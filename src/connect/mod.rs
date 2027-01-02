//! Apps the owner connects on the Plugins page: Notion, Linear, GitHub and any other service that
//! speaks MCP over HTTPS.
//!
//! * Connecting is the owner's own act in the app: a sign-in in the browser, or a key they paste. The
//!   token is sealed in the operating system's vault and never reaches the model, a log or a file.
//! * Nothing is contacted at startup. An app is opened when an agent asks for it with
//!   `open_connector`, and only then do its tools and their descriptions, which are outside text, enter
//!   the conversation. A conversation that uses no app pays nothing for it, in tokens or in trust.
//! * Every call goes through the ordinary approval gate. The one switch is per app: its look-ups may
//!   run without asking (the owner's decision, 2026-12-22), offered only where a look-up stays in the owner's own
//!   account, and only for the tools in `lookups`, each checked by hand. It never applies in a
//!   conversation that came from outside the desk or that holds a credential, nor in a job or anything
//!   else that runs without the owner having just asked for it, nor to a call that names a web address
//!   the owner did not give.
//! * An app has the owner sign in at its own site. Before a sign-in anywhere else, the owner is told
//!   where it leads, and a sign-in at another listed service is refused.
//! * The tools an app offered when it was connected are pinned. If they change, every call needs a
//!   fresh approval and the switch stops working until the owner has looked at them.

pub mod catalog;
pub mod directory;
mod lookups;
#[cfg(test)]
pub(crate) mod mock;
pub(crate) mod site;
pub mod tool;

use crate::config::Config;
use crate::mcp::{AppRules, AppTools, HttpMcpClient, ToolNote};
use crate::tools::Tool;
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

const FILE: &str = "connections.json";
const FILE_BYTES: u64 = 24 * 1024 * 1024;
const VERSION: u32 = 1;
const MAX_APPS: usize = 64;
const SIGN_IN_TTL: Duration = Duration::from_secs(600);
const MAX_SIGN_INS: usize = 16;
/// Words the app's own addresses use (`server::apps_api`), so no app may have them as its id.
const RESERVED: &[&str] = &["connect", "directory", "sign-ins"];
/// How long one app may take to answer and list its tools.
const OPEN_LIMIT: Duration = Duration::from_secs(45);

/// One connected app, as `connections.json` keeps it. No secret is ever in here.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Connection {
    pub id: String,
    pub name: String,
    pub endpoint: String,
    /// A public OAuth client id the owner made in the service. Empty when HERON registers its own.
    pub client_id: String,
    pub enabled: bool,
    /// The owner's switch: look-ups run without asking.
    pub lookups: bool,
    /// The tools as the owner last reviewed them.
    pub tools: Vec<ToolNote>,
    pub pin: String,
    pub connected_at: i64,
}

impl Default for Connection {
    fn default() -> Self {
        Self { id: String::new(), name: String::new(), endpoint: String::new(), client_id: String::new(), enabled: true, lookups: false, tools: vec![], pin: String::new(), connected_at: 0 }
    }
}

impl Connection {
    /// The entry of the service this is: one HERON knows, at the address HERON knows.
    pub fn listed(&self) -> Option<&'static catalog::Entry> {
        catalog::find(&self.id).filter(|entry| entry.url == self.endpoint)
    }

    /// Whether the look-ups switch may be offered: a look-up there asks only the owner's own account,
    /// and HERON knows which tools those are.
    pub fn may_offer_lookups(&self) -> bool {
        self.listed().is_some_and(catalog::Entry::offers_lookups)
    }

    /// Whether a tool only looks things up, as far as the owner is told. For a listed service that is
    /// what was checked by hand; for any other, only the service's word, and it always asks.
    pub fn looks_only(&self, tool: &ToolNote) -> bool {
        tool.looks_only && (!self.may_offer_lookups() || lookups::of(&self.id).contains(&tool.name.as_str()))
    }

    /// Where the app is, as the owner is shown it.
    pub fn host(&self) -> String {
        url::Url::parse(&self.endpoint).map(|url| site::host(&url)).unwrap_or_default()
    }

    /// The name, with the address for a service HERON does not know: its name is only what someone
    /// called it.
    pub fn full_name(&self) -> String {
        if self.listed().is_some() { self.name.clone() } else { format!("{} ({})", self.name, self.host()) }
    }

    fn free(&self) -> HashSet<String> {
        if !(self.lookups && self.may_offer_lookups()) {
            return HashSet::new();
        }
        self.tools.iter().filter(|t| self.looks_only(t)).map(|t| t.name.clone()).collect()
    }
}

#[derive(Serialize, Deserialize)]
struct File {
    version: u32,
    apps: Vec<Connection>,
}

pub(crate) fn valid_id(id: &str) -> bool {
    (2..=24).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-') && !id.starts_with('-') && !id.ends_with('-')
}

