//! The owner's paired phones.
//!
//! A phone is paired by scanning a code the Mac shows. The code works once, for five minutes, and
//! gives the phone a key of its own. Heron keeps only the key's SHA-256, so a copy of the database
//! lets nobody in, and removing a phone ends its key without touching the others.

use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use sha2::Digest;

// A restore keeps this computer's own: these names are in `KEPT_KV` (app.rs) and `THIS_COMPUTER` (backup_file).
const KEY: &str = "phones";
const PORT: &str = "phones:port";
const CODE: &str = "phones:code";
const ROOM: &str = "phones:room";
/// How long a pairing code works.
pub const CODE_SECS: i64 = 300;
/// Wrong codes before the waiting one is thrown away.
const MAX_TRIES: u8 = 5;
/// The most phones paired at once.
pub const MAX_PHONES: usize = 10;
/// `last_seen` is written at most this often.
const SEEN_EVERY_SECS: i64 = 300;
const MAX_NAME_CHARS: usize = 40;
/// How long a phone's new key waits for its six numbers, and how often they may be typed wrong.
pub const KEY_WAITS_SECS: i64 = 300;
const MAX_TYPED: u8 = 3;
/// New keys a phone may offer in [`KEY_WAITS_SECS`].
const MAX_OFFERED: u8 = 5;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Phone {
    pub id: String,
    pub name: String,
    /// SHA-256 of the phone's key, in hex. Never sent to a client.
    key_hash: String,
    pub added: i64,
    pub last_seen: i64,
    /// Where it takes notifications, once it said so.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub push: Option<PushTo>,
    /// The key that signs a yes. None: off.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    approve_key: Option<ApproveKey>,
    /// A new key that waits for its six numbers. The one in use stays until then.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    waiting_key: Option<WaitingKey>,
}

/// How to notify a phone: its address at the relay, and the key only it can open the message with.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct PushTo {
    pub address: String,
    /// 32 bytes in base64.
    pub key: String,
}

impl std::fmt::Debug for PushTo {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("PushTo(…)")
    }
}

fn hash(secret: &str) -> String {
    sha2::Sha256::digest(secret.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

/// The key a phone made in its Secure Enclave, which signs only after its owner's face or finger.
/// It counts once the owner typed the phone's six numbers at the Mac.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct ApproveKey {
    /// The public half, 65 bytes (x963) in base64.
    public: String,
    added: i64,
}

/// A key whose six numbers were not typed yet.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct WaitingKey {
    key: ApproveKey,
    digits: String,
    tries: u8,
    /// What the numbers were made with, besides the key (base64).
    #[serde(default)]
    salt: String,
    /// The keys this phone offered in a row, and when the first of them came.
    #[serde(default)]
    offered: u8,
    #[serde(default)]
    since: i64,
}

/// Whether a phone may say yes to more than the small things, with a signature.
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Approving {
    Off,
    /// Its key waits for the six numbers.
    Waiting,
    On,
}

impl Phone {
    pub fn approving(&self, now: i64) -> Approving {
        match (&self.waiting_key, &self.approve_key) {
            (Some(w), _) if now < w.key.added + KEY_WAITS_SECS => Approving::Waiting,
            (_, Some(_)) => Approving::On,
            _ => Approving::Off,
        }
    }

    /// What the phone makes the six numbers with, while its key waits for them.
    pub fn salt(&self, now: i64) -> Option<&str> {
        self.waiting_key.as_ref().filter(|_| self.approving(now) == Approving::Waiting).map(|w| w.salt.as_str())
    }

    /// The public key that is on, or that waits for its numbers, so the phone knows which of its keys is meant.
    pub fn key_now(&self, now: i64) -> Option<&str> {
        match self.approving(now) {
            Approving::Off => None,
            Approving::Waiting => self.waiting_key.as_ref().map(|w| w.key.public.as_str()),
            Approving::On => self.approve_key.as_ref().map(|k| k.public.as_str()),
        }
    }

    /// The key whose signature counts as the owner's yes. None unless the phone is on.
    pub fn signing_key(&self, now: i64) -> Option<&str> {
        self.approve_key.as_ref().filter(|_| self.approving(now) == Approving::On).map(|k| k.public.as_str())
    }
}

/// What the owner's typing at the Mac came to.
#[derive(Debug, PartialEq)]
pub enum Typed {
    Right,
    /// With the tries that are left. At none, the phone starts again.
    Wrong(u8),
    /// No key waits, or it waited too long.
    Nothing,
}

