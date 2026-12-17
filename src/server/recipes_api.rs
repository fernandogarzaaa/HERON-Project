//! Heron recipes over the API (see [`crate::recipes`]). Every route is local-only, like the other
//! settings routes: another device can neither preview nor import a recipe.
//!
//! * `GET /api/recipes`: the bundled examples, `[{id, name, description, when, placeholders, text}]`.
//! * `POST /api/recipes/preview {text | bundled, values?}`: what it does and the permissions it needs.
//! * `POST /api/recipes/dry-run {text | bundled, values}`: `{status, steps, notices, error, check}`; nothing runs for real.
//! * `POST /api/recipes/import {text | bundled, values, check}`: `{id, enabled: false, allow: ""}`.
//! * `GET /api/recipes/export/{id}`: one of the owner's automations as recipe JSON, `{text}`.

use super::{bad, ApiError, ApiResult, S};
use crate::recipes::{self, Recipe};
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::Json;
use serde::Deserialize;
use serde_json::json;
use std::collections::BTreeMap;

#[derive(Deserialize)]
pub(super) struct RecipeBody {
    #[serde(default)]
    text: Option<String>,
    #[serde(default)]
    bundled: Option<String>,
    #[serde(default)]
    values: BTreeMap<String, String>,
    #[serde(default)]
    check: String,
}

impl RecipeBody {
    fn recipe(&self) -> std::result::Result<Recipe, ApiError> {
        let text = match (&self.text, &self.bundled) {
            (Some(t), None) => t.as_str(),
            (None, Some(id)) => recipes::bundled(id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "There is no bundled recipe by that name.".into()))?,
            _ => return Err(bad("Send the recipe as text, or name a bundled one.")),
        };
        Recipe::parse(text).map_err(|e| bad(&format!("{e:#}")))
    }
}

pub(super) async fn list_recipes() -> ApiResult {
    let mut out = vec![];
    for b in recipes::BUNDLED {
        let r = Recipe::parse(b.text)?;
        out.push(json!({"id": b.id, "name": r.name, "description": r.description, "when": r.when, "placeholders": r.placeholders, "text": b.text}));
    }
    Ok(Json(json!(out)))
}

pub(super) async fn preview_recipe(State(st): S, Json(b): Json<RecipeBody>) -> ApiResult {
    let recipe = b.recipe()?;
    Ok(Json(recipes::preview(&st.app, &recipe, &b.values)))
}

pub(super) async fn dry_run_recipe(State(st): S, Json(b): Json<RecipeBody>) -> ApiResult {
    let filled = b.recipe()?.fill(&b.values, &st.app.tools.names()).map_err(|e| bad(&format!("{e:#}")))?;
    let (record, check) = recipes::dry_run(&filled).await.map_err(|e| bad(&format!("{e:#}")))?;
    let mut out = json!(record);
    out["check"] = json!(check);
    out["outline"] = json!(filled.workflow.describe());
    Ok(Json(out))
}

pub(super) async fn import_recipe(State(st): S, Json(b): Json<RecipeBody>) -> ApiResult {
    let filled = b.recipe()?.fill(&b.values, &st.app.tools.names()).map_err(|e| bad(&format!("{e:#}")))?;
    if b.check != filled.check() {
        return Err(ApiError(StatusCode::CONFLICT, "Run the dry run of this recipe, with these values, before importing it.".into()));
    }
    let id = recipes::import(&st.app, &filled, &b.check).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({"id": id, "name": filled.name, "enabled": false, "allow": ""})))
}

pub(super) async fn export_recipe(State(st): S, Path(id): Path<i64>) -> ApiResult {
    let schedule = st.app.store.get_schedule(id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "That job no longer exists.".into()))?;
    let recipe = Recipe::export(&schedule).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({"text": serde_json::to_string_pretty(&recipe)?})))
}
