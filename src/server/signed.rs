//! A yes from a paired phone to anything the owner could allow at the Mac, signed after Face ID.
//!
//! The phone holds a P-256 key in its Secure Enclave. Heron draws a card with all of the call and
//! keeps its bytes; the phone shows those bytes and signs them; Heron checks the signature over the
//! bytes it kept, works out the call once more, and runs it only when nothing differs. A card is used
//! up by the first answer, good or bad, and lives two minutes. What the Mac itself would refuse is
//! refused here as well, and a signature never sets a rule: it is for one call.
//!
//! The key counts after the owner typed six numbers from the phone at the Mac.

use super::approvals::AskedCall;
use super::*;
use crate::app::CallNow;
use crate::permissions::{Effect, Verdict};
use crate::phones::{self, Approving, Phone, Typed};
use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use serde::Serialize;
use std::collections::VecDeque;

const ENROL: &[u8] = b"heron-enrol-v1\0";
const APPROVE: &[u8] = b"heron-approve-v1\0";
const CALL: &[u8] = b"heron-call-v1\0";
/// How long a card may be answered.
const CARD_SECS: i64 = 120;
/// More than this is not read on a phone, so it is answered at the Mac.
const MAX_TEXT_CHARS: usize = 8_000;
/// Heron's own words repeat the arguments, with a mark before each line of an edit.
const MAX_SAYS_CHARS: usize = 2 * MAX_TEXT_CHARS;
const MAX_AN_HOUR: usize = 20;
/// Bad signatures until the phone's right is switched off.
const MAX_BAD: u8 = 5;
/// How long the phone has to look at its owner's face when a call starts.
const CALL_ASK_SECS: i64 = 60;
/// How long one look counts. A longer call goes on without it.
const KNOWN_CALL_SECS: i64 = 60 * 60;
/// How long after picking up a call from Heron the phone's own call may begin.
const PICKED_UP_SECS: i64 = 120;

/// What the phone shows and signs. The phone gets these bytes and never makes them itself.
#[derive(Serialize, Deserialize)]
struct Card {
    v: u8,
    /// The certificate's SHA-256, as in the pairing code.
    computer: String,
    phone: String,
    kind: String,
    id: String,
    session: String,
    nonce: String,
    until: i64,
    tool: String,
    effect: String,
    tainted: bool,
    folder: String,
    target: Option<String>,
    args_hash: String,
    who: String,
    /// What Heron says the call does, as the Mac shows it. The arguments may be only a number that stands for something.
    says: Option<String>,
    /// The whole call.
    text: String,
    /// What the owner should know before they say yes.
    warnings: Vec<String>,
    /// The plain sentence Heron's gate makes for this call ([card_sentence]). Never from
    /// the agent's own words about it.
    /// Missing on cards from an older Heron, which are written exactly as before.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    sentence: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub(super) enum About {
    Live(String),
    Parked(i64),
    /// Running this job now, with the permissions it has.
    Job(i64),
}

/// A card a phone may still answer.
struct Open {
    bytes: Vec<u8>,
    phone: String,
    about: About,
    now: CallNow,
    says: Option<String>,
    /// [`Drawn::row`] when it was shown.
    row: String,
    until: i64,
}

/// The open cards, by nonce, and how often each phone said yes or signed wrongly. A restart forgets them.
#[derive(Default)]
pub(super) struct Cards {
    open: HashMap<String, Open>,
    yeses: HashMap<String, VecDeque<i64>>,
    bad: HashMap<String, u8>,
    /// Per phone: the question about the call it wants to start, the call its owner is known to hold,
    /// and the call from Heron it picked up last (the agent, the conversation that holds what it said first, when).
    call_asked: HashMap<String, (CallCard, Vec<u8>)>,
    calls: HashMap<String, KnownCall>,
    picked_up: HashMap<String, (String, Option<String>, i64)>,
}

/// What a phone signs when a call starts. It says nothing but which call at which computer.
#[derive(Clone, Serialize, Deserialize)]
struct CallCard {
    v: u8,
    kind: String,
    computer: String,
    phone: String,
    nonce: String,
    until: i64,
}

/// A call whose phone signed for it after Face ID.
struct KnownCall {
    /// SHA-256 of what the phone sends with each phrase. None once the call can't show any more who speaks.
    pass: Option<String>,
    /// The key that signed. Another key, or none, ends it.
    key: String,
    until: i64,
    /// Its conversations, by agent.
    sessions: HashMap<String, String>,
    /// Heron made this call, and may have read out what others wrote.
    rang: bool,
}

impl Cards {
    pub(super) fn forget(&mut self, phone: &str) {
        self.open.retain(|_, c| c.phone != phone);
        self.yeses.remove(phone);
        self.bad.remove(phone);
        self.call_asked.remove(phone);
        self.calls.remove(phone);
        self.picked_up.remove(phone);
    }

    /// Count a yes, unless this hour's are used up.
    fn count(&mut self, phone: &str, now: i64) -> bool {
        let yeses = self.yeses.entry(phone.to_string()).or_default();
        yeses.retain(|at| now - at < 3600);
        if yeses.len() >= MAX_AN_HOUR {
            return false;
        }
        yeses.push_back(now);
        true
    }
}

