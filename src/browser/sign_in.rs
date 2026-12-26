//! `browser_sign_in`: sign in to one site with one saved login, after one yes from the owner.
//!
//! - The yes is for this login on this site and nothing else. It covers a second page of the same
//!   sign-in only on the same site, within a few seconds. Another site is another question.
//! - Heron finds the form itself. It fills only what looks like a sign-in: one password field, at most
//!   one name field, sending by POST to the same site. Anything else is left to the owner.
//! - Checking, typing and pressing happen in one step inside the page that was checked, in a world the
//!   page's scripts cannot reach. A page that moves on makes that step fail, and nothing is typed.
//! - Being signed in approves nothing after it, and what the page shows is still outside content.

use super::*;
use crate::capability_gate::{take, target_of, ActionKind};
use crate::login_broker::{self as broker, LoginRef, Origin, Refusal, VaultLogin};

pub const TOOL: &str = "browser_sign_in";
const SCRIPT: &str = include_str!("sign_in.js");
/// How long the second page of a sign-in may take to show its password field.
const SECOND_PAGE: Duration = Duration::from_secs(15);
/// Shorter secrets cannot be told apart from ordinary words, so a page that shows one back could not be cleaned.
pub(super) const SHORTEST: usize = 4;
pub(super) const TOO_SHORT: &str = "That saved password is too short for Heron to keep out of the conversation, so it was not used. The owner can sign in themselves (browser_handoff).";

#[derive(Debug, PartialEq, Eq, serde::Deserialize)]
struct Step {
    state: String,
    #[serde(default)]
    why: String,
}

fn refusal(why: &str) -> String {
    match why {
        "moved" => Refusal::PageMoved.to_string(),
        "frame" => Refusal::Frame.to_string(),
        "elsewhere" => Refusal::FormElsewhere.to_string(),
        "in_address" => "This form would put the password in the page's address, so Heron doesn't use it. The owner can sign in themselves (browser_handoff).".into(),
        "other_account" => "This page is asking for the password of another account than the saved login's. Nothing was typed.".into(),
        "confirms" => "This page looks like it asks to confirm the password for something, not to sign in, so Heron didn't fill it. Nothing was typed. The owner can do that themselves (browser_handoff).".into(),
        "ignored" => "The page did not take what Heron filled in. The owner can sign in themselves (browser_handoff).".into(),
        "changed" => "The page changed while Heron was filling it in, so it stopped before signing in. Look at the page again with browser_read.".into(),
        _ => "This doesn't look like a plain sign-in form (one password, at most one name field), so Heron didn't fill it. The owner can sign in themselves (browser_handoff).".into(),
    }
}

/// Run one step in a fresh isolated world of the page as it is now.
async fn step(b: &Live, step: &str, site: &Origin, login: Option<&VaultLogin>) -> Result<Step> {
    let username = login.map(|l| l.username.expose()).unwrap_or("");
    // Only the step that types the password is given it.
    let password = login.filter(|_| matches!(step, "password" | "second")).map(|l| l.password.expose()).unwrap_or("");
    let answer = in_own_world(b, SCRIPT, json!([step, site.as_str(), username, password])).await?;
    serde_json::from_value(answer).map_err(|_| anyhow!("the page could not be filled in"))
}

/// The owner may take the window at any moment. Nothing is typed under them.
fn still_ours() -> Result<()> {
    refuse_while_owner()
}

pub(super) fn detail(a: &Value, home: &Path) -> String {
    let site = site_arg(a);
    let entry = a.get("login").and_then(|v| v.as_str()).and_then(|v| LoginRef::parse(v).ok()).and_then(|id| broker::Registry::load(home).ok()?.get(&id).cloned());
    let asked = a.get("site").and_then(|v| v.as_str()).and_then(|v| Origin::parse(v).ok());
    match (entry, asked) {
        (Some(e), Some(origin)) if e.opens_on(&origin) => format!(
            "Sign in to {site} with \u{201c}{}\u{201d} from {}.\n\nHeron types the username and password on {origin} and presses the sign-in button, this once. It leaves a page that asks to confirm the password for something else to you. It never sees the password. Whatever it does after signing in is asked about as usual.",
            e.label,
            e.vault.source()
        ),
        (Some(e), _) => format!("Refuse: the saved login \u{201c}{}\u{201d} is for {}, not {site}. Nothing will be read or typed.", e.label, e.site.origin.host()),
        (None, _) => format!("Refuse: there is no saved login {} for {site}. Nothing will be read or typed.", login_arg(a)),
    }
}

/// Which field of a plain sign-in form for `site` the page shows first.
async fn form_on(b: &Live, site: &Origin) -> Result<String> {
    if !b.tab.opened {
        bail!("no page is open yet. Open one with browser_open first");
    }
    let now = step(b, "look", site, None).await?;
    match now.state.as_str() {
        "username" | "password" => Ok(now.state),
        "none" => bail!("There is no sign-in form on this page. Open the site's sign-in page first."),
        _ => bail!(refusal(&now.why)),
    }
}

