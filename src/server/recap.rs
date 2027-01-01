//! `/api/recap`: what happened while the owner was away, and the year in numbers. What waits for an
//! answer is not repeated here: `GET /api/approvals` has it, with the whole card.

use super::*;

/// What happened since the owner last used Heron.
async fn get_recap(State(st): S) -> ApiResult {
    Ok(Json(crate::recap::since_seen(&st.app.store)?))
}

#[derive(Deserialize)]
struct Seen {
    /// The `until` of the recap that was read. Without it, now: the owner is using Heron.
    until: Option<i64>,
}

async fn post_seen(State(st): S, Json(b): Json<Seen>) -> ApiResult {
    let at = crate::recap::seen(&st.app.store, b.until.unwrap_or_else(crate::util::now_ts))?;
    Ok(Json(json!({"seen": at})))
}

#[derive(Deserialize)]
struct Year {
    year: Option<i32>,
}

async fn get_year(State(st): S, Query(q): Query<Year>) -> ApiResult {
    use chrono::Datelike;
    Ok(Json(crate::recap::year(&st.app.store, q.year.unwrap_or_else(|| chrono::Local::now().year()))?))
}

#[derive(Deserialize)]
struct Estimate {
    agent: String,
    minutes: i64,
}

/// How long one bot's usual job took the owner before.
async fn post_estimate(State(st): S, Json(b): Json<Estimate>) -> ApiResult {
    crate::recap::estimate(&st.app.store, &b.agent, b.minutes)?;
    Ok(Json(json!({"agent": b.agent, "minutes": b.minutes})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/recap", get(get_recap))
        .route("/recap/seen", post(post_seen))
        .route("/recap/year", get(get_year))
        .route("/recap/estimates", post(post_estimate))
}