fn cards(st: &super::ServerState) -> std::sync::MutexGuard<'_, Cards> {
    st.phones.cards.lock().unwrap_or_else(|e| e.into_inner())
}

pub(super) fn changed() -> super::ApiError {
    super::ApiError(StatusCode::CONFLICT, crate::app::NotAsShown.to_string())
}

fn at_the_mac(why: &str) -> super::ApiError {
    super::ApiError(StatusCode::FORBIDDEN, format!("{why} Answer it at the Mac."))
}

fn signature_holds(public: &str, prefix: &[u8], said: &[u8], signature: &str) -> bool {
    let (Ok(public), Ok(signature)) = (BASE64.decode(public), BASE64.decode(signature)) else { return false };
    ring::signature::UnparsedPublicKey::new(&ring::signature::ECDSA_P256_SHA256_ASN1, public).verify(&[prefix, said].concat(), &signature).is_ok()
}

// ---------- setting it up ----------

/// What a new key is signed over, without the prefix: this computer, this phone, this key.
fn enrol_message(computer: &str, phone: &str, public: &[u8]) -> Vec<u8> {
    [computer.as_bytes(), phone.as_bytes(), public].concat()
}

/// The six numbers both sides work out from the same message and salt. Heron draws the salt only when it has
/// the key, so the numbers are not known before.
fn digits(message: &[u8], salt: &[u8]) -> String {
    use sha2::Digest;
    let hash = sha2::Sha256::new().chain_update(ENROL).chain_update(message).chain_update(salt).finalize();
    let first = u64::from_be_bytes(hash[..8].try_into().expect("a hash has 32 bytes"));
    format!("{:06}", first % 1_000_000)
}

#[derive(Deserialize)]
pub(super) struct NewKey {
    public: String,
    proof: String,
    /// Whether the phone makes the numbers with the salt it gets back. An older app does not.
    #[serde(default)]
    salted: bool,
}

/// The phone made a key. It waits for the owner to type its numbers at the Mac.
/// Only over the pinned connection: whoever could answer as this Mac could choose the salt.
pub(super) async fn new_key(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<NewKey>) -> super::ApiResult {
    let Some(computer) = super::phones::fingerprint(&st).await else { return Err(super::bad("Heron is closing its door for phones. Try again.")) };
    let public = BASE64.decode(&b.public).unwrap_or_default();
    if public.len() != 65 || public[0] != 4 {
        return Err(super::bad("That is not a P-256 key."));
    }
    if !b.salted {
        return Err(super::bad("Update Heron on this iPhone first, then set this up."));
    }
    let message = enrol_message(&computer, &phone.id, &public);
    if !signature_holds(&b.public, ENROL, &message, &b.proof) {
        return Err(super::bad("The phone did not sign for this key."));
    }
    let mut salt = [0u8; 32];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut salt).map_err(|_| anyhow::anyhow!("this computer gave no random numbers"))?;
    let (numbers, salt) = (digits(&message, &salt), BASE64.encode(salt));
    if !phones::wait_for_digits(&st.app.store, &phone.id, BASE64.encode(&public), numbers, salt.clone(), crate::util::now_ts())? {
        return Err(super::ApiError(StatusCode::TOO_MANY_REQUESTS, "That was too often. Wait five minutes, then try again.".into()));
    }
    cards(&st).open.retain(|_, c| c.phone != phone.id);
    st.app.store.audit("", "phone.key", &phone.name, "waiting", &phone.id);
    tell_state(&st, &phone.id);
    Ok(Json(json!({"approving": Approving::Waiting, "salt": salt})))
}

#[derive(Deserialize)]
pub(super) struct Switch {
    digits: Option<String>,
    on: Option<bool>,
}

/// At the Mac: the numbers the owner reads on the phone, or off.
pub(super) async fn switch(State(st): super::S, Path(id): Path<String>, Json(b): Json<Switch>) -> super::ApiResult {
    let phone = find(&st, &id).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That phone is no longer paired.".into()))?;
    let store = &st.app.store;
    match (b.digits, b.on) {
        (Some(given), None) => {
            let given: String = given.chars().filter(|c| !c.is_whitespace()).collect();
            match phones::type_digits(store, &id, &given, crate::util::now_ts())? {
                Typed::Right => {
                    cards(&st).forget(&id);
                    store.audit("", "phone.key", &phone.name, "user-local", &format!("{id} may sign"));
                    tell_state(&st, &id);
                }
                Typed::Wrong(left) => {
                    tell_state(&st, &id);
                    return Err(super::bad(&match left {
                        0 => "Those are not the numbers on the iPhone. Set it up again on the iPhone.".to_string(),
                        1 => "Those are not the numbers on the iPhone. You can try once more.".to_string(),
                        n => format!("Those are not the numbers on the iPhone. You can try {n} more times."),
                    }));
                }
                Typed::Nothing => return Err(super::bad("The numbers ran out. Set it up again on the iPhone.")),
            }
        }
        (None, Some(false)) => switch_off(&st, &phone, "user-local")?,
        _ => return Err(super::bad("Send the six numbers, or \"on\": false.")),
    }
    Ok(Json(json!({"approving": find(&st, &id).map_or(Approving::Off, |p| p.approving(crate::util::now_ts()))})))
}

