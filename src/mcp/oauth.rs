//! OAuth 2.1 authorization-code + PKCE (S256) for a remote MCP server.
//!
//! The access token and the refresh token are sealed with the database key and
//! then kept in the OS credential vault (or the in-memory test vault). They are
//! never written to `secrets.json`, never written to config, and never placed
//! in an error string.

use crate::config::Config;
use anyhow::{anyhow, bail, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use url::Url;

const VERIFIER_LEN: usize = 64;
const PENDING_SECS: u64 = 600;
const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";

/// What the token endpoint returned. `Debug` does not include the secrets.
#[derive(Clone)]
pub struct TokenSet {
    pub access_token: String,
    pub refresh_token: String,
    pub expires_at: i64,
    pub resource: String,
    pub token_endpoint: String,
    pub client_id: String,
}

impl std::fmt::Debug for TokenSet {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("TokenSet([redacted])")
    }
}

#[derive(Serialize, Deserialize)]
struct Stored {
    access_token: String,
    refresh_token: String,
    expires_at: i64,
    resource: String,
    token_endpoint: String,
    client_id: String,
    /// The origin of the server this was given for. One saved without it is not used.
    #[serde(default)]
    origin: String,
}

/// One in-flight sign-in. The verifier never leaves this process except as the
/// token-endpoint `code_verifier`, and only after `state` and `iss` check out.
pub struct Pending {
    state: String,
    verifier: String,
    challenge: String,
    redirect_uri: String,
    client_id: String,
    token_endpoint: String,
    resource: String,
    issuer: String,
    iss_required: bool,
    authorize: Url,
    issued: Mutex<Instant>,
    used: AtomicBool,
}

impl Pending {
    pub fn state(&self) -> &str {
        &self.state
    }

    pub fn authorize_url(&self) -> &Url {
        &self.authorize
    }

    #[cfg(test)]
    pub fn expire_for_test(&self) {
        *self.issued.lock().unwrap_or_else(|e| e.into_inner()) =
            Instant::now() - Duration::from_secs(PENDING_SECS + 1);
    }

    #[cfg(test)]
    pub fn corrupt_verifier_for_test(&mut self) {
        self.verifier = "b".repeat(VERIFIER_LEN);
    }
}

impl std::fmt::Debug for Pending {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Pending([redacted])")
    }
}

pub(crate) fn challenge_s256(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}

