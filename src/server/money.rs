//! Bills and subscriptions: the list, a drafted cancellation, and what the owner says about a row.
//! Nothing here pays, cancels or sends.

use super::*;
use crate::login_import::Hidden;
use crate::money::statement::{self, Account};
use crate::money::{self, Bill, Settings};
use axum::body::Bytes;
use base64::Engine;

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
    Ok(Json(json!({"bills": shown.iter().map(|b| row(b, now)).collect::<Vec<_>>(), "a_month": money::a_month(&all, now), "on": s.on, "days": s.days, "can_read_mail": can_read, "looked_at": looked_at, "note": note, "statements": statements(&st).await})))
}

#[derive(Deserialize)]
struct Change {
    /// Remove every bill. Only with the switch off.
    #[serde(default)]
    forget: bool,
    on: Option<bool>,
    days: Option<u8>,
    /// Whether conversations may look at the statements.
    statements: Option<bool>,
    /// Whether Heron looks for statements in the mail.
    statements_mail: Option<bool>,
}

async fn set(State(st): super::S, Json(b): Json<Change>) -> super::ApiResult {
    let store = &st.app.store;
    let was = money::settings(store);
    let now = Settings { on: b.on.unwrap_or(was.on), days: b.days.unwrap_or(was.days), statements: b.statements.unwrap_or(was.statements), statements_mail: b.statements_mail.unwrap_or(was.statements_mail) };
    if b.forget && now.on {
        return Err(super::bad("Turn off the mail switch first."));
    }
    money::save_settings(store, &now).map_err(failed)?;
    if now.on != was.on {
        store.audit("bills", "bills.mail", if now.on { "on" } else { "off" }, "user-local", "");
        money::run::look_soon(store)?;
    }
    if now.statements != was.statements {
        store.audit("bills", "statements.chat", if now.statements { "on" } else { "off" }, "user-local", "");
    }
    if now.statements_mail != was.statements_mail {
        store.audit("bills", "statements.mail", if now.statements_mail { "on" } else { "off" }, "user-local", "");
        statement::mail::switched(store)?;
    }
    if b.forget {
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

/// The accounts with what came in and went out each month. Their rows are asked for one month at a time.
async fn statements(st: &Arc<super::ServerState>) -> Value {
    let (app, in_chat) = (st.app.clone(), money::settings(&st.app.store).statements);
    let read = tokio::task::spawn_blocking(move || statement::list(&app.store, &app.cfg().home)).await;
    let (accounts, problem) = match read {
        Ok(Ok(all)) => (all, None),
        _ => (vec![], Some("The statements on this computer could not be opened.")),
    };
    json!({"accounts": accounts.iter().map(account).collect::<Vec<_>>(), "in_chat": in_chat, "problem": problem, "mail": statement::mail::shown(&st.app)})
}

fn account(a: &Account) -> Value {
    let last = a.rows.last();
    json!({
        "id": a.id, "name": a.name, "currency": a.currency, "months": a.months(), "from": a.rows.first().map(|r| r.day), "to": last.map(|r| r.day),
        "unsure": a.rows.iter().filter(|r| !r.sure).count(),
    })
}

/// The body holds a statement and its password, so no error quotes it.
#[derive(Deserialize)]
struct NewStatement {
    /// Base64.
    data: String,
    file: String,
    #[serde(default)]
    password: Hidden,
    #[serde(default)]
    account: String,
}

async fn add_statement(State(st): super::S, body: Bytes) -> super::ApiResult {
    let new: NewStatement = serde_json::from_slice(&body).map_err(|_| super::bad("Choose a PDF or a CSV file."))?;
    drop(body);
    let bytes = base64::engine::general_purpose::STANDARD.decode(&new.data).map_err(|_| super::bad("Choose a PDF or a CSV file."))?;
    let app = st.app.clone();
    let work = move || statement::add(&app.store, &app.cfg().home, &statement::File { bytes, name: &new.file, password: &new.password.0, account: &new.account });
    let added = tokio::task::spawn_blocking(work).await.map_err(|_| super::bad("Heron couldn't read this file."))?.map_err(failed)?;
    st.app.store.audit("bills", "statements.add", "", "user-local", "");
    let mut all = list(State(st)).await?;
    all.0["added"] = json!(added);
    Ok(all)
}

/// The password is for the files only, so no error quotes the body.
#[derive(Deserialize)]
struct OpenStatements {
    bank: String,
    password: Hidden,
}

async fn open_statements(State(st): super::S, body: Bytes) -> super::ApiResult {
    let b: OpenStatements = serde_json::from_slice(&body).map_err(|_| super::bad("Type the password first."))?;
    drop(body);
    let opened = st.app.open_statements(&b.bank, &b.password.0).await.map_err(failed)?;
    st.app.store.audit("bills", "statements.open", "", "user-local", "");
    let mut all = list(State(st)).await?;
    all.0["opened"] = json!(opened);
    Ok(all)
}

async fn dismiss_statement(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    statement::mail::dismiss(&st.app.store, &id).map_err(failed)?;
    list(State(st)).await
}

async fn statement_rows(State(st): super::S, Path((id, month)): Path<(String, String)>) -> super::ApiResult {
    let app = st.app.clone();
    let all = tokio::task::spawn_blocking(move || statement::list(&app.store, &app.cfg().home)).await.map_err(|_| super::bad("The statements could not be opened."))?.map_err(failed)?;
    let a = all.into_iter().find(|a| a.id == id).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That account is gone.".into()))?;
    let rows: Vec<&statement::Row> = a.rows.iter().rev().filter(|r| r.day.format("%Y-%m").to_string() == month).collect();
    Ok(Json(json!({"rows": rows})))
}

async fn remove_statements(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    statement::remove(&st.app.store, &id).map_err(|_| super::ApiError(StatusCode::NOT_FOUND, "That account is gone.".into()))?;
    st.app.store.audit("bills", "statements.remove", "", "user-local", "");
    list(State(st)).await
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/bills", get(list).post(set)).route("/bills/{id}/mark", post(mark)).route("/bills/{id}/draft", post(draft))
        .route("/statements", post(add_statement).layer(axum::extract::DefaultBodyLimit::max(statement::MAX_FILE / 3 * 4 + 8_192)))
        .route("/statement-mail", post(open_statements))
        .route("/statement-mail/{id}", delete(dismiss_statement))
        .route("/statements/{id}", delete(remove_statements))
        .route("/statements/{id}/{month}", get(statement_rows))
}
