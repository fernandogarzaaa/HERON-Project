//! The Passwords page: the owner's saved logins, adding one by hand, and importing an export.
//!
//! Only this computer reaches these routes (see `auth`). A body here can hold every password a person
//! has, so it is read as bytes and never through an extractor whose errors quote what they could not
//! read. Nothing answered, audited or logged here holds a password.

use super::*;
use crate::login_broker::{LoginRef, Origin, Registry, VaultItem};
use crate::login_import::{self, Hidden};
use crate::login_vault::{self, Change, NewLogin};
use axum::body::Bytes;

/// Keychain calls can wait for the owner, so they stay off the server's own threads.
async fn off_thread<T: Send + 'static>(st: &Arc<ServerState>, work: impl FnOnce(&crate::config::Config) -> anyhow::Result<T> + Send + 'static) -> Result<T, ApiError> {
    let cfg = st.app.cfg();
    tokio::task::spawn_blocking(move || work(&cfg)).await.map_err(|_| bad("The password vault stopped. Try again."))?.map_err(|e| bad(&format!("{e:#}")))
}

/// Id, label, site and where the secret is kept, and the username of a login in Heron's own vault.
/// `vault` says whether this computer can keep one, and why its logins don't open when they don't.
async fn listing(st: &Arc<ServerState>) -> Result<Value, ApiError> {
    off_thread(st, |cfg| {
        let logins = Registry::load(&cfg.home)?.logins;
        let ours = logins.iter().any(|e| matches!(e.vault, VaultItem::Heron { .. }));
        let (known, problem) = match if ours { login_vault::known(cfg) } else { Ok(vec![]) } {
            Ok(known) => (known, None),
            Err(e) => (vec![], Some(e.to_string())),
        };
        let rows: Vec<Value> = logins
            .iter()
            .map(|e| {
                let mut row = json!(e);
                if matches!(e.vault, VaultItem::Heron { .. }) {
                    let found = known.iter().find(|k| k.id == e.id);
                    row["vault"]["username"] = json!(found.map(|k| k.username.as_str()));
                    row["vault"]["opens"] = json!(found.is_some());
                }
                row
            })
            .collect();
        Ok(json!({"logins": rows, "vault": {"available": login_vault::available(cfg), "problem": problem}}))
    })
    .await
}

pub(super) async fn list_logins(State(st): S) -> ApiResult {
    Ok(Json(listing(&st).await?))
}

/// Add or replace a binding to a Keychain or 1Password item.
async fn put_login(State(st): S, body: Bytes) -> ApiResult {
    let entry: crate::login_broker::LoginEntry = serde_json::from_slice(&body).map_err(|_| bad("A saved login needs an id, a label, an https:// site and a Keychain or 1Password item."))?;
    let (id, site) = (entry.id.as_str().to_string(), entry.site.origin.to_string());
    off_thread(&st, move |cfg| {
        let _one = login_vault::change_lock();
        let mut registry = Registry::load(&cfg.home)?;
        registry.put(entry).map_err(anyhow::Error::msg)?;
        registry.save(&cfg.home)
    })
    .await?;
    st.app.store.audit("", "login_saved", &id, "allowed", &format!("bound to {site}"));
    Ok(Json(listing(&st).await?))
}

async fn delete_login(State(st): S, Path(id): Path<String>) -> ApiResult {
    let id = LoginRef::parse(&id).map_err(bad)?;
    let removed = off_thread(&st, {
        let id = id.clone();
        move |cfg| {
            if login_vault::remove(cfg, &id)? {
                return Ok(true);
            }
            let _one = login_vault::change_lock();
            let mut registry = Registry::load(&cfg.home)?;
            let removed = registry.remove(&id);
            if removed {
                registry.save(&cfg.home)?;
            }
            Ok(removed)
        }
    })
    .await?;
    if !removed {
        return Err(ApiError(StatusCode::NOT_FOUND, "There is no saved login with that id.".into()));
    }
    st.app.store.audit("", "login_removed", id.as_str(), "allowed", "");
    Ok(Json(listing(&st).await?))
}

#[derive(serde::Deserialize)]
struct Typed {
    #[serde(default)]
    label: Option<String>,
    #[serde(default)]
    site: Option<String>,
    #[serde(default)]
    username: Option<Hidden>,
    #[serde(default)]
    password: Option<Hidden>,
}

fn typed(body: &Bytes) -> Result<Typed, ApiError> {
    serde_json::from_slice(body).map_err(|_| bad("A login needs a website, a username and a password."))
}

fn site(raw: &str) -> Result<Origin, ApiError> {
    login_import::site_of(raw).map_err(|_| bad("Type the website's address, such as github.com. Heron signs in over https only."))
}

/// A login the owner typed in.
async fn add_password(State(st): S, body: Bytes) -> ApiResult {
    let new = typed(&body)?;
    let site = site(new.site.as_deref().unwrap_or(""))?;
    let label = new.label.unwrap_or_default();
    let login = NewLogin { named: !label.trim().is_empty(), label, site: site.clone(), username: new.username.unwrap_or_default().0, password: new.password.unwrap_or_default().0 };
    let id = off_thread(&st, move |cfg| login_vault::add(cfg, login)).await?;
    st.app.store.audit("", "login_saved", id.as_str(), "allowed", &format!("in the password vault, for {site}"));
    Ok(Json(listing(&st).await?))
}

/// Change a login. A part that is left out stays as it is.
async fn change_password(State(st): S, Path(id): Path<String>, body: Bytes) -> ApiResult {
    let id = LoginRef::parse(&id).map_err(bad)?;
    let new = typed(&body)?;
    let to = new.site.as_deref().map(site).transpose()?;
    let change = Change { label: new.label.filter(|l| !l.trim().is_empty()), site: to, username: new.username.map(|h| h.0), password: new.password.map(|h| h.0).filter(|p| !p.is_empty()) };
    off_thread(&st, {
        let id = id.clone();
        move |cfg| login_vault::change(cfg, &id, change)
    })
    .await?;
    st.app.store.audit("", "login_saved", id.as_str(), "allowed", "changed in the password vault");
    Ok(Json(listing(&st).await?))
}

/// What is in an export: its logins without their passwords. Nothing is saved yet.
async fn read_import(State(st): S, body: Bytes) -> ApiResult {
    let preview = off_thread(&st, move |cfg| login_import::preview(cfg, &body)).await?;
    Ok(Json(json!(preview)))
}

/// Save the ticked rows of an import.
async fn save_import(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    let rows: Vec<usize> = b["rows"].as_array().into_iter().flatten().filter_map(|r| r.as_u64()).map(|r| r as usize).collect();
    let saved = off_thread(&st, move |cfg| login_import::commit(cfg, &id, &rows)).await?;
    st.app.store.audit("", "logins_imported", "", "allowed", &format!("{} added, {} updated in the password vault", saved.added, saved.updated));
    let mut out = listing(&st).await?;
    out["saved"] = json!(saved);
    Ok(Json(out))
}

async fn cancel_import(State(st): S, Path(id): Path<String>) -> ApiResult {
    login_import::cancel(&st.app.cfg(), &id);
    Ok(Json(json!({"ok": true})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/logins", get(list_logins).post(put_login))
        .route("/logins/{id}", delete(delete_login))
        .route("/passwords", post(add_password))
        .route("/passwords/{id}", post(change_password))
        .route("/password-imports", post(read_import).layer(axum::extract::DefaultBodyLimit::max(login_import::MAX_FILE_BYTES + 1)))
        .route("/password-imports/{id}", post(save_import).delete(cancel_import))
}
