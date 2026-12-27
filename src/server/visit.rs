//! Travel, Dress-Up finish, and feeding for the visit stage.

use super::*;
use crate::visit::{self, VisitStage};

pub(super) async fn get_visit(State(st): S) -> ApiResult {
    Ok(Json(json!({ "visit": visit::saved(&st.app.store) })))
}

fn told(st: &ServerState, stage: &crate::visit::VisitStage) {
    st.app.events.publish("", "", json!({"type": "visit_changed", "visit": stage}));
}

/// Save Travel, finish, and feeding counters. Looks stay on `/looks`.
pub(super) async fn set_visit(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let Some(raw) = b.get("visit") else {
        return Err(bad("Say which visit."));
    };
    let mut stage = serde_json::from_value::<VisitStage>(raw.clone())
        .map_err(|_| bad("That visit is not one Heron can keep."))?;
    // Feeding counters belong to POST /visit/feed. A Travel or finish save must not wipe them.
    let current = visit::saved(&st.app.store);
    stage.last_fed_at = current.last_fed_at;
    stage.favorite_treat = current.favorite_treat;
    stage.fed_count = current.fed_count;
    let saved = visit::save(&st.app.store, stage)
        .map_err(|_| bad("That visit is not one Heron can keep."))?;
    told(&st, &saved);
    Ok(Json(json!({ "visit": saved })))
}

/// Give Heron a treat. The count and the favourite stay on the computer.
pub(super) async fn feed(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let treat = b["treat"].as_str().unwrap_or("").trim();
    if treat.is_empty() {
        return Err(bad("Say which treat."));
    }
    let at = b["at"]
        .as_f64()
        .unwrap_or_else(|| crate::util::now_ts() as f64);
    let saved = visit::feed(&st.app.store, treat, at)
        .map_err(|_| bad("That treat is not one Heron can eat."))?;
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
