//! Self-evolution routes. The handlers live in `crate::evolution`.

use super::*;

impl crate::evolution::routes::EvolutionAccess for Arc<super::ServerState> {
    fn store(&self) -> crate::store::Store {
        self.app.store.clone()
    }

    fn evolution_config(&self) -> crate::config::EvolutionConfig {
        self.app.cfg().evolution.clone()
    }

    fn home(&self) -> std::path::PathBuf {
        self.app.cfg().home.clone()
    }
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .merge(crate::evolution::routes::routes::<Arc<ServerState>>())
}
