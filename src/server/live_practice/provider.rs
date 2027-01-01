use super::*;
use crate::bot_channel::Socket;
use crate::store::Store;
use base64::{engine::general_purpose::STANDARD, Engine};
use futures_util::SinkExt;
use tokio::time::{sleep_until, timeout_at};
use tokio_tungstenite::tungstenite::Message as Frame;

const ENDPOINT: &str = "wss://api.openai.com/v1/live/sessions";
const BYTES_PER_SECOND: usize = 48_000;
const NO_LINK: &str = "The live voice connection ended.";
const STOPPED: &str = "Microphone off. Live rehearsal ended.";
const DENIED: &str = "Live voice is unavailable on this account or network. Check access before retrying.";

pub(super) struct Relay {
    input: mpsc::Receiver<Batch>,
    stop: watch::Receiver<bool>,
    status: watch::Sender<Value>,
}

fn start() -> Value {
    json!({
        "type": "session.start",
        "session": {
            "model": MODEL,
            "audio":{"format":{"type":"audio/pcm","rate":24000},"output":{"voice":"marin"}},
            "delegation":{"type":"client"},
            "store":false,
            "instructions": "Play a friendly teammate in a fictional scheduling exercise. When the user asks for the plan, describe a made-up Tuesday workshop in two sentences. Expect interruptions. Stop speaking immediately when interrupted. Accept corrections and briefly repeat the corrected day without reverting to Tuesday. Stay in the exercise. No real names, personal data, requests for more information, delegation, actions or tools."
        }
    })
}

fn resolve(event: &Value) -> Option<String> {
    let session = &event["session"];
    let id = session["id"].as_str()?;
    (event["type"] == "session.started"
        && !id.is_empty() && id.len() <= 256
        && session["status"] == "active" && session["model"] == MODEL
        && session["audio"]["format"]["type"] == "audio/pcm"
        && session["audio"]["format"]["rate"] == 24_000
        && session["audio"]["output"]["voice"] == "marin"
        && session["delegation"]["type"] == "client"
        && session.get("store").is_none_or(|v| v == false))
        .then(|| id.to_owned())
}

fn milliseconds(event: &Value) -> Option<u64> {
    let usage = &event["usage"];
    let seconds = usage["seconds"].as_f64()?;
    if !(0.0..=meter::MAX_BILLABLE_MS as f64 / 1000.0).contains(&seconds)
        || usage.get("video_seconds").is_some_and(|v| v.as_f64() != Some(0.0))
        || usage.get("paused_seconds").is_some_and(|v| v.as_f64() != Some(0.0))
        || usage.get("active_seconds").is_some_and(|v| v.as_f64() != Some(seconds))
    {
        return None;
    }
    Some((seconds * 1000.0).ceil() as u64)
}

fn pcm(encoded: &str, max: usize) -> Option<Vec<u8>> {
    if encoded.is_empty() || encoded.len() > max.div_ceil(3) * 4 {
        return None;
    }
    let bytes = STANDARD.decode(encoded).ok()?;
    (bytes.len() <= max && bytes.len() % 2 == 0).then_some(bytes)
}

async fn send(socket: &mut Socket, event: Value) -> Option<()> {
    timeout(Duration::from_millis(400), socket.send(Frame::Text(event.to_string().into()))).await.ok()?.ok()
}

async fn receive(socket: &mut Socket) -> Option<Value> {
    loop {
        match socket.next().await?.ok()? {
            Frame::Text(text) if text.len() <= 96_000 => return serde_json::from_str(text.as_str()).ok(),
            Frame::Ping(_) | Frame::Pong(_) => tokio::task::yield_now().await,
            _ => return None,
        }
    }
}

struct Stream {
    id: String,
    started: Instant,
    seq: u32,
    uploaded: usize,
    output: Vec<u8>,
    usage: u64,
    terminal: Option<Option<u64>>,
}

impl Stream {
    fn opened(id: String, started: Instant) -> Self {
        Self { id, started, seq: 0, uploaded: 0, output: Vec::new(), usage: 0, terminal: None }
    }