/// An id made from the name the owner gave.
fn id_from_name(name: &str) -> String {
    let mut id = String::new();
    for c in name.chars().map(|c| c.to_ascii_lowercase()) {
        if c.is_ascii_alphanumeric() {
            id.push(c);
        } else if !id.ends_with('-') && !id.is_empty() {
            id.push('-');
        }
    }
    id.truncate(20);
    let id = id.trim_matches('-').to_string();
    if id.len() < 2 { "app".into() } else { id }
}

/// Check an address the owner typed or picked: HTTPS at a public name, or this computer.
pub(crate) fn check_endpoint(raw: &str) -> Result<url::Url> {
    let url = url::Url::parse(raw.trim()).map_err(|_| anyhow!("Use the app's full address, starting with https://."))?;
    if raw.len() > 2048 || !url.username().is_empty() || url.password().is_some() || url.fragment().is_some() {
        bail!("Use the app's plain address, without a name or password in it.");
    }
    if url.query().is_some() {
        bail!("Leave out the part of the address after the question mark. If it holds a key, paste the key in its own field, so it is kept in your keychain.");
    }
    if crate::mcp::is_loopback(&url) {
        let port = url.port_or_known_default().unwrap_or(0);
        if crate::server::bound_ports().contains(&port) {
            bail!("That is Heron's own address.");
        }
        return Ok(url);
    }
    if url.scheme() != "https" || crate::permissions::url_host_obviously_local(&url) || !matches!(url.host(), Some(url::Host::Domain(d)) if d.trim_end_matches('.').contains('.')) {
        bail!("Heron connects to apps over HTTPS at a public address, or to one running on this computer.");
    }
    Ok(url)
}

/// What the owner asked to connect.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Request {
    /// An app from the catalog, or one already connected, to sign in again.
    pub id: String,
    /// For an app that is not in the catalog.
    pub name: String,
    pub url: String,
    /// A key instead of a sign-in.
    pub key: String,
    pub client_id: String,
    /// The other site the owner has agreed to sign in at, after HERON named it.
    pub sign_in_at: String,
}

/// The sign-in leads to another site than the app's own, and the owner has not been told yet.
#[derive(Debug)]
struct OtherSite(String);

impl std::fmt::Display for OtherSite {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "the sign-in is at {}", self.0)
    }
}

impl std::error::Error for OtherSite {}

/// The sign-in worked, and then the app did not. The page in the browser says no more than that,
/// because the rest may be the service's own words.
#[derive(Debug)]
struct NotOpened { app: String, why: String }

impl std::fmt::Display for NotOpened {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} accepted the sign-in but could not be opened: {}", self.app, self.why)
    }
}

impl std::error::Error for NotOpened {}

pub enum Started {
    Connected(Box<Connection>),
    SignIn { url: String, attempt: String },
    /// Ask the owner first, in these words. `site` goes back in `Request::sign_in_at`.
    OtherSite { site: String, message: String },
}

struct Live {
    client: Arc<HttpMcpClient>,
    rules: Arc<AppRules>,
    tools: Vec<Arc<dyn Tool>>,
    notes: Vec<ToolNote>,
    fingerprint: String,
    review: String,
    account: u64,
}

impl Live {
    fn can_offer_tools(&self) -> bool {
        !self.rules.changed.load(Ordering::SeqCst) && !self.rules.signed_out.load(Ordering::SeqCst)
    }
}

enum Phase {
    Waiting(Box<(crate::mcp::SignIn, Arc<HttpMcpClient>, Connection)>),
    /// The code is being redeemed. A second callback finds nothing to use.
    Working,
    Done,
    Failed(String),
}

struct Attempt {
    app_id: String,
    started: Instant,
    state: String,
    phase: Phase,
}

/// The connected apps of one HERON. The tool registry asks it for an app's tools.
pub struct Hub {
    owner: std::sync::Weak<Self>,
    home: PathBuf,
    /// Names already used by servers in the settings file. Two apps never share a tool name.
    taken: Vec<String>,
    live: RwLock<BTreeMap<String, Live>>,
    /// Apps that need the owner to sign in again.
    signed_out: Mutex<HashSet<String>>,
    attempts: Mutex<HashMap<String, Attempt>>,
    /// Opening, connecting and disconnecting happen one at a time.
    change: tokio::sync::Mutex<()>,
}

/// Google's servers take no sign-in that Heron can make this way, so these two point to the one that works.
fn cannot_sign_in(app: &Connection) -> Option<String> {
    let google = app.listed().is_some_and(|entry| matches!(entry.id, "gmail" | "google-calendar"));
    google.then(|| format!("{} can't be connected here. Use Settings › Connections › Google instead.", app.name))
}

fn token_name(id: &str) -> String {
    format!("app_{id}")
}

impl Hub {
    pub fn new(cfg: &Config) -> Arc<Hub> {
        let taken = cfg.mcp.servers.keys().map(|name| crate::mcp::sanitize(name).to_ascii_lowercase()).collect();
        Arc::new_cyclic(|owner| Hub { owner: owner.clone(), home: cfg.home.clone(), taken, live: Default::default(), signed_out: Default::default(), attempts: Default::default(), change: Default::default() })
    }

