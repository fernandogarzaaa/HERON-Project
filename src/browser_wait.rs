//! A run waiting for the owner in the browser: a CAPTCHA, a two-factor code, a passkey, or a
//! sign-in that Heron must not do itself.
//!
//! Heron recognises these pages from the page's address and markup only. It never solves a
//! challenge, never reads an image, and never types a code. The run that met the page hands the
//! window to the owner and waits in its own tool call; other runs and the rest of Heron carry on.
//! The wait ends when the owner hands the window back, or when the page has moved on past the
//! challenge for a few seconds. Ending the wait approves nothing and clears no taint: every later
//! action asks exactly as it would have.

use serde::{Deserialize, Serialize};
use std::sync::OnceLock;
use std::time::Duration;
use tokio::sync::watch;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WaitReason {
    Captcha,
    TwoFactor,
    Passkey,
    SignIn,
}

impl WaitReason {
    pub fn parse(raw: &str) -> Option<WaitReason> {
        match raw.trim() {
            "captcha" => Some(WaitReason::Captcha),
            "two_factor" | "2fa" => Some(WaitReason::TwoFactor),
            "passkey" => Some(WaitReason::Passkey),
            "sign_in" => Some(WaitReason::SignIn),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            WaitReason::Captcha => "captcha",
            WaitReason::TwoFactor => "two_factor",
            WaitReason::Passkey => "passkey",
            WaitReason::SignIn => "sign_in",
        }
    }

    /// For the owner: "a CAPTCHA", "a two-factor code", …
    pub fn label(self) -> &'static str {
        match self {
            WaitReason::Captcha => "a CAPTCHA",
            WaitReason::TwoFactor => "a two-factor code",
            WaitReason::Passkey => "a passkey or security key",
            WaitReason::SignIn => "a sign-in",
        }
    }
}

/// The run that is waiting, for the app's card and notification. No page content.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct WaitingForOwner {
    pub session_id: String,
    pub reason: WaitReason,
    /// The host of the page, such as `github.com`.
    pub site: String,
    pub since: i64,
}

fn state() -> &'static watch::Sender<Option<WaitingForOwner>> {
    static STATE: OnceLock<watch::Sender<Option<WaitingForOwner>>> = OnceLock::new();
    STATE.get_or_init(|| watch::channel(None).0)
}

/// Who is waiting now, if anyone.
pub fn current() -> Option<WaitingForOwner> {
    state().borrow().clone()
}

/// Changes to the waiting state, for the app's card and notification.
pub fn subscribe() -> watch::Receiver<Option<WaitingForOwner>> {
    state().subscribe()
}

pub(crate) fn begin(w: WaitingForOwner) {
    state().send_replace(Some(w));
}

/// End the wait for `session_id`. Another run's wait is left alone.
pub(crate) fn end(session_id: &str) {
    state().send_if_modified(|s| {
        if s.as_ref().is_some_and(|w| w.session_id == session_id) {
            *s = None;
            true
        } else {
            false
        }
    });
}

// ---------------- recognising a challenge ----------------

/// What the page shows, gathered by [`DETECT`]. Addresses and markup only; no field values.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct Signals {
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub title: String,
    /// Addresses of the page's frames.
    #[serde(default)]
    pub frames: Vec<String>,
    /// A CAPTCHA widget's markup (`.g-recaptcha`, `.h-captcha`, `.cf-turnstile`, `[data-sitekey]`).
    #[serde(default)]
    pub captcha_widget: bool,
    #[serde(default)]
    pub password: bool,
    /// A one-time-code field (`autocomplete=one-time-code`, or a name like otp, totp, mfa).
    #[serde(default)]
    pub code_field: bool,
    /// A field asking for a passkey (`autocomplete` with `webauthn`).
    #[serde(default)]
    pub webauthn_field: bool,
    /// The start of the page's visible text, lower case, for a few fixed phrases.
    #[serde(default)]
    pub text: String,
    /// A field for a user name or email address, as the first step of many sign-ins has.
    #[serde(default)]
    pub name_field: bool,
    /// The address Heron had opened before the page asked for the owner. Not from the page.
    #[serde(skip)]
    pub asked: String,
}