/// Compare two strings without stopping at the first differing byte.
pub(crate) fn ct_eq(a: &str, b: &str) -> bool {
    let left = Sha256::digest(a.as_bytes());
    let right = Sha256::digest(b.as_bytes());
    let mut diff = 0u8;
    for (x, y) in left.iter().zip(right.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Two spellings of one issuer: servers disagree with themselves about a trailing slash.
pub(crate) fn same_issuer(a: &str, b: &str) -> bool {
    !a.is_empty() && a.trim() == a && a == b
}

fn random_token() -> String {
    let mut raw = Vec::with_capacity(VERIFIER_LEN);
    for _ in 0..4 {
        raw.extend_from_slice(uuid::Uuid::new_v4().as_bytes());
    }
    raw.truncate(VERIFIER_LEN);
    raw.into_iter()
        .map(|b| ALPHABET[(b as usize) % ALPHABET.len()] as char)
        .collect()
}

fn redirect_ok(uri: &str) -> Result<Url> {
    let url = Url::parse(uri)
        .map_err(|_| anyhow!("OAuth callbacks must use this computer's loopback address"))?;
    let host = url.host_str().unwrap_or("");
    let loopback = matches!(host, "127.0.0.1" | "localhost" | "::1");
    if url.scheme() != "http"
        || !loopback
        || url.port().is_none()
        || url.query().is_some()
        || url.fragment().is_some()
        || !url.username().is_empty()
    {
        bail!("OAuth callbacks must use this computer's loopback address");
    }
    Ok(url)
}

pub(crate) struct Start<'a> {
    pub client_id: &'a str,
    pub redirect_uri: &'a str,
    pub authorize_endpoint: &'a str,
    pub token_endpoint: &'a str,
    pub resource: &'a str,
    pub issuer: &'a str,
    pub iss_required: bool,
    pub scope: &'a str,
}

/// What an authorization request says. `request` and `request_uri` would replace all the rest.
const OURS: &[&str] = &[
    "response_type",
    "client_id",
    "redirect_uri",
    "code_challenge",
    "code_challenge_method",
    "state",
    "resource",
    "scope",
    "request",
    "request_uri",
];

/// Build the authorization URL and the pending record. No network.
pub(crate) fn begin(start: Start<'_>) -> Result<Pending> {
    let Start {
        client_id,
        redirect_uri,
        authorize_endpoint,
        token_endpoint,
        resource,
        issuer,
        iss_required,
        scope,
    } = start;
    let client_id = client_id.trim();
    if client_id.is_empty() || client_id.len() > 512 || client_id.chars().any(|c| c.is_control()) {
        bail!("this MCP server needs a public OAuth client id");
    }
    redirect_ok(redirect_uri)?;
    let authorize = Url::parse(authorize_endpoint)
        .map_err(|_| anyhow!("the authorization endpoint is not a URL"))?;
    // What HERON asks for is HERON's to say, so the address may not have said any of it already.
    let ours = |key: &str| OURS.iter().any(|name| key.eq_ignore_ascii_case(name));
    if authorize.query_pairs().any(|(key, _)| ours(&key)) {
        bail!("the sign-in address already carried an answer that is Heron's to give, so Heron stopped");
    }
    let verifier = random_token();
    let state = random_token();
    let challenge = challenge_s256(&verifier);
    let mut url = authorize;
    {
        let mut q = url.query_pairs_mut();
        q.append_pair("response_type", "code");
        q.append_pair("client_id", client_id);
        q.append_pair("redirect_uri", redirect_uri);
        q.append_pair("code_challenge", &challenge);
        q.append_pair("code_challenge_method", "S256");
        q.append_pair("state", &state);
        q.append_pair("resource", resource);
        if !scope.is_empty() {
            q.append_pair("scope", scope);
        }
    }
    if url.as_str().contains(&verifier) {
        bail!("the authorization URL would have carried the PKCE verifier");
    }
    Ok(Pending {
        state,
        verifier,
        challenge,
        redirect_uri: redirect_uri.to_string(),
        client_id: client_id.to_string(),
        token_endpoint: token_endpoint.to_string(),
        resource: resource.to_string(),
        issuer: issuer.to_string(),
        iss_required,
        authorize: url,
        issued: Mutex::new(Instant::now()),
        used: AtomicBool::new(false),
    })
}

/// Check state, issuer, expiry and that the verifier still matches the challenge
/// that was sent. Does not mark the sign-in used and does not contact the network.
pub(crate) fn validate(
    pending: &Pending,
    code: &str,
    state: &str,
    iss: Option<&str>,
) -> Result<()> {
    let issued = *pending.issued.lock().unwrap_or_else(|e| e.into_inner());
    if issued.elapsed() > Duration::from_secs(PENDING_SECS) {
        bail!("the sign-in expired");
    }
    if pending.used.load(Ordering::SeqCst) {
        bail!("this sign-in was already used");
    }
    if !ct_eq(state, &pending.state) {
        bail!("OAuth state did not match");
    }
    match (pending.iss_required, iss) {
        (true, None) => bail!("the authorization response did not name its issuer"),
        (_, Some(got)) if !same_issuer(got, &pending.issuer) => {
            bail!("the authorization response named an unexpected issuer")
        }
        _ => {}
    }
    if code.is_empty()
        || code.len() > 1024
        || code.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        bail!("the authorization code was rejected");
    }
    if !ct_eq(&challenge_s256(&pending.verifier), &pending.challenge) {
        bail!("the PKCE verifier does not match the challenge that was sent");
    }
    Ok(())
}

/// Mark the sign-in used. A second exchange cannot proceed.
pub(crate) fn consume(pending: &Pending) -> Result<()> {
    if pending.used.swap(true, Ordering::SeqCst) {
        bail!("this sign-in was already used");
    }
    Ok(())
}

pub(crate) fn token_form<'a>(pending: &'a Pending, code: &'a str) -> Vec<(&'a str, &'a str)> {
    vec![
        ("grant_type", "authorization_code"),
        ("code", code),
        ("redirect_uri", pending.redirect_uri.as_str()),
        ("client_id", pending.client_id.as_str()),
        ("code_verifier", pending.verifier.as_str()),
        ("resource", pending.resource.as_str()),
    ]
}

