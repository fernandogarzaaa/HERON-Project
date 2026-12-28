use anyhow::{anyhow, Result};
use reqwest::Client;
use std::sync::Arc;
use tokio::sync::OnceCell;

/// Building a client reads the system trust store. Keep that work off startup and
/// the async worker, and keep each connection pool with the policy that built it.
pub(crate) struct LazyClient {
    client: OnceCell<Client>,
    build: Arc<dyn Fn() -> reqwest::Result<Client> + Send + Sync>,
}

impl LazyClient {
    pub(crate) fn new(build: impl Fn() -> reqwest::Result<Client> + Send + Sync + 'static) -> Self {
        Self { client: OnceCell::new(), build: Arc::new(build) }
    }

    pub(crate) async fn get(&self) -> Result<&Client> {
        self.client.get_or_try_init(|| async {
            let build = self.build.clone();
            tokio::task::spawn_blocking(move || build()).await
                .map_err(|_| anyhow!("HTTP client setup was interrupted. Try again."))?
                .map_err(|_| anyhow!("Could not set up the HTTP client. Check the system network settings and try again."))
        }).await
    }

    #[cfg(test)]
    pub(crate) fn initialized(&self) -> bool {
        self.client.initialized()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[tokio::test]
    async fn deferred_client_retries_a_failed_build_then_reuses_one_pool() {
        let builds = Arc::new(AtomicUsize::new(0));
        let attempts = builds.clone();
        let runtime = std::thread::current().id();
        let client = LazyClient::new(move || {
            assert_ne!(std::thread::current().id(), runtime);
            let builder = Client::builder().no_proxy().tls_built_in_root_certs(false);
            if attempts.fetch_add(1, Ordering::Relaxed) == 0 {
                return builder.user_agent("invalid\nheader").build();
            }
            builder.build()
        });
        assert_eq!(builds.load(Ordering::Relaxed), 0);
        let error = client.get().await.unwrap_err();
        assert!(!format!("{error:#}").contains("invalid"));
        assert_eq!(builds.load(Ordering::Relaxed), 1);
        let (first, second) = tokio::join!(client.get(), client.get());
        assert!(std::ptr::eq(first.unwrap(), second.unwrap()));
        client.get().await.unwrap();
        assert_eq!(builds.load(Ordering::Relaxed), 2);
    }
}