/// Gather [`Signals`]. It reads no field's value.
pub const DETECT: &str = r#"(() => {
  const shown = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const inputs = [...document.querySelectorAll('input')].filter(shown);
  const named = el => ((el.name || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('aria-label') || '')).toLowerCase();
  const code = inputs.some(el => (el.getAttribute('autocomplete') || '').toLowerCase() === 'one-time-code' || /\b(otp|totp|mfa|2fa|one[-_ ]?time|verification[-_ ]?code|security[-_ ]?code|auth[-_ ]?code|two[-_ ]?factor)\b/.test(named(el)));
  return JSON.stringify({
    url: location.href,
    title: (document.title || '').slice(0, 200),
    frames: [...document.querySelectorAll('iframe')].slice(0, 30).map(f => f.src || ''),
    captcha_widget: !!document.querySelector('.g-recaptcha, .h-captcha, .cf-turnstile, [data-sitekey], #challenge-form, #cf-challenge-running'),
    password: inputs.some(el => el.type === 'password'),
    code_field: code,
    name_field: inputs.some(el => /\b(username|email)\b/.test((el.getAttribute('autocomplete') || '').toLowerCase()) || /\b(user[-_ ]?name|user[-_ ]?id|login|identifier|email|account)\b/.test(named(el))),
    webauthn_field: inputs.some(el => (el.getAttribute('autocomplete') || '').toLowerCase().includes('webauthn')),
    text: ((document.body && document.body.innerText) || '').slice(0, 3000).toLowerCase(),
  });
})()"#;

const CAPTCHA_FRAMES: &[&str] = &["google.com/recaptcha", "recaptcha.net", "hcaptcha.com", "challenges.cloudflare.com", "arkoselabs.com", "funcaptcha.com", "captcha-delivery.com"];
const TWO_FACTOR_PHRASES: &[&str] = &["two-factor", "two factor", "2-step verification", "verification code", "authenticator app", "enter the code", "one-time code", "security code"];
const PASSKEY_PHRASES: &[&str] = &["passkey", "security key", "use your fingerprint", "touch id", "windows hello"];

/// Which challenge the page shows, if one. Markup and address first; a phrase alone counts only
/// for a passkey or a code, never for a CAPTCHA.
pub fn classify(s: &Signals) -> Option<WaitReason> {
    let url = s.url.to_ascii_lowercase();
    let path = url::Url::parse(&url).map(|u| u.path().to_string()).unwrap_or_default();
    let title = s.title.to_ascii_lowercase();
    if s.captcha_widget || s.frames.iter().any(|f| CAPTCHA_FRAMES.iter().any(|c| f.to_ascii_lowercase().contains(c))) || path.contains("/captcha") || url.contains("/cdn-cgi/challenge-platform") || title == "just a moment..." {
        return Some(WaitReason::Captcha);
    }
    if s.code_field || ["/two-factor", "/2fa", "/mfa", "/otp", "/totp"].iter().any(|p| path.contains(p)) {
        return Some(WaitReason::TwoFactor);
    }
    if s.webauthn_field || (!s.password && PASSKEY_PHRASES.iter().any(|p| s.text.contains(p))) || path.contains("/webauthn") || path.contains("/passkey") {
        return Some(WaitReason::Passkey);
    }
    if !s.password && TWO_FACTOR_PHRASES.iter().any(|p| s.text.contains(p)) && s.text.contains("code") {
        return Some(WaitReason::TwoFactor);
    }
    if s.password {
        return Some(WaitReason::SignIn);
    }
    None
}

fn without_fragment(url: &str) -> &str {
    url.split('#').next().unwrap_or(url)
}

/// The page has moved on past the challenge: a new address on the site Heron was asked to open, with no
/// challenge and no step of a sign-in on it. Anywhere else the owner may still be busy, and hands back.
pub fn moved_on(start: &Signals, now: &Signals) -> bool {
    let home = if start.asked.is_empty() { &start.url } else { &start.asked };
    without_fragment(&now.url) != without_fragment(&start.url)
        && (now.url.starts_with("https://") || now.url.starts_with("http://"))
        && site(&now.url).is_some_and(|now| site(home).as_ref() == Some(&now))
        && classify(now).is_none()
        && !(now.name_field && signing_in(&now.url))
}

