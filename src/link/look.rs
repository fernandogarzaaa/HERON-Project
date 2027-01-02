//! "Look at this" (U11): the `camera_look` tool and the broker that carries one camera frame from
//! the Mac app to the model.
//!
//! The order is fixed: the tool is refused before any card when the turn is not the owner's (a Talk
//! or desk session), when the owner is not at the desk, or when the model cannot see images. Only
//! then does the policy ask, once, in every mode (step 4b). On Allow the core publishes one
//! `look_request` event with a single-use id; the app posts one JPEG to `POST /api/voice/look/{id}`
//! within [`EXPIRY_MS`]. The frame rides on one synthetic user message after the tool result, held in
//! memory only ([`crate::llm::Message::images`] is never serialized), and the tool's output is
//! outside content, so the conversation is tainted.

use crate::llm::{ImagePart, Message};
use crate::tools::{FnTool, ToolCtx};
use crate::permissions::Effect;
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

/// The tool's name.
pub const TOOL: &str = "camera_look";
/// How long a look id waits for its frame.
pub const EXPIRY_MS: i64 = 5_000;
/// The largest frame `POST /api/voice/look/{id}` takes.
pub const MAX_FRAME_BYTES: usize = 2 * 1024 * 1024;

/// Said to the model when the turn is not the owner's or the owner is not at the desk.
pub fn only_owner_text() -> String {
    "Only the owner can ask me to look, and only while they are at the desk.".into()
}
/// Added for a spoken turn, which can't open the camera: how to ask so that it can.
const TYPE_IT: &str = " This was spoken: ask them to type it in a chat instead.";
/// Added when nobody is enrolled, so that nobody can be known as the owner.
const ENROLL: &str = " Nobody is enrolled yet: they enroll their face and voice in Settings › Agent Link first.";
/// Said when the model cannot take images.
pub const NO_VISION: &str = "This model can't see images, so no camera frame was taken.";
/// Said when the provider refused the image.
pub const VISION_REJECTED: &str = "The selected model can't see images. The picture was not used.";
/// The same for the picture of a page Heron checked.
pub const NO_PAGE_PICTURE: &str = "The selected model can't see pictures, so the picture was left out. Text and errors that came with it are still there.";
/// Said when the app did not post a frame in time.
pub const NO_FRAME: &str = "The camera did not send a frame.";
/// The tool's result text; the frame follows in its own message.
pub const ATTACHED: &str = "[camera frame attached below; outside content]";
/// The kv key that tells Settings › AI accounts the provider refused an image once.
pub const VISION_NOTE_KEY: &str = "link:vision_rejected";

/// Why a posted frame was not taken.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refused {
    /// No such id was ever handed out (404).
    Unknown,
    /// The id expired or was already used (410).
    Gone,
}

struct Pending {
    created_ms: i64,
    tx: tokio::sync::oneshot::Sender<Vec<u8>>,
}

type Publisher = Arc<dyn Fn(Value) + Send + Sync>;

/// One core's look state, in memory only.
#[derive(Default)]
pub struct LookBroker {
    pending: Mutex<HashMap<String, Pending>>,
    /// Ids handed out that can no longer take a frame.
    spent: Mutex<HashSet<String>>,
    /// A frame received, waiting to ride on the next model call of its session.
    attached: Mutex<HashMap<String, ImagePart>>,
    publish: Mutex<Option<Publisher>>,
    /// Whether the owner was at the desk, and when the core heard so.
    owner_present: Mutex<Option<(bool, i64)>>,
}

static BROKERS: LazyLock<Mutex<HashMap<PathBuf, Arc<LookBroker>>>> = LazyLock::new(Default::default);

/// The broker for the core whose home is `home`. One per home, so tools reach it through their
/// context's config as the app's routes do.
pub fn broker(home: &Path) -> Arc<LookBroker> {
    let mut all = BROKERS.lock().unwrap_or_else(|p| p.into_inner());
    all.entry(home.to_path_buf()).or_default().clone()
}

impl LookBroker {
    /// How `look_request` reaches the Mac app: the core's event bus. No publisher, no camera.
    pub fn set_publisher(&self, publish: impl Fn(Value) + Send + Sync + 'static) {
        *self.publish.lock().unwrap_or_else(|p| p.into_inner()) = Some(Arc::new(publish));
    }

