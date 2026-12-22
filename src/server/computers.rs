//! The owner's other computers: list, add, remove. This computer only, like every route the phone
//! package is not given.

use super::*;
use crate::computers;

async fn list(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"computers": computers::all(&st.app.store)?})))
}

#[derive(Deserialize)]
struct Add {
    name: String,
    address: String,
    #[serde(default)]
    folder: String,
}

async fn add(State(st): super::S, Json(b): Json<Add>) -> super::ApiResult {
    let said = computers::add(&st.app.store, &b.name, &b.address, &b.folder).await?;
    Ok(Json(json!({"said": said})))
}

async fn remove(State(st): super::S, Path(name): Path<String>) -> super::ApiResult {
    computers::remove(&st.app.store, &name)?;
    Ok(Json(json!({"removed": true})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/computers", get(list).post(add)).route("/computers/{name}", axum::routing::delete(remove))
}
