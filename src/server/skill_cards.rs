//! Save a completed run as a skill, edit the card, and export a redacted pack.

use super::{bad, ApiError, ApiResult, S};
use crate::skill_export::{self, RunSummary, SkillCard};
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;

#[derive(Deserialize)]
pub(super) struct SaveBody {
    #[serde(default)]
    run_id: Option<String>,
    #[serde(default)]
    run: Option<RunSummary>,
}

fn failed(e: anyhow::Error) -> ApiError {
    let msg = format!("{e:#}");
    if msg.contains("not on this computer") {
        return ApiError(StatusCode::NOT_FOUND, msg);
    }
    bad(&msg)
}

pub(super) async fn list_cards(State(st): S) -> ApiResult {
    let cards = skill_export::current_cards(&st.app.store, &st.app.cfg()).map_err(failed)?;
    Ok(Json(json!({ "cards": cards })))
}

pub(super) async fn get_card(State(st): S, Path(id): Path<String>) -> ApiResult {
    Ok(Json(json!(skill_export::get_card(&st.app.store, &id).map_err(failed)?)))
}

pub(super) async fn save_from_run(State(st): S, headers: HeaderMap, Json(body): Json<SaveBody>) -> ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let cfg = st.app.cfg();
    let card = match (body.run_id, body.run) {
        (Some(id), None) => skill_export::save_run(&st.app.store, &cfg, &id),
        (None, Some(run)) => skill_export::save_summary(&st.app.store, &cfg, run),
        (Some(id), Some(mut run)) => {
            if run.id.is_empty() {
                run.id = id;
            } else if run.id != id {
                return Err(bad("The run id and the run summary id do not match."));
            }
            skill_export::save_summary(&st.app.store, &cfg, run)
        }
        (None, None) => return Err(bad("Send a run id or a run summary.")),
    }
    .map_err(failed)?;
    st.app.store.audit("skills", "skill.from_run", &card.slug, "user-local", &card.source_run_id);
    Ok(Json(json!(card)))
}

pub(super) async fn update_card(State(st): S, headers: HeaderMap, Path(id): Path<String>, Json(card): Json<SkillCard>) -> ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let saved = skill_export::update_card(&st.app.store, &st.app.cfg(), &id, card).map_err(failed)?;
    Ok(Json(json!(saved)))
}

pub(super) async fn export_card(State(st): S, Path(id): Path<String>) -> ApiResult {
    let pack = skill_export::export_card(&st.app.store, &id).map_err(failed)?;
    Ok(Json(json!(pack)))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/skill-cards", get(list_cards))
        .route("/skill-cards/from-run", post(save_from_run))
        .route("/skill-cards/{id}", get(get_card).post(update_card))
        .route("/skill-cards/{id}/export", get(export_card))
}