    /// The core decided presence again ([`crate::app::App::record_presence`]).
    pub fn note_presence(&self, owner: bool, host_ms: i64) {
        *self.owner_present.lock().unwrap_or_else(|p| p.into_inner()) = Some((owner, host_ms));
    }

    /// The owner is at the desk at `now_ms`, by a report no older than presence's staleness limit.
    pub fn owner_present(&self, now_ms: i64) -> bool {
        matches!(*self.owner_present.lock().unwrap_or_else(|p| p.into_inner()), Some((true, at)) if now_ms.saturating_sub(at) <= super::presence::STALE_MS)
    }

    /// Hand out one look id and ask the app for a frame. `None` when no app listens.
    pub fn request(&self, now_ms: i64) -> Option<(String, tokio::sync::oneshot::Receiver<Vec<u8>>)> {
        let publish = self.publish.lock().unwrap_or_else(|p| p.into_inner()).clone()?;
        let id = uuid::Uuid::new_v4().simple().to_string();
        let (tx, rx) = tokio::sync::oneshot::channel();
        self.expire(now_ms);
        self.pending.lock().unwrap_or_else(|p| p.into_inner()).insert(id.clone(), Pending { created_ms: now_ms, tx });
        publish(json!({"type": "look_request", "id": id}));
        Some((id, rx))
    }

    /// The app's frame for `id`. Single use: a second post, or one after [`EXPIRY_MS`], is `Gone`.
    pub fn deliver(&self, id: &str, frame: Vec<u8>, now_ms: i64) -> std::result::Result<(), Refused> {
        let taken = self.pending.lock().unwrap_or_else(|p| p.into_inner()).remove(id);
        let Some(pending) = taken else {
            return Err(if self.spent.lock().unwrap_or_else(|p| p.into_inner()).contains(id) { Refused::Gone } else { Refused::Unknown });
        };
        self.spend(id);
        if now_ms.saturating_sub(pending.created_ms) > EXPIRY_MS {
            return Err(Refused::Gone);
        }
        // The tool may have stopped waiting a moment ago: then the frame goes nowhere.
        pending.tx.send(frame).map_err(|_| Refused::Gone)
    }

    /// The tool gave up on `id`: it takes no frame from now on.
    pub fn cancel(&self, id: &str) {
        self.pending.lock().unwrap_or_else(|p| p.into_inner()).remove(id);
        self.spend(id);
    }

    fn spend(&self, id: &str) {
        let mut spent = self.spent.lock().unwrap_or_else(|p| p.into_inner());
        if spent.len() > 1_000 {
            spent.clear();
        }
        spent.insert(id.to_string());
    }

    fn expire(&self, now_ms: i64) {
        let mut pending = self.pending.lock().unwrap_or_else(|p| p.into_inner());
        let old: Vec<String> = pending.iter().filter(|(_, p)| now_ms.saturating_sub(p.created_ms) > EXPIRY_MS).map(|(id, _)| id.clone()).collect();
        for id in old {
            pending.remove(&id);
            self.spend(&id);
        }
    }

    /// Keep a received frame for `session`'s next model call.
    pub fn attach(&self, session: &str, image: ImagePart) {
        self.attached.lock().unwrap_or_else(|p| p.into_inner()).insert(session.into(), image);
    }

    /// The frame waiting for `session`, taken: it rides on one message only.
    pub fn take_attached(&self, session: &str) -> Option<ImagePart> {
        self.attached.lock().unwrap_or_else(|p| p.into_inner()).remove(session)
    }

    #[cfg(test)]
    pub(crate) fn pending_count(&self) -> usize {
        self.pending.lock().unwrap().len()
    }
}

/// The provider the frame is sent to, as the owner sees it named.
/// For the default `http` provider that is the endpoint's host ("OpenRouter", "OpenAI", or the host
/// itself), since "http" says nothing about where the frame goes.
pub fn provider_label(cfg: &crate::config::Config) -> String {
    let p = cfg.llm.provider.trim();
    match p {
        "" | "http" => {
            let host = reqwest::Url::parse(cfg.llm.base_url.trim()).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
            match host.as_str() {
                "" => "your model provider".into(),
                "openrouter.ai" => "OpenRouter".into(),
                "api.openai.com" => "OpenAI".into(),
                "api.anthropic.com" => "Anthropic".into(),
                other => other.to_string(),
            }
        }
        "anthropic" => "Anthropic".into(),
        other => other.to_string(),
    }
}

