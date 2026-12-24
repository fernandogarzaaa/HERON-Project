//! Which addresses belong to one owner, as far as a host name tells.

/// Endings under which anyone can have a name: `a.netlify.app` and `b.netlify.app` are strangers.
/// The list cannot be complete, so nothing is allowed because of it: a sign-in on another host than an
/// unlisted app's own is always shown to the owner first (`Hub::check_sign_in`).
const SHARED: &[&str] = &[
    "amazonaws.com", "appspot.com", "azurecontainerapps.io", "azurewebsites.net", "bubbleapps.io", "cloudfront.net", "deno.dev", "firebaseapp.com", "fly.dev", "github.io", "gitlab.io", "glitch.me", "herokuapp.com",
    "hf.space", "lovable.app", "netlify.app", "ngrok.app", "ngrok.io", "ngrok-free.app", "onrender.com", "pages.dev", "railway.app", "render.com", "replit.app", "replit.dev", "run.app", "supabase.co", "surge.sh",
    "trycloudflare.com", "vercel.app", "web.app", "workers.dev",
];

/// The part of a host name its owner registered: `notion.com` for `mcp.notion.com`.
pub fn of(host: &str) -> String {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    let labels: Vec<&str> = host.split('.').collect();
    if labels.len() < 3 || host.parse::<std::net::IpAddr>().is_ok() {
        return host;
    }
    let last = |n: usize| labels[labels.len() - n..].join(".");
    // `co.uk`, `com.au` and the like.
    let national = labels[labels.len() - 1].len() == 2 && labels[labels.len() - 2].len() <= 3;
    match SHARED.iter().find(|end| host.ends_with(&format!(".{end}"))) {
        Some(end) => last((end.split('.').count() + 1).min(labels.len())),
        None if national => last(3),
        None => last(2),
    }
}

/// The site of an address. On this computer each port is a service of its own.
pub fn of_url(raw: &str) -> Option<String> {
    let url = url::Url::parse(raw).ok()?;
    if crate::mcp::is_loopback(&url) {
        return Some(url.origin().ascii_serialization());
    }
    url.host_str().map(of)
}

/// The host of an address as the owner is shown it, with the port for this computer.
pub fn host(url: &url::Url) -> String {
    let host = url.host_str().unwrap_or_default();
    match url.port() {
        Some(port) => format!("{host}:{port}"),
        None => host.to_string(),
    }
}

/// Whether a name uses letters that pass for Latin ones beside real Latin ones, as in `Nоtion` with a
/// Cyrillic о.
pub fn mixes_look_alikes(name: &str) -> bool {
    // Greek, Cyrillic, Armenian and Cherokee have such letters. Japanese or Arabic beside Latin is fine.
    let passes = |c: char| matches!(c, '\u{370}'..='\u{3ff}' | '\u{400}'..='\u{58f}' | '\u{13a0}'..='\u{13ff}' | '\u{1d00}'..='\u{1dbf}' | '\u{1f00}'..='\u{1fff}' | '\u{2c80}'..='\u{2cff}' | '\u{a640}'..='\u{a69f}' | '\u{ab30}'..='\u{abbf}' | '\u{ff00}'..='\u{ff5e}' | '\u{1d400}'..='\u{1d7ff}');
    name.chars().any(passes) && name.chars().any(|c| c.is_ascii_alphabetic())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_name_in_two_alphabets_that_look_alike_is_noticed() {
        for (name, mixed) in [("N\u{43e}tion", true), ("Notion", false), ("Нотион", false), ("Notion 日本", false), ("Café", false)] {
            assert_eq!(mixes_look_alikes(name), mixed, "{name}");
        }
    }

    #[test]
    fn a_site_is_what_one_owner_registered() {
        for (host, site) in [
            ("mcp.notion.com", "notion.com"),
            ("Auth.Monday.com.", "monday.com"),
            ("notion.com", "notion.com"),
            ("a.b.example.co.uk", "example.co.uk"),
            ("evil.netlify.app", "evil.netlify.app"),
            ("x.evil.netlify.app", "evil.netlify.app"),
            ("notion.com.evil.example", "evil.example"),
            ("93.184.216.34", "93.184.216.34"),
        ] {
            assert_eq!(of(host), site, "{host}");
        }
        assert_ne!(of_url("http://127.0.0.1:1/x"), of_url("http://127.0.0.1:2/x"));
    }
}
