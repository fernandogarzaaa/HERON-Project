//! Heron's own code in the app: which version this is, where a copy of the code is, and the changes
//! Heron is making to itself. This computer only: the phone package is not given these routes.

use super::*;
use crate::done_check::{self, Outcome};
use crate::evolution::own_change::{self, Own};
use crate::project_copy as pc;

fn describe(st: &ServerState) -> Result<Value> {
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let folder = own_change::checkout(&cfg);
    let official = folder.as_ref().is_some_and(|f| pc::is_herons_own(f));
    let commit = crate::own_code::COMMIT;
    Ok(json!({
        "version": env!("CARGO_PKG_VERSION"),
        "commit": (!commit.is_empty()).then_some(commit),
        "repository": format!("https://github.com/{}", crate::own_code::REPOSITORY),
        "folder": folder,
        // Set, but no longer there or no longer Heron's code.
        "missing": folder.is_none() && !cfg.evolution.repo_path.trim().is_empty(),
        "suggested": own_change::found(&cfg, store),
        "official": official,
        "open_pull_request": cfg.evolution.open_pull_request,
        "changes": own_change::all(store),
        "gaps": crate::evolution::ways::gaps(&cfg, store)?.into_iter().take(10).map(|g| json!({"what": g.what, "count": g.count})).collect::<Vec<_>>(),
    }))
}

async fn show(State(st): super::S) -> Response {
    super::copies::git(st, describe).await
}

#[derive(Deserialize)]
struct Set {
    /// The folder of the code. Empty takes it away.
    folder: Option<String>,
    open_pull_request: Option<bool>,
}

async fn set(State(st): super::S, peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>, headers: HeaderMap, Json(b): Json<Set>) -> Response {
    if let Err(error) = super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers) {
        return error.into_response();
    }
    super::copies::git(st, move |st| {
        let folder = b.folder.as_deref().map(str::trim).map(|f| if f.is_empty() { Ok(String::new()) } else { chosen(st, f) }).transpose()?;
        st.app.update_config(crate::app::ConfigChange::edit(|c| {
            if let Some(folder) = &folder {
                c.evolution.repo_path = folder.clone();
            }
            if let Some(on) = b.open_pull_request {
                c.evolution.open_pull_request = on;
            }
        }))?;
        describe(st)
    })
    .await
}

fn chosen(st: &ServerState, folder: &str) -> Result<String> {
    let at = dunce::canonicalize(crate::permissions::expand_tilde(folder)).map_err(|_| anyhow::anyhow!("There is no folder at {folder}."))?;
    if !own_change::is_heron(&at) {
        anyhow::bail!("That folder is not a copy of Heron's code. Choose the folder that holds its Cargo.toml.");
    }
    crate::permissions::check_workspace(&at, &st.app.cfg())?;
    Ok(at.display().to_string())
}

/// A reply in this conversation has ended. When it finished a change to Heron's own code, its checks
/// passed and the owner switched this on, the draft pull request is opened. Otherwise the change
/// waits for them to look, as every other does.
pub(super) async fn after_turn(st: &Arc<ServerState>, sid: &str) {
    if !st.app.cfg().evolution.open_pull_request {
        return;
    }
    let (state, id) = (st.clone(), sid.to_string());
    let done = tokio::task::spawn_blocking(move || open_draft(&state, &id)).await.unwrap_or_else(|e| Err(anyhow::anyhow!("{e}")));
    match done {
        Ok(Some(url)) => super::look_after::inform(st, sid, &format!("Heron finished a change to its own code and its security tests passed. The draft pull request is open: {url}")),
        Ok(None) => {}
        Err(e) => super::look_after::inform(st, sid, &format!("Heron finished a change to its own code, but did not open a pull request: {e:#}")),
    }
}

fn open_draft(st: &ServerState, sid: &str) -> Result<Option<String>> {
    let store = &st.app.store;
    let ours = pc::of(store, sid)?.is_some_and(|c| c.state == pc::State::Open && c.own == Some(Own::Change));
    if !ours || store.waits_for_approval(sid)? || crate::pull_request::of(store, sid)?.is_some() {
        return Ok(None);
    }
    // The check Heron set for this work, not one that was put in its place.
    let passed = |r: done_check::Receipt| r.outcome == Outcome::Passed && r.command == own_change::CHECK;
    if done_check::chosen(store, sid).is_none_or(|c| c.command != own_change::CHECK) || !done_check::last(store, sid).is_some_and(passed) {
        return Ok(None);
    }
    let seen = pc::unpublished_from_start(store, sid)?;
    if seen.files.is_empty() {
        return Ok(None);
    }
    if let Some(why) = crate::pull_request::must_be_seen(&seen.files, &seen.patch) {
        anyhow::bail!("{why}. Look at the changes, then publish them yourself.");
    }
    let title = store.session_title(sid).trim_start_matches("✦ ").to_string();
    pc::commit(store, sid, &seen.tree, &title)?;
    let body = format!("Heron wrote this change to its own code after its owner approved the plan. `{}` passed on their computer. Nobody has read it yet.\n\nOpened by Heron {}.", own_change::CHECK, env!("CARGO_PKG_VERSION"));
    let done = pc::publish(store, sid, &seen.tree, &title, &body)?;
    match (done.url, done.note) {
        (Some(url), _) => Ok(Some(url)),
        (None, note) => anyhow::bail!(note.unwrap_or_else(|| "GitHub gave no address for it.".into())),
    }
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/evolution/code", get(show).post(set))
}