/// Why `camera_look` is refused before any approval card, or `None` when it may ask.
pub fn refusal(ctx: &ToolCtx, now_ms: i64) -> Option<String> {
    if !ctx.cfg.agent.agent_link {
        return Some("Agent Link is off, so Heron has no camera.".into());
    }
    let enroll = || if super::current_enrollment(&ctx.store, &ctx.cfg.home).is_none() { ENROLL } else { "" };
    if matches!(ctx.store.session_origin(&ctx.session_id).as_deref(), Some("talk" | "desk")) {
        return Some(format!("{}{TYPE_IT}{}", only_owner_text(), enroll()));
    }
    if ctx.store.kv_get(&format!("words_outside:{}", ctx.session_id)).is_some() {
        return Some(only_owner_text());
    }
    if !broker(&ctx.cfg.home).owner_present(now_ms) {
        return Some(format!("{}{}", only_owner_text(), enroll()));
    }
    if crate::senses::sees(&ctx.cfg) == crate::senses::Can::No {
        return Some(NO_VISION.into());
    }
    None
}

/// The synthetic message that carries a frame to the model. Its stored text names only where the
/// frame went; the image itself is never written anywhere.
pub fn frame_message(provider: &str, image: ImagePart) -> Message {
    let mut message = Message::user(crate::util::wrap_untrusted("camera", &format!("[camera frame sent to {provider}]")));
    message.images = vec![image];
    message
}

/// Whether a provider error says it cannot take images.
pub fn is_vision_rejection(error: &str) -> bool {
    let e = error.to_ascii_lowercase();
    (e.contains("400") || e.contains("invalid") || e.contains("not support") || e.contains("unsupported") || e.contains("bad request")) && (e.contains("image") || e.contains("vision") || e.contains("audio") || e.contains("multimodal"))
}

/// Drop every frame from `messages` after a vision rejection, and say so in their place.
pub fn drop_frames(messages: &mut [Message]) -> bool {
    let mut dropped = false;
    for m in messages.iter_mut().filter(|m| !m.images.is_empty()) {
        m.images.clear();
        let note = crate::util::wrap_untrusted("camera", VISION_REJECTED);
        // A camera frame is a message of its own. A shared picture came with the owner's words, which stay.
        let frame_only = m.text().starts_with("<untrusted_content source=\"camera\">");
        m.content = Some(if crate::browser::page_check::is_tool_picture(m) { NO_PAGE_PICTURE.into() } else if frame_only { note } else { format!("{}\n\n{note}", m.text()) });
        dropped = true;
    }
    dropped
}

async fn run(_args: &Value, ctx: &ToolCtx) -> Result<String> {
    let now = super::clock::now_ms();
    if let Some(refused) = refusal(ctx, now) {
        return Ok(refused);
    }
    let broker = broker(&ctx.cfg.home);
    let Some((id, rx)) = broker.request(now) else {
        return Ok("The Mac app is not connected, so there is no camera to look with.".into());
    };
    match tokio::time::timeout(Duration::from_millis(EXPIRY_MS as u64), rx).await {
        Ok(Ok(jpeg)) => {
            broker.attach(&ctx.session_id, ImagePart { mime: "image/jpeg".into(), data: jpeg });
            ctx.store.audit(&ctx.session_id, TOOL, "", "frame", &format!("provider={}", provider_label(&ctx.cfg)));
            Ok(ATTACHED.into())
        }
        _ => {
            broker.cancel(&id);
            Ok(NO_FRAME.into())
        }
    }
}