pub(super) async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
    crate::login_fill::reject_secret_args(args).map_err(|e| anyhow!(e))?;
    let id = LoginRef::parse(arg_str(args, "login")?).map_err(|e| anyhow!(e))?;
    let site = Origin::parse(arg_str(args, "site")?).map_err(|e| anyhow!(e))?;
    let permit = take(ActionKind::Login, &target_of(TOOL, args), ctx)?;
    permit.ensure(ActionKind::Login)?;
    let entry = broker::Registry::load(&ctx.cfg.home)?.get(&id).cloned().ok_or(Refusal::UnknownLogin)?;
    if !entry.opens_on(&site) {
        bail!(Refusal::SiteMismatch);
    }
    let limit = max_chars(args);
    // The page as it is now, before the vault is asked for anything.
    with_browser(ctx, |b| {
        let site = site.clone();
        Box::pin(async move { form_on(b, &site).await })
    })
    .await?;
    // The vault can wait for the owner to unlock it. The browser is free meanwhile, for another conversation.
    let cfg = ctx.cfg.clone();
    let login = tokio::task::spawn_blocking(move || vault(&cfg).read(&entry)).await.map_err(|_| anyhow!("the login lookup stopped. Nothing was typed."))?.map_err(|e| anyhow!(e))?;
    if login.password.expose().chars().count() < SHORTEST {
        bail!(TOO_SHORT);
    }
    with_browser(ctx, move |b| {
        Box::pin(async move {
            permit.ensure(ActionKind::Login)?;
            // The page may have changed while the vault was asked.
            let state = form_on(b, &site).await?;
            {
                let mut typed = typed_secrets().lock().unwrap_or_else(|e| e.into_inner());
                typed.remember(&login.password);
                typed.remember(&login.username);
            }
            let done = fill(b, &state, &site, &login).await;
            let note = done.map_err(|e| anyhow!("{}", scrub(&format!("{e:#}"))))?;
            settle(b).await?;
            let page = look(b, limit).await?;
            Ok(format!("{note} The password is not in this reply, and signing in approved nothing else.\n{}", scrub(&page)))
        })
    })
    .await
}

/// Type and press, on this page and, when the site splits its sign-in, on the next.
async fn fill(b: &mut Live, state: &str, site: &Origin, login: &VaultLogin) -> Result<String> {
    if state == "username" {
        if login.username.is_empty() {
            bail!("This page asks for a username, and that saved login has none.");
        }
        still_ours()?;
        let done = step(b, "username", site, Some(login)).await.map_err(|_| anyhow!("The page moved on before the username was typed. Look at it again with browser_read."))?;
        match done.state.as_str() {
            "pressed" => {}
            "filled" => return Ok(format!("Filled the username on {site}. The page has no clear button for going on, so press it yourself and call this again for the password.")),
            _ => bail!(refusal(&done.why)),
        }
        if !second_page(b, site).await? {
            return Ok(format!("Filled the username on {site} and went on. No password field came up on {site}, so the password was not used."));
        }
    }
    still_ours()?;
    let done = step(b, if state == "username" { "second" } else { "password" }, site, Some(login)).await;
    match done {
        Ok(s) if s.state == "pressed" => Ok(format!("Signed in on {site} with the saved login: filled it in and pressed the button. Check the page below for whether the site accepted it.")),
        Ok(s) if s.state == "filled" => Ok(format!("Filled the saved login on {site}. The page has no clear sign-in button, so it was not sent. Press it yourself.")),
        Ok(s) => bail!(refusal(&s.why)),
        // The press can take the page away before it answers. Whether it did shows on the next look.
        Err(_) => Ok(format!("Heron was filling in the saved login on {site} when the page moved on. Check the page below for whether it is signed in.")),
    }
}

/// Wait for the password field of a two-page sign-in, on the same site only.
async fn second_page(b: &Live, site: &Origin) -> Result<bool> {
    let began = Instant::now();
    while began.elapsed() < SECOND_PAGE {
        tokio::time::sleep(Duration::from_millis(300)).await;
        still_ours()?;
        // The first page may still be there for a moment, with a passkey hint of its own.
        let mut waiting_for_page = true;
        // An error here is a page between two addresses.
        if let Ok(now) = step(b, "next", site, None).await {
            match (now.state.as_str(), now.why.as_str()) {
                ("password", _) => return Ok(true),
                ("refused", "moved") => {
                    let here = current_url(b).await.unwrap_or_default();
                    // A blank page or one still loading has no site yet.
                    if let Ok(other) = Origin::parse(&here) {
                        if other != *site {
                            return Ok(false);
                        }
                    }
                }
                ("refused", "changed") => {}
                ("refused", why) => bail!(refusal(why)),
                ("username", _) => waiting_for_page = false,
                _ => {}
            }
        }
        if waiting_for_page && signals(b).await.and_then(|s| crate::browser_wait::classify(&s)).is_some_and(|r| r != crate::browser_wait::WaitReason::SignIn) {
            return Ok(false);
        }
    }
    Ok(false)
}

#[cfg(test)]
#[path = "sign_in_tests.rs"]
mod tests;
