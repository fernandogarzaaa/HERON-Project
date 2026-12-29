//! Travel, Dress-Up finish, and feeding for the visit stage.

use super::*;
use crate::visit::{self, VisitStage};

pub(super) async fn get_visit(State(st): S) -> ApiResult {
    let stage = visit::saved(&st.app.store).map_err(|_| save_error())?;
    Ok(Json(json!({ "visit": stage })))
}

fn told(st: &ServerState, stage: &crate::visit::VisitStage) {
    st.app.events.publish("", "", json!({"type": "visit_changed", "visit": stage}));
}

fn save_error() -> ApiError {
    ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "The Mac could not read or save your visit. Check the Mac and try again.")
}

#[derive(Deserialize)]
struct Update {
    visit: VisitStage,
    change: Option<visit::Change>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FinishUpdate {
    expected: String,
    next: String,
}

pub(super) async fn set_visit(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let saved = if let Some(change) = b.get("replaceFinish") {
        if b.get("visit").is_some() || b.get("change").is_some() {
            return Err(bad("Send only the finish change."));
        }
        let FinishUpdate { expected, next } = serde_json::from_value(change.clone())
            .map_err(|_| bad("Send both the original and new finish."))?;
        if !visit::FINISHES.contains(&expected.as_str()) || !visit::FINISHES.contains(&next.as_str()) {
            return Err(bad("Choose a finish from the list."));
        }
        visit::replace_finish(&st.app.store, &expected, next).map_err(|error| {
            if error.is::<visit::FinishChanged>() {
                ApiError(StatusCode::CONFLICT, error.to_string())
            } else {
                save_error()
            }
        })?
    } else {
        let Update { visit: stage, change } = serde_json::from_value(b)
            .map_err(|_| bad("That visit is not one Heron can keep."))?;
        let stage = stage.checked().map_err(|_| bad("Choose a room and finish from the list."))?;
        visit::save(&st.app.store, stage, change).map_err(|_| save_error())?
    };
    told(&st, &saved);
    Ok(Json(json!({ "visit": saved })))
}

/// Give Heron a treat. The count and the favourite stay on the computer.
pub(super) async fn feed(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let treat = b["treat"].as_str().unwrap_or("").trim();
    if treat.is_empty() {
        return Err(bad("Say which treat."));
    }
    let at = match b.get("at") {
        None | Some(Value::Null) => crate::util::now_ts() as f64,
        Some(value) => value.as_f64().ok_or_else(|| bad("The feeding time is invalid."))?,
    };
    if !visit::TREATS.contains(&treat) || !at.is_finite() || at < 0.0 {
        return Err(bad("Choose an available treat and a valid feeding time."));
    }
    let saved = visit::feed(&st.app.store, treat, at).map_err(|_| save_error())?;
    told(&st, &saved);
    Ok(Json(json!({ "visit": saved })))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/visit", get(get_visit).post(set_visit))
        .route("/visit/feed", post(feed))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::mac;
    use super::*;

    #[tokio::test]
    async fn a_phone_keeps_travel_finish_and_feeding_on_the_computer() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let first = phone.json("GET", "/visit", Value::Null).await;
        assert_eq!(first["visit"]["visit"]["kind"].as_str(), Some("lake"));
        assert_eq!(first["visit"]["finish"].as_str(), Some("satin"));
        assert_eq!(first["visit"]["fedCount"].as_u64(), Some(0));

        let kept = phone
            .json(
                "POST",
                "/visit",
                json!({"visit": {"visit": {"kind": "office", "id": "loft"}, "finish": "ceramic", "lastFedAt": 0, "favoriteTreat": "", "fedCount": 0}}),
            )
            .await;
        assert_eq!(kept["visit"]["visit"]["id"].as_str(), Some("loft"));
        assert_eq!(kept["visit"]["finish"].as_str(), Some("ceramic"));
        assert_eq!(
            phone.json("GET", "/visit", Value::Null).await["visit"]["visit"]["id"].as_str(),
            Some("loft")
        );

        let fed = phone
            .json(
                "POST",
                "/visit/feed",
                json!({"treat": "berry-tart", "at": 42.0}),
            )
            .await;
        assert_eq!(fed["visit"]["fedCount"].as_u64(), Some(1));
        assert_eq!(fed["visit"]["favoriteTreat"].as_str(), Some("berry-tart"));
        assert_eq!(fed["visit"]["lastFedAt"].as_f64(), Some(42.0));
        assert_eq!(
            fed["visit"]["visit"]["id"].as_str(),
            Some("loft"),
            "feeding keeps the room"
        );

        for (path, body, status) in [
            ("/visit", json!({}), 400),
            (
                "/visit",
                json!({"visit": {"visit": {"kind": "office", "id": "attic"}, "finish": "satin"}}),
                400,
            ),
            (
                "/visit",
                json!({"visit": {"visit": {"kind": "lake", "id": "lake"}, "finish": "neon"}}),
                400,
            ),
            ("/visit/feed", json!({}), 400),
            ("/visit/feed", json!({"treat": "pizza"}), 400),
        ] {
            assert_eq!(
                phone.send("POST", path, body.clone()).await.status(),
                status,
                "{path} {body}"
            );
        }
        assert_eq!(
            phone.json("POST", "/visit", json!({"visit": {"visit": {"kind": "outdoor", "id": "terrace"}, "finish": "wood", "fedCount": 1, "favoriteTreat": "berry-tart", "lastFedAt": 42.0}})).await["visit"]["visit"]["kind"].as_str(),
            Some("outdoor")
        );
    }

}
