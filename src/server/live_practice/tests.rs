use super::*;
use crate::bot_channel::{Io, Socket};
use crate::spending::HERON;
use crate::store::Store;
use futures_util::SinkExt;
use tokio_tungstenite::tungstenite::{protocol::Role, Message};

pub(in crate::server) fn reserve_audio(st: &ServerState) -> Result<impl FnOnce() + '_> {
    let store = &st.app.store;
    let hold = meter::Reservation::reserve(store, HERON)?;
    Ok(move || {
        assert_eq!(hold.settle(store, Some(1_000)).unwrap(), 12_500);
    })
}

async fn sockets() -> (Socket, Socket) {
    let (client, server) = tokio::io::duplex(1 << 16);
    let client = Socket::from_raw_socket(Box::new(client) as Box<dyn Io>, Role::Client, None).await;
    let server = Socket::from_raw_socket(Box::new(server) as Box<dyn Io>, Role::Server, None).await;
    (client, server)
}

async fn event(socket: &mut Socket) -> Value {
    let frame = timeout(Duration::from_secs(2), socket.next()).await.unwrap().unwrap().unwrap();
    serde_json::from_str(frame.to_text().unwrap()).unwrap()
}

async fn emit(socket: &mut Socket, frame: Value) {
    socket.send(Message::Text(frame.to_string().into())).await.unwrap();
}

async fn accept(socket: &mut Socket) -> Value {
    let first = event(socket).await;
    assert_eq!(first["type"], "session.start");
    let mut session = first["session"].clone();
    assert_eq!(session["model"], MODEL);
    assert_eq!(session["store"], false);
    assert_eq!(session["delegation"], json!({"type":"client"}));
    assert_eq!(session["audio"]["format"], json!({"type":"audio/pcm","rate":24000}));
    for forbidden in ["input", "tools", "video", "user", "key", "session_id"] {
        assert!(session.get(forbidden).is_none());
    }
    session["status"] = json!("active");
    session["id"] = json!("synthetic");
    emit(socket, json!({"type":"session.started","session":session})).await;
    session
}

#[test]
fn only_direct_openai_without_proxy_or_cli() {
    let mut cfg = Config::default();
    cfg.llm.provider = "http".into();
    for url in ["https://api.openai.com.example/v1", "http://api.openai.com/v1", "https://api.openai.com/v1?forward", "https://example.com/v1"] {
        cfg.llm.base_url = url.into();
        assert!(!direct(&cfg));
    }
    cfg.llm.base_url = "https://api.openai.com/v1".into();
    assert!(direct(&cfg));
    cfg.llm.provider = "codex".into();
    assert!(!direct(&cfg));
}

#[test]
fn consent_is_short_lived_bound_and_consumed_once() {
    let mut room = Room::default();
    let offer = room.offer("source".into()).ok().unwrap();
    let ticket = offer["ticket"].as_str().unwrap();
    assert_eq!(offer["seconds"], 30);
    assert_eq!(offer["reserve_micros"], 30000);
    assert!(!offer.to_string().contains("source"));
    assert!(room.claim(ticket, "changed").is_err());
    assert!(room.claim("other", "source").is_err());
    assert!(room.claim(ticket, "source").is_ok());
    assert!(room.claim(ticket, "source").is_err());
    let offer = room.offer("source".into()).ok().unwrap();
    room.grant.as_mut().unwrap().expires = Instant::now();
    assert!(room.claim(offer["ticket"].as_str().unwrap(), "source").is_err());
    for data in [
        json!({"action":"begin","ticket":"one"}),
        json!({"action":"offer","video":true}),
        json!({"action":"audio","ticket":"one","seq":0,"pcm":"AQA=","tools":[]}),
        json!({"action":"audio","ticket":"one","seq":0,"pcm":"AQA=","history":"sample"}),
    ] {
        assert!(serde_json::from_value::<Action>(data).is_err());
    }
}

