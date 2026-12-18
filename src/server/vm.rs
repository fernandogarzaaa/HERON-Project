//! Computer-use and VM routes. The handlers live in `crate::computer` and `crate::vm`.

use super::*;

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/computer/status", get(crate::computer::routes::status))
        .route("/computer/ready", post(crate::computer::routes::ready))
        .route("/computer/result", post(crate::computer::routes::result))
        .route("/computer/end", post(crate::computer::routes::end))
        .route("/computer/pending", get(crate::computer::routes::pending))
        .merge(crate::vm::api())
}
