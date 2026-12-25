//! One encrypted file that carries Heron to another computer (`backup_file`): make it, look at it, set
//! it ready for the next start, and say how that went. This computer only, like every route the phone
//! package is not given. The password is used and forgotten: no answer, error or log holds it.

use super::*;
use crate::backup_file as bf;
use std::path::PathBuf;
use zeroize::Zeroizing;

/// The path and the password, taken by hand: an error about the request must not repeat them.
fn file_and_password(b: &mut Value) -> std::result::Result<(PathBuf, Zeroizing<String>), ApiError> {
    let mut text = |key: &str| match b.get_mut(key).map(Value::take) {
        Some(Value::String(s)) if !s.is_empty() => Some(s),
        _ => None,
    };
    let password = text("password").map(Zeroizing::new).ok_or_else(|| bad("Give the password of the backup."))?;
    let path = text("path").map(PathBuf::from).filter(|p| p.is_absolute()).ok_or_else(|| bad("Give the whole path of the backup file."))?;
    Ok((path, password))
}

/// Making the key takes a moment and the data can be large, so this never runs on the server's own
/// threads.
async fn with_file(st: Arc<ServerState>, mut b: Value, work: impl FnOnce(&App, &std::path::Path, &str) -> Result<Value> + Send + 'static) -> Response {
    let (path, password) = match file_and_password(&mut b) {
        Ok(given) => given,
        Err(e) => return e.into_response(),
    };
    let done = tokio::task::spawn_blocking(move || work(&st.app, &path, &password)).await;
    let e = match done {
        Ok(Ok(answer)) => return Json(answer).into_response(),
        Ok(Err(e)) => e,
        Err(_) => anyhow::anyhow!("Heron hit an internal error."),
    };
    let code = if bf::is_wrong_password(&e) { "wrong_password" } else { "refused" };
    (StatusCode::BAD_REQUEST, Json(json!({"error": code, "message": format!("{e:#}")}))).into_response()
}

async fn status(State(st): super::S) -> super::ApiResult {
    let home = &st.app.cfg().home;
    Ok(Json(json!({
        "last_made": bf::last_made(&st.app.store), "left_out": bf::LEFT_OUT, "extension": bf::EXTENSION, "min_password": bf::MIN_PASSWORD,
        "pending": bf::is_pending(home), "report": bf::last_report(home),
    })))
}

async fn make(State(st): super::S, Json(b): Json<Value>) -> Response {
    with_file(st, b, |app, path, password| {
        let manifest = bf::create(&app.cfg(), &app.store, path, password)?;
        app.store.audit("", "backup", &path.display().to_string(), "allowed", "saved an encrypted backup to move to another computer");
        Ok(json!({"path": path, "manifest": manifest, "left_out": bf::LEFT_OUT}))
    })
    .await
}

async fn look(State(st): super::S, Json(b): Json<Value>) -> Response {
    with_file(st, b, |_, path, password| Ok(json!({"manifest": bf::look(path, password)?, "left_out": bf::LEFT_OUT}))).await
}

/// Set ready. It takes the place of what is here when Heron starts next.
async fn restore(State(st): super::S, Json(b): Json<Value>) -> Response {
    with_file(st, b, |app, path, password| {
        let manifest = bf::prepare(&app.cfg(), path, password)?;
        app.store.audit("", "restore", &path.display().to_string(), "allowed", "prepared a backup to restore at the next start");
        Ok(json!({"manifest": manifest, "restart_needed": true}))
    })
    .await
}

async fn cancel(State(st): super::S) -> super::ApiResult {
    bf::cancel(&st.app.cfg().home)?;
    Ok(Json(json!({"pending": false})))
}

async fn forget_report(State(st): super::S) -> super::ApiResult {
    bf::forget_report(&st.app.cfg().home);
    Ok(Json(json!({"report": null})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/move-backup", get(status).post(make))
        .route("/move-backup/look", post(look))
        .route("/move-backup/restore", post(restore).delete(cancel))
        .route("/move-backup/report", axum::routing::delete(forget_report))
}