#[test]
fn reservation_enforces_caps_and_keeps_unknown_charges_visible() {
    use crate::spend_guardrails::{report, save_config, GuardrailConfig};
    let store = Store::in_memory().unwrap();
    let mut caps = GuardrailConfig::default();
    caps.global.usd = Some(0.02);
    save_config(&store, caps).unwrap();
    assert!(meter::Reservation::reserve(&store, HERON).is_err());
    save_config(&store, GuardrailConfig::default()).unwrap();
    crate::spending::change(&store, serde_json::from_value(json!({"day":0.01})).unwrap()).unwrap();
    assert!(meter::Reservation::reserve(&store, HERON).is_err());
    crate::spending::change(&store, serde_json::from_value(json!({"day":0.05})).unwrap()).unwrap();
    let hold = meter::Reservation::reserve(&store, HERON).unwrap();
    assert_eq!(store.spending_total("").unwrap(), (0.03, 1));
    assert!(!meter::preflight(&store, HERON));
    assert_eq!(hold.settle(&store, Some(700)).unwrap(), 12500);
    assert_eq!(store.spending_total("").unwrap(), (0.0125, 0));
    assert_eq!(store.kv_get("live_practice_audio_ms").as_deref(), Some("700"));
    let hold = meter::Reservation::reserve(&store, HERON).unwrap();
    assert_eq!(hold.settle(&store, None).unwrap(), 0);
    assert_eq!(report(&store).unwrap().utc.calls, 1);
    let hold = meter::Reservation::reserve(&store, HERON).unwrap();
    assert_eq!(hold.settle(&store, Some(30000)).unwrap(), 25000);
    assert_eq!(report(&store).unwrap().utc.tokens, 0);
    assert!(!meter::preflight(&store, HERON));
}

#[test]
fn changed_reservation_cannot_keep_voice_running_or_reprice_the_replacement() {
    let store = Store::in_memory().unwrap();
    let hold = meter::Reservation::reserve(&store, HERON).unwrap();
    store.with_conn(|db| {
        db.execute("UPDATE spend_events SET model='different-trial' WHERE status='unpriced'", [])?;
        Ok(())
    }).unwrap();
    assert!(!hold.current(&store));
    assert!(hold.settle(&store, Some(1000)).is_err());
    assert_eq!(store.spending_total("").unwrap(), (0.03, 1));
    assert_eq!(store.kv_get("live_practice_audio_ms"), None);
}

#[test]
fn selected_account_owns_the_reservation_caps_and_settlement() {
    use crate::spend_guardrails::{report, save_config, GuardrailConfig};
    use crate::spending;

    let store = Store::in_memory().unwrap();
    let mut cfg = Config::default();
    assert_eq!(meter::billing_bot(&cfg), HERON);
    cfg.llm.account = "work".into();
    let bot = meter::billing_bot(&cfg);
    assert_eq!(bot, "account:work");
    let mut limits = spending::Change::default();
    limits.bots.insert(bot.clone(), Some(0.02));
    spending::change(&store, limits).unwrap();
    assert!(!meter::preflight(&store, &bot));
    assert!(meter::preflight(&store, HERON));
    let mut limits = spending::Change::default();
    limits.bots.insert(bot.clone(), Some(0.04));
    spending::change(&store, limits).unwrap();
    let mut caps = GuardrailConfig::default();
    caps.bots.entry(bot.clone()).or_default().usd = Some(0.02);
    save_config(&store, caps).unwrap();
    assert!(meter::Reservation::reserve(&store, &bot).is_err());
    save_config(&store, GuardrailConfig::default()).unwrap();
    let hold = meter::Reservation::reserve(&store, &bot).unwrap();
    assert_eq!(store.spent("", Some(&bot)).unwrap(), 0.03);
    assert_eq!(store.spent("", Some(HERON)).unwrap(), 0.0);
    assert_eq!(hold.settle(&store, Some(15_000)).unwrap(), 12_500);
    assert_eq!(store.spent("", Some(&bot)).unwrap(), 0.0125);
    let report = report(&store).unwrap();
    assert_eq!(report.by_bot[0].id, bot);
    assert_eq!(report.by_bot[0].unpriced_calls, 0);
    assert!(!meter::preflight(&store, &bot));
    assert!(meter::preflight(&store, HERON));
}