pub(crate) fn refresh_form<'a>(
    client_id: &'a str,
    refresh: &'a str,
    resource: &'a str,
) -> Vec<(&'a str, &'a str)> {
    vec![
        ("grant_type", "refresh_token"),
        ("refresh_token", refresh),
        ("client_id", client_id),
        ("resource", resource),
    ]
}

impl Pending {
    pub(crate) fn token_endpoint(&self) -> &str {
        &self.token_endpoint
    }
    pub(crate) fn client_id(&self) -> &str {
        &self.client_id
    }
    pub(crate) fn resource(&self) -> &str {
        &self.resource
    }
}

/// Read a token response. Only the `error` code is kept from a refusal.
pub(crate) fn parse_token(
    status: u16,
    body: &str,
    resource: &str,
    token_endpoint: &str,
    client_id: &str,
    previous_refresh: &str,
) -> Result<TokenSet> {
    if !(200..300).contains(&status) {
        let code = serde_json::from_str::<serde_json::Value>(body)
            .ok()
            .and_then(|v| v.get("error").and_then(|e| e.as_str()).map(str::to_string));
        let which = code.unwrap_or_else(|| "rejected".into());
        let which =
            if which.len() <= 40 && which.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                which
            } else {
                "rejected".into()
            };
        bail!("the token endpoint refused the sign-in ({which})");
    }
    let v: serde_json::Value = serde_json::from_str(body)
        .map_err(|_| anyhow!("the token endpoint returned nothing usable"))?;
    let access = v
        .get("access_token")
        .and_then(|t| t.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    if access.is_empty() || access.chars().any(|c| c.is_control()) {
        bail!("the token endpoint returned nothing usable");
    }
    let refresh = v
        .get("refresh_token")
        .and_then(|t| t.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let refresh = if refresh.is_empty() {
        previous_refresh.to_string()
    } else {
        refresh
    };
    let expires_in = v.get("expires_in").and_then(|n| n.as_i64()).unwrap_or(0);
    let expires_at = if expires_in > 0 {
        chrono::Utc::now().timestamp() + expires_in
    } else {
        0
    };
    Ok(TokenSet {
        access_token: access,
        refresh_token: refresh,
        expires_at,
        resource: resource.to_string(),
        token_endpoint: token_endpoint.to_string(),
        client_id: client_id.to_string(),
    })
}

fn secret_name(server: &str) -> String {
    let mut name = format!("mcp_oauth_{}", crate::mcp::sanitize(server));
    name.truncate(80);
    name
}

/// Seal the token and put only the ciphertext in the vault. A vault that is
/// not available fails closed: nothing is written to the secrets file. `origin` is the server's own.
pub(crate) fn store(cfg: &Config, server: &str, origin: &str, token: &TokenSet) -> Result<()> {
    let key = Config::database_key(&cfg.home)?;
    let stored = Stored {
        access_token: token.access_token.clone(),
        refresh_token: token.refresh_token.clone(),
        expires_at: token.expires_at,
        resource: token.resource.clone(),
        token_endpoint: token.token_endpoint.clone(),
        client_id: token.client_id.clone(),
        origin: origin.to_string(),
    };
    let plain = serde_json::to_string(&stored)?;
    let sealed = crate::fieldcrypt::seal(&key, &plain)
        .map_err(|_| anyhow!("could not seal the MCP token"))?;
    if !crate::fieldcrypt::is_sealed(&sealed)
        || sealed.contains(&token.access_token)
        || (!token.refresh_token.is_empty() && sealed.contains(&token.refresh_token))
    {
        bail!("refusing to store an MCP token that is not sealed");
    }
    cfg.store_vault_only_secret(&secret_name(server), &sealed)?;
    Ok(())
}

/// Remove a server's token from the vault. Removing one that is not there is fine.
pub(crate) fn forget(cfg: &Config, server: &str) -> Result<()> {
    cfg.delete_vault_only_secret(&secret_name(server))
}

#[cfg(test)]
pub(crate) fn is_saved(cfg: &Config, server: &str) -> bool {
    cfg.vault_only_secret_checked(&secret_name(server)).is_ok_and(|saved| saved.is_some())
}

/// The stored token, or `None` when the server at `origin` has none: a name alone does not open a
/// token that was given for another address. An unsealed value is refused.
pub(crate) fn load(cfg: &Config, server: &str, origin: &str) -> Result<Option<TokenSet>> {
    let Some(raw) = cfg.vault_only_secret_checked(&secret_name(server))? else {
        return Ok(None);
    };
    if !crate::fieldcrypt::is_sealed(&raw) {
        bail!("refusing an unsealed MCP token");
    }
    let key = Config::database_key(&cfg.home)?;
    let plain = crate::fieldcrypt::try_open(&key, &raw)
        .map_err(|_| anyhow!("could not open the MCP token"))?;
    let stored: Stored =
        serde_json::from_str(&plain).map_err(|_| anyhow!("could not open the MCP token"))?;
    if stored.access_token.is_empty() {
        bail!("could not open the MCP token");
    }
    if stored.origin != origin {
        return Ok(None);
    }
    Ok(Some(TokenSet {
        access_token: stored.access_token,
        refresh_token: stored.refresh_token,
        expires_at: stored.expires_at,
        resource: stored.resource,
        token_endpoint: stored.token_endpoint,
        client_id: stored.client_id,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Pending {
        begin(Start {
            client_id: "public-client",
            redirect_uri: "http://127.0.0.1:9/oauth/callback/mcp",
            authorize_endpoint: "http://127.0.0.1:9/authorize",
            token_endpoint: "http://127.0.0.1:9/token",
            resource: "http://127.0.0.1:9/mcp",
            issuer: "http://127.0.0.1:9",
            iss_required: true,
            scope: "mcp",
        })
        .unwrap()
    }

    #[test]
    fn pkce_challenge_is_s256_and_the_verifier_stays_off_the_url() {
        let pending = sample();
        assert_eq!(challenge_s256(&pending.verifier), pending.challenge);
        assert_ne!(challenge_s256(&"a".repeat(VERIFIER_LEN)), pending.challenge);
        assert!(pending.verifier.len() >= 43 && pending.verifier.len() <= 128);
        assert!(pending
            .verifier
            .chars()
            .all(|c| ALPHABET.contains(&(c as u8))));
        let url = pending.authorize_url().as_str();
        assert!(url.contains("code_challenge_method=S256"), "{url}");
        assert!(
            url.contains(&format!("code_challenge={}", pending.challenge)),
            "{url}"
        );
        assert!(url.contains("resource="), "{url}");
        assert!(!url.contains(&pending.verifier), "{url}");
        assert_eq!(format!("{pending:?}"), "Pending([redacted])");
    }

    #[test]
    fn issuer_identity_preserves_trailing_slashes_and_presence() {
        let mut pending = sample();
        for required in [true, false] {
            pending.iss_required = required;
            let check = |issuer: Option<&str>| validate(&pending, "code-1", pending.state(), issuer);
            assert_eq!(check(None).is_ok(), !required);
            assert!(check(Some(&pending.issuer)).is_ok());
            for different in ["", " ", " http://127.0.0.1:9", "http://127.0.0.1:9 ", "http://127.0.0.1:9/"] {
                let err = check(Some(different)).unwrap_err();
                assert!(err.to_string().contains("issuer"));
            }
        }
        assert!(same_issuer("https://auth.example/", "https://auth.example/"));
        assert!(!same_issuer("https://auth.example/", "https://auth.example"));
        assert!(!same_issuer("", ""));
    }

    #[test]
    fn state_issuer_and_verifier_are_rejected_before_any_exchange() {
        let pending = sample();
        let err = validate(
            &pending,
            "code-1",
            "not-the-state",
            Some(pending.issuer.as_str()),
        )
        .unwrap_err()
        .to_string();
        assert_eq!(err, "OAuth state did not match");
        assert!(!err.contains(&pending.state) && !err.contains("code-1"));
        let err = validate(&pending, "code-1", pending.state(), None)
            .unwrap_err()
            .to_string();
        assert!(err.contains("issuer"), "{err}");
        let err = validate(
            &pending,
            "code-1",
            pending.state(),
            Some("http://evil.example"),
        )
        .unwrap_err()
        .to_string();
        assert!(err.contains("issuer"), "{err}");
        assert!(!err.contains("evil.example"), "{err}");
        let mut broken = sample();
        broken.corrupt_verifier_for_test();
        let err = validate(
            &broken,
            "code-1",
            broken.state(),
            Some(broken.issuer.as_str()),
        )
        .unwrap_err()
        .to_string();
        assert!(err.contains("verifier"), "{err}");
        assert!(!err.contains(&broken.verifier));
        validate(
            &pending,
            "code-1",
            pending.state(),
            Some(pending.issuer.as_str()),
        )
        .unwrap();
    }

    #[test]
    fn an_expired_or_reused_sign_in_is_refused() {
        let pending = sample();
        pending.expire_for_test();
        assert!(validate(
            &pending,
            "code-1",
            pending.state(),
            Some("http://127.0.0.1:9")
        )
        .unwrap_err()
        .to_string()
        .contains("expired"));
        let pending = sample();
        consume(&pending).unwrap();
        assert!(validate(
            &pending,
            "code-1",
            pending.state(),
            Some("http://127.0.0.1:9")
        )
        .unwrap_err()
        .to_string()
        .contains("already used"));
        assert!(consume(&pending).is_err());
    }

    #[test]
    fn a_token_is_sealed_in_the_vault_and_absent_from_disk() {
        let dir = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(dir.path()).unwrap().join("home");
        std::fs::create_dir_all(&home).unwrap();
        let home = dunce::canonicalize(&home).unwrap();
        let cfg = Config {
            home: home.clone(),
            ..Config::default()
        };
        cfg.enroll_test_vault();
        let token = TokenSet {
            access_token: "mcp-test-access".into(),
            refresh_token: "mcp-test-refresh".into(),
            expires_at: 0,
            resource: "http://127.0.0.1/mcp".into(),
            token_endpoint: "http://127.0.0.1/token".into(),
            client_id: "public-client".into(),
        };
        assert_eq!(format!("{token:?}"), "TokenSet([redacted])");
        let origin = "http://127.0.0.1";
        store(&cfg, "remote", origin, &token).unwrap();
        assert!(load(&cfg, "remote", "https://other.example").unwrap().is_none());
        let entries = crate::config::test_vault::entries(&home);
        let saved = entries
            .iter()
            .find(|(name, _)| name.starts_with("mcp_oauth_"))
            .expect("vault entry");
        assert!(saved.1.starts_with("enc1:"), "{}", saved.1);
        assert!(!saved.1.contains("mcp-test-access"));
        assert!(!saved.1.contains("mcp-test-refresh"));
        let loaded = load(&cfg, "remote", origin).unwrap().unwrap();
        assert_eq!(loaded.access_token, "mcp-test-access");
        assert_eq!(loaded.refresh_token, "mcp-test-refresh");
        assert!(!cfg.home.join("secrets.json").exists());
        for entry in walk(&home) {
            let text = std::fs::read_to_string(&entry).unwrap_or_default();
            assert!(!text.contains("mcp-test-access"), "{}", entry.display());
            assert!(!text.contains("mcp-test-refresh"), "{}", entry.display());
        }
    }

    fn walk(dir: &std::path::Path) -> Vec<std::path::PathBuf> {
        let mut out = vec![];
        let Ok(read) = std::fs::read_dir(dir) else {
            return out;
        };
        for entry in read.flatten() {
            let path = entry.path();
            if path.is_dir() {
                out.extend(walk(&path));
            } else {
                out.push(path);
            }
        }
        out
    }

    #[test]
    fn a_sign_in_address_that_answers_for_heron_is_refused() {
        let start = |authorize_endpoint: &str| {
            begin(Start {
                client_id: "id",
                redirect_uri: "http://127.0.0.1:9/cb",
                authorize_endpoint,
                token_endpoint: "https://auth.example/token",
                resource: "https://mcp.example/mcp",
                issuer: "https://auth.example",
                iss_required: false,
                scope: "",
            })
        };
        assert!(start("https://auth.example/authorize?tenant=1").is_ok());
        for given in ["resource=x", "Scope=all", "state=", "request_uri=urn:x"] {
            let address = format!("https://auth.example/authorize?tenant=1&{given}");
            assert!(start(&address).is_err(), "{given}");
        }
    }

    #[test]
    fn a_redirect_off_loopback_is_refused() {
        let err = begin(Start {
            client_id: "id",
            redirect_uri: "https://example.com/cb",
            authorize_endpoint: "https://auth.example/authorize",
            token_endpoint: "https://auth.example/token",
            resource: "https://mcp.example/mcp",
            issuer: "https://auth.example",
            iss_required: false,
            scope: "",
        })
        .unwrap_err();
        assert!(err.to_string().contains("loopback"), "{err}");
    }
}
