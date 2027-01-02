//! Signing in: a PKCE sign-in in the owner's browser for exactly the parts they picked.

use super::{accounts, graph, held, save_accounts, vault_key, writes, Account, Held, Part, MAX_ACCOUNTS};
use crate::config::Config;
use crate::oauth::{self, own_client, Provider, SignInError};
use crate::store::Store;
use anyhow::{bail, Result};
use serde_json::Value;
use std::time::{Duration, Instant};
use url::Url;

/// The tenant every personal Microsoft account belongs to.
const PERSONAL: &str = "9188040d-6c67-4c5b-b112-36a304b66dad";
const LASTS: Duration = Duration::from_secs(600);

/// A sign-in the browser has not come back from. It is used once.
pub struct Pending {
    pub state: String,
    parts: Vec<Part>,
    /// For a known account: the one that must come back.
    account: Option<String>,
    client_id: String,
    authority: &'static str,
    redirect_uri: String,
    verifier: String,
    started: Instant,
    /// What to send an organization's administrator. None for an account known to be personal.
    pub admin_message: Option<String>,
}

impl Pending {
    pub fn expired(&self) -> bool {
        self.started.elapsed() > LASTS
    }
}

/// What the owner can send their administrator: what Heron asks for, and the link that approves exactly that.
fn admin_message(cfg: &Config, client_id: &str, parts: &[Part]) -> Result<String> {
    let mut scopes: Vec<String> = ["openid", "profile", "offline_access"].map(String::from).into();
    scopes.extend(parts.iter().flat_map(|p| p.scopes()).map(|s| format!("https://graph.microsoft.com/{s}")));
    // `organizations` is the directory of whoever opens the link.
    let mut link = Url::parse(&format!("{}/organizations/v2.0/adminconsent", graph::hosts(cfg).login))?;
    link.query_pairs_mut()
        .append_pair("client_id", client_id)
        .append_pair("scope", &scopes.join(" "))
        .append_pair("redirect_uri", "http://localhost/oauth/callback/microsoft");
    // Some mail programs end a link at a plus sign.
    let link = link.as_str().replace('+', "%20");
    let asks = parts.iter().map(|p| format!("- {}: {}", p.title(), p.scopes().join(", "))).collect::<Vec<_>>().join("\n");
    Ok(format!("Hello,\n\n\
        I would like to use Heron, an assistant that runs on my own computer, with my work or school account. \
        Microsoft says that an administrator has to approve it first.\n\n\
        Application (client) ID: {client_id}\n\
        Delegated Microsoft Graph permissions, which reach only what the signed-in person can already reach:\n{asks}\n\n\
        To approve them, open this link and sign in as an administrator of our organization:\n{link}\n\n\
        Good to know:\n\
        - Microsoft may warn that the publisher isn't verified.\n\
        - The approval counts for everyone in our organization who signs in to this app. You can limit or remove it in the Microsoft Entra admin center, under Enterprise applications.\n\
        - After you accept, the browser goes to an address on your own computer (localhost) and may say that the page can't be opened. The approval is saved by then.\n\n\
        Thank you."))
}

/// The app Heron signs in with: the owner's own, or the one this build came with.
pub fn client_id(cfg: &Config) -> Result<Option<String>> {
    Ok(own_client::read(cfg, Provider::Microsoft)?.map(|c| c.client_id).or_else(|| oauth::bundled_client_id(cfg, Provider::Microsoft)))
}

pub fn begin(cfg: &Config, store: &Store, parts: &[Part], account: Option<&str>, port: u16) -> Result<(Pending, Url)> {
    let mut parts = parts.to_vec();
    parts.sort();
    parts.dedup();
    if parts.is_empty() {
        bail!("Pick at least one app to connect.");
    }
    let Some(client_id) = client_id(cfg)? else { bail!("Set up Microsoft sign-in first.") };
    let all = accounts(store);
    let known = match account {
        Some(id) => Some(all.iter().find(|a| a.id == id).ok_or_else(|| anyhow::anyhow!("That account isn't in Heron."))?),
        None => None,
    };
    if known.is_none() && all.len() >= MAX_ACCOUNTS {
        bail!("Heron can connect up to five accounts here. Disconnect one to add another.");
    }
    if known.is_some_and(|a| a.personal) && parts.iter().any(|p| p.work_only()) {
        bail!("Microsoft offers Teams and SharePoint to work and school accounts only. This is a personal account.");
    }
    // Microsoft's page for organizations refuses a personal account, before it asks for what that can't have.
    let authority = if parts.iter().any(|p| p.work_only()) { "organizations" } else { "common" };
    let mut scopes = vec!["openid", "profile", "offline_access"];
    scopes.extend(parts.iter().flat_map(|p| p.scopes()));
    let (state, verifier) = (oauth::random_secret(), oauth::random_secret());
    // The address the mail sign-in uses too, so one registration serves both.
    let redirect_uri = format!("http://localhost:{port}/oauth/callback/microsoft");
    let mut url = Url::parse(&format!("{}/{authority}/oauth2/v2.0/authorize", graph::hosts(cfg).login))?;
    url.query_pairs_mut()
        .append_pair("client_id", &client_id)
        .append_pair("response_type", "code")
        .append_pair("response_mode", "query")
        .append_pair("redirect_uri", &redirect_uri)
        .append_pair("scope", &scopes.join(" "))
        .append_pair("state", &state)
        .append_pair("code_challenge_method", "S256")
        .append_pair("code_challenge", &oauth::challenge(&verifier));
    match known {
        Some(a) => url.query_pairs_mut().append_pair("login_hint", &a.label),
        None => url.query_pairs_mut().append_pair("prompt", "select_account"),
    };
    let admin_message = if known.is_some_and(|a| a.personal) { None } else { Some(admin_message(cfg, &client_id, &parts)?) };
    let pending = Pending { admin_message, state, parts, account: account.map(str::to_string), client_id, authority, redirect_uri, verifier, started: Instant::now() };
    Ok((pending, url))
}