/// Equal without stopping at the first difference.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn clean_name(name: &str) -> String {
    let name: String = name.chars().filter(|c| !c.is_control()).collect::<String>().trim().chars().take(MAX_NAME_CHARS).collect();
    if name.is_empty() { "iPhone".into() } else { name }
}

pub fn list(store: &Store) -> Result<Vec<Phone>> {
    Ok(match store.kv_read(KEY)? {
        Some(saved) => serde_json::from_str(&saved)?,
        None => vec![],
    })
}

/// Change the saved phones in one step, so two changes at once cannot lose one of them. A list that
/// cannot be read is left as it is.
fn change<T>(store: &Store, edit: impl FnOnce(&mut Vec<Phone>) -> Result<T>) -> Result<T> {
    let mut out = Err(anyhow::anyhow!("the list of phones could not be changed"));
    store.kv_update(KEY, |old| {
        let saved = old.unwrap_or_else(|| "[]".into());
        let mut phones: Vec<Phone> = match serde_json::from_str(&saved) {
            Ok(phones) => phones,
            Err(e) => {
                out = Err(anyhow::anyhow!("the list of phones could not be read: {e}"));
                return saved;
            }
        };
        out = edit(&mut phones);
        match (&out, serde_json::to_string(&phones)) {
            (Ok(_), Ok(new)) => new,
            _ => saved,
        }
    })?;
    out
}

/// Save a new phone. Returns it with its key, which is never stored or shown again.
pub fn add(store: &Store, name: &str) -> Result<(Phone, String)> {
    let key = crate::server::new_token();
    let now = crate::util::now_ts();
    let phone = Phone { id: uuid::Uuid::new_v4().simple().to_string(), name: clean_name(name), key_hash: hash(&key), added: now, last_seen: now, push: None, approve_key: None, waiting_key: None };
    let saved = phone.clone();
    change(store, move |phones| {
        if phones.len() >= MAX_PHONES {
            bail!("{MAX_PHONES} phones are already paired. Remove one first.");
        }
        phones.push(saved);
        Ok(())
    })?;
    Ok((phone, key))
}

/// Remove a phone, so its key stops working. False when it was not there.
pub fn remove(store: &Store, id: &str) -> Result<bool> {
    change(store, |phones| {
        let before = phones.len();
        phones.retain(|p| p.id != id);
        Ok(phones.len() < before)
    })
}

/// The phone this key belongs to. None for an unknown key, and when the list cannot be read.
pub fn by_key(store: &Store, key: &str) -> Option<Phone> {
    let given = hash(key);
    let mut found = None;
    for phone in list(store).ok()? {
        if same(&phone.key_hash, &given) {
            found = Some(phone);
        }
    }
    found
}

fn change_one<T>(store: &Store, id: &str, edit: impl FnOnce(&mut Phone) -> T) -> Result<T> {
    change(store, |phones| Ok(edit(phones.iter_mut().find(|p| p.id == id).ok_or_else(|| anyhow::anyhow!("that phone is no longer paired"))?)))
}

/// Keep a phone's new key until the owner types its six numbers. A key in use stays in the record. False
/// when the phone offered too many in a row; the one that waits then stays.
pub fn wait_for_digits(store: &Store, id: &str, public: String, digits: String, salt: String, now: i64) -> Result<bool> {
    change_one(store, id, |p| {
        let (offered, since) = p.waiting_key.as_ref().filter(|w| now < w.since + KEY_WAITS_SECS).map_or((0, now), |w| (w.offered, w.since));
        if offered >= MAX_OFFERED {
            return false;
        }
        p.waiting_key = Some(WaitingKey { key: ApproveKey { public, added: now }, digits, tries: 0, salt, offered: offered + 1, since });
        true
    })
}

/// The owner typed what their phone shows. The right numbers turn the key on, in place of an older one.
pub fn type_digits(store: &Store, id: &str, digits: &str, now: i64) -> Result<Typed> {
    change_one(store, id, |p| {
        let Some(mut waiting) = p.waiting_key.take().filter(|w| now < w.key.added + KEY_WAITS_SECS) else { return Typed::Nothing };
        if same(&waiting.digits, digits) {
            p.approve_key = Some(waiting.key);
            return Typed::Right;
        }
        waiting.tries += 1;
        let left = MAX_TYPED.saturating_sub(waiting.tries);
        if left > 0 {
            p.waiting_key = Some(waiting);
        }
        Typed::Wrong(left)
    })
}

