//! Where the phone app's characters live.

use super::looks::{answered, count, describer, words};
use super::*;
use crate::places::{self, Place};

/// The `place` a request names. None: not mentioned. Some(None): back to the lake.
fn place_field(b: &Value) -> std::result::Result<Option<Option<Place>>, ApiError> {
    let Some(place) = b.get("place") else { return Ok(None) };
    if place.is_null() {
        return Ok(Some(None));
    }
    let place = serde_json::from_value::<Place>(place.clone()).ok().filter(|_| place.is_object()).and_then(|p| p.checked().ok());
    place.map(|p| Some(Some(p))).ok_or_else(|| bad("That place is not one Heron can draw."))
}

pub(super) async fn get_place(State(st): S) -> ApiResult {
    Ok(Json(json!({"place": places::saved(&st.app.store)})))
}

/// Save a place. Null goes back to the lake.
pub(super) async fn set_place(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let Some(place) = place_field(&b)? else { return Err(bad("Say which place.")) };
    Ok(Json(json!({"place": places::save(&st.app.store, place)?})))
}

/// Turn the owner's words into a place to try. It starts from `place` when one is sent, or from the saved
/// one, and saves nothing.
pub(super) async fn describe(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let words = words(&b)?;
    let now = place_field(&b)?.flatten().unwrap_or_else(|| places::saved(&st.app.store));
    let model = describer(&st)?;
    let made = answered(true, places::describe(&*st.app.llm, &model, &now, words)).await?;
    count(&st, &made.usage);
    Ok(Json(json!({"place": made.place, "note": made.note})))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::mac;
    use super::*;
    use crate::llm::Message;

    #[tokio::test]
    async fn a_phone_describes_a_place_and_only_what_is_kept_is_saved() {
        let answers = vec![Message::assistant(r##"{"place": {"scene": "beach", "hour": "dusk", "land": "#e6a5b4", "things": ["lighthouse"]}, "note": ""}"##), Message::assistant("No.")];
        let mac = mac(answers, |_| {}).await;
        let phone = mac.pair().await;
        let lake = phone.json("GET", "/place", Value::Null).await;
        assert_eq!((lake["place"]["scene"].as_str(), lake["place"]["hour"].as_str()), (Some("lake"), Some("clock")));
        let made = phone.json("POST", "/place/describe", json!({"words": "a pink beach at sunset with a lighthouse"})).await;
        assert_eq!((made["place"]["scene"].as_str(), made["place"]["things"][0].as_str()), (Some("beach"), Some("lighthouse")));
        assert_eq!(phone.json("GET", "/place", Value::Null).await, lake, "it is only tried");
        assert_eq!(phone.json("POST", "/place", json!({"place": made["place"]})).await["place"], made["place"]);
        assert_eq!(phone.json("GET", "/place", Value::Null).await["place"], made["place"]);
        for (path, body, status) in [("/place", json!({}), 400), ("/place", json!({"place": "beach"}), 400), ("/place", json!({"place": {"scene": "volcano"}}), 400), ("/place/describe", json!({"words": " "}), 400), ("/place/describe", json!({"words": "x".repeat(601)}), 400), ("/place/describe", json!({"words": "x"}), 502)] {
            assert_eq!(phone.send("POST", path, body.clone()).await.status(), status, "{path} {body}");
        }
        assert_eq!(phone.json("POST", "/place", json!({"place": null})).await, lake);
    }
}