    fn cfg(&self) -> Config {
        Config { home: self.home.clone(), ..Config::default() }
    }

    // ---- the saved list ----

    pub fn list(&self) -> Result<Vec<Connection>> {
        let Some(bytes) = crate::connectors::read_own_file(&self.home.join(FILE), FILE_BYTES)? else {
            return Ok(vec![]);
        };
        let file: File = serde_json::from_slice(&bytes).context("The list of connected apps is damaged, so Heron left it as it is.")?;
        if file.version != VERSION {
            bail!("The list of connected apps was written by a newer Heron.");
        }
        Ok(file.apps.into_iter().filter(|app| valid_id(&app.id) && check_endpoint(&app.endpoint).is_ok()).collect())
    }

    fn update<T>(&self, change: impl FnOnce(&mut Vec<Connection>) -> Result<T>) -> Result<T> {
        let _lock = crate::connectors::lock_registry(&self.cfg())?;
        let mut apps = self.list()?;
        let out = change(&mut apps)?;
        apps.sort_by_key(|a| a.name.to_lowercase());
        let text = serde_json::to_vec_pretty(&File { version: VERSION, apps })?;
        // A longer list could not be read back, and every app would be gone.
        if text.len() as u64 > FILE_BYTES {
            bail!("The list of connected apps is too large to save with this change, so Heron left it as it was. Remove an app you do not use, then try again.");
        }
        crate::connectors::write_own_file(&self.home.join(FILE), &text)?;
        Ok(out)
    }

    pub fn get(&self, id: &str) -> Result<Connection> {
        self.list()?.into_iter().find(|app| app.id == id).ok_or_else(|| anyhow!("That app is not connected."))
    }

    /// The apps an agent may open, by name. An unreadable list is no apps.
    pub fn ready(&self) -> Vec<Connection> {
        self.list().unwrap_or_default().into_iter().filter(|app| app.enabled && !self.is_signed_out(&app.id)).collect()
    }

    /// The connected app an agent means by `wanted`: its id, or its name in any case, with or without
    /// its address. An id is one app's alone, so it goes first.
    pub fn named(&self, wanted: &str) -> Option<Connection> {
        let wanted = wanted.trim();
        let mut apps = self.list().unwrap_or_default();
        let at = apps.iter().position(|app| app.id.eq_ignore_ascii_case(wanted)).or_else(|| apps.iter().position(|app| app.name.eq_ignore_ascii_case(wanted) || app.full_name().eq_ignore_ascii_case(wanted)))?;
        Some(apps.swap_remove(at))
    }

    // ---- tools, for the registry ----

