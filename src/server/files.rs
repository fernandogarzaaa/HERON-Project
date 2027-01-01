//! My files: the folders an agent may answer from, what was left out of them, and showing a source
//! in its folder. This computer only, like every route the phone package is not given.

use super::*;
use crate::my_files::{index::Counts, sync, Index};

/// The most left-out files listed. The count is always the full one.
const LISTED: usize = 200;

/// Add a folder to the settings. Nothing is read yet.
pub(super) fn add_folder(app: &App, raw: &str) -> std::result::Result<(), super::ApiError> {
    let folder = crate::permissions::resolve_path(&app.workspace, raw);
    if let Some(why) = sync::refusal(&folder, &app.workspace, &app.cfg()) {
        return Err(super::bad(why));
    }
    let Some(folder) = folder.to_str().map(str::to_string) else {
        return Err(super::bad("Heron can't use a folder whose name isn't ordinary text. Rename it and try again."));
    };
    if !Index::open(&app.cfg().home)?.bind_folder(&folder, std::path::Path::new(&folder))? {
        return Err(super::bad("The folder now points somewhere else. Remove it and choose the folder again."));
    }
    app.update_config(ConfigChange::edit(|c| {
        if !c.sources.folders.contains(&folder) {
            c.sources.folders.push(folder.clone());
        }
    }))?;
    Ok(())
}

/// Bring the index up to date, whether or not anyone waits for it.
pub(super) fn read_folders(app: &Arc<App>) -> tokio::task::JoinHandle<anyhow::Result<usize>> {
    let app = app.clone();
    tokio::spawn(async move {
        let done = sync::run_for(&app).await;
        if let Err(e) = &done {
            eprintln!("HERON: reading your files stopped: {e:#}");
        }
        done
    })
}

fn folder_counts(index: Option<&Index>, path: &str) -> anyhow::Result<(bool, Counts)> {
    let found = sync::folder_found(index, std::path::Path::new(path))?;
    let counts = match index {
        Some(i) if found => i.counts(path)?,
        _ => Counts { incomplete: true, ..Counts::default() },
    };
    Ok((found, counts))
}

pub(super) async fn source_summary(app: &App) -> Value {
    let cfg = app.cfg();
    let disconnected = || json!({"connected": false, "folders": [], "indexed": 0, "left_out": 0, "learned": 0});
    if cfg.sources.folders.is_empty() {
        return disconnected();
    }
    let reading = sync::progress(&cfg.home).is_some();
    let selected = cfg.clone();
    static CHECKS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(4);
    let check = async {
        let permit = CHECKS.acquire().await.ok()?;
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let index = Index::for_search(&selected.home).ok()??;
            let mut totals = Counts::default();
            for path in &selected.sources.folders {
                let (_, row) = folder_counts(Some(&index), path).ok()?;
                totals.files += row.files;
                totals.left_out += row.left_out;
                totals.incomplete |= row.incomplete;
            }
            Some(totals)
        })
        .await
        .ok()
        .flatten()
    };
    let counts = tokio::time::timeout(Duration::from_secs(2), check).await.unwrap_or(None);

    let current = app.cfg();
    let folders = &current.sources.folders;
    if folders.is_empty() {
        return disconnected();
    }
    let Some(counts) = counts.filter(|_| folders == &cfg.sources.folders) else {
        return json!({"connected": true, "folders": folders, "indexed": null, "scan": "unavailable"});
    };
    let scan = if reading { "reading" } else if counts.incomplete { "incomplete" } else { "complete" };
    json!({"connected": true, "folders": folders, "indexed": counts.files, "left_out": counts.left_out, "scan": scan})
}

async fn view(st: &Arc<ServerState>) -> super::ApiResult {
    let app = st.app.clone();
    let shown = tokio::task::spawn_blocking(move || -> anyhow::Result<Value> {
        let cfg = app.cfg();
        let reading = sync::progress(&cfg.home);
        let index = Index::existing(&cfg.home)?;
        let mut folders = vec![];
        let mut available = vec![];
        let (mut files, mut left_out) = (0, 0);
        for path in &cfg.sources.folders {
            let (found, counts) = folder_counts(index.as_ref(), path)?;
            if found {
                available.push(path.clone());
            }
            files += counts.files;
            left_out += counts.left_out;
            let root = std::path::Path::new(path);
            let name = root.file_name().map_or_else(|| path.clone(), |n| n.to_string_lossy().into_owned());
            let mut row = json!({"path": path, "name": name, "files": counts.files, "left_out": counts.left_out, "found": found});
            if counts.incomplete && reading.is_none() {
                row["incomplete"] = json!(true);
            }
            folders.push(row);
        }
        let in_part = index.as_ref().map(|i| i.in_part(&available, LISTED)).transpose()?.unwrap_or_default();
        let in_part: Vec<Value> = in_part.into_iter().map(|(folder, name)| json!({"folder": folder, "name": name})).collect();
        let listed = index.map(|i| i.left_out_for(Some(&available), LISTED)).transpose()?.unwrap_or_default();
        let listed: Vec<Value> = listed.into_iter().map(|(folder, name, why)| json!({"folder": folder, "name": name, "why": why})).collect();
        Ok(json!({
            "folders": folders, "files": files, "left_out": left_out, "left_out_files": listed, "in_part_files": in_part,
            "reading": reading,
            // Passages in an answer go to the model that writes it, unless that runs here. The address
            // is left from another choice when a CLI provider is in use.
            "model": super::settings::model_label(&cfg),
            "model_is_local": cfg.llm.provider == "http" && crate::llm::endpoint_is_local(&cfg.llm.base_url),
        }))
    })
    .await??;
    Ok(Json(shown))
}