/// The phone can sign no yes any more, until a key is set up again.
pub fn stop_approving(store: &Store, id: &str) -> Result<()> {
    change_one(store, id, |p| (p.approve_key, p.waiting_key) = (None, None))
}

/// Save how to notify a phone, or that it takes no notifications.
pub fn set_push(store: &Store, id: &str, push: Option<PushTo>) -> Result<()> {
    change_one(store, id, |p| p.push = push)
}

/// The relay says this address is no longer good. One the phone gave since then stays.
pub fn forget_push(store: &Store, id: &str, address: &str) -> Result<()> {
    change(store, |phones| {
        for p in phones.iter_mut().filter(|p| p.id == id && p.push.as_ref().is_some_and(|to| to.address == address)) {
            p.push = None;
        }
        Ok(())
    })
}

/// Note that a phone was here just now.
pub fn seen(store: &Store, phone: &Phone) {
    let now = crate::util::now_ts();
    if now - phone.last_seen < SEEN_EVERY_SECS {
        return;
    }
    let noted = change(store, |phones| {
        if let Some(p) = phones.iter_mut().find(|p| p.id == phone.id) {
            p.last_seen = now;
        }
        Ok(())
    });
    if let Err(e) = noted {
        eprintln!("heron: could not note when a phone was last here: {e:#}");
    }
}

/// The port phones know, kept so they find Heron again after a restart.
pub fn port(store: &Store) -> Option<u16> {
    store.kv_get(PORT).and_then(|p| p.parse().ok())
}

pub fn set_port(store: &Store, port: u16) -> Result<()> {
    store.kv_set(PORT, &port.to_string())
}

/// The one pairing code that is waiting to be scanned. Saved, so `heron phone pair` can make one for
/// a Heron that runs as a service; only its SHA-256 is.
#[derive(Serialize, Deserialize)]
struct Code {
    hash: String,
    until: i64,
    tries: u8,
}

fn read_code(saved: Option<&str>) -> Option<Code> {
    serde_json::from_str(saved?).ok()
}

/// A new code. It replaces the one before it.
pub fn start_code(store: &Store, now: i64) -> Result<(String, i64)> {
    let code = crate::server::new_token();
    let until = now + CODE_SECS;
    store.kv_set(CODE, &serde_json::to_string(&Code { hash: hash(&code), until, tries: 0 })?)?;
    Ok((code, until))
}

pub fn stop_code(store: &Store) -> Result<()> {
    store.kv_set(CODE, "")
}

/// What the waiting code is called at the relay, in place of a phone's id.
pub fn code_id(store: &Store, now: i64) -> Option<String> {
    read_code(store.kv_get(CODE).as_deref()).filter(|c| now < c.until).map(|c| format!("code:{}", c.hash))
}

/// The relay for phones away from home: the owner's, or Heron's own. Tests reach none by themselves.
pub fn relay(cfg: &crate::config::ServerConfig) -> Option<&str> {
    cfg.phone_relay.as_deref().or((!crate::test_isolation::isolation_enabled()).then_some(crate::phone_relay::OWN))
}

/// This computer's room at the relay, or None when no relay is set. The secret that opens the room is
/// made on first use. It lets its holder answer for this computer at the relay and no further: a phone
/// still accepts only this computer's certificate.
pub fn room(store: &Store, relay: Option<&str>) -> Result<Option<crate::phone_relay::Room>> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    let Some(relay) = relay.map(str::trim).filter(|r| !r.is_empty()) else { return Ok(None) };
    let saved = match store.kv_read(ROOM)? {
        Some(saved) => saved,
        // Whoever comes second takes what the first one made.
        None => {
            let mut made = [0u8; 32];
            aes_gcm::aead::rand_core::RngCore::fill_bytes(&mut aes_gcm::aead::OsRng, &mut made);
            store.kv_update(ROOM, |old| old.unwrap_or_else(|| STANDARD.encode(made)))?
        }
    };
    let secret = STANDARD.decode(saved)?.try_into().map_err(|_| anyhow::anyhow!("this computer's key for the relay is damaged"))?;
    crate::phone_relay::Room::new(relay, secret).map(Some)
}