/// The site an address belongs to: the name its owner registered (`example.co.uk`, `ada.github.io`), or an IP
/// address as it is.
fn site(url: &str) -> Option<String> {
    let url = url::Url::parse(url).ok()?;
    match url.host()? {
        url::Host::Domain(host) => {
            let host = host.trim_end_matches('.');
            Some(psl::domain_str(host).unwrap_or(host).to_string())
        }
        ip => Some(ip.to_string()),
    }
}

/// Whether the address reads like a sign-in page's.
fn signing_in(url: &str) -> bool {
    let url = url.to_ascii_lowercase();
    ["login", "log-in", "signin", "sign-in", "sign_in", "logon", "auth", "sso", "session", "account", "identif"].iter().any(|word| url.contains(word))
}

/// How a wait ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Resume {
    /// The owner pressed "Hand back to Heron".
    HandedBack,
    /// The page moved on past the challenge and stayed there.
    MovedOn,
    /// Nobody finished in time. The window stays with the owner.
    TimedOut,
}

/// Polls in a row the page must have moved on for before the run resumes, so a page that passes
/// through on its way to another step does not end the wait.
pub const STEADY_POLLS: u32 = 5;

/// Wait until the owner hands back, the page moves on, or `limit` passes. `owner_has` says whether
/// the owner still holds the window; `peek` reads the page's signals without driving it.
pub async fn wait<O, P, F>(start: &Signals, owner_has: O, mut peek: P, poll: Duration, limit: Duration) -> Resume
where
    O: Fn() -> bool,
    P: FnMut() -> F,
    F: std::future::Future<Output = Option<Signals>>,
{
    let began = tokio::time::Instant::now();
    let mut steady = 0;
    loop {
        if !owner_has() {
            return Resume::HandedBack;
        }
        if began.elapsed() >= limit {
            return Resume::TimedOut;
        }
        match peek().await {
            Some(now) if moved_on(start, &now) => {
                steady += 1;
                if steady >= STEADY_POLLS {
                    return Resume::MovedOn;
                }
            }
            _ => steady = 0,
        }
        tokio::time::sleep(poll).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::Arc;

    fn page(url: &str) -> Signals {
        Signals { url: url.into(), ..Default::default() }
    }

    #[test]
    fn challenges_are_recognised_from_markup_and_address() {
        let recaptcha = Signals { frames: vec!["https://www.google.com/recaptcha/api2/anchor?k=x".into()], ..page("https://shop.example/login") };
        assert_eq!(classify(&recaptcha), Some(WaitReason::Captcha));
        assert_eq!(classify(&Signals { captcha_widget: true, ..page("https://a.example/") }), Some(WaitReason::Captcha));
        assert_eq!(classify(&Signals { title: "Just a moment...".into(), ..page("https://a.example/") }), Some(WaitReason::Captcha));
        assert_eq!(classify(&Signals { code_field: true, ..page("https://github.com/sessions/verified-device") }), Some(WaitReason::TwoFactor));
        assert_eq!(classify(&page("https://github.com/sessions/two-factor/app")), Some(WaitReason::TwoFactor));
        assert_eq!(classify(&Signals { text: "enter the code from your authenticator app".into(), ..page("https://a.example/check") }), Some(WaitReason::TwoFactor));
        assert_eq!(classify(&Signals { webauthn_field: true, password: true, ..page("https://a.example/login") }), Some(WaitReason::Passkey));
        assert_eq!(classify(&Signals { text: "use a passkey to sign in".into(), ..page("https://a.example/login") }), Some(WaitReason::Passkey));
        assert_eq!(classify(&Signals { password: true, ..page("https://a.example/login") }), Some(WaitReason::SignIn));
        // A login form that merely mentions passkeys is still a sign-in, and an ordinary page is nothing.
        assert_eq!(classify(&Signals { password: true, text: "or sign in with a passkey".into(), ..page("https://a.example/login") }), Some(WaitReason::SignIn));
        assert_eq!(classify(&Signals { text: "our blog: captcha history".into(), ..page("https://a.example/blog") }), None);
        assert_eq!(classify(&page("https://a.example/dashboard")), None);
    }

    #[test]
    fn moving_on_needs_a_new_address_with_no_challenge() {
        let start = Signals { code_field: true, ..page("https://github.com/sessions/two-factor") };
        assert!(!moved_on(&start, &start));
        assert!(!moved_on(&start, &page("https://github.com/sessions/two-factor#retry")));
        assert!(!moved_on(&start, &Signals { password: true, ..page("https://github.com/login") }));
        assert!(!moved_on(&start, &page("about:blank")));
        assert!(moved_on(&start, &page("https://github.com/")));
        assert!(!moved_on(&start, &page("https://app.example/callback?code=1")), "another site: the owner may still be busy");
        assert!(!moved_on(&start, &Signals { name_field: true, ..page("https://github.com/login/other") }), "the first step of a sign-in");
        assert!(moved_on(&start, &Signals { name_field: true, ..page("https://github.com/settings") }));
        // A sign-in on another site ends back where Heron was asked to go.
        let sso = Signals { password: true, asked: "https://shop.example.com/cart".into(), ..page("https://accounts.id.example/step") };
        assert!(!moved_on(&sso, &page("https://accounts.id.example/welcome")) && moved_on(&sso, &page("https://www.example.com/cart")));
        // Strangers can share the end of a name.
        for (asked, other, own) in [("https://shop.co.uk/cart", "https://id.co.uk/welcome", "https://www.shop.co.uk/cart"), ("https://ada.github.io/", "https://bob.github.io/home", "https://ada.github.io/home")] {
            let start = Signals { password: true, asked: asked.into(), ..page("https://accounts.id.example/step") };
            assert!(!moved_on(&start, &page(other)) && moved_on(&start, &page(own)), "{asked}");
        }
    }

    #[tokio::test]
    async fn the_wait_ends_on_hand_back_on_a_steady_new_page_or_on_time() {
        let start = Signals { captcha_widget: true, ..page("https://a.example/login") };
        let tick = Duration::from_millis(1);
        // The owner hands back.
        let owner = Arc::new(AtomicBool::new(true));
        let polls = Arc::new(AtomicUsize::new(0));
        let (o, p) = (owner.clone(), polls.clone());
        let got = wait(&start, move || o.load(Ordering::SeqCst), move || {
            let (owner, polls) = (owner.clone(), p.clone());
            async move {
                if polls.fetch_add(1, Ordering::SeqCst) == 2 {
                    owner.store(false, Ordering::SeqCst);
                }
                Some(Signals { captcha_widget: true, ..page("https://a.example/login") })
            }
        }, tick, Duration::from_secs(5)).await;
        assert_eq!(got, Resume::HandedBack);
        // The page passes through a new address once, then settles on one.
        let seq = Arc::new(std::sync::Mutex::new(vec!["https://a.example/dash", "https://a.example/login", "https://a.example/dash"]));
        let got = wait(&start, || true, move || {
            let seq = seq.clone();
            async move {
                let mut s = seq.lock().unwrap();
                let url = if s.is_empty() { "https://a.example/dash" } else { s.remove(0) };
                Some(if url.ends_with("/login") { Signals { password: true, ..page(url) } } else { page(url) })
            }
        }, tick, Duration::from_secs(5)).await;
        assert_eq!(got, Resume::MovedOn);
        // Still on the challenge: the wait gives up and the owner keeps the window.
        let got = wait(&start, || true, || async { Some(Signals { captcha_widget: true, ..page("https://a.example/login") }) }, tick, Duration::from_millis(20)).await;
        assert_eq!(got, Resume::TimedOut);
    }

    #[test]
    fn only_the_waiting_run_clears_its_wait() {
        begin(WaitingForOwner { session_id: "run-a".into(), reason: WaitReason::TwoFactor, site: "github.com".into(), since: 1 });
        let rx = subscribe();
        end("run-b");
        assert_eq!(current().map(|w| w.session_id), Some("run-a".into()));
        assert!(!rx.has_changed().unwrap());
        end("run-a");
        assert!(current().is_none());
        assert!(rx.has_changed().unwrap());
        assert_eq!(WaitReason::parse("two_factor"), Some(WaitReason::TwoFactor));
        assert_eq!(WaitReason::parse("solve it"), None);
    }
}