#[test]
fn model_comparison_and_live_voice_respect_each_others_pending_cost() {
    use super::super::paid_text;
    use crate::{llm::Usage, spending};

    let mut cfg = Config::default();
    cfg.llm.provider = "http".into();
    cfg.llm.base_url = "https://trial.invalid/v1".into();
    cfg.llm.model = "voice-trial-fixture".into();
    cfg.llm.account = "work".into();
    let bot = meter::billing_bot(&cfg);
    let store = Store::in_memory().unwrap();
    let limits = json!({"bots":{"account:work":1.0},"prices":{"voice-trial-fixture":{"input":1,"output":1}}});
    spending::change(&store, serde_json::from_value(limits).unwrap()).unwrap();
    let usage = Usage { prompt_tokens: 40, completion_tokens: 10, ..Default::default() };
    let quote = paid_text::Quote::comparison(&store, &cfg, bot.clone(), cfg.llm.model.clone(), usage.clone()).unwrap();
    paid_text::check_budget(&store, &cfg, &[(&quote, 1)]).unwrap();
    let audio = meter::Reservation::reserve(&store, &bot).unwrap();
    assert!(paid_text::check_budget(&store, &cfg, &[(&quote, 1)]).is_err());
    audio.settle(&store, None).unwrap();
    if crate::risk_notice::required() {
        let denied = store.with_conn(|db| {
            let tx = db.transaction()?;
            quote.reserve(&tx, &cfg)?;
            Ok(())
        });
        assert!(denied.unwrap_err().is::<crate::risk_notice::RiskNoticeNotAccepted>());
    }
    crate::risk_notice::accept_current(&store).unwrap();
    let trial = store.with_conn(|db| {
        let tx = db.transaction()?;
        let trial = quote.reserve(&tx, &cfg)?;
        tx.commit()?;
        Ok(trial)
    }).unwrap();
    assert!(meter::Reservation::reserve(&store, &bot).is_err());
    store.with_conn(|db| {
        let tx = db.transaction()?;
        trial.settle(&tx, &usage)?;
        tx.commit()?;
        Ok(())
    }).unwrap();
    assert!(meter::preflight(&store, &bot));
}

#[tokio::test]
async fn correction_survives_an_interruption_and_final_usage_is_counted_once() {
    let store = Store::in_memory().unwrap();
    let (link, relay) = provider::Relay::pair("one".into());
    let (client, mut server) = sockets().await;
    let exercise = async {
        let session = accept(&mut server).await;
        assert_eq!(link.clone().wait(false).await.ok().unwrap()["status"], "ready");
        emit(&mut server, json!({"type":"session.usage.updated","usage":{"seconds":8}})).await;
        emit(&mut server, json!({"type":"session.output_audio.delta","delta":"AQA="})).await;
        emit(&mut server, json!({"type":"session.output_transcript.delta","delta":"synthetic"})).await;
        let mut seq = 0;
        loop {
            let first = link.clone().exchange(seq, "AAA=".into()).await.ok().unwrap();
            assert_eq!(event(&mut server).await, json!({"type":"session.input_audio.append","audio":"AAA="}));
            seq += 1;
            if first["pcm"] != "" {
                assert_eq!(first, json!({"status":"audio","pcm":"AQA="}));
                break;
            }
            assert!(seq <= 3);
        }
        let _ = link.clone().exchange(seq, "AgA=".into()).await.ok().unwrap();
        assert_eq!(event(&mut server).await, json!({"type":"session.input_audio.append","audio":"AgA="}));
        link.stop.send_replace(true);
        assert_eq!(event(&mut server).await, json!({"type":"session.close"}));
        emit(&mut server, json!({"type":"session.closed","session":session,"usage":{"seconds":21}})).await;
        let receipt = link.clone().wait(true).await.ok().unwrap();
        assert_eq!(receipt["micros"], 17500);
        assert_eq!(receipt["audio_ms"], 21000);
        assert!(!receipt.to_string().contains("synthetic"));
        assert_eq!(link.exchange(seq + 1, "AAA=".into()).await.ok().unwrap(), receipt);
    };
    tokio::join!(relay.run(client, &store, HERON, || true), exercise);
    assert_eq!(store.spending_total("").unwrap(), (0.0175, 0));
    assert_eq!(store.kv_get("live_practice_audio_ms").as_deref(), Some("21000"));
}