async fn list(State(st): super::S) -> super::ApiResult {
    view(&st).await
}

#[derive(Deserialize)]
struct Folder {
    path: String,
}

async fn add(State(st): super::S, Json(b): Json<Folder>) -> super::ApiResult {
    if b.path.trim().is_empty() {
        return Err(super::bad("Choose a folder first."));
    }
    add_folder(&st.app, &b.path)?;
    refresh(State(st)).await
}

/// Take a folder away, and with it its passages and what conversations quoted from it.
async fn remove(State(st): super::S, Json(b): Json<Folder>) -> super::ApiResult {
    if !st.app.cfg().sources.folders.contains(&b.path) {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Heron isn't using that folder.".into()));
    }
    st.app.update_config(ConfigChange::edit(|c| c.sources.folders.retain(|f| *f != b.path)))?;
    read_folders(&st.app).await??;
    view(&st).await
}

async fn refresh(State(st): super::S) -> super::ApiResult {
    if let Ok(result) = tokio::time::timeout(Duration::from_millis(600), read_folders(&st.app)).await {
        result??;
    }
    view(&st).await
}

#[derive(Deserialize)]
struct Shown {
    session_id: String,
    mark: i64,
}

/// Show a source in its folder, for a client that cannot do that itself. It takes the mark, never a
/// path, and only shows the file: opening one would let a document run what it holds.
fn checked(app: &App, request: Shown) -> anyhow::Result<(sync::Citation, Option<String>)> {
    use sync::Citation;
    let cfg = app.cfg();
    let session = &request.session_id;
    let unavailable = || (Citation::Unavailable, None);
    let Some(index) = Index::existing(&cfg.home)? else { return Ok(unavailable()) };
    let Some(hit) = index.marked(session, request.mark)? else { return Ok(unavailable()) };
    if !crate::my_files::cite::was_cited(&index, session, request.mark, &app.store.load_messages(session)?)
        && !crate::my_files::cite::was_cited(&index, session, request.mark, &app.store.earlier_messages(session)?) {
        return Ok(unavailable());
    }
    let result = sync::check_indexed_citation(&cfg, &index, &hit);
    if !Arc::ptr_eq(&cfg, &app.cfg()) || index.marked(session, request.mark)?.as_ref() != Some(&hit) {
        return Ok(unavailable());
    }
    let path = matches!(result, Citation::Current { .. } | Citation::Moved { .. }).then_some(hit.path);
    Ok((result, path))
}

async fn citation(State(st): super::S, Json(b): Json<Shown>) -> super::ApiResult {
    let (result, _) = tokio::task::spawn_blocking(move || checked(&st.app, b)).await??;
    Ok(Json(json!(result)))
}

pub(super) fn citation_routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/files/citation", post(citation).layer(axum::extract::DefaultBodyLimit::max(4096)))
}

async fn reveal(State(st): super::S, Json(b): Json<Shown>) -> super::ApiResult {
    let gone = || super::ApiError(StatusCode::NOT_FOUND, "That file has moved or is no longer one Heron uses.".into());
    let (_, path) = tokio::task::spawn_blocking(move || checked(&st.app, b)).await??;
    let path = path.ok_or_else(gone)?;
    #[cfg(not(test))]
    show_in_folder(&path).map_err(|_| super::bad("Heron couldn't open the folder."))?;
    Ok(Json(json!({"shown": path})))
}

#[cfg(any(target_os = "macos", test))]
fn run(command: &mut std::process::Command) -> std::io::Result<()> {
    match command.status()? {
        status if status.success() => Ok(()),
        status => Err(std::io::Error::other(status.to_string())),
    }
}

#[cfg(not(test))]
fn show_in_folder(path: &str) -> std::io::Result<()> {
    #[cfg(target_os = "macos")]
    return run(std::process::Command::new("/usr/bin/open").arg("-R").arg(path));
    #[cfg(windows)]
    return std::process::Command::new("explorer").arg(format!("/select,{path}")).status().map(|_| ());
    #[cfg(not(any(target_os = "macos", windows)))]
    return open::that_detached(std::path::Path::new(path).parent().unwrap_or(std::path::Path::new("/")));
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .merge(citation_routes())
        .route("/files", get(list))
        .route("/files/folders", post(add))
        .route("/files/folders/remove", post(remove))
        .route("/files/refresh", post(refresh))
        .route("/files/reveal", post(reveal))
}

#[cfg(all(test, unix))]
mod tests {
    #[test]
    fn a_folder_that_did_not_open_is_an_error() {
        assert!(super::run(&mut std::process::Command::new("true")).is_ok());
        assert!(super::run(&mut std::process::Command::new("false")).is_err());
    }
}
