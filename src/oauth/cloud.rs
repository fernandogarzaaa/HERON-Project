use super::{account_label, account_subject, challenge, random_secret, AccountRef, Hidden, Pending, Provider, ProviderHttp};
use crate::config::Config;
use serde::Serialize;
use serde_json::Value;
use std::time::{Duration, Instant};
use url::Url;

mod metadata;
pub(crate) use metadata::{Cursor, Lookup, Reply};

const DRIVE_METADATA: &str = "https://www.googleapis.com/auth/drive.metadata.readonly";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Failure {
    Registration,
    /// A mail account of this provider was never fully saved, so its registration can't be compared.
    UnfinishedAccount,
    Consent,
    Expired,
    Cancelled,
    Permission,
    Provider,
    Throttled,
    InvalidQuery,
    RestartSearch,
    Unavailable,
}

pub(crate) struct Grant {
    provider: Provider,
    access: String,
    pub label: Option<String>,
    pub expires: Instant,
}

fn client_id(cfg: &Config, provider: Provider, supplied: &str) -> Result<String, Failure> {
    let supplied = supplied.trim();
    let id = if supplied.is_empty() {
        match provider {
            Provider::Google => option_env!("HERON_GOOGLE_DRIVE_CLIENT_ID"),
            Provider::Microsoft => option_env!("HERON_ONEDRIVE_CLIENT_ID"),
        }
        .ok_or(Failure::Registration)?
        .trim()
    } else {
        supplied
    };
    let valid = match provider {
        Provider::Microsoft => uuid::Uuid::parse_str(id)
            .is_ok_and(|value| !value.is_nil() && value.hyphenated().to_string().eq_ignore_ascii_case(id)),
        Provider::Google => super::own_client::is_google_client_id(id),
    };
    if id.len() > 256 || !valid {
        return Err(Failure::Registration);
    }
    if super::own_client::read(cfg, provider).map_err(|_| Failure::Registration)?.is_some_and(|own| own.client_id.eq_ignore_ascii_case(id)) {
        return Err(Failure::Registration);
    }
    if super::bundled_client_id(cfg, provider).is_some_and(|v| v.trim().eq_ignore_ascii_case(id)) {
        return Err(Failure::Registration);
    }
    for account in super::read_registry(cfg, provider).map_err(|_| Failure::Registration)? {
        let record = super::read_record(cfg, &AccountRef::new(provider, account)).map_err(|_| Failure::Registration)?;
        match record.and_then(|r| r.client_id).filter(|v| !v.trim().is_empty()) {
            None => return Err(Failure::UnfinishedAccount),
            Some(theirs) if theirs.trim().eq_ignore_ascii_case(id) => return Err(Failure::Registration),
            Some(_) => {}
        }
    }
    if super::upgrade_pending(cfg, provider).map_err(|_| Failure::Registration)? {
        return Err(Failure::Registration);
    }
    Ok(id.to_owned())
}

/// Google refuses a desktop client without its secret, so a sign-in that lacks it never starts. A
/// supplied client ID needs its own secret; the bundled one's is never sent with it.
fn client_secret(provider: Provider, supplied_id: &str, supplied: &str) -> Result<Option<Hidden>, Failure> {
    if provider == Provider::Microsoft {
        return Ok(None);
    }
    let secret = if supplied_id.trim().is_empty() { option_env!("HERON_GOOGLE_DRIVE_CLIENT_SECRET").unwrap_or_default() } else { supplied }.trim();
    super::own_client::is_client_secret(secret).then(|| Some(Hidden(secret.to_owned()))).ok_or(Failure::Registration)
}