#[tokio::test]
async fn a_pause_after_ready_blocks_the_very_next_audio_batch() {
    use std::sync::atomic::{AtomicBool, Ordering};

    let store = Store::in_memory().unwrap();
    let (link, relay) = provider::Relay::pair("one".into());
    let (client, mut server) = sockets().await;
    let allowed = AtomicBool::new(true);
    let exercise = async {
        let session = accept(&mut server).await;
        assert_eq!(link.clone().wait(false).await.ok().unwrap()["status"], "ready");
        allowed.store(false, Ordering::SeqCst);
        let close = async {
            assert_eq!(event(&mut server).await, json!({"type":"session.close"}));
            emit(&mut server, json!({"type":"session.closed","session":session,"usage":{"seconds":1}})).await;
        };
        let (receipt, _) = tokio::join!(link.exchange(0, "AAA=".into()), close);
        let receipt = receipt.ok().unwrap();
        assert_eq!(receipt["status"], "ended");
        assert_eq!(receipt["micros"], 12_500);
    };
    tokio::join!(relay.run(client, &store, HERON, || allowed.load(Ordering::SeqCst)), exercise);
    assert_eq!(store.spending_total("").unwrap(), (0.0125, 0));
}

#[tokio::test]
async fn mute_during_start_waits_for_ack_then_closes_without_audio() {
    for (id, known) in [("synthetic", true), ("unrelated", false)] {
        let store = Store::in_memory().unwrap();
        let (link, relay) = provider::Relay::pair("one".into());
        let (client, mut server) = sockets().await;
        let exercise = async {
            let first = event(&mut server).await;
            assert_eq!(first["type"], "session.start");
            link.stop.send_replace(true);
            tokio::task::yield_now().await;
            let mut session = first["session"].clone();
            session["status"] = json!("active");
            session["id"] = json!("synthetic");
            emit(&mut server, json!({"type":"session.started","session":session})).await;
            assert_eq!(event(&mut server).await, json!({"type":"session.close"}));
            session["id"] = json!(id);
            emit(&mut server, json!({"type":"session.closed","session":session,"usage":{"seconds":1}})).await;
            let receipt = link.wait(false).await.ok().unwrap();
            assert_eq!(receipt["status"], "ended");
            assert_eq!(receipt["micros"].as_u64(), known.then_some(12_500));
        };
        tokio::join!(relay.run(client, &store, HERON, || true), exercise);
        assert_eq!(store.spending_total("").unwrap(), if known { (0.0125, 0) } else { (0.03, 1) });
    }
}

#[tokio::test]
async fn disconnected_or_stale_audio_never_retries_or_removes_the_hold() {
    for (seq, pcm) in [(1, "AAA="), (0, "AA=="), (0, "!")] {
        let store = Store::in_memory().unwrap();
        let (link, relay) = provider::Relay::pair("one".into());
        let (client, mut server) = sockets().await;
        let exercise = async move {
            let _ = accept(&mut server).await;
            let _ = link.clone().wait(false).await.ok().unwrap();
            let exercise = link.exchange(seq, pcm.into());
            let reject = async move {
                assert_eq!(event(&mut server).await, json!({"type":"session.close"}));
            };
            let (receipt, _) = tokio::join!(exercise, reject);
            let receipt = receipt.ok().unwrap();
            assert_eq!(receipt["status"], "ended");
            assert!(receipt["micros"].is_null());
        };
        tokio::join!(relay.run(client, &store, HERON, || true), exercise);
        assert_eq!(store.spending_total("").unwrap(), (0.03, 1));
        assert!(!meter::preflight(&store, HERON));
    }
}