    fn update(&mut self, event: &Value) -> Option<()> {
        match event["type"].as_str()? {
            "session.output_audio.delta" => {
                let bytes = pcm(event["delta"].as_str()?, BYTES_PER_SECOND - self.output.len())?;
                self.output.extend(bytes);
            }
            "session.usage.updated" => {
                let usage = milliseconds(event)?;
                if usage < self.usage {
                    return None;
                }
                self.usage = usage;
            }
            "session.input_transcript.delta" | "session.output_transcript.delta" => {}
            _ => return None,
        }
        Some(())
    }

    fn append(&mut self, batch: &Batch) -> Option<Value> {
        if batch.seq != self.seq || batch.answer.is_closed() {
            return None;
        }
        let bytes = pcm(&batch.pcm, BYTES_PER_SECOND / 2)?.len();
        let sent = self.uploaded + bytes;
        let elapsed = self.started.elapsed().as_millis() as usize;
        if sent > LIMIT as usize * BYTES_PER_SECOND || sent > (elapsed + 250) * BYTES_PER_SECOND / 1000 {
            return None;
        }
        self.uploaded = sent;
        self.seq += 1;
        Some(json!({"type":"session.input_audio.append","audio":batch.pcm}))
    }

    fn final_usage(&self, event: &Value) -> Option<u64> {
        if event["type"] != "session.closed" || event["session"]["id"] != self.id
            || event["session"]["model"] != MODEL
        {
            return None;
        }
        milliseconds(event).filter(|n| *n >= self.usage)
    }

    async fn close(&mut self, socket: &mut Socket) -> Option<u64> {
        send(socket, json!({"type":"session.close"})).await?;
        while let Some(event) = receive(socket).await {
            match event["type"].as_str()? {
                "session.closed" => return self.final_usage(&event),
                "session.output_audio.delta" => {}
                _ => self.update(&event)?,
            }
        }
        None
    }
}

impl Relay {
    pub(super) fn pair(ticket: String) -> (Connection, Self) {
        let (tx, input) = mpsc::channel(1);
        let (cancel, stop) = watch::channel(false);
        let (status, state) = watch::channel(json!({"status":"connecting"}));
        (Connection { ticket, tx, stop: cancel, status: state }, Self { input, stop, status })
    }

    fn decline(&self, message: &str) {
        self.status.send_replace(json!({"status":"ended","message":message,"micros":0}));
    }

    pub(super) async fn connect(mut self, st: Arc<ServerState>, cfg: Arc<Config>, key: String) {
        let permitted = || enabled(&st) && Arc::ptr_eq(&cfg, &st.app.cfg());
        let bot = meter::billing_bot(&cfg);
        if !permitted() || *self.stop.borrow() || !meter::preflight(&st.app.store, &bot) {
            return self.decline(STOPPED);
        }
        let socket = {
            let auth = format!("Bearer {key}");
            drop(key);
            tokio::select! {
                biased;
                _ = self.stop.changed() => return self.decline(STOPPED),
                result = timeout(Duration::from_secs(4), crate::bot_channel::open_socket_as(ENDPOINT, Some(&auth))) => result,
            }
        };
        match socket {
            Ok(Ok(socket)) => self.run(socket, &st.app.store, &bot, permitted).await,
            _ => self.decline(DENIED),
        }
    }