pub(crate) fn begin(cfg: &Config, provider: Provider, supplied: &str, supplied_secret: &str, port: u16) -> Result<(String, Pending, Url), Failure> {
    let client_id = client_id(cfg, provider, supplied)?;
    let client_secret = client_secret(provider, supplied, supplied_secret)?;
    let (host, scope, prompt) = match provider {
        Provider::Google => ("127.0.0.1", format!("openid email {DRIVE_METADATA}"), "select_account consent"),
        Provider::Microsoft => ("localhost", "openid email Files.Read".to_owned(), "consent"),
    };
    let redirect_uri = format!("http://{host}:{port}/oauth/callback/files/{}", provider.name());
    let verifier = random_secret();
    let state = random_secret();
    let mut url = Url::parse(provider.authorize_url()).map_err(|_| Failure::Registration)?;
    url.query_pairs_mut()
        .append_pair("client_id", &client_id)
        .append_pair("response_type", "code")
        .append_pair("redirect_uri", &redirect_uri)
        .append_pair("scope", &scope)
        .append_pair("prompt", prompt)
        .append_pair("state", &state)
        .append_pair("code_challenge_method", "S256")
        .append_pair("code_challenge", &challenge(&verifier));
    if provider == Provider::Google {
        url.query_pairs_mut().append_pair("access_type", "online");
    }
    Ok((state, Pending { provider, client_id, redirect_uri, verifier, issued_at: Instant::now(), requested: None, client_secret }, url))
}

fn granted(provider: Provider, token: &Value) -> bool {
    let Some(scope) = token["scope"].as_str() else { return false };
    let mut files = false;
    for permission in scope.split_ascii_whitespace() {
        match (provider, permission) {
            (_, "openid" | "email") | (Provider::Google, "https://www.googleapis.com/auth/userinfo.email") => {}
            (Provider::Google, DRIVE_METADATA) => files = true,
            (Provider::Microsoft, s) if s.strip_prefix("https://graph.microsoft.com/").unwrap_or(s).eq_ignore_ascii_case("Files.Read") => files = true,
            _ => return false,
        }
    }
    files
}

pub(crate) async fn finish(http: &ProviderHttp, pending: Pending, code: &str) -> Result<Grant, Failure> {
    if pending.expired() || code.is_empty() || code.len() > 4096 || code.chars().any(char::is_control) {
        return Err(Failure::Expired);
    }
    let provider = pending.provider;
    let mut fields = vec![
        ("client_id", pending.client_id.as_str()), ("code", code), ("code_verifier", &pending.verifier),
        ("redirect_uri", &pending.redirect_uri), ("grant_type", "authorization_code"),
    ];
    if let Some(Hidden(secret)) = &pending.client_secret {
        fields.push(("client_secret", secret));
    }
    let (status, token) = http.post_form(provider.token_url(), &fields).await.map_err(|_| Failure::Provider)?;
    if status != 200 {
        return Err(match token["error"].as_str() {
            Some("invalid_client" | "unauthorized_client" | "redirect_uri_mismatch") => Failure::Registration,
            Some("access_denied" | "invalid_scope" | "consent_required") => Failure::Permission,
            Some("invalid_grant") => Failure::Expired,
            _ => Failure::Provider,
        });
    }
    if !granted(provider, &token) {
        return Err(Failure::Permission);
    }
    account_subject(provider, &pending.client_id, &token).map_err(|_| Failure::Permission)?;
    let access = token["access_token"].as_str()
        .filter(|s| !s.is_empty() && s.len() <= 32768 && s.bytes().all(|b| b.is_ascii_graphic()))
        .ok_or(Failure::Provider)?;
    if !token["token_type"].as_str().is_some_and(|s| s.eq_ignore_ascii_case("bearer")) {
        return Err(Failure::Provider);
    }
    let seconds = token["expires_in"].as_u64().filter(|n| *n > 10).ok_or(Failure::Expired)?;
    let expires = Instant::now() + Duration::from_secs((seconds - 5).min(1800));
    Ok(Grant { provider, access: access.to_owned(), label: account_label(&token).filter(|s| visible(s)), expires })
}

fn visible(text: &str) -> bool {
    !text.trim().is_empty() && !text.chars().any(|c| c.is_control()
        || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
}
