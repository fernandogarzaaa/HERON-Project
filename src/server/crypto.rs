//! Crypto accounts on the page: connecting, alerts, limits, and trades the owner places with a click.
//! No key comes back out of here.

use super::*;
use crate::crypto::{self, exchange::Key, net::Net, run, trade, wallet, Account, Dec, Place, Platform};

fn failed(e: anyhow::Error) -> super::ApiError {
    let msg = format!("{e:#}");
    if msg == "unknown_account" {
        return super::ApiError(StatusCode::NOT_FOUND, "That account is gone.".into());
    }
    super::bad(&msg)
}

/// Amounts as text: a number on a page would lose digits.
fn n(d: Dec) -> String {
    crypto::show(d)
}

fn row(a: &Account, s: &crypto::Settings) -> Value {
    let (kind, address, explorer, standing, trades) = match &a.place {
        Place::Exchange(p) => (p.name(), None, None, p.standing(), p.trades() && a.key_trades),
        Place::Wallet { chain, address } => (chain.name(), Some(address.clone()), Some(chain.explorer(address)), "", false),
    };
    json!({
        "id": a.id, "name": a.name, "kind": kind, "wallet": address.is_some(), "address": address, "explorer": explorer, "standing": standing, "can_trade": trades,
        "pretend": a.exchange().is_some_and(Platform::pretend), "live": s.live.contains(&a.id), "usd": format!("{:.2}", a.usd()), "unknown_tokens": a.unknown_tokens, "at": a.at, "problem": a.problem,
        "holdings": a.holdings.iter().map(|h| json!({"coin": h.coin, "amount": n(h.amount), "usd": h.usd.map(|u| format!("{u:.2}"))})).collect::<Vec<_>>(),
    })
}

fn trade_row(t: &trade::Trade) -> Value {
    json!({"id": t.what.id, "account": t.what.account_name, "pretend": t.what.pretend(), "buy": t.what.buy, "coin": t.what.coin, "quote": t.what.quote, "amount": n(t.filled), "money": n(t.money), "state": t.state, "at": t.placed, "text": t.told()})
}

fn all(st: &super::ServerState) -> anyhow::Result<Value> {
    let (store, cfg) = (&st.app.store, st.app.cfg());
    let (s, trades) = (crypto::settings(store), trade::trades(store, &cfg)?);
    Ok(json!({
        "accounts": crypto::accounts(store, &cfg)?.iter().map(|a| row(a, &s)).collect::<Vec<_>>(),
        "platforms": Platform::ALL.iter().map(|p| json!({"id": p, "name": p.name(), "trades": p.trades(), "passphrase": p.needs_passphrase(), "standing": p.standing()})).collect::<Vec<_>>(),
        "chains": wallet::Chain::ALL.iter().map(|c| json!({"id": c, "name": c.name()})).collect::<Vec<_>>(),
        "alerts": run::alerts(store)?.iter().map(|a| json!({"id": a.id, "coin": a.coin, "above": a.above, "price": n(a.price)})).collect::<Vec<_>>(),
        "trades": trades.iter().rev().take(50).map(trade_row).collect::<Vec<_>>(),
        "practice": trade::purse(store).iter().map(|(coin, amount)| json!({"coin": coin, "amount": n(*amount)})).collect::<Vec<_>>(),
        "practised": trade::practised(&trades), "spent_today": format!("{:.2}", trade::spent(&trades, crate::util::now_ts())), "can_keep_keys": cfg.vault_available(),
        "in_chat": s.in_chat, "tell_changes": s.tell_changes, "stopped": s.stopped, "per_trade": n(s.per_trade), "per_day": n(s.per_day),
    }))
}

async fn list(State(st): super::S) -> super::ApiResult {
    Ok(Json(all(&st).map_err(failed)?))
}