    pub(super) async fn run(mut self, mut socket: Socket, store: &Store, bot: &str, permitted: impl Fn() -> bool) {
        if *self.stop.borrow() || !permitted() {
            return self.decline(STOPPED);
        }
        let Ok(hold) = meter::Reservation::reserve(store, bot) else {
            return self.decline(LIMIT_MESSAGE);
        };
        if !permitted() || *self.stop.borrow() {
            let _ = hold.settle(store, None);
            return self.decline(STOPPED);
        }
        let started = Instant::now();
        let connected = timeout(Duration::from_secs(4), async {
            send(&mut socket, start()).await?;
            let response = receive(&mut socket);
            tokio::pin!(response);
            let event = tokio::select! {
                biased;
                _ = self.stop.changed() => timeout(Duration::from_secs(1), &mut response).await.ok().flatten(),
                event = &mut response => event,
            };
            Some(match event? {
                event if event["type"] == "error" => Err(()),
                event => Ok(resolve(&event)?),
            })
        }).await.ok().flatten();
        if connected == Some(Err(())) {
            // The session was refused before it began, so there is nothing to pay.
            drop(socket);
            let _ = hold.settle(store, None);
            return self.decline(if *self.stop.borrow() { STOPPED } else { DENIED });
        }
        let (reason, usage) = if let Some(Ok(id)) = connected {
            let mut stream = Stream::opened(id, started);
            let deadline = started + Duration::from_secs(LIMIT);
            let budget_current = || hold.current(store);
            let muted = *self.stop.borrow();
            let ready = !muted && budget_current() && permitted();
            let reason = if ready && !*self.stop.borrow() && Instant::now() < deadline {
                let left_ms = deadline.saturating_duration_since(Instant::now()).as_millis() as u64;
                self.status.send_replace(json!({"status":"ready","left_ms":left_ms}));
                self.pump(&mut socket, &mut stream, deadline, permitted, budget_current).await
            } else {
                STOPPED
            };
            self.status.send_replace(json!({"status":"closing"}));
            let usage = match stream.terminal {
                Some(final_usage) => final_usage,
                None => timeout(Duration::from_secs(4), stream.close(&mut socket)).await.ok().flatten(),
            };
            (reason, usage)
        } else {
            (if *self.stop.borrow() { STOPPED } else { DENIED }, None)
        };
        drop(socket);
        let micros = usage.and_then(|ms| hold.settle(store, Some(ms)).ok());
        self.status.send_replace(json!({
            "status":"ended","message":reason,"audio_ms":usage,"micros":micros,
            "reserve_micros":meter::HOLD
        }));
    }

    async fn pump(
        &mut self,
        socket: &mut Socket,
        stream: &mut Stream,
        deadline: Instant,
        permitted: impl Fn() -> bool,
        budget_current: impl Fn() -> bool,
    ) -> &'static str {
        let mut heartbeat = Instant::now() + Duration::from_millis(1500);
        let mut check = Instant::now() + Duration::from_secs(1);
        loop {
            tokio::select! {
                biased;
                _ = self.stop.changed() => return STOPPED,
                _ = sleep_until(deadline) => return "Time is up. Live rehearsal ended.",
                _ = sleep_until(heartbeat) => return NO_LINK,
                _ = sleep_until(check) => {
                    if !permitted() || !budget_current() {
                        return "The Mac settings or spending limit changed.";
                    }
                    check = Instant::now() + Duration::from_secs(1);
                }
                batch = self.input.recv() => {
                    let Some(batch) = batch else { return STOPPED };
                    let Some(event) = stream.append(&batch) else { return NO_LINK };
                    if !permitted() {
                        return "The Mac settings or spending limit changed.";
                    }
                    if *self.stop.borrow() || batch.answer.is_closed() || Instant::now() >= deadline {
                        return STOPPED;
                    }
                    tokio::select! {
                        biased;
                        _ = self.stop.changed() => return STOPPED,
                        result = timeout_at(deadline, send(socket, event)) => {
                            if !matches!(result, Ok(Some(()))) {
                                return NO_LINK;
                            }
                        }
                    }
                    let pcm = STANDARD.encode(&stream.output);
                    stream.output.clear();
                    if batch.answer.send(json!({"status":"audio","pcm":pcm})).is_err() {
                        return STOPPED;
                    }
                    heartbeat = Instant::now() + Duration::from_millis(1500);
                }
                incoming = receive(socket) => {
                    let Some(event) = incoming else { return NO_LINK };
                    if event["type"] == "session.closed" {
                        stream.terminal = Some(stream.final_usage(&event));
                        return NO_LINK;
                    }
                    if stream.update(&event).is_none() {
                        return NO_LINK;
                    }
                }
            }
        }
    }
}