fn switch_off(st: &super::ServerState, phone: &Phone, by: &str) -> Result<()> {
    phones::stop_approving(&st.app.store, &phone.id)?;
    cards(st).forget(&phone.id);
    st.app.store.audit("", "phone.key", &phone.name, by, &format!("{} may not sign", phone.id));
    tell_state(st, &phone.id);
    Ok(())
}

fn find(st: &super::ServerState, id: &str) -> Option<Phone> {
    phones::list(&st.app.store).ok()?.into_iter().find(|p| p.id == id)
}

/// Tell the Mac's window and the phone where it stands.
fn tell_state(st: &super::ServerState, id: &str) {
    let state = find(st, id).map_or(Approving::Off, |p| p.approving(crate::util::now_ts()));
    st.app.events.publish("", "", json!({"type": "phone_approving", "id": id, "approving": state}));
}

const ALLOWED: &str = "Allowed on your iPhone";
const CHANGED: &str = "Changed on your iPhone";

fn said_yes(phone: &Phone) -> String {
    format!("{} said yes to ", phone.name)
}

/// Whether a notice only tells this phone what its owner just did on it. The Mac and the other phones still get it.
pub(super) fn is_its_own(phone: &Phone, title: &str, body: &str) -> bool {
    (title == ALLOWED && body.starts_with(&said_yes(phone))) || (title == CHANGED && body.starts_with(&format!("{}: ", phone.name)))
}

/// Say at the Mac what a phone changed there.
pub(super) fn tell_change(st: &super::ServerState, phone: &Phone, what: &str) {
    notice(st, CHANGED, &format!("{}: {what}", phone.name));
}

fn notice(st: &super::ServerState, title: &str, body: &str) {
    let _ = st.app.store.add_inbox(title, body);
    st.app.notify(&st.app.cfg(), title, body, crate::brief::NoticeKind::Other, crate::alerts::priority_of(title));
}

// ---------- the card ----------

/// Kinds of call a signature may allow: every one the owner could allow at the Mac (their decision of
/// 2026-12-24), outside content or not. What is refused there in every mode is refused here.
/// Adding a teammate and a live financial order, transfer or withdrawal are the exceptions: only a
/// yes at the Mac allows those ([`crate::capability_gate::requires_mac_desktop_approval`]).
fn may_be_signed(tool: &str, effect: Effect) -> bool {
    if crate::capability_gate::requires_mac_desktop_approval(tool) {
        return false;
    }
    match effect {
        Effect::LocalRead
        | Effect::LocalStateWrite
        | Effect::WorkspaceWrite
        | Effect::SensitiveRead
        | Effect::SensitiveWrite
        | Effect::ProcessExec
        | Effect::NetworkRead
        | Effect::NetworkEgress
        | Effect::ExternalWrite
        | Effect::Privileged
        | Effect::OutsideRead => true,
        Effect::Refused | Effect::Forbidden => false,
    }
}

/// [`may_be_signed`], and neither the owner's rules nor the ceiling for phones nor the agent's own refuse it.
fn rules_let_it(st: &super::ServerState, call: &AskedCall, now: &CallNow) -> bool {
    let ctx = st.app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(&call.session_id);
    ctx.tainted.store(now.tainted, std::sync::atomic::Ordering::SeqCst);
    let narrowing = crate::agents::narrowing_for_session(&st.app.store, &call.session_id);
    let asked = crate::permissions::Call { tool: &call.tool, summary: &call.summary, effect: now.effect, read_target: now.target.as_deref() };
    may_be_signed(&call.tool, now.effect) && !matches!(st.app.channel_policy(crate::permissions::PHONE_CALL).decide_narrowed(&asked, &ctx, narrowing.as_ref()), Verdict::Deny(_))
}

/// A waiting call as it stands now, with everything a phone has to show.
struct Drawn {
    call: AskedCall,
    now: CallNow,
    /// The store's name for what a parked request says ([`crate::store::ParkedApproval::card`]).
    row: String,
    folder: String,
    target: Option<String>,
    who: String,
    says: Option<String>,
    text: String,
    warnings: Vec<String>,
}

