//! Recurring owner requests: list the proposals, confirm one, or dismiss it.
//! Confirming saves a job that is off. Nothing runs until the owner turns it on.

use super::*;
use crate::habits::{self, Proposal};

fn row(p: &Proposal) -> Value {
    json!({
        "id": p.id, "title": p.title, "prompt": p.prompt, "count": p.count,
        "status": p.status, "schedule_id": p.schedule_id,
    })
}

async fn list(State(st): S) -> ApiResult {
    let all = habits::list(&st.app.store).map_err(|_| {
        ApiError(StatusCode::INTERNAL_SERVER_ERROR, "Could not read saved habits. Try refreshing the list.".into())
    })?;
    let open: Vec<_> = all.iter().filter(|p| p.status == "proposed").map(row).collect();
    Ok(Json(json!({"open": open, "all": all.iter().map(row).collect::<Vec<_>>()})))
}

async fn confirm(State(st): S, Path(id): Path<String>) -> ApiResult {
    let proposal = habits::confirm(&st.app.store, &id).map_err(|e| bad(&e.to_string()))?;
    st.app.wake_idle();
    Ok(Json(row(&proposal)))
}

async fn dismiss(State(st): S, Path(id): Path<String>) -> ApiResult {
    let proposal = habits::dismiss(&st.app.store, &id).map_err(|e| bad(&e.to_string()))?;
    Ok(Json(row(&proposal)))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/habits", get(list))
        .route("/habits/{id}/confirm", post(confirm))
        .route("/habits/{id}/dismiss", post(dismiss))
}
