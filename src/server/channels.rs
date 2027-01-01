//! Telegram credentials. Replacement and removal share one lock.

use super::*;

// Credential replacement and removal must be one serialized transition. The
// Tokio mutex covers handlers in this process; the home-scoped file lock below
// also serializes separate `heron serve` processes sharing the same HERON_HOME.
// Keep the lock file in place: unlinking a locked inode can let another process
// lock a new inode while the first process still holds the old one.
pub(super) static TELEGRAM_CREDENTIAL_TRANSITION: tokio::sync::Mutex<()> =
    tokio::sync::Mutex::const_new(());

pub(super) fn open_telegram_credential_transition_lock(home: std::path::PathBuf) -> Result<std::fs::File> {
    std::fs::create_dir_all(&home)?;
    let home = std::fs::canonicalize(home)?;
    let path = home.join("telegram-credential-transition.lock");
    let mut options = std::fs::OpenOptions::new();
    options.read(true).write(true).create(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    }
    // File locks are released by the OS when this handle is dropped or the
    // process exits. This is deliberately blocking and is only called via
    // spawn_blocking from an async request handler.
    file.lock()?;
    Ok(file)
}

pub(super) async fn acquire_telegram_credential_transition_lock(
    home: std::path::PathBuf,
) -> Result<std::fs::File> {
    tokio::task::spawn_blocking(move || open_telegram_credential_transition_lock(home)).await?
}

pub(super) async fn get_telegram(State(st): super::S) -> super::ApiResult {
    let configured = st.app.cfg().vault_only_secret_present("telegram_token");
    let paired = crate::telegram::paired_chat(&st.app).is_some();
    let code = (configured && !paired).then(|| crate::telegram::show_pairing_code(&st.app));
    Ok(Json(json!({
        "configured": configured,
        "link": configured.then(|| crate::telegram::bot_link(&st.app, code.as_deref())).flatten(),
        "paired": paired,
        "rebind_pending": crate::telegram::rebind_pending(&st.app),
        "code": code,
    })))
}