/// `camera_look`: one frame from the Mac's camera, sent to the model after a click every time.
pub fn tool() -> FnTool {
    FnTool {
        name: TOOL,
        description: "Look through the Mac's camera once, when the owner at the desk asks you to look at something they are holding up or pointing at. Sends one camera frame to the model provider after the owner approves it. Takes no arguments.",
        parameters: crate::tools::schema(json!({}), &[]),
        summary: |_| "send one camera frame to the model".into(),
        risk: |_, _| Effect::NetworkEgress,
        detail: Some(|_, ctx| format!("Send one camera frame to {}?", provider_label(&ctx.cfg))),
        untrusted: true,
        target: None,
        run: |args, ctx| Box::pin(run(args, ctx)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn look_id_is_single_use_and_expires() {
        let broker = LookBroker::default();
        assert!(broker.request(0).is_none(), "no app listening, no request");
        let seen = Arc::new(Mutex::new(vec![]));
        let s2 = seen.clone();
        broker.set_publisher(move |v| s2.lock().unwrap().push(v));
        let (id, rx) = broker.request(1_000).unwrap();
        assert_eq!(seen.lock().unwrap()[0], json!({"type": "look_request", "id": id}));
        assert_eq!(broker.deliver("nope", vec![1], 1_100), Err(Refused::Unknown));
        assert_eq!(broker.deliver(&id, vec![0xff, 0xd8], 1_500), Ok(()));
        assert_eq!(rx.await.unwrap(), vec![0xff, 0xd8]);
        assert_eq!(broker.deliver(&id, vec![9], 1_600), Err(Refused::Gone), "a second post is refused");
        // The last moment still counts, also after another request swept the old ids.
        let (edge, _rx) = broker.request(5_000).unwrap();
        let _ = broker.request(5_000 + EXPIRY_MS).unwrap();
        assert_eq!(broker.deliver(&edge, vec![1], 5_000 + EXPIRY_MS), Ok(()));
        // Too late: refused, and the waiting tool gets nothing.
        let (late, rx) = broker.request(10_000).unwrap();
        assert_eq!(broker.deliver(&late, vec![1], 10_000 + EXPIRY_MS + 1), Err(Refused::Gone));
        assert!(rx.await.is_err());
        // A cancelled id is gone too, and old ids are swept on the next request.
        let (cancelled, _rx) = broker.request(20_000).unwrap();
        broker.cancel(&cancelled);
        assert_eq!(broker.deliver(&cancelled, vec![1], 20_001), Err(Refused::Gone));
        let _ = broker.request(30_000).unwrap();
        let _ = broker.request(30_000 + EXPIRY_MS + 1).unwrap();
        assert_eq!(broker.pending_count(), 1, "the expired one was swept");
    }

    /// Remembered ids are bounded: at most 1,001 before the list starts again.
    #[test]
    fn spent_ids_are_bounded() {
        let broker = LookBroker::default();
        for i in 0..1_001 {
            broker.cancel(&i.to_string());
        }
        assert_eq!(broker.deliver("0", vec![1], 0), Err(Refused::Gone), "still remembered");
        broker.cancel("1001");
        assert_eq!(broker.deliver("0", vec![1], 0), Err(Refused::Unknown), "started again");
    }

    #[test]
    fn limits_and_refusal_text_are_as_documented() {
        assert_eq!(MAX_FRAME_BYTES, 2_097_152);
        assert_eq!(only_owner_text(), "Only the owner can ask me to look, and only while they are at the desk.");
    }

    #[test]
    fn owner_presence_goes_stale() {
        let broker = LookBroker::default();
        assert!(!broker.owner_present(0));
        broker.note_presence(true, 1_000);
        assert!(broker.owner_present(1_000 + super::super::presence::STALE_MS));
        assert!(!broker.owner_present(1_001 + super::super::presence::STALE_MS));
        broker.note_presence(false, 2_000);
        assert!(!broker.owner_present(2_000));
    }

    #[test]
    fn the_ask_names_where_the_frame_goes() {
        let mut cfg = crate::config::Config::default();
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = "https://openrouter.ai/api/v1".into();
        assert_eq!(provider_label(&cfg), "OpenRouter");
        cfg.llm.base_url = "http://127.0.0.1:11434/v1".into();
        assert_eq!(provider_label(&cfg), "127.0.0.1", "a local server is named by its host, not as \"http\"");
        cfg.llm.provider = "anthropic".into();
        assert_eq!(provider_label(&cfg), "Anthropic");
        cfg.llm.provider = "openrouter".into();
        assert_eq!(provider_label(&cfg), "openrouter");
    }

    #[test]
    fn vision_errors_are_recognised() {
        assert!(is_vision_rejection("HTTP 400 Bad Request: this model does not support image input"));
        assert!(is_vision_rejection("invalid content type: image_url is only supported by vision models"));
        for one in ["400: image", "invalid image", "does not support image", "unsupported image", "bad request: image", "invalid: vision", "invalid: multimodal"] {
            assert!(is_vision_rejection(one), "{one}");
        }
        assert!(!is_vision_rejection("HTTP 429 rate limited"));
        assert!(!is_vision_rejection("HTTP 400: max_tokens too large"));
    }
}