fn draw(st: &super::ServerState, about: &About) -> std::result::Result<Drawn, super::ApiError> {
    st.app.reload_rules();
    let store = &st.app.store;
    let (call, tainted, bot, again, row) = match about {
        About::Job(id) => return draw_job(st, *id),
        About::Live(id) => {
            let (call, bot) = st.approvals.lock().unwrap().get(id).map(|p| (p.call.clone(), p.event["bot"].as_str().map(String::from))).ok_or_else(changed)?;
            let tainted = call.tainted || st.app.session_tainted(&call.session_id);
            let again = call.detail.starts_with(crate::agent::GATE_DETAIL);
            (call, tainted, bot, again, String::new())
        }
        About::Parked(id) => {
            let row = store.get_approval(*id).filter(|p| p.status == "new").ok_or_else(changed)?;
            // What such an action does is not in its request.
            if crate::journal::resume_handler(&row.tool).is_some() {
                return Err(at_the_mac("The phone can't show all of this."));
            }
            let call = AskedCall::parked(&row).ok_or_else(changed)?;
            (call, st.app.taint_of_parked(&row), None, crate::journal::workspace_for(store, *id).is_some(), row.card)
        }
    };
    let now = match st.app.call_now(&call.session_id, &call.tool, &call.args, tainted)? {
        // It would now do something else than Heron asked for.
        Some(now) if now.effect != call.risk => return Err(at_the_mac("This is not what it was when Heron asked.")),
        Some(now) => now,
        // Heron's own question, not a tool's call.
        None if matches!(about, About::Live(_)) => CallNow { effect: call.risk, tainted, args_hash: crate::journal::args_hash(&call.args), folder: st.app.folder_for(&call.session_id)?, target: None },
        None => return Err(at_the_mac("The tool for this is not here now.")),
    };
    if !rules_let_it(st, &call, &now) {
        return Err(at_the_mac("Your settings don't let a phone allow this."));
    }
    let who = match bot {
        Some(bot) => bot,
        None => crate::agents::bound_agent(store, &call.session_id)?.map_or_else(|| crate::agents::main_agent_name(store), |a| a.name),
    };
    let says = st.app.tools.get(&call.tool).and_then(|_| says(&call));
    if says.as_deref().is_some_and(|s| !as_written(s) || s.chars().count() > MAX_SAYS_CHARS) || crate::tools::card::is_cut(&call.detail) {
        return Err(at_the_mac("The phone can't show all of this."));
    }
    let own = if st.app.tools.get(&call.tool).is_none() { format!("{}\n{}\n\n", call.summary, call.detail) } else { String::new() };
    let text = whole(&call.args).map(|args| format!("{own}{args}"));
    let plain = |p: &std::path::Path| p.to_str().filter(|p| as_written(p)).map(String::from);
    let (folder, target) = (plain(&now.folder), now.target.as_deref().map(plain));
    let (Some(text), Some(folder), false) = (text.filter(|t| as_written(t) && t.chars().count() <= MAX_TEXT_CHARS), folder, target == Some(None)) else {
        return Err(at_the_mac("The phone can't show all of this."));
    };
    if !as_written(&call.tool) || !as_written(&who) {
        return Err(at_the_mac("The phone can't show all of this."));
    }
    let mut warnings = warnings(&call, &now, again);
    if crate::login_broker::TOOLS.contains(&call.tool.as_str()) {
        warnings.push(login_account_warning(&st.app.cfg(), call.args["login"].as_str()));
    }
    Ok(Drawn { call, now, row, folder, target: target.flatten(), who, says, text, warnings })
}

/// A job as it would run now: its instructions, its steps and what it may do without asking.
fn draw_job(st: &super::ServerState, id: i64) -> std::result::Result<Drawn, super::ApiError> {
    let job = st.app.store.get_schedule(id).ok_or_else(changed)?;
    super::phone_jobs::may_run(st, &job)?;
    let allowed: Vec<&str> = job.allow.lines().map(str::trim).filter(|r| !r.is_empty()).collect();
    let mut args = json!({"name": job.name, "instructions": job.prompt});
    if !job.workflow.is_empty() {
        args["steps"] = json!(job.workflow);
    }
    if !allowed.is_empty() {
        args["may_do_without_asking"] = json!(allowed.join("\n"));
    }
    let folder = st.app.workspace.clone();
    let shown = folder.to_str().filter(|p| as_written(p)).map(String::from);
    let (Some(text), Some(shown)) = (whole(&args).filter(|t| as_written(t) && t.chars().count() <= MAX_TEXT_CHARS), shown) else {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "The phone can't show all of this job. Run it at the Mac.".into()));
    };
    let warnings = if allowed.is_empty() { vec![] } else { vec!["This job has permissions of its own. What they cover happens without another question.".to_string()] };
    let now = CallNow { effect: Effect::ProcessExec, tainted: false, args_hash: crate::journal::args_hash(&args), folder, target: None };
    let call = AskedCall { session_id: String::new(), tool: "run_job".into(), summary: job.name, detail: String::new(), risk: now.effect, tainted: false, args };
    Ok(Drawn { call, now, row: String::new(), folder: shown, target: None, who: crate::agents::main_agent_name(&st.app.store), says: None, text, warnings })
}

/// The gate's plain sentence for the card, from the call as it is now.
fn sentence_of(drawn: &Drawn) -> String {
    let target = drawn.now.target.as_deref();
    crate::card_sentence::sentence(&drawn.who, &crate::card_sentence::Facts { tool: &drawn.call.tool, effect: drawn.now.effect, target, folder: Some(&drawn.now.folder), args: &drawn.call.args })
}

/// Heron's own words about a tool's call: the longer text of the Mac's card, and the short one when the longer one
/// does not hold it. None when they are only the call's one argument over again.
fn says(call: &AskedCall) -> Option<String> {
    let detail = call.detail.strip_prefix(crate::agent::GATE_DETAIL).unwrap_or(&call.detail).trim();
    let summary = call.summary.trim();
    let words = if detail.contains(summary) { detail.to_string() } else { format!("{summary}\n{detail}").trim().to_string() };
    let only_the_argument = call.args.as_object().is_some_and(|a| a.len() == 1 && a.values().all(|v| v.as_str().is_some_and(|v| v.trim() == words)));
    (!words.is_empty() && !only_the_argument).then_some(words)
}

