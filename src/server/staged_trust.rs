//! Owner-only staged-trust report and seal. Reads and seals stay on this computer.

use super::*;
use axum::extract::Query;

#[derive(Deserialize)]
pub(super) struct Window {
    days: Option<u32>,
}

#[derive(Deserialize)]
pub(super) struct SealBody {
    class_id: String,
}

pub(super) async fn get_report(
    State(st): S,
    peer: Option<axum::extract::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Query(q): Query<Window>,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let days = q.days.unwrap_or(14).max(1) as i64;
    let since = crate::util::now_ts() - days * 86_400;
    let report = crate::staged_trust::report_since(&st.app.store, since)
        .map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!(report)))
}

pub(super) async fn list_classes(
    State(st): S,
    peer: Option<axum::extract::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let proposed =
        crate::staged_trust::proposals(&st.app.store).map_err(|e| bad(&format!("{e:#}")))?;
    let sealed = crate::staged_trust::classes(&st.app.store).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({ "proposed": proposed, "sealed": sealed })))
}

pub(super) async fn seal_class(
    State(st): S,
    peer: Option<axum::extract::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(b): Json<SealBody>,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let class = crate::staged_trust::seal(&st.app.store, &b.class_id)
        .map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!(class)))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/staged-trust/report", get(get_report))
        .route("/staged-trust/classes", get(list_classes))
        .route("/staged-trust/seal", post(seal_class))
}