#[tokio::test]
async fn no_paid_start_after_denial_or_immediate_mute() {
    for mute in [true, false] {
        let store = Store::in_memory().unwrap();
        let (link, relay) = provider::Relay::pair("one".into());
        let (client, mut server) = sockets().await;
        if mute {
            link.stop.send_replace(true);
        }
        relay.run(client, &store, HERON, || mute).await;
        assert_eq!(link.wait(false).await.ok().unwrap()["micros"], 0);
        assert!(!matches!(server.next().await, Some(Ok(Message::Text(_)))));
        assert_eq!(store.spending_total("").unwrap(), (0.0, 0));
    }
}

#[tokio::test]
async fn desktop_only_rejects_the_browser_nonlocal_clients_and_paired_phone() {
    let mac = super::super::phones::tests::mac(vec![], |_| {}).await;
    let phone = mac.pair().await;
    let response = phone.send("POST", "/practice/live/audio", json!({"action":"offer"})).await;
    assert!(!response.status().is_success());
    let desk = Desk::default();
    for (ip, browser) in [([127, 0, 0, 1], true), ([192, 0, 2, 1], false)] {
        let mut headers = HeaderMap::new();
        if browser {
            headers.insert(header::ORIGIN, "http://127.0.0.1".parse().unwrap());
        }
        let peer = Some(Extension(ConnectInfo(std::net::SocketAddr::from((ip, 10001)))));
        let denied = control(State(mac.st.clone()), Extension(desk.clone()), peer, headers, Json(Action::Offer {})).await;
        assert_eq!(denied.err().unwrap().0, StatusCode::FORBIDDEN);
    }
    let begin = Action::Begin {
        consent: false, model: MODEL.into(), seconds: LIMIT, reserve_micros: meter::HOLD, ticket: new_token(),
    };
    assert!(command(mac.st.clone(), desk, begin).await.is_err());
    assert_eq!(mac.st.app.store.spending_total("").unwrap(), (0.0, 0));
}

#[tokio::test]
async fn provider_closing_first_prices_only_a_matching_terminal_receipt() {
    for (id, seconds, known) in [("synthetic", 24, true), ("other", 24, false), ("synthetic", 37, false)] {
        let store = Store::in_memory().unwrap();
        let (link, relay) = provider::Relay::pair("one".into());
        let (client, mut server) = sockets().await;
        let exercise = async {
            let mut session = accept(&mut server).await;
            let _ = link.clone().wait(false).await.ok().unwrap();
            session["id"] = json!(id);
            emit(&mut server, json!({"type":"session.closed","session":session,"usage":{"seconds":seconds}})).await;
            assert!(!matches!(server.next().await, Some(Ok(Message::Text(_)))));
            let receipt = link.wait(true).await.ok().unwrap();
            assert_eq!(receipt["micros"].as_u64(), known.then_some(20_000));
        };
        tokio::join!(relay.run(client, &store, HERON, || true), exercise);
        let expected = if known { (0.02, 0) } else { (0.03, 1) };
        assert_eq!(store.spending_total("").unwrap(), expected);
    }
}

#[tokio::test]
async fn a_session_that_was_refused_before_it_began_costs_nothing() {
    for (first, held) in [(json!({"type":"error","error":{"code":"invalid"}}), false), (json!({"type":"session.started"}), true)] {
        let store = Store::in_memory().unwrap();
        let (link, relay) = provider::Relay::pair("one".into());
        let (client, mut server) = sockets().await;
        let exercise = async {
            assert_eq!(event(&mut server).await["type"], "session.start");
            emit(&mut server, first).await;
            assert_eq!(link.wait(false).await.ok().unwrap()["status"], "ended");
        };
        tokio::join!(relay.run(client, &store, HERON, || true), exercise);
        assert_eq!(store.spending_total("").unwrap(), if held { (0.03, 1) } else { (0.0, 0) });
        assert_eq!(meter::preflight(&store, HERON), !held);
    }
}

#[test]
fn the_same_openai_settings_fit_a_rehearsal_and_a_document_review() {
    let mut cfg = Config::default();
    for provider in ["", "http", " http "] {
        cfg.llm.provider = provider.into();
        cfg.llm.base_url = " https://api.openai.com/v1/ ".into();
        assert!(direct(&cfg), "{provider}");
    }
    cfg.llm.base_url = "https://api.openai.com.example/v1".into();
    assert!(!direct(&cfg));
}
