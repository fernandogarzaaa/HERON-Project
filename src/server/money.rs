//! Bills and subscriptions: the list, a drafted cancellation, and what the owner says about a row.
//! Nothing here pays, cancels or sends.

use super::*;
use crate::money::{self, Bill, Settings};

fn failed(e: anyhow::Error) -> super::ApiError {
    if e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() {
        return super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into());
    }
    let msg = format!("{e:#}");
    if msg == "unknown_bill" {
        return super::ApiError(StatusCode::NOT_FOUND, "That bill is gone.".into());
    }
    super::bad(&msg)
}

/// Some subscriptions end only in a shop's own settings, whatever is written to them.
fn where_to_cancel(b: &Bill) -> Option<&'static str> {
    match money::read::domain(&b.address).as_str() {
        "apple.com" => Some("Subscriptions bought through Apple end in the App Store: click your name, then Account Settings, then Subscriptions."),
        "google.com" => Some("Subscriptions bought through Google Play end there, under Payments & subscriptions."),
        "paypal.com" => Some("PayPal ends regular payments in your PayPal settings, under automatic payments."),
        _ => None,
    }
}

fn row(b: &Bill, now: i64) -> Value {
    let v = b.view(now);
    let last = b.facts.last();
    json!({
        "id": b.id, "name": b.name, "address": b.address, "write_to": b.write_to(), "subscription": v.subscription, "amount": v.amount, "every": v.every,
        "last_paid": v.last_paid, "next": v.next, "events": v.events, "is_new": b.is_new(), "asked_to_cancel": b.asked_to_cancel, "ended": b.ended, "draft": b.draft,
        "quote": last.map(|f| &f.quote), "subject": last.map(|f| &f.subject), "at": last.map(|f| f.at).unwrap_or(0), "where_to_cancel": where_to_cancel(b),
    })
}

async fn list(State(st): super::S) -> super::ApiResult {
    let (store, cfg, now) = (&st.app.store, st.app.cfg(), crate::util::now_ts());
    let s = money::settings(store);
    let all = money::list(store);
    let shown: Vec<&Bill> = all.iter().filter(|b| b.counts()).collect();
    let can_read = cfg.sources.email.is_some() || store.kv_get("mail_local").is_some() || crate::oauth::Provider::ALL.into_iter().any(|p| crate::oauth::connected_accounts(&cfg, p).is_ok_and(|a| !a.is_empty()));
    let (looked_at, note) = money::run::status(store);
    Ok(Json(json!({"bills": shown.iter().map(|b| row(b, now)).collect::<Vec<_>>(), "a_month": money::a_month(&all, now), "on": s.on, "days": s.days, "can_read_mail": can_read, "looked_at": looked_at, "note": note})))
}

#[derive(Deserialize)]
struct Change {
    /// Remove every bill. Only with the switch off.
    #[serde(default)]
    forget: bool,
    on: Option<bool>,
    days: Option<u8>,
}

async fn set(State(st): super::S, Json(b): Json<Change>) -> super::ApiResult {
    let store = &st.app.store;
    let was = money::settings(store);
    let now = Settings { on: b.on.unwrap_or(was.on), days: b.days.unwrap_or(was.days) };
    money::save_settings(store, &now).map_err(failed)?;
    if now.on != was.on {
        store.audit("bills", "bills.mail", if now.on { "on" } else { "off" }, "user-local", "");
        money::run::look_soon(store)?;
    }
    if b.forget {
        if now.on {
            return Err(super::bad("Turn off the mail switch first."));
        }
        money::forget_all(store)?;
        store.audit("bills", "bills.forget", "", "user-local", "");
    }
    list(State(st)).await
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Said {
    /// It is theirs.
    Mine,
    /// It is not, or it is none.
    NotMine,
    /// Paid, or kept as it is.
    Settled,
    /// It is not cancelled, whatever a mail said.
    Active,
    /// They sent the cancellation.
    AskedToCancel,
    /// It is cancelled.
    Ended,
    /// It was not cancelled after all.
    Resumed,
}

#[derive(Deserialize)]
struct Mark {
    said: Said,
}

async fn mark(State(st): super::S, Path(id): Path<String>, Json(b): Json<Mark>) -> super::ApiResult {
    let (store, now) = (&st.app.store, crate::util::now_ts());
    let bill = match b.said {
        Said::Mine => money::change(store, &id, |b| b.mine = true),
        Said::NotMine => money::change(store, &id, |b| b.hidden = true),
        Said::Settled => money::settle(store, &id, false, now),
        Said::Active => money::settle(store, &id, true, now),
        Said::AskedToCancel => money::change(store, &id, |b| b.asked_to_cancel = Some(now)),
        Said::Ended => money::change(store, &id, |b| {
            b.ended = Some(now);
            b.ended_by_owner = Some(now);
            b.mine = true;
        }),
        Said::Resumed => money::change(store, &id, |b| {
            b.ended = None;
            b.ended_by_owner = None;
            b.asked_to_cancel = None;
        }),
    };
    Ok(Json(row(&bill.map_err(failed)?, now)))
}

async fn draft(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(row(&st.app.draft_cancellation(&id).await.map_err(failed)?, crate::util::now_ts())))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/bills", get(list).post(set)).route("/bills/{id}/mark", post(mark)).route("/bills/{id}/draft", post(draft))
}