/// Whether a person sees every character of this, in the order it is written.
fn login_account_warning(cfg: &crate::config::Config, login: Option<&str>) -> String {
    let id = login.and_then(|id| crate::login_broker::LoginRef::parse(id).ok());
    let account = id.and_then(|id| crate::login_vault::account(cfg, &id)).filter(|a| as_written(a));
    account.map_or_else(|| "Heron can't tell which account this login is for.".into(), |a| format!("The account is {a}."))
}

fn as_written(text: &str) -> bool {
    crate::hidden_text::reveal(text) == text && !text.contains(['\u{2028}', '\u{2029}'])
}

/// Every argument in full, each under its own name. The lines of a longer one are moved in, so that
/// nothing written inside an argument can pass for the next one.
fn whole(args: &Value) -> Option<String> {
    let Value::Object(map) = args else { return None };
    let mut out = vec![];
    for (name, value) in map {
        let plain = !name.is_empty() && name.chars().all(|c| c.is_alphanumeric() || matches!(c, '_' | '-' | '.'));
        let name = if plain { name.clone() } else { serde_json::to_string(name).ok()? };
        let value = match value {
            Value::String(s) => s.clone(),
            other => serde_json::to_string_pretty(other).ok()?,
        };
        out.push(if value.contains('\n') { format!("{name}:\n  {}", value.replace('\n', "\n  ")) } else { format!("{name}: {value}") });
    }
    Some(if out.is_empty() { "It has no details.".into() } else { out.join("\n") })
}

/// What the owner should know before a yes: outside content, and what is lost, installed or sent.
/// These words only add to the card. Nothing is refused or allowed by them.
fn warnings(call: &AskedCall, now: &CallNow, again: bool) -> Vec<String> {
    let mut out = vec![];
    if now.tainted {
        out.push("Heron read something from outside before it asked for this, and that may have shaped it. Allow it only if it is what you want.".to_string());
    }
    if again {
        out.push("This was cut off before and may already have been done, partly or fully. A yes does it again.".to_string());
    }
    let before = out.len();
    let tool = call.tool.as_str();
    if crate::permissions::runs_commands(tool) {
        let command = call.args["command"].as_str().unwrap_or_default();
        command_warnings(command, &now.folder, &mut out);
        if call.args["read_folders"].as_array().is_some_and(|f| !f.is_empty()) {
            out.push("This command may read everything in the folders named here, this once.".into());
        }
    }
    match tool {
        "write_file" if now.target.as_deref().is_some_and(|t| t.is_file()) => out.push("This replaces everything that is in the file now.".into()),
        "forget" | "schedule_remove" => out.push("This deletes something Heron keeps for you.".into()),
        "save_skill" | "save_automation" | "update_persona" | "propose_team_bot" | "request_evolution" | crate::own_settings::TOOL => out.push("This changes how Heron works from now on.".into()),
        _ => {}
    }
    if crate::agents::LATER_WORK.contains(&tool) {
        out.push("Heron will do this work by itself later, without asking you then.".into());
    }
    if tool.starts_with("mcp__") && ["delete", "remove", "destroy", "drop", "trash", "purge"].iter().any(|w| tool.to_lowercase().contains(w)) {
        out.push("This deletes something in a connected app.".into());
    }
    match now.effect {
        Effect::ExternalWrite | Effect::NetworkEgress => out.push("This sends what is written here out of your computer, or changes something elsewhere.".into()),
        // Only a button that pays has this effect in these tools.
        Effect::SensitiveWrite if matches!(tool, "browser_click" | "computer_act") => out.push("This presses a button that buys or pays for something.".into()),
        Effect::SensitiveRead | Effect::SensitiveWrite => out.push("This touches a file or a login that may hold passwords or keys.".into()),
        Effect::Privileged if out.len() == before => out.push("This is hard to undo, or reaches outside the working folder.".into()),
        _ => {}
    }
    out
}