pub fn code_waits(store: &Store, now: i64) -> bool {
    read_code(store.kv_get(CODE).as_deref()).is_some_and(|c| now < c.until)
}

/// Whether `given` is the waiting code. A right code is used up, and so is one guessed at too often.
pub fn take_code(store: &Store, given: &str, now: i64) -> Result<bool> {
    let mut right = false;
    store.kv_update(CODE, |saved| {
        let Some(mut code) = read_code(saved.as_deref()).filter(|c| now < c.until) else { return String::new() };
        right = same(&code.hash, &hash(given));
        code.tries += 1;
        if right || code.tries >= MAX_TRIES {
            return String::new();
        }
        serde_json::to_string(&code).unwrap_or_default()
    })?;
    Ok(right)
}

/// Where a phone may find this computer: its name on the local network, then its addresses. A
/// Tailscale address is among them when Tailscale runs, which is how the phone gets here from away.
/// `outside` is the name the owner gave a computer that is reached over the internet (`phone_host`).
pub fn hosts(outside: Option<&str>) -> Vec<String> {
    let mut hosts: Vec<String> = outside.map(str::to_string).into_iter().chain(local_name()).collect();
    for ip in addresses() {
        if usable(ip) && !hosts.contains(&ip.to_string()) {
            hosts.push(ip.to_string());
        }
    }
    hosts
}

/// Not this computer's own address, and not one a network card gives itself when it has no network.
fn usable(ip: std::net::Ipv4Addr) -> bool {
    !ip.is_loopback() && !ip.is_link_local() && !ip.is_unspecified()
}

/// This computer's name for people.
pub fn computer_name() -> String {
    host_name().map(|n| n.trim_end_matches(".local").to_string()).filter(|n| !n.is_empty()).unwrap_or_else(|| "My computer".into())
}