/// The parts whose permissions are all in `scope`.
fn granted(scope: &str) -> Vec<Part> {
    let given: Vec<String> = scope.split_ascii_whitespace().map(|s| s.rsplit('/').next().unwrap_or(s).to_ascii_lowercase()).collect();
    Part::ALL.into_iter().filter(|p| p.scopes().iter().all(|s| given.contains(&s.to_ascii_lowercase()))).collect()
}

fn claims(token: &Value) -> Value {
    use base64::Engine as _;
    token["id_token"].as_str().and_then(|jwt| jwt.split('.').nth(1))
        .and_then(|part| base64::engine::general_purpose::URL_SAFE_NO_PAD.decode(part.trim_end_matches('=')).ok())
        .and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or(Value::Null)
}

/// Finish with the code the browser brought back. Gives the account and the parts Microsoft left out.
pub async fn finish(cfg: &Config, store: &Store, pending: Pending, code: &str) -> Result<(Account, Vec<Part>)> {
    if pending.expired() || code.is_empty() || code.len() > 4096 {
        bail!("The sign-in took too long. Start it again.");
    }
    let token = graph::token_request(cfg, pending.authority, &[
        ("client_id", &pending.client_id), ("code", code), ("code_verifier", &pending.verifier),
        ("redirect_uri", &pending.redirect_uri), ("grant_type", "authorization_code"),
    ]).await?;
    let subject = oauth::account_subject(Provider::Microsoft, &pending.client_id, &token)?;
    let id = oauth::account_id(Provider::Microsoft, &format!("apps\n{subject}"));
    let Some(refresh_token) = token["refresh_token"].as_str().filter(|t| !t.is_empty()) else { return Err(SignInError::NoOfflineAccess.into()) };
    // Microsoft lists what was approved earlier too. Only what was picked now counts.
    let parts: Vec<Part> = granted(token["scope"].as_str().unwrap_or_default()).into_iter().filter(|p| pending.parts.contains(p)).collect();
    let missing: Vec<Part> = pending.parts.iter().filter(|p| !parts.contains(p)).copied().collect();
    if parts.is_empty() {
        bail!("Microsoft gave Heron none of the apps you picked. An administrator may have to approve Heron first.");
    }
    let claims = claims(&token);
    let _guard = writes();
    let mut all = accounts(store);
    if let Some(wanted) = pending.account.as_ref().filter(|wanted| **wanted != id) {
        let Some(wanted) = all.iter().find(|a| a.id == *wanted) else { bail!("This account was disconnected during the sign-in.") };
        bail!("You signed in as a different account. Choose {} in the account chooser.", wanted.label);
    }
    let at = all.iter().position(|a| a.id == id);
    if pending.account.is_some() && at.is_none() {
        bail!("This account was disconnected during the sign-in.");
    }
    if at.is_none() && all.len() >= MAX_ACCOUNTS {
        bail!("Heron can connect up to five accounts here. Disconnect one to add another.");
    }
    let was = at.map(|i| all[i].clone());
    let account = Account {
        id: id.clone(),
        label: oauth::account_label(&token).or_else(|| was.as_ref().map(|a| a.label.clone())).unwrap_or_else(|| "Microsoft account".into()),
        personal: claims["tid"].as_str().is_some_and(|t| t.eq_ignore_ascii_case(PERSONAL)),
        me: claims["oid"].as_str().unwrap_or_default().to_string(),
        look: was.as_ref().is_some_and(|a| a.look),
        notice: was.as_ref().is_some_and(|a| a.notice) && parts.contains(&Part::Chats),
        parts,
        signed_out: false,
    };
    match at {
        Some(i) => all[i] = account.clone(),
        None => all.push(account.clone()),
    }
    let before = held(cfg, &id)?;
    cfg.store_vault_only_secret(&vault_key(&id), &serde_json::to_string(&Held { refresh_token: refresh_token.into(), client_id: pending.client_id, authority: pending.authority.into() })?)?;
    graph::forget_access(cfg, &id);
    if let Err(e) = save_accounts(store, &all) {
        // No token stays behind that nothing lists.
        if before.is_none() {
            let _ = cfg.delete_vault_only_secret(&vault_key(&id));
        }
        return Err(e);
    }
    Ok((account, missing))
}
