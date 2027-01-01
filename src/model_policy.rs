use crate::{config::Config, store::Store};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::future::Future;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum ModelPolicy {
    #[default]
    Configured,
    LocalOnly,
    ZeroRetention,
    #[serde(skip_deserializing)]
    Unavailable,
}

tokio::task_local! {
    static ACTIVE: ModelPolicy;
}

#[derive(Debug)]
pub(crate) struct Blocked(&'static str);

impl std::fmt::Display for Blocked {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}

impl std::error::Error for Blocked {}

pub(crate) fn current() -> ModelPolicy {
    ACTIVE.try_with(|policy| *policy).unwrap_or_default()
}

pub(crate) fn check(provider: &str) -> Result<()> {
    current().allows(provider)
}

pub(crate) fn check_client(client: &dyn crate::llm::Llm) -> Result<()> {
    if current() != ModelPolicy::Configured {
        check(&client.requested_provider())?;
    }
    Ok(())
}

pub(crate) fn provider(cfg: &Config) -> String {
    if crate::llm::is_demo(cfg) {
        "demo".into()
    } else if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) {
        cfg.llm.provider.trim().to_owned()
    } else {
        crate::spending::routes::provider(cfg)
    }
}

pub(crate) fn before_handoff(store: &Store, cfg: &Config, to: &str) -> Result<()> {
    if current() == ModelPolicy::Configured {
        return Ok(());
    }
    if to == crate::accounts::SETTINGS {
        return check(&provider(cfg));
    }
    let account = crate::accounts::get(store, to)?;
    check(&provider(&crate::accounts::config_for(cfg, &account, None)))
}

impl ModelPolicy {
    pub(crate) fn stored(value: Option<&str>) -> Self {
        match value {
            None => Self::Configured,
            Some(raw) => serde_json::from_str(raw).unwrap_or(Self::Unavailable),
        }
    }

    fn read(store: &Store, key: &str) -> Self {
        match store.kv_read(key) {
            Ok(raw) => Self::stored(raw.as_deref()),
            Err(_) => Self::Unavailable,
        }
    }

    pub(crate) fn session(store: &Store, sid: &str) -> Self {
        Self::read(store, &format!("session_model_policy:{sid}"))
    }

    pub(crate) fn schedule(store: &Store, id: i64) -> Self {
        Self::read(store, &format!("job_model_policy:{id}"))
    }

    pub(crate) fn attach(self, store: &Store, sid: &str) -> Result<()> {
        if self == Self::Configured {
            return Ok(());
        }
        let key = format!("session_model_policy:{sid}");
        store.try_kv_update(&key, |old| Ok(serde_json::to_string(&self.max(Self::stored(old.as_deref())))?))?;
        Ok(())
    }

    pub(crate) async fn scope<F: Future>(self, work: F) -> F::Output {
        ACTIVE.scope(self.max(current()), Box::pin(work)).await
    }

    pub(crate) fn allows(self, target: &str) -> Result<()> {
        if self == Self::Unavailable {
            return Err(Blocked("Could not verify this job’s AI privacy setting. Check the job on your Mac before trying again.").into());
        }
        if self == Self::Configured || matches!(target, "demo" | "replay") {
            return Ok(());
        }
        if self == Self::ZeroRetention {
            return Err(Blocked("Stopped before sending. Zero data retention is unverified for this account, endpoint and request.").into());
        }
        match target.split_once(':') {
            Some(("http" | "anthropic", host)) if crate::llm::host_is_loopback(host) => Ok(()),
            _ => Err(Blocked("Stopped before sending. This job only allows AI endpoints on this Mac. Choose a local model in Settings.").into()),
        }
    }
}