fn command_warnings(command: &str, folder: &std::path::Path, out: &mut Vec<String>) {
    let mut add = |words: &str, part: &str| {
        let line = format!("{words}: {}", crate::util::preview(part, 200));
        if !out.contains(&line) {
            out.push(line);
        }
    };
    let packages: Vec<String> = crate::slopguard::install_targets(command, &crate::slopguard::Local { workspace: folder, home: &crate::toolchain::user_home() }).iter().map(|t| format!("{} ({})", t.name, t.registry.label())).collect();
    if !packages.is_empty() {
        add("This installs and may run other people's code", &packages.join(", "));
    }
    for part in command.split(['\n', ';', '&', '|', '(', ')', '`']).map(str::trim).filter(|p| !p.is_empty()) {
        // The program after `sudo`, `env` and settings such as `A=b`, without its folder.
        let mut words = part.split_whitespace().map(|w| w.trim_matches(['"', '\'', '\\'])).skip_while(|w| w.contains('=') || w.starts_with('-') || matches!(*w, "sudo" | "env" | "command" | "nohup" | "time" | "xargs" | "exec" | "{" | "then" | "do" | "else"));
        let program = words.next().unwrap_or_default().rsplit('/').next().unwrap_or_default().to_lowercase();
        let rest: Vec<&str> = words.collect();
        let first = rest.iter().find(|w| !w.starts_with('-')).copied().unwrap_or_default();
        let has = |any: &[&str]| rest.iter().any(|w| any.contains(w));
        let lower = part.to_lowercase();
        let deletes = matches!(program.as_str(), "rm" | "rmdir" | "rd" | "ri" | "del" | "erase" | "remove-item" | "clear-content" | "unlink" | "shred" | "trash" | "dropdb" | "truncate")
            || (program == "git" && (has(&["clean", "--hard", "-D"]) || (first == "stash" && has(&["drop", "clear"])) || (has(&["checkout", "restore"]) && has(&["--", ".", "restore"]))))
            || (program == "find" && has(&["-delete", "rm"]))
            || (matches!(program.as_str(), "docker" | "podman" | "kubectl") && has(&["rm", "rmi", "prune", "delete"]))
            || ["drop table", "drop database", "truncate table", "delete from"].iter().any(|w| lower.contains(w));
        let installs = matches!(program.as_str(), "brew" | "apt" | "apt-get" | "dnf" | "yum" | "port" | "snap" | "winget" | "choco" | "gem" | "go" | "mas" | "npm" | "pnpm" | "yarn" | "bun" | "pip" | "pip3" | "uv" | "cargo" | "installer")
            && has(&["install", "add", "i", "-pkg"])
            || (program == "pacman" && rest.iter().any(|w| w.starts_with("-S")))
            || matches!(program.as_str(), "npx" | "bunx" | "uvx" | "install-module" | "install-package");
        let sends = (matches!(program.as_str(), "git" | "docker" | "podman") && has(&["push"]))
            || (matches!(program.as_str(), "npm" | "pnpm" | "yarn" | "cargo" | "twine" | "gem" | "vsce") && has(&["publish", "upload", "push"]))
            || (program == "gh" && has(&["create", "comment", "merge", "upload", "edit", "close", "review", "api"]))
            || matches!(program.as_str(), "scp" | "sftp" | "rsync" | "mail" | "sendmail" | "mutt")
            || (program == "curl" && rest.iter().any(|w| w.starts_with("-d") || w.starts_with("--data") || w.starts_with("-F") || w.starts_with("--form") || w.starts_with("-T") || w.starts_with("--upload") || w.starts_with("--json") || w.contains("POST") || w.contains("PUT") || w.contains("DELETE")))
            || (program == "wget" && rest.iter().any(|w| w.starts_with("--post") || w.starts_with("--body")))
            || matches!(program.as_str(), "vercel" | "netlify" | "fly" | "flyctl" | "wrangler" | "firebase" | "heroku");
        if deletes {
            add("This deletes or throws away", part);
        }
        if installs && packages.is_empty() {
            add("This installs and may run other people's code", part);
        }
        if sends {
            add("This sends or publishes something outside your computer", part);
        }
    }
    let lower = command.to_lowercase();
    let shell = |w: &str| matches!(w.rsplit('/').next(), Some("sh" | "bash" | "zsh" | "python" | "python3" | "node"));
    // The word after a pipe, also with `;`, `&` or `)` written right behind it.
    if (lower.contains("curl") || lower.contains("wget")) && command.split('|').skip(1).filter_map(|p| p.split_whitespace().find(|w| *w != "sudo")).any(|w| shell(w) || w.split([';', '&', ')']).next().is_some_and(shell)) {
        add("This runs a program straight from the internet", command);
    }
}

/// Whether this phone may answer that call with a signature: it is on, and the whole of it can be shown.
pub(super) fn phone_may_sign(st: &super::ServerState, phone: &Phone, about: &About) -> bool {
    phone.signing_key(crate::util::now_ts()).is_some() && draw(st, about).is_ok()
}

#[derive(Deserialize)]
pub(super) struct AskYes {
    kind: String,
    id: Value,
}

impl AskYes {
    fn about(&self) -> Option<About> {
        match (self.kind.as_str(), &self.id) {
            ("live", Value::String(id)) => Some(About::Live(id.clone())),
            ("parked", Value::String(id)) => id.parse().ok().map(About::Parked),
            ("parked", id) => id.as_i64().map(About::Parked),
            ("job", id) => id.as_i64().map(About::Job),
            _ => None,
        }
    }
}

fn off() -> super::ApiError {
    super::ApiError(StatusCode::FORBIDDEN, "This phone can't allow this yet. Set it up in the app, then type its six numbers at the Mac.".into())
}