pub(super) async fn set_telegram(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let token = b.get("token").and_then(|t| t.as_str()).map(str::trim).unwrap_or("");
    if b.get("confirm").and_then(|v| v.as_bool()) == Some(true) && token.is_empty() {
        if !crate::telegram::confirm_rebind(&st.app)? {
            return Err(super::bad("Nothing is waiting to pair. Send the code from this screen again from your phone."));
        }
        return get_telegram(State(st)).await;
    }
    // Telegram bot tokens look like 123456789:AA...; reject anything else before it is stored or used in a URL.
    let valid = token.split_once(':').map(|(id, key)| !id.is_empty() && id.chars().all(|c| c.is_ascii_digit()) && key.len() >= 20 && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')).unwrap_or(false);
    if !valid {
        return Err(super::bad("That does not look like a bot token. Create a bot with @BotFather in Telegram and paste the token it gives you."));
    }
    // Serialize the complete credential transition, including verification,
    // so a concurrent DELETE cannot remove a token installed by this POST.
    let _transition = TELEGRAM_CREDENTIAL_TRANSITION.lock().await;
    let cfg = st.app.cfg();
    cfg.ensure_home()?;
    let _interprocess_transition =
        acquire_telegram_credential_transition_lock(cfg.home.clone()).await?;
    // A saved token that cannot be read is not "no token": taking it as one would revoke the pairing
    // below. A token an older build saved under an alias spelling of the home counts as saved.
    let old_token = cfg.secret_checked("telegram_token")?;
    let replacing = old_token.as_deref() != Some(token);
    // A wrong or revoked token would otherwise unpair the phone and leave a gateway that never connects.
    let bot = match replacing {
        true => Some(crate::telegram::verify_token(&cfg.telegram.api_base, token).await.map_err(|msg| super::bad(&msg))?),
        false => None,
    };
    if !cfg!(any(target_os = "macos", windows)) {
        return Err(super::ApiError(StatusCode::NOT_IMPLEMENTED,
            "Telegram bot credentials require a verified native vault; Linux is not yet supported.".into()));
    }
    if replacing {
        // Cursor initialization is a safe preflight. If SQLite cannot persist
        // it, preserve the current pairing and leave the running gateway alone.
        crate::telegram::preflight_token_replacement(&st.app, token)?;
        crate::telegram::stop(&st.app);
        // A gateway in another Heron process sharing this home stops on its next poll.
        if let Err(err) = crate::telegram::bump_generation(&st.app) {
            crate::telegram::spawn_if_configured(&st.app);
            return Err(err.into());
        }
        // The durable pairing revocation must commit before the credential can change.
        // If it fails, leave the old token/pairing intact and restart the old gateway.
        if let Err(err) = crate::telegram::unpair(&st.app) {
            crate::telegram::spawn_if_configured(&st.app);
            return Err(err.into());
        }
        // No plaintext-file fallback is permitted for bot credentials.
        if let Err(err) = cfg.store_vault_only_secret("telegram_token", token) {
            // The pairing is already revoked. The old token stays configured, so the old bot
            // restarts unpaired and Settings shows a new pairing code.
            crate::telegram::spawn_if_configured(&st.app);
            return Err(err.into());
        }
        // A second process may have started with the old token after the first
        // generation bump but before the vault write. Fence that gateway too.
        if let Err(err) = crate::telegram::bump_generation(&st.app) {
            // The new credential is already installed. Start it, while production
            // gateways independently verify their captured token against the vault;
            // stale processes therefore exit even if the generation write failed.
            crate::telegram::spawn_if_configured(&st.app);
            return Err(err.into());
        }
    } else {
        // Re-saving the same verified token does not revoke the existing pairing.
        cfg.store_vault_only_secret("telegram_token", token)?;
    }
    if let Some(bot) = bot {
        crate::telegram::remember_bot(&st.app, &bot)?;
    }
    // Restarts the connection, so a replaced token is the one in use and there is only ever one reader.
    crate::telegram::spawn_if_configured(&st.app);
    get_telegram(State(st)).await
}

pub(super) async fn remove_telegram(State(st): super::S) -> super::ApiResult {
    let _transition = TELEGRAM_CREDENTIAL_TRANSITION.lock().await;
    let cfg = st.app.cfg();
    cfg.ensure_home()?;
    let _interprocess_transition =
        acquire_telegram_credential_transition_lock(cfg.home.clone()).await?;
    crate::telegram::stop(&st.app);
    if let Err(err) = crate::telegram::bump_generation(&st.app) {
        crate::telegram::spawn_if_configured(&st.app);
        return Err(err.into());
    }
    // Revocation must commit before the token is erased. On failure, preserve the
    // configured credential and restart the previous (still-paired) gateway.
    if let Err(err) = crate::telegram::unpair(&st.app) {
        crate::telegram::spawn_if_configured(&st.app);
        return Err(err.into());
    }
    // Remove the legacy plaintext copy first. If the file is damaged or cannot
    // be rewritten, keep the native credential so the gateway can recover. From
    // here on the pairing is already revoked: a failure restarts the bot unpaired.
    if let Err(err) = cfg.clear_legacy_secret("telegram_token") {
        crate::telegram::spawn_if_configured(&st.app);
        return Err(err.into());
    }
    if let Err(err) = cfg.delete_vault_only_secret("telegram_token") {
        crate::telegram::spawn_if_configured(&st.app);
        return Err(err.into());
    }
    // Invalidate a gateway that may have captured the old credential between
    // the initial stop signal and successful vault/fallback removal.
    if let Err(err) = crate::telegram::bump_generation(&st.app) {
        // The vault item is gone. Stale gateways also verify the configured
        // token on every poll and will stop even if this final fence cannot persist.
        return Err(err.into());
    }
    Ok(Json(json!({"configured": false, "paired": false})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/telegram", get(get_telegram).post(set_telegram).delete(remove_telegram))
}