async fn refresh(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let net = Net::of(&cfg);
    for a in crypto::accounts(&st.app.store, &cfg).map_err(failed)? {
        // One that was removed meanwhile is no reason to stop.
        let _ = run::refresh(&net, &st.app.store, &cfg, &a.id, false).await;
    }
    list(State(st)).await
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Connect {
    Exchange {
        platform: Platform,
        #[serde(flatten)]
        key: Key,
    },
    Wallet {
        address: String,
        chain: Option<wallet::Chain>,
        #[serde(default)]
        name: String,
    },
}

async fn connect(State(st): super::S, Json(b): Json<Connect>) -> super::ApiResult {
    let (store, cfg) = (&st.app.store, st.app.cfg());
    let net = Net::of(&cfg);
    let added = match b {
        Connect::Exchange { platform, key } => crypto::connect_exchange(&net, store, &cfg, platform, key).await,
        Connect::Wallet { address, chain, name } => crypto::add_wallet(&net, store, &cfg, &address, chain, &name).await,
    };
    let added = added.map_err(failed)?;
    store.audit("crypto", "crypto.connect", &added.name, "user-local", "");
    list(State(st)).await
}

async fn remove(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    crypto::remove(&st.app.store, &st.app.cfg(), &id).map_err(failed)?;
    st.app.store.audit("crypto", "crypto.remove", "", "user-local", "");
    list(State(st)).await
}

async fn history(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let cfg = st.app.cfg();
    let past = run::history(&Net::of(&cfg), &st.app.store, &cfg, &id).await.map_err(failed)?;
    Ok(Json(json!({"history": past.iter().map(|p| json!({"at": p.at, "pair": p.pair, "buy": p.buy, "amount": n(p.amount), "price": n(p.price), "fee": p.fee})).collect::<Vec<_>>()})))
}

#[derive(Deserialize)]
struct Change {
    in_chat: Option<bool>,
    tell_changes: Option<bool>,
    stopped: Option<bool>,
    per_trade: Option<Dec>,
    per_day: Option<Dec>,
    /// Switch real trades on or off for one account.
    live: Option<Live>,
    #[serde(default)]
    refill_practice: bool,
}

#[derive(Deserialize)]
struct Live {
    account: String,
    on: bool,
}

async fn set(State(st): super::S, Json(b): Json<Change>) -> super::ApiResult {
    let (store, cfg) = (&st.app.store, st.app.cfg());
    if let Some(l) = b.live.as_ref().filter(|l| l.on) {
        let a = crypto::account(store, &cfg, &l.account).map_err(failed)?;
        if !a.key_trades || !a.exchange().is_some_and(Platform::trades) {
            return Err(super::bad("This account's key can only look. Connect one that may also trade."));
        }
        if !trade::practised(&trade::trades(store, &cfg).map_err(failed)?) {
            return Err(super::bad("Make one practice trade first."));
        }
    }
    crypto::change_settings(store, |s| {
        s.in_chat = b.in_chat.unwrap_or(s.in_chat);
        s.tell_changes = b.tell_changes.unwrap_or(s.tell_changes);
        s.stopped = b.stopped.unwrap_or(s.stopped);
        s.per_trade = b.per_trade.unwrap_or(s.per_trade);
        s.per_day = b.per_day.unwrap_or(s.per_day);
        if let Some(l) = &b.live {
            s.live.retain(|id| *id != l.account);
            if l.on {
                s.live.push(l.account.clone());
            }
        }
    })
    .map_err(failed)?;
    if b.refill_practice {
        trade::refill(store)?;
    }
    for (what, on) in [("crypto.stop", b.stopped), ("crypto.in_chat", b.in_chat), ("crypto.live", b.live.as_ref().map(|l| l.on))] {
        if let Some(on) = on {
            store.audit("crypto", what, if on { "on" } else { "off" }, "user-local", "");
        }
    }
    list(State(st)).await
}

#[derive(Deserialize)]
struct NewAlert {
    coin: String,
    above: bool,
    price: Dec,
}

async fn add_alert(State(st): super::S, Json(b): Json<NewAlert>) -> super::ApiResult {
    run::add_alert(&Net::of(&st.app.cfg()), &st.app.store, &b.coin, b.above, b.price).await.map_err(failed)?;
    list(State(st)).await
}

async fn remove_alert(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    run::remove_alert(&st.app.store, &id).map_err(failed)?;
    list(State(st)).await
}

async fn prepare(State(st): super::S, Json(b): Json<trade::Ask>) -> super::ApiResult {
    let cfg = st.app.cfg();
    let p = trade::prepare(&Net::of(&cfg), &st.app.store, &cfg, &b).await.map_err(failed)?;
    Ok(Json(json!({"id": p.id, "pretend": p.pretend(), "text": p.card()})))
}

/// The click under a prepared trade is the owner's yes to it.
async fn place(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let cfg = st.app.cfg();
    let t = trade::place(&Net::of(&cfg), &st.app.store, &cfg, &id).await.map_err(failed)?;
    Ok(Json(trade_row(&t)))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/crypto", get(list).post(set))
        .route("/crypto/refresh", post(refresh))
        .route("/crypto/accounts", post(connect))
        .route("/crypto/accounts/{id}", axum::routing::delete(remove))
        .route("/crypto/accounts/{id}/history", get(history))
        .route("/crypto/alerts", post(add_alert))
        .route("/crypto/alerts/{id}", axum::routing::delete(remove_alert))
        .route("/crypto/trades", post(prepare))
        .route("/crypto/trades/{id}/place", post(place))
}