    fn read_live(&self) -> std::sync::RwLockReadGuard<'_, BTreeMap<String, Live>> {
        self.live.read().unwrap_or_else(|e| e.into_inner())
    }

    pub fn tool(&self, full_name: &str) -> Option<Arc<dyn Tool>> {
        self.read_live().values().flat_map(|app| &app.tools).find(|t| t.name() == full_name).cloned()
    }

    pub fn tool_names(&self) -> Vec<String> {
        self.read_live().values().filter(|app| app.can_offer_tools()).flat_map(|app| &app.tools).map(|t| t.name().to_string()).collect()
    }

    /// An open app's tools, by the service's own names; all of them when `only` is empty.
    pub fn tools_of(&self, id: &str, only: &HashSet<String>) -> Vec<Arc<dyn Tool>> {
        let live = self.read_live();
        let Some(app) = live.get(id).filter(|app| app.can_offer_tools()) else { return vec![] };
        app.tools.iter().zip(&app.notes).filter(|(_, note)| only.is_empty() || only.contains(&note.name) || only.contains(&note.full_name)).map(|(tool, _)| tool.clone()).collect()
    }

    pub fn notes_of(&self, id: &str) -> Option<Vec<ToolNote>> {
        self.read_live().get(id).map(|app| app.notes.clone())
    }

    // ---- opening ----

    fn rules(&self, app: &Connection) -> Arc<AppRules> {
        let host = url::Url::parse(&app.endpoint).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
        Arc::new(AppRules { hub: self.owner.clone(), label: app.name.clone(), host, free: RwLock::new(app.free()), changed: AtomicBool::new(false), signed_out: AtomicBool::new(false) })
    }

    async fn fetch(&self, app: &Connection, client: Arc<HttpMcpClient>, initial: bool) -> Result<Live> {
        let rules = self.rules(app);
        let loaded = async {
            if initial {
                crate::mcp::open_app(client, &app.id, rules.clone()).await
            } else {
                crate::mcp::app_tools(client, &app.id, rules.clone()).await
            }
        };
        let AppTools { client, tools, notes, fingerprint } = tokio::time::timeout(OPEN_LIMIT, loaded).await
            .map_err(|_| anyhow!("{} took too long to answer.", app.name))??;
        // Whether a tool only looks things up is part of what the owner reviewed.
        let mut marks: Vec<(&str, bool)> = notes.iter().map(|n| (n.name.as_str(), n.looks_only)).collect();
        marks.sort_unstable();
        let fingerprint = crate::util::sha256_hex(format!("{fingerprint}\n{}", json!(marks)).as_bytes());
        let account = client.account_epoch();
        Ok(Live { client, rules, tools, notes, fingerprint, review: crate::server::new_token(), account })
    }

    pub(crate) async fn check_catalog(&self, id: &str, client: &Arc<HttpMcpClient>, force: bool) -> Result<()> {
        let app = self.get(id)?;
        let matches = |live: &Live| Arc::ptr_eq(client, &live.client)
            && !live.rules.signed_out.load(Ordering::SeqCst);
        if !app.enabled || !self.read_live().get(id).is_some_and(matches) {
            bail!("The app connection changed. Open the app again.");
        }
        if !force && client.catalog_fresh() {
            return Ok(());
        }
        let next = self.fetch(&app, client.clone(), false).await?;
        let mut open = self.live.write().unwrap_or_else(|e| e.into_inner());
        let current = open.get_mut(id).filter(|live| matches(live))
            .ok_or_else(|| anyhow!("The app connection changed. Open the app again."))?;
        if current.fingerprint != next.fingerprint {
            current.rules.changed.store(true, Ordering::SeqCst);
            next.rules.changed.store(next.fingerprint != app.pin, Ordering::SeqCst);
            *next.rules.free.write().unwrap_or_else(|e| e.into_inner()) = self.get(id)?.free();
            *current = next;
        } else if current.account != next.account {
            current.review = next.review;
            current.account = next.account;
        }
        Ok(())
    }

    /// Make an app's tools available, contacting it if this HERON has not done so yet.
    pub async fn open(&self, id: &str) -> Result<Connection> {
        let app = self.get(id)?;
        if !app.enabled {
            bail!("{} is switched off. The user can switch it on under Plugins.", app.name);
        }
        if self.is_open(id) {
            let client = self.client_of(id).ok_or_else(|| anyhow!("This app is no longer open."))?;
            let _catalog = client.catalog_lock.lock().await;
            self.check_catalog(id, &client, false).await
                .inspect_err(|err| self.note_auth_failure(id, &client, err))?;
            return self.get(id);
        }
        let _one = self.change.lock().await;
        // It may have been opened, or disconnected, while this waited.
        let app = self.get(id)?;
        if self.is_open(id) {
            return Ok(app);
        }
        if self.lacks_sign_in(&app)? {
            self.note_signed_out(id);
            if let Some(why) = cannot_sign_in(&app) {
                bail!("{why}");
            }
            bail!("{} needs the user to sign in again, under Plugins.", app.name);
        }
        let client = crate::mcp::app_client(&token_name(id), &app.endpoint, &app.client_id, &self.home)?;
        match self.fetch(&app, client, true).await {
            Ok(live) => {
                let app = self.admit(id, live)?;
                if !app.enabled {
                    bail!("{} is switched off. The user can switch it on under Plugins.", app.name);
                }
                Ok(app)
            }
            Err(err) if crate::mcp::needs_sign_in(&err) => {
                self.note_signed_out(id);
                bail!("{} needs the user to sign in again, under Plugins.", app.name)
            }
            Err(err) => Err(err),
        }
    }

    /// Take in an app that answered, under the owner's choices as they are saved now: they may have
    /// changed while the app was being contacted. The list is read while no one else can see or change
    /// the open apps, and every choice is saved before it is applied to them, so none is missed.
    fn admit(&self, id: &str, live: Live) -> Result<Connection> {
        let mut open = self.live.write().unwrap_or_else(|e| e.into_inner());
        let app = self.get(id)?;
        live.rules.changed.store(live.fingerprint != app.pin, Ordering::SeqCst);
        *live.rules.free.write().unwrap_or_else(|e| e.into_inner()) = app.free();
        self.signed_out.lock().unwrap_or_else(|e| e.into_inner()).remove(id);
        let old = if app.enabled { open.insert(id.to_string(), live) } else { open.remove(id) };
        if let Some(old) = old {
            old.client.close();
        }
        Ok(app)
    }

    /// Take an open app's tools away. A call that still waits for an approval is refused.
    fn drop_live(&self, id: &str) -> Option<Live> {
        let live = self.live.write().unwrap_or_else(|e| e.into_inner()).remove(id)?;
        live.client.close();
        Some(live)
    }

    /// The connection an open app uses now.
    fn client_of(&self, id: &str) -> Option<Arc<HttpMcpClient>> {
        self.read_live().get(id).map(|live| live.client.clone())
    }

    fn note_auth_failure(&self, id: &str, client: &Arc<HttpMcpClient>, err: &anyhow::Error) {
        if !crate::mcp::needs_sign_in(err) {
            return;
        }
        if let Some(live) = self.read_live().get(id).filter(|live| Arc::ptr_eq(&live.client, client)) {
            live.rules.signed_out.store(true, Ordering::SeqCst);
        }
    }

    /// Open the apps that own the tools `wanted` picks. For a call that was approved, or written into
    /// an automation, before HERON was restarted.
    pub(crate) fn operations(&self, id: &str) -> Vec<Value> {
        self.client_of(id).map(|client| client.operation_views()).unwrap_or_default()
    }

    pub(crate) async fn advance(&self, id: &str, request: crate::mcp::OperationRequest) -> Result<()> {
        let client = self.client_of(id).ok_or_else(|| anyhow!("The original connection is no longer available."))?;
        let _catalog = if request.supplies_input() { None } else { Some(client.catalog_lock.lock().await) };
        client.advance(self, id, request).await
            .inspect_err(|err| self.note_auth_failure(id, &client, err))
    }

    #[cfg(test)]
    pub(crate) fn expire_month_for_test(&self, id: &str) {
        self.client_of(id).unwrap().expire_month_for_test();
    }

    #[cfg(test)]
    pub(crate) fn allow_next_poll_for_test(&self, id: &str) {
        self.client_of(id).unwrap().allow_next_poll_for_test();
    }

    pub async fn open_for(&self, wanted: impl Fn(&str) -> bool) {
        for app in self.ready() {
            if !self.is_open(&app.id) && app.tools.iter().any(|t| wanted(&t.full_name)) {
                let _ = self.open(&app.id).await;
            }
        }
    }

    fn is_open(&self, id: &str) -> bool {
        self.read_live().get(id).is_some_and(|app| !app.rules.signed_out.load(Ordering::SeqCst))
    }

    /// The service refused the saved sign-in. Its tools go away until the owner signs in again.
    fn note_signed_out(&self, id: &str) {
        self.signed_out.lock().unwrap_or_else(|e| e.into_inner()).insert(id.to_string());
        self.drop_live(id);
    }

    // ---- connecting ----

    /// A listed app that signs in through the browser, with no sign-in or key saved for it. Some
    /// services list their tools to anyone, so such a list does not mean the account is connected.
    fn lacks_sign_in(&self, app: &Connection) -> Result<bool> {
        if !app.listed().is_some_and(|entry| entry.sign_in == catalog::SignIn::Browser) {
            return Ok(false);
        }
        Ok(crate::mcp::saved_app(&self.cfg(), &token_name(&app.id), &app.endpoint)?.is_empty())
    }

    /// The record a request describes, before anything is contacted.
    fn plan(&self, request: &Request) -> Result<Connection> {
        let apps = self.list()?;
        let client_id = request.client_id.trim().to_string();
        if let Some(known) = apps.iter().find(|app| app.id == request.id) {
            if catalog::find(&known.id).is_some() && known.listed().is_none() {
                bail!("An older connection uses this name at {}. Disconnect it before connecting the listed app.", known.host());
            }
            let mut app = known.clone();
            if !client_id.is_empty() {
                app.client_id = client_id;
            }
            return Ok(app);
        }
        if apps.len() >= MAX_APPS {
            bail!("Disconnect an app first. Heron keeps up to {MAX_APPS}.");
        }
        let mut app = Connection { client_id, connected_at: crate::util::now_ts(), ..Default::default() };
        if let Some(entry) = catalog::find(&request.id) {
            (app.id, app.name, app.endpoint) = (entry.id.into(), entry.name.into(), entry.url.into());
        } else {
            if !request.id.is_empty() {
                bail!("Heron does not know that app. Add it by its address.");
            }
            let endpoint = check_endpoint(&request.url)?;
            let name: String = crate::mcp::plain_line(&request.name).chars().filter(|c| c.is_alphanumeric() || " .-_&'+()".contains(*c)).take(40).collect();
            app.name = name.trim().to_string();
            if app.name.chars().count() < 2 {
                bail!("Give the app a name.");
            }
            app.endpoint = endpoint.to_string();
            if let Some(entry) = catalog::CATALOG.iter().find(|entry| check_endpoint(entry.url).is_ok_and(|url| url == endpoint)) {
                bail!("{} is already in the list. Connect it there.", entry.name);
            }
            if let Some(entry) = catalog::named_like(&app.name) {
                bail!("{} is the name of an app in Heron's list, which is at another address. If this is a different app, give it a name of its own.", entry.name);
            }
            if site::mixes_look_alikes(&app.name) {
                bail!("That name mixes letters of different alphabets that look the same. Type it again.");
            }
            if apps.iter().any(|a| a.endpoint == app.endpoint || a.name.eq_ignore_ascii_case(&app.name)) {
                bail!("An app with that name or address is already connected.");
            }
            let base = id_from_name(&app.name);
            let used = |id: &str| apps.iter().any(|a| a.id == id) || catalog::find(id).is_some() || self.taken.iter().any(|t| t == id) || RESERVED.contains(&id);
            app.id = (1..100).map(|n| if n == 1 { base.clone() } else { format!("{base}-{n}") }).find(|id| valid_id(id) && !used(id)).ok_or_else(|| anyhow!("Give the app another name."))?;
        }
        if self.taken.contains(&app.id) {
            bail!("Your settings file already connects a server called {}. Remove it there first.", app.id);
        }
        Ok(app)
    }

    /// Whether the owner may be sent to `page` to sign in to `app`. A service could otherwise have them
    /// sign in to someone else's, and use what that returns.
    fn check_sign_in(app: &Connection, page: &url::Url, agreed: &str) -> Result<()> {
        let (own, there) = (site::of_url(&app.endpoint), site::of_url(page.as_str()));
        let host = site::host(page);
        let expected = match app.listed() {
            Some(entry) => own == there || (!entry.sign_in_site.is_empty() && there.as_deref() == Some(entry.sign_in_site)),
            None => host == app.host(),
        };
        if expected {
            return Ok(());
        }
        if let Some(other) = page.host_str().and_then(catalog::at_site).filter(|other| own != there && other.id != app.id) {
            bail!("{} asked you to sign in to {} instead of its own account, so Heron stopped.", app.name, other.name);
        }
        if host == agreed {
            return Ok(());
        }
        Err(anyhow::Error::new(OtherSite(host)))
    }

    /// Connect an app, or begin the sign-in it asks for. `redirect` is this server's callback address.
    pub async fn connect(&self, request: &Request, redirect: &str) -> Result<Started> {
        let _one = self.change.lock().await;
        let app = self.plan(request)?;
        let key = request.key.trim();
        let sign_in = app.listed().map(|e| e.sign_in);
        if let Some(why) = cannot_sign_in(&app).filter(|_| key.is_empty()) {
            bail!("{why}");
        }
        if sign_in == Some(catalog::SignIn::Open) && (!key.is_empty() || !app.client_id.is_empty()) {
            bail!("{} is public. Leave credentials out.", app.name);
        }
        if app.id == "helpscout" && (!key.is_empty() || !app.client_id.is_empty()) {
            bail!("Help Scout uses browser sign-in. Leave the app ID and key out.");
        }
        let wants_secret = !key.is_empty() || sign_in.is_some_and(|kind| kind != catalog::SignIn::Open);
        if wants_secret && !self.cfg().vault_available() {
            bail!("Heron keeps sign-ins in the Mac's keychain, and this computer has no such place, so it cannot connect {} here.", app.name);
        }
        self.forget_attempts(&app.id);
        let known = self.get(&app.id).is_ok();
        let client = crate::mcp::app_client(&token_name(&app.id), &app.endpoint, &app.client_id, &self.home)?;
        // The open connection must not save a renewed sign-in over a new one.
        let old = self.client_of(&app.id);
        let _held = match &old {
            Some(old) => Some(old.hold_refresh().await),
            None => None,
        };
        let mut before = None;
        if !key.is_empty() {
            if known {
                before = Some(crate::mcp::saved_app(&self.cfg(), &token_name(&app.id), &app.endpoint)?);
            }
            crate::mcp::store_app_key(&client, key)?;
        } else if !known {
            // Nothing left over from an earlier connection may sign this one in.
            crate::mcp::forget_app(&self.cfg(), &token_name(&app.id))?;
        }
        let answer = match self.fetch(&app, client.clone(), true).await {
            // Tools listed to someone who has not signed in: go on to the sign-in.
            Ok(_) if key.is_empty() && self.lacks_sign_in(&app)? => None,
            Ok(live) => return Ok(Started::Connected(Box::new(self.keep(app, live)?))),
            Err(err) => Some(err),
        };
        // A key that did not work does not cost the owner the sign-in that did.
        if let Some(before) = before {
            crate::mcp::put_back(&self.cfg(), &token_name(&app.id), &app.endpoint, before)?;
        }
        match answer {
            Some(err) if !crate::mcp::needs_sign_in(&err) => {
                if !known && !key.is_empty() {
                    let _ = crate::mcp::forget_app(&self.cfg(), &token_name(&app.id));
                }
                Err(err)
            }
            _ => {
                if sign_in == Some(catalog::SignIn::Open) {
                    bail!("{} asked for sign-in unexpectedly. No account was connected.", app.name);
                }
                if !key.is_empty() {
                    if !known {
                        let _ = crate::mcp::forget_app(&self.cfg(), &token_name(&app.id));
                    }
                    bail!("{} did not accept that key.", app.name);
                }
                if !self.cfg().vault_available() {
                    bail!("Heron keeps sign-ins in the Mac's keychain, and this computer has no such place, so it cannot connect {} here.", app.name);
                }
                let pending = match client.begin_oauth(redirect, |page| Self::check_sign_in(&app, page, request.sign_in_at.trim())).await {
                    Ok(pending) => pending,
                    Err(err) if app.id == "helpscout" && crate::mcp::needs_client_id(&err) => {
                        bail!("Help Scout could not register this connection. Check API access with your administrator, then retry browser sign-in.");
                    }
                    Err(err) => match err.downcast_ref::<OtherSite>() {
                        Some(OtherSite(site)) => {
                            let message = format!("{} ({}) wants you to sign in at {site}. It will then be able to use your {site} account.", app.name, app.host());
                            return Ok(Started::OtherSite { site: site.clone(), message });
                        }
                        None => return Err(err),
                    },
                };
                let url = pending.authorize_url().to_string();
                let attempt = crate::server::new_token();
                let mut attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
                attempts.retain(|_, a| a.started.elapsed() < SIGN_IN_TTL);
                if attempts.len() >= MAX_SIGN_INS {
                    bail!("Too many unfinished sign-ins. Try again in a few minutes.");
                }
                attempts.insert(attempt.clone(), Attempt {
                    app_id: app.id.clone(), started: Instant::now(), state: pending.state().to_string(),
                    phase: Phase::Waiting(Box::new((pending, client, app))),
                });
                Ok(Started::SignIn { url, attempt })
            }
        }
    }

    /// Save an app that answered, with the tools it offered as the ones the owner is shown.
    fn keep(&self, mut app: Connection, live: Live) -> Result<Connection> {
        let id = app.id.clone();
        (app.tools, app.pin) = (live.notes.clone(), live.fingerprint.clone());
        self.update(|apps| {
            if let Some(known) = apps.iter().find(|a| a.id == app.id) {
                // The owner's choices as they are now, not as they were when the sign-in began.
                (app.enabled, app.lookups, app.connected_at) = (known.enabled, known.lookups, known.connected_at);
                // Signing in again is not a review: tools that changed meanwhile still wait for one.
                if !known.pin.is_empty() && known.pin != app.pin {
                    (app.tools, app.pin) = (known.tools.clone(), known.pin.clone());
                }
            }
            apps.retain(|a| a.id != app.id);
            apps.push(app);
            Ok(())
        })?;
        self.admit(&id, live)
    }

    /// The browser came back from the service. Returns the app's name, or a sentence for the owner.
    /// Nothing the service wrote is in either.
    pub async fn callback(&self, query: &HashMap<String, String>) -> std::result::Result<String, String> {
        const OVER: &str = "This sign-in has expired or was already used. Start again in Heron.";
        let state = query.get("state").cloned().unwrap_or_default();
        let _one = self.change.lock().await;
        let found = {
            let mut attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
            attempts.iter_mut().find(|(_, a)| a.state == state && a.started.elapsed() < SIGN_IN_TTL && matches!(a.phase, Phase::Waiting(_))).map(|(id, a)| (id.clone(), std::mem::replace(&mut a.phase, Phase::Working)))
        };
        let Some((attempt, Phase::Waiting(waiting))) = found else { return Err(OVER.into()) };
        let (pending, client, app) = *waiting;
        let name = app.name.clone();
        let outcome = match (query.get("error"), query.get("code")) {
            (None, Some(code)) => self.redeem(app, client, &pending, code, &state, query.get("iss").map(String::as_str)).await,
            (Some(error), _) if error == "access_denied" => Err(anyhow!("You did not allow the connection, so nothing was connected.")),
            _ => Err(anyhow!("{name} did not finish the sign-in. Try again.")),
        };
        let mut attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
        let (phase, result) = match outcome {
            Ok(_) => (Phase::Done, Ok(name)),
            Err(err) => {
                let page = match err.downcast_ref::<NotOpened>() {
                    Some(_) => format!("{name} accepted the sign-in, but Heron could not open it. Heron's window says why."),
                    None => format!("{err:#}"),
                };
                (Phase::Failed(format!("{err:#}")), Err(page))
            }
        };
        if let Some(a) = attempts.get_mut(&attempt) {
            a.phase = phase;
        }
        result
    }

    async fn redeem(&self, app: Connection, client: Arc<HttpMcpClient>, pending: &crate::mcp::SignIn, code: &str, state: &str, iss: Option<&str>) -> Result<Connection> {
        let known = self.get(&app.id).is_ok();
        {
            // The connection this sign-in replaces may not save its own over it.
            let old = self.client_of(&app.id);
            let _held = match &old {
                Some(old) => Some(old.hold_refresh().await),
                None => None,
            };
            client.finish_oauth(&self.cfg(), pending, code, state, iss).await?;
            self.drop_live(&app.id);
        }
        let kept = match self.fetch(&app, client, true).await {
            Ok(live) => self.keep(app.clone(), live),
            Err(err) => Err(anyhow::Error::new(NotOpened { app: app.name.clone(), why: format!("{err:#}") })),
        };
        if kept.is_err() && !known {
            let _ = crate::mcp::forget_app(&self.cfg(), &token_name(&app.id));
        }
        kept
    }

    /// How a sign-in is going, for the window that waits for it.
    pub fn attempt(&self, attempt: &str) -> Value {
        let attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
        let Some(current) = attempts.get(attempt).filter(|a| a.started.elapsed() < SIGN_IN_TTL) else {
            return json!({"status": "expired", "id": "", "message": "This sign-in has ended. Start again if needed."});
        };
        match &current.phase {
            Phase::Waiting(_) | Phase::Working => json!({"status": "waiting", "id": "", "message": ""}),
            Phase::Done => json!({"status": "connected", "id": current.app_id, "message": ""}),
            Phase::Failed(message) => json!({"status": "failed", "id": "", "message": message}),
        }
    }

    fn forget_attempts(&self, id: &str) {
        self.attempts.lock().unwrap_or_else(|e| e.into_inner()).retain(|_, attempt| attempt.app_id != id);
    }

    // ---- the owner's choices ----

    pub fn set_enabled(&self, id: &str, on: bool) -> Result<Connection> {
        let app = self.edit(id, |app| {
            app.enabled = on;
            Ok(())
        })?;
        if !on {
            self.drop_live(id);
        }
        Ok(app)
    }

    pub fn set_lookups(&self, id: &str, on: bool) -> Result<Connection> {
        let app = self.edit(id, |app| {
            if on && !app.may_offer_lookups() {
                bail!("Heron does not know which tools of {} only look things up in your own account, so it asks each time.", app.name);
            }
            app.lookups = on;
            Ok(())
        })?;
        // Read again while no one else can: of two changes at once, the one saved last counts.
        let open = self.live.write().unwrap_or_else(|e| e.into_inner());
        if let Some(live) = open.get(id) {
            *live.rules.free.write().unwrap_or_else(|e| e.into_inner()) = self.get(id).map(|app| app.free()).unwrap_or_default();
            if !on {
                live.client.clear_operations();
            }
        }
        Ok(app)
    }

    fn edit(&self, id: &str, change: impl FnOnce(&mut Connection) -> Result<()>) -> Result<Connection> {
        self.update(|apps| {
            let app = apps.iter_mut().find(|a| a.id == id).ok_or_else(|| anyhow!("That app is not connected."))?;
            change(app)?;
            Ok(app.clone())
        })
    }

    /// The owner looked at the tools an app offers now and accepts them. `pin` names what was shown,
    /// so tools that change again in between are not accepted unseen.
    pub async fn accept(&self, id: &str, pin: &str) -> Result<Connection> {
        if self.changed(id).as_deref() != Some(pin) {
            bail!("The tools changed again. Look at them once more.");
        }
        let client = self.client_of(id).ok_or_else(|| anyhow!("Open the app again."))?;
        let _catalog = client.catalog_lock.lock().await;
        self.check_catalog(id, &client, true).await
            .inspect_err(|err| self.note_auth_failure(id, &client, err))?;
        let live = self.read_live();
        let now = live.get(id).ok_or_else(|| anyhow!("Open the app's page again to see its tools."))?;
        if now.review != pin || !now.rules.changed.load(Ordering::SeqCst) {
            bail!("The tools changed again. Look at them once more.");
        }
        let (notes, fingerprint) = (now.notes.clone(), now.fingerprint.clone());
        let app = self.edit(id, |app| {
            if !app.enabled {
                bail!("This app is switched off.");
            }
            (app.tools, app.pin) = (notes, fingerprint);
            Ok(())
        })?;
        *now.rules.free.write().unwrap_or_else(|e| e.into_inner()) = app.free();
        now.rules.changed.store(false, Ordering::SeqCst);
        Ok(app)
    }

    /// Whether an open app's tools differ from the reviewed ones, and the name of what it offers now.
    pub fn changed(&self, id: &str) -> Option<String> {
        self.read_live().get(id).filter(|app| app.rules.changed.load(Ordering::SeqCst)).map(|app| app.review.clone())
    }

    pub(crate) fn review(&self, id: &str) -> Option<(String, Vec<ToolNote>)> {
        self.read_live().get(id).filter(|app| app.rules.changed.load(Ordering::SeqCst))
            .map(|app| (app.review.clone(), app.notes.clone()))
    }

    /// Let one tool of an open app look things up unasked, as for a listed app.
    #[cfg(test)]
    pub(crate) fn free_for_test(&self, id: &str, tool: &str) {
        self.read_live()[id].rules.free.write().unwrap().insert(tool.into());
    }

    pub fn is_signed_out(&self, id: &str) -> bool {
        self.signed_out.lock().unwrap_or_else(|e| e.into_inner()).contains(id) || self.read_live().get(id).is_some_and(|app| app.rules.signed_out.load(Ordering::SeqCst))
    }

    /// Forget an app: its sign-in first, so a failure never leaves a sign-in HERON no longer lists.
    pub async fn disconnect(&self, id: &str) -> Result<Connection> {
        let _one = self.change.lock().await;
        self.forget_attempts(id);
        let app = self.get(id)?;
        // First of all, so that no call still under way can save a renewed sign-in afterwards.
        let live = self.drop_live(id);
        if let Some(live) = &live {
            drop(live.client.hold_refresh().await);
        }
        crate::mcp::forget_app(&self.cfg(), &token_name(id))?;
        self.update(|apps| {
            apps.retain(|a| a.id != id);
            Ok(())
        })?;
        self.signed_out.lock().unwrap_or_else(|e| e.into_inner()).remove(id);
        if let Some(live) = live {
            tokio::spawn(async move {
                let _ = live.client.shutdown().await;
            });
        }
        Ok(app)
    }
}

#[cfg(test)]
mod tests;
