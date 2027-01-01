//! The owner's own Google app: a desktop client ID and its client secret, entered in Settings and kept
//! only in the credential vault. The public build has neither, and Google's token endpoint refuses a
//! desktop client without its secret, PKCE or not. Microsoft needs no secret, so it has no entry.
use super::{bundled_client_id, bundled_google_secret, stored_client_id, AccountRecord, Provider};
use crate::config::Config;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

const KEY: &str = "oauth_google_client";

/// No `Debug`: the secret must not reach a log.
#[derive(Serialize, Deserialize)]
pub(crate) struct OwnClient {
    pub client_id: String,
    pub client_secret: String,
}

/// Whether `id` looks like a Google client ID: `<number>-<name>.apps.googleusercontent.com`.
pub(crate) fn is_google_client_id(id: &str) -> bool {
    id.len() <= 256 && id.strip_suffix(".apps.googleusercontent.com").and_then(|p| p.split_once('-')).is_some_and(|(number, name)| {
        !number.is_empty() && number.bytes().all(|b| b.is_ascii_digit())
            && !name.is_empty() && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
    })
}

pub(crate) fn is_client_secret(secret: &str) -> bool {
    !secret.is_empty() && secret.len() <= 256 && secret.bytes().all(|b| b.is_ascii_graphic())
}

/// A damaged entry reads as none, so that the owner can enter it again.
pub(crate) fn read(cfg: &Config, provider: Provider) -> Result<Option<OwnClient>> {
    if provider != Provider::Google {
        return Ok(None);
    }
    Ok(cfg.vault_only_secret_checked(KEY)?.and_then(|text| serde_json::from_str(&text).ok()))
}

pub(crate) fn save(cfg: &Config, client_id: &str, client_secret: &str) -> Result<()> {
    let (client_id, client_secret) = (client_id.trim(), client_secret.trim());
    if !is_google_client_id(client_id) {
        bail!("That isn't a Google client ID. It ends in .apps.googleusercontent.com.");
    }
    if !is_client_secret(client_secret) {
        bail!("Enter the client secret Google shows for this client ID.");
    }
    cfg.store_vault_only_secret(KEY, &serde_json::to_string(&OwnClient { client_id: client_id.into(), client_secret: client_secret.into() })?)
}

pub(crate) fn remove(cfg: &Config) -> Result<()> {
    cfg.delete_vault_only_secret(KEY)
}

/// The client ID a sign-in uses when the request names none, and whether the sign-in can finish with it.
/// In order: the account's own (Sign in again), the owner's app, the newest listed account's, the
/// bundled one. The first that can finish wins; when none can, the first there is.
pub(crate) fn choose(cfg: &Config, provider: Provider, record: Option<&AccountRecord>) -> Result<Option<(String, bool)>> {
    let own = read(cfg, provider)?.map(|c| c.client_id);
    let bundled = bundled_client_id(cfg, provider);
    let ready = |id: &str| provider != Provider::Google || own.as_deref() == Some(id)
        || bundled.as_deref() == Some(id) && bundled_google_secret().is_some();
    let known = [record.and_then(|r| r.client_id.clone()).filter(|c| !c.is_empty()), own.clone(), stored_client_id(cfg, provider)?, bundled.clone()];
    let mut known = known.into_iter().flatten().map(|id| { let ready = ready(&id); (id, ready) }).collect::<Vec<_>>();
    let at = known.iter().position(|(_, ready)| *ready).unwrap_or(0);
    Ok((!known.is_empty()).then(|| known.swap_remove(at)))
}