/// `<name>.local`, which phones on the same network can look up. None when the name is something else.
fn local_name() -> Option<String> {
    let name = host_name()?;
    let first = name.strip_suffix(".local").unwrap_or(&name);
    (!first.is_empty() && first.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')).then(|| format!("{first}.local"))
}

#[cfg(unix)]
fn host_name() -> Option<String> {
    let mut buf = [0u8; 256];
    // SAFETY: the buffer and its length belong together; one byte is kept so it always ends in 0.
    let ok = unsafe { libc::gethostname(buf.as_mut_ptr().cast(), buf.len() - 1) } == 0;
    let end = buf.iter().position(|b| *b == 0)?;
    ok.then(|| String::from_utf8_lossy(&buf[..end]).into_owned()).filter(|n| !n.is_empty())
}

#[cfg(not(unix))]
fn host_name() -> Option<String> {
    std::env::var("COMPUTERNAME").ok().filter(|n| !n.is_empty())
}

#[cfg(unix)]
fn addresses() -> Vec<std::net::Ipv4Addr> {
    let mut found = vec![];
    let mut first: *mut libc::ifaddrs = std::ptr::null_mut();
    // SAFETY: getifaddrs fills `first` with a list that stays valid until freeifaddrs, and each
    // address is read as IPv4 only when its family says it is.
    unsafe {
        if libc::getifaddrs(&mut first) != 0 {
            return found;
        }
        let mut next = first;
        while let Some(entry) = next.as_ref() {
            if entry.ifa_flags & libc::IFF_UP as libc::c_uint != 0 {
                if let Some(address) = entry.ifa_addr.as_ref().filter(|a| i32::from(a.sa_family) == libc::AF_INET) {
                    let v4 = std::ptr::read_unaligned(std::ptr::from_ref(address).cast::<libc::sockaddr_in>());
                    found.push(std::net::Ipv4Addr::from(u32::from_be(v4.sin_addr.s_addr)));
                }
            }
            next = entry.ifa_next;
        }
        libc::freeifaddrs(first);
    }
    found
}

/// The address this computer would reach the internet from. Nothing is sent to find out.
#[cfg(not(unix))]
fn addresses() -> Vec<std::net::Ipv4Addr> {
    let found = std::net::UdpSocket::bind("0.0.0.0:0").and_then(|s| {
        s.connect("192.0.2.1:9")?;
        s.local_addr()
    });
    match found.map(|a| a.ip()) {
        Ok(std::net::IpAddr::V4(ip)) => vec![ip],
        _ => vec![],
    }
}

/// What the Mac's code says: where to find Heron, the certificate to accept, the one-time code, and the
/// way in through the relay when there is one.
pub fn link(hosts: &[String], port: u16, fingerprint: &str, code: &str, room: Option<&crate::phone_relay::Room>) -> String {
    let mut query = url::form_urlencoded::Serializer::new(String::new());
    query.append_pair("v", "1");
    for host in hosts {
        query.append_pair("h", host);
    }
    query.append_pair("p", &port.to_string()).append_pair("f", &fingerprint.replace(':', "")).append_pair("c", code);
    if let Some((room, host)) = room.and_then(|r| Some((r, r.plain_host()?))) {
        query.append_pair("r", host).append_pair("m", &room.name()).append_pair("j", &room.key(&format!("code:{}", hash(code))));
    }
    format!("heron://pair?{}", query.finish())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_new_key_counts_only_after_its_numbers_and_leaves_the_old_one_until_then() {
        let store = Store::in_memory().unwrap();
        let (phone, _) = add(&store, "a").unwrap();
        let now = 1_000;
        let state = |at| list(&store).unwrap()[0].approving(at);
        let key = |at| list(&store).unwrap()[0].signing_key(at).map(String::from);
        assert_eq!((state(now), type_digits(&store, &phone.id, "", now).unwrap()), (Approving::Off, Typed::Nothing));
        assert!(wait_for_digits(&store, &phone.id, "one".into(), "000123".into(), "salt".into(), now).unwrap());
        assert_eq!((state(now), key(now)), (Approving::Waiting, None));
        assert_eq!(type_digits(&store, &phone.id, "123", now).unwrap(), Typed::Wrong(2));
        assert_eq!(type_digits(&store, &phone.id, "000123", now).unwrap(), Typed::Right);
        assert_eq!((state(now), key(now).as_deref()), (Approving::On, Some("one")));

        // Three wrong tries throw the new key away, and so do five minutes.
        assert!(wait_for_digits(&store, &phone.id, "two".into(), "555555".into(), "salt".into(), now).unwrap());
        assert_eq!((state(now), key(now)), (Approving::Waiting, None));
        assert_eq!([(); 3].map(|_| type_digits(&store, &phone.id, "000000", now).unwrap()), [Typed::Wrong(2), Typed::Wrong(1), Typed::Wrong(0)]);
        assert_eq!(type_digits(&store, &phone.id, "555555", now).unwrap(), Typed::Nothing);
        assert_eq!(key(now).as_deref(), Some("one"));
        assert!(wait_for_digits(&store, &phone.id, "two".into(), "555555".into(), "salt".into(), now).unwrap());
        assert_eq!(state(now + KEY_WAITS_SECS), Approving::On);
        assert_eq!(type_digits(&store, &phone.id, "555555", now + KEY_WAITS_SECS).unwrap(), Typed::Nothing);

        // Only so many keys in a row. The last one taken still waits then.
        let later = now + KEY_WAITS_SECS;
        let offer = |digits: &str, at| wait_for_digits(&store, &phone.id, "three".into(), digits.into(), digits.into(), at).unwrap();
        assert_eq!([1, 2, 3, 4, 5, 6].map(|n| offer(&n.to_string(), later)), [true, true, true, true, true, false]);
        assert_eq!(list(&store).unwrap()[0].salt(later), Some("5"));
        assert_eq!(list(&store).unwrap()[0].key_now(later), Some("three"));
        assert_eq!(list(&store).unwrap()[0].key_now(later + KEY_WAITS_SECS), Some("one"), "the old one is on again");
        assert!(offer("7", later + KEY_WAITS_SECS));
        assert_eq!(list(&store).unwrap()[0].salt(later + 2 * KEY_WAITS_SECS), None);

        stop_approving(&store, &phone.id).unwrap();
        assert_eq!((state(now), key(now)), (Approving::Off, None));
        assert!(stop_approving(&store, "nobody").is_err());
    }

    #[test]
    fn a_phone_is_known_by_its_key_until_it_is_removed() {
        let store = Store::in_memory().unwrap();
        let (one, key_one) = add(&store, "  inan's\niPhone ").unwrap();
        let (two, key_two) = add(&store, "").unwrap();
        assert_eq!((one.name.as_str(), two.name.as_str()), ("inan'siPhone", "iPhone"));
        assert_eq!(by_key(&store, &key_one).unwrap().id, one.id);
        assert!(by_key(&store, "").is_none() && by_key(&store, &one.key_hash).is_none(), "the saved hash is not a key");
        assert!(!store.kv_get(KEY).unwrap().contains(&key_one), "the key itself is never saved");
        assert!(remove(&store, &one.id).unwrap());
        assert!(!remove(&store, &one.id).unwrap());
        assert!(by_key(&store, &key_one).is_none());
        assert_eq!(by_key(&store, &key_two).unwrap().id, two.id);
    }

    #[test]
    fn a_list_that_cannot_be_read_lets_nobody_in_and_is_not_overwritten() {
        let store = Store::in_memory().unwrap();
        let (_, key) = add(&store, "a").unwrap();
        store.kv_set(KEY, "damaged").unwrap();
        assert!(by_key(&store, &key).is_none());
        assert!(add(&store, "b").is_err() && remove(&store, "x").is_err());
        assert_eq!(store.kv_get(KEY).as_deref(), Some("damaged"));
    }

    #[test]
    fn there_is_a_limit_to_how_many_phones() {
        let store = Store::in_memory().unwrap();
        for _ in 0..MAX_PHONES {
            add(&store, "p").unwrap();
        }
        assert!(add(&store, "one more").is_err());
        assert_eq!(list(&store).unwrap().len(), MAX_PHONES);
    }

    #[test]
    fn a_code_works_once_for_five_minutes_and_not_after_five_guesses() {
        let store = Store::in_memory().unwrap();
        let start = |now| start_code(&store, now).unwrap();
        let take = |code: &str, now| take_code(&store, code, now).unwrap();
        assert!(!take("", 0), "nothing is waiting");
        let (code, until) = start(100);
        assert_eq!(until, 100 + CODE_SECS);
        assert!(!take("wrong", 101));
        assert!(!store.kv_get(CODE).unwrap().contains(&code), "the code itself is never saved");
        assert!(take(&code, 102));
        assert!(!take(&code, 103), "used up");

        let (late, until) = start(100);
        assert!(code_waits(&store, until - 1) && !code_waits(&store, until));
        assert!(!take(&late, until));

        let (guessed, _) = start(100);
        for _ in 0..MAX_TRIES {
            assert!(!take("wrong", 101));
        }
        assert!(!take(&guessed, 101), "too many guesses end the code");

        let (old, _) = start(100);
        let (new, _) = start(100);
        assert!(!take(&old, 101) && take(&new, 101), "a new code replaces the old one");
    }

    #[test]
    fn the_link_carries_every_address_and_no_colons() {
        let link = link(&["mac.local".into(), "100.64.0.7".into()], 7879, "AB:CD", "secret", None);
        assert_eq!(link, "heron://pair?v=1&h=mac.local&h=100.64.0.7&p=7879&f=ABCD&c=secret");
    }

    #[test]
    fn the_link_opens_the_relay_for_the_waiting_code_only() {
        let store = Store::in_memory().unwrap();
        assert!(room(&store, None).unwrap().is_none() && room(&store, Some(" ")).unwrap().is_none());
        assert!(room(&store, Some("http://relay.example")).is_err(), "only HTTPS");
        let at = room(&store, Some("https://relay.example/")).unwrap().unwrap();
        assert_eq!((at.name(), at.url().as_str()), (room(&store, Some("https://relay.example")).unwrap().unwrap().name(), "https://relay.example"));
        let (code, until) = start_code(&store, 100).unwrap();
        let id = code_id(&store, 101).unwrap();
        assert!(link(&[], 1, "AB", &code, Some(&at)).ends_with(&format!("&r=relay.example&m={}&j={}", at.name(), at.key(&id))));
        assert_eq!(code_id(&store, until), None);
        let odd = room(&store, Some("https://relay.example:8443")).unwrap().unwrap();
        assert!(!link(&[], 1, "AB", &code, Some(&odd)).contains("&r="), "a code holds a host name only");
    }

    #[test]
    fn addresses_a_phone_cannot_use_are_left_out() {
        for (ip, want) in [("127.0.0.1", false), ("169.254.3.4", false), ("0.0.0.0", false), ("192.168.1.20", true), ("100.101.102.103", true)] {
            assert_eq!(usable(ip.parse().unwrap()), want, "{ip}");
        }
        assert_eq!(hosts(Some("heron.example.com")).first().map(String::as_str), Some("heron.example.com"));
        assert!(!hosts(None).iter().any(|h| h.starts_with("127.") || h.starts_with("169.254.")));
    }
}