/// Draw the card for one waiting call. A newer card for the same call takes its place.
pub(super) async fn ask_yes(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<AskYes>) -> super::ApiResult {
    let now = crate::util::now_ts();
    phone.signing_key(now).ok_or_else(off)?;
    let about = b.about().ok_or_else(|| super::bad("Say which question this is about."))?;
    let computer = super::phones::fingerprint(&st).await.ok_or_else(changed)?;
    let drawn = draw(&st, &about)?;
    let mut nonce = [0u8; 32];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut nonce).map_err(|_| anyhow::anyhow!("this computer gave no random numbers"))?;
    let nonce = BASE64.encode(nonce);
    let until = now + CARD_SECS;
    let sentence = sentence_of(&drawn);
    let card = Card {
        v: 2,
        computer,
        phone: phone.id.clone(),
        kind: b.kind,
        id: match &about {
            About::Live(id) => id.clone(),
            About::Parked(id) | About::Job(id) => id.to_string(),
        },
        session: drawn.call.session_id,
        nonce: nonce.clone(),
        until,
        tool: drawn.call.tool,
        effect: drawn.now.effect.label().into(),
        tainted: drawn.now.tainted,
        folder: drawn.folder,
        target: drawn.target,
        args_hash: drawn.now.args_hash.clone(),
        who: drawn.who,
        says: drawn.says.clone(),
        text: drawn.text,
        warnings: drawn.warnings,
        sentence: Some(sentence),
    };
    let bytes = serde_json::to_vec(&card)?;
    let answer = json!({"card": BASE64.encode(&bytes)});
    let mut cards = cards(&st);
    cards.open.retain(|_, c| now < c.until && (c.phone != phone.id || c.about != about));
    cards.open.insert(nonce, Open { bytes, phone: phone.id, about, now: drawn.now, says: drawn.says, row: drawn.row, until });
    Ok(Json(answer))
}

#[derive(Deserialize)]
pub(super) struct Yes {
    nonce: String,
    signature: String,
}

/// The owner's yes to the card with this nonce. The order of the checks matters: the card is used up
/// first, and the call is taken last.
pub(super) async fn yes(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<Yes>) -> super::ApiResult {
    let now = crate::util::now_ts();
    let card = cards(&st).open.remove(&b.nonce).filter(|c| c.phone == phone.id && now < c.until).ok_or_else(changed)?;
    // Read again: the phone may have been removed or switched off since its key was looked at.
    let phone = find(&st, &phone.id).ok_or_else(off)?;
    let key = phone.signing_key(now).ok_or_else(off)?;
    if !signature_holds(key, APPROVE, &card.bytes, &b.signature) {
        count_bad(&st, &phone, "phone.approve")?;
        return Err(super::ApiError(StatusCode::FORBIDDEN, "This yes was not signed by the key of this phone.".into()));
    }
    let drawn = draw(&st, &card.about)?;
    if drawn.now != card.now || drawn.says != card.says || drawn.row != card.row {
        return Err(changed());
    }
    // The sentence the owner saw is part of what was signed.
    if let Ok(shown) = serde_json::from_slice::<Card>(&card.bytes) {
        if shown.sentence.is_some_and(|shown| shown != sentence_of(&drawn)) {
            return Err(changed());
        }
    }
    if !cards(&st).count(&phone.id, now) {
        return Err(super::ApiError(StatusCode::TOO_MANY_REQUESTS, format!("This phone allowed {MAX_AN_HOUR} things in the last hour. Answer this one at the Mac.")));
    }
    cards(&st).bad.remove(&phone.id);
    match card.about {
        About::Live(ref id) => {
            let given = super::chat::settle(&st, super::chat::ApproveBody { id: id.clone(), decision: "once".into() }, crate::capability_gate::signed_on_phone(card.now.tainted)).map_err(|_| changed())?;
            note(&st, &phone, &card, &drawn.call, &b.signature);
            Ok(given)
        }
        About::Job(id) => {
            super::phone_jobs::begin(&st, &phone, id, true)?;
            note(&st, &phone, &card, &drawn.call, &b.signature);
            Ok(Json(json!({"started": true})))
        }
        About::Parked(id) => {
            note(&st, &phone, &card, &drawn.call, &b.signature);
            super::approvals::answer(&st, super::approvals::From::Signed(card.now), id, &json!({"action": "approve", "card": card.row})).await
        }
    }
}

/// Count a wrong signature. Too many switch the phone's right off.
fn count_bad(st: &super::ServerState, phone: &Phone, what: &str) -> Result<()> {
    let bad = {
        let mut cards = cards(st);
        let bad = cards.bad.entry(phone.id.clone()).or_default();
        *bad += 1;
        *bad
    };
    st.app.store.audit("", what, &phone.name, "bad-signature", &phone.id);
    if bad >= MAX_BAD {
        switch_off(st, phone, "auto")?;
        notice(st, "A phone may no longer allow risky work", &format!("{} sent {MAX_BAD} answers that its key did not sign. To use it for this again, set it up again on the iPhone.", phone.name));
    }
    Ok(())
}

// ---------- a call the owner is known to hold ----------

fn random() -> Result<String> {
    let mut bytes = [0u8; 32];
    ring::rand::SecureRandom::fill(&ring::rand::SystemRandom::new(), &mut bytes).map_err(|_| anyhow::anyhow!("this computer gave no random numbers"))?;
    Ok(BASE64.encode(bytes))
}

/// The phone wants to start a call and to show that its owner is there. Only its newest question counts.
pub(super) async fn ask_call(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>) -> super::ApiResult {
    let now = crate::util::now_ts();
    phone.signing_key(now).ok_or_else(off)?;
    let computer = super::phones::fingerprint(&st).await.ok_or_else(changed)?;
    let card = CallCard { v: 1, kind: "call".into(), computer, phone: phone.id.clone(), nonce: random()?, until: now + CALL_ASK_SECS };
    let bytes = serde_json::to_vec(&card)?;
    let answer = json!({"card": BASE64.encode(&bytes)});
    cards(&st).call_asked.insert(phone.id, (card, bytes));
    Ok(Json(answer))
}

