//! Keeps this computer reachable for its phones from anywhere, through Heron's relay
//! (`crate::phone_relay`, `[server] phone_relay`). It is on only while the door for phones is open.

use super::*;
use crate::phone_relay::{self, Room, Status};
use tokio::sync::watch;

/// How long the code a phone was paired with still opens the way, so the answer to it arrives.
const CODE_LINGERS: Duration = Duration::from_secs(30);

pub(super) struct Away {
    room: Room,
    port: u16,
    phones: watch::Sender<Vec<String>>,
    status: watch::Receiver<Status>,
    /// The pairing code last seen waiting, by its relay id, and when that was.
    code: Option<(String, std::time::Instant)>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Away {
    fn drop(&mut self) {
        self.task.abort();
    }
}

fn room(st: &super::ServerState) -> Result<Option<Room>> {
    crate::phones::room(&st.app.store, crate::phones::relay(&st.app.cfg().server))
}

/// Bring the relay in line with the settings, the door and the paired phones. Cheap when nothing changed.
pub(super) async fn tend(st: &super::ServerState, door: Option<u16>) {
    let mut away = st.phones.away.lock().await;
    let (Some(port), Ok(Some(room))) = (door, room(st)) else {
        *away = None;
        return;
    };
    // A list that can't be read changes nothing: the door lets nobody in then anyway.
    let Ok(phones) = crate::phones::list(&st.app.store) else { return };
    let mut ids: Vec<String> = phones.into_iter().map(|p| p.id).collect();
    if away.as_ref().is_none_or(|a| a.port != port || a.room != room || a.task.is_finished()) {
        let (phones, allowed) = watch::channel(vec![]);
        let (said, status) = watch::channel(Status::Connecting);
        crate::egress::record(&st.app.store, crate::egress::Note { host: room.host(), surface: "phone", agent: "heron", session_id: "", bytes: 0, allowed: true, approval_id: "" });
        let task = tokio::spawn(phone_relay::run(room.clone(), std::net::SocketAddr::from(([127, 0, 0, 1], port)), allowed, said));
        *away = Some(Away { room, port, phones, status, code: None, task });
    }
    let Some(away) = away.as_mut() else { return };
    if let Some(code) = crate::phones::code_id(&st.app.store, crate::util::now_ts()) {
        away.code = Some((code, std::time::Instant::now()));
    }
    away.code.take_if(|(_, seen)| seen.elapsed() > CODE_LINGERS);
    ids.extend(away.code.as_ref().map(|(id, _)| id.clone()));
    away.phones.send_if_modified(|now| {
        let changed = *now != ids;
        *now = ids;
        changed
    });
}

/// What a phone needs to come in through the relay, or null without one. `id` is the phone's.
pub(super) fn way(st: &super::ServerState, id: &str) -> Value {
    match room(st) {
        Ok(Some(room)) => json!({"url": room.url(), "room": room.name(), "key": room.key(id)}),
        _ => Value::Null,
    }
}

/// For the Mac to show. Null without a relay.
pub(super) async fn status(st: &super::ServerState) -> Value {
    let room = match room(st) {
        Ok(Some(room)) => room,
        Ok(None) => return Value::Null,
        Err(e) => return json!({"host": null, "on": false, "problem": format!("{e:#}"), "full_until": null}),
    };
    let now = st.phones.away.lock().await.as_ref().map(|a| a.status.borrow().clone());
    let problem = match &now {
        Some(Status::Away(why)) => Some(why.clone()),
        _ => None,
    };
    let full_until = match &now {
        Some(Status::Full(until)) if *until > crate::util::now_ts() => Some(*until),
        _ => None,
    };
    json!({"host": room.host(), "on": now == Some(Status::Connected), "problem": problem, "full_until": full_until})
}
