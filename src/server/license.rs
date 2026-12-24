//! Settings › License. Anyone signed in may see it; the key is changed only on this computer.

use super::*;

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/license", get(show)).route("/license/activate", post(activate)).route("/license/remove", post(remove))
}

async fn show(State(st): super::S) -> Json<Value> {
    Json(crate::license::describe(&st.app.store))
}

#[derive(Deserialize)]
struct KeyBody {
    key: String,
}

async fn activate(State(st): super::S, headers: HeaderMap, Json(b): Json<KeyBody>) -> super::ApiResult {
    connectors::local_connector_admin(&st, &headers)?;
    crate::license::activate(&st.app.store, &b.key).await.map_err(said)?;
    st.app.store.audit("license", "license.activate", "", "user-local", "key added");
    Ok(show(State(st)).await)
}

async fn remove(State(st): super::S, headers: HeaderMap) -> super::ApiResult {
    connectors::local_connector_admin(&st, &headers)?;
    crate::license::remove(&st.app.store).await.map_err(said)?;
    st.app.store.audit("license", "license.remove", "", "user-local", "key removed");
    Ok(show(State(st)).await)
}

/// The sentence for the person, without the technical cause under it.
fn said(e: anyhow::Error) -> super::ApiError {
    super::bad(&e.to_string())
}