/// The phone's key signed for this call, which it does only after Face ID. `pass` goes with each phrase of
/// it from then on. A call before this one is over. It approves nothing: every yes has a card and a look of its own.
pub(super) async fn begin_call(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<Yes>) -> super::ApiResult {
    let now = crate::util::now_ts();
    let (_, bytes) = cards(&st).call_asked.remove(&phone.id).filter(|(c, _)| c.nonce == b.nonce && now < c.until).ok_or_else(changed)?;
    let phone = find(&st, &phone.id).ok_or_else(off)?;
    let key = phone.signing_key(now).ok_or_else(off)?;
    if !signature_holds(key, CALL, &bytes, &b.signature) {
        count_bad(&st, &phone, "phone.call")?;
        return Err(super::ApiError(StatusCode::FORBIDDEN, "This call was not signed by the key of this phone.".into()));
    }
    let pass = random()?;
    {
        let mut cards = cards(&st);
        cards.bad.remove(&phone.id);
        // Shown too late to go on from what Heron said, it can still be the same call.
        let picked_up = cards.picked_up.remove(&phone.id).filter(|(_, _, at)| now - at < KNOWN_CALL_SECS);
        let rang = picked_up.is_some();
        let sessions = picked_up.into_iter().filter(|(_, _, at)| now - at < PICKED_UP_SECS).filter_map(|(agent, session, _)| Some((agent, session?))).collect();
        let call = KnownCall { pass: Some(crate::util::sha256_hex(pass.as_bytes())), key: key.to_string(), until: now + KNOWN_CALL_SECS, sessions, rang };
        cards.calls.insert(phone.id.clone(), call);
    }
    st.app.store.audit("", "phone.call", &phone.name, "known", &phone.id);
    Ok(Json(json!({"pass": pass})))
}

#[derive(Deserialize)]
pub(super) struct Pass {
    pass: String,
}

/// The call is over, or the phone was locked: what is said from here on is heard as before.
pub(super) async fn end_call(State(st): super::S, axum::Extension(phone): axum::Extension<Phone>, Json(b): Json<Pass>) -> super::ApiResult {
    let pass = crate::util::sha256_hex(b.pass.as_bytes());
    // The next call may have begun before this arrived.
    if let Some(call) = cards(&st).calls.get_mut(&phone.id).filter(|call| call.pass.as_ref() == Some(&pass)) {
        call.pass = None;
    }
    Ok(Json(json!({"ok": true})))
}

/// A phone picked up a call from Heron. What the agent says first is in `session`, when it could be kept.
pub(super) fn picked_up(st: &super::ServerState, phone: &str, agent: &str, session: Option<&str>) {
    cards(st).picked_up.insert(phone.into(), (agent.into(), session.map(Into::into), crate::util::now_ts()));
}

/// The conversations of the call this phone's owner is known to hold, by agent. None when `pass` is not
/// that call's, its time is up, or the key that signed for it is no longer the phone's.
pub(super) fn known_call(st: &super::ServerState, phone: &str, pass: Option<&str>) -> Option<HashMap<String, String>> {
    let (pass, now) = (crate::util::sha256_hex(pass?.as_bytes()), crate::util::now_ts());
    let phone = find(st, phone)?;
    let cards = cards(st);
    let call = cards.calls.get(&phone.id)?;
    (call.pass.as_ref() == Some(&pass) && now < call.until && phone.signing_key(now) == Some(call.key.as_str())).then(|| call.sessions.clone())
}

/// This conversation is the known call's with that agent. On a call Heron made it is marked, and what the
/// owner always allows asks there.
pub(super) fn hold(st: &super::ServerState, phone: &str, agent: &str, session: &str) -> anyhow::Result<()> {
    let rang = cards(st).calls.get_mut(phone).is_none_or(|call| {
        call.sessions.insert(agent.into(), session.into());
        call.rang
    });
    if rang {
        st.app.store.kv_set(&crate::always::rang_key(session), "1")?;
    }
    Ok(())
}

/// Whether this conversation is one of this phone's last known call.
pub(super) fn was_held(st: &super::ServerState, phone: &str, session: &str) -> bool {
    cards(st).calls.get(phone).is_some_and(|call| call.sessions.values().any(|s| s == session))
}

/// Keep who said yes to what, with the proof, and show it at the Mac.
fn note(st: &super::ServerState, phone: &Phone, card: &Open, call: &AskedCall, signature: &str) {
    let summary = crate::util::redact_secrets(&crate::util::preview(&call.summary, 300));
    st.app.store.audit_row(&crate::store::AuditRow {
        session_id: &call.session_id,
        tool: &call.tool,
        args: &summary,
        decision: "approved-on-phone",
        result: &format!("{} ({}) signed card {} with {signature}", phone.name, phone.id, crate::util::sha256_hex(&card.bytes)),
        tainted: card.now.tainted,
        ..Default::default()
    });
    notice(st, ALLOWED, &format!("{}{}: {summary}", said_yes(phone), call.tool));
}

#[cfg(test)]
pub(super) mod tests;
