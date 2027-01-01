//! What a failed model call means for the person using Heron, and the one thing to do about it.
//!
//! The transports report a failure as `[model] 429 Too Many Requests from https://…: {json}`, which
//! is right for a log and wrong for a chat window. [`for_user`] puts the plain sentence first and
//! keeps the provider's own words after it, so nothing is hidden. Text it does not recognise is
//! returned unchanged: errors from the CLI providers and from Heron itself already say what to do.

use crate::util::preview;

/// Said after a failure that sending the message again can get past.
const KEPT: &str = "Nothing is lost: what Heron already did in this conversation is kept, so you can say \"continue\".";

/// What went wrong, by what the owner can do about it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Problem {
    /// The provider refused the key, or there is none.
    Key,
    /// The account behind the key has no credit or quota left.
    Credit,
    /// Too many requests for now.
    Busy,
    /// The provider does not know the model that was asked for.
    NoSuchModel,
    /// The conversation no longer fits in what the model can read.
    TooLong,
    /// The provider itself is failing or overloaded.
    Down,
    /// The service could not be reached at all.
    Unreachable,
    /// The model did not answer in time.
    Slow,
    /// The reply stopped part-way.
    CutOff,
    /// The model answered with nothing.
    Empty,
}

/// The parts of a transport's error line.
struct Parts<'a> {
    model: &'a str,
    status: Option<u16>,
    /// The address after `from`, when there is one.
    address: Option<&'a str>,
    /// Everything after the model: the provider's own words.
    rest: &'a str,
}

fn parts(raw: &str) -> Option<Parts<'_>> {
    let line = raw.strip_prefix("all models failed; last error: ").unwrap_or(raw);
    let line = line.strip_prefix('[')?;
    let (model, rest) = line.split_once("] ")?;
    if model.is_empty() || model.contains('\n') {
        return None;
    }
    let status = rest.get(..3).filter(|d| d.bytes().all(|b| b.is_ascii_digit()) && rest[3..].starts_with(' ')).and_then(|d| d.parse().ok());
    let address = status.and_then(|_| rest.split_once(" from ")).map(|(_, after)| after.split([':', ' ', '\n']).collect::<Vec<_>>()).and_then(|_| {
        let after = rest.split_once(" from ")?.1;
        let end = after.find(": ").unwrap_or(after.len());
        Some(after[..end].trim())
    });
    Some(Parts { model, status, address, rest })
}

fn has(text: &str, words: &[&str]) -> bool {
    let lower = text.to_lowercase();
    words.iter().any(|w| lower.contains(w))
}

fn classify(p: &Parts<'_>) -> Option<Problem> {
    let said = p.rest;
    // What the provider says outranks the status: OpenAI answers 429 to an empty account, and
    // several servers answer 400 to everything.
    if has(said, &["insufficient_quota", "insufficient credit", "insufficient funds", "insufficient balance", "exceeded your current quota", "credit balance is too low", "requires more credits", "payment required", "billing"]) {
        return Some(Problem::Credit);
    }
    if has(said, &["context length", "context_length", "context window", "maximum context", "prompt is too long", "too many tokens", "request too large", "input is too long"]) {
        return Some(Problem::TooLong);
    }
    if has(said, &["model_not_found", "model not found", "no endpoints found", "is not a valid model", "unknown model", "no such model"]) || (has(said, &["model"]) && has(said, &["does not exist", "not found", "not supported"]) && matches!(p.status, Some(400 | 404))) {
        return Some(Problem::NoSuchModel);
    }
    match p.status {
        Some(401 | 403) => Some(Problem::Key),
        Some(402) => Some(Problem::Credit),
        Some(404) => Some(Problem::NoSuchModel),
        Some(408 | 504) => Some(Problem::Slow),
        Some(413) => Some(Problem::TooLong),
        Some(429) => Some(Problem::Busy),
        Some(500..=599) => Some(Problem::Down),
        Some(_) => None,
        None if said.starts_with("network error:") && has(said, &["timed out", "timeout"]) => Some(Problem::Slow),
        None if said.starts_with("network error:") => Some(Problem::Unreachable),
        None if said.starts_with("the model's reply was cut off") => Some(Problem::CutOff),
        None if said.starts_with("empty response from model") => Some(Problem::Empty),
        None => None,
    }
}

/// Where a failed call was going, for a sentence: the host of an address, or the address as given.
fn host(address: &str) -> String {
    url::Url::parse(address).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_else(|| address.to_string())
}

/// The address in a `reqwest` network error (`… for url (https://host/path)`).
fn url_in(text: &str) -> Option<&str> {
    let after = text.split_once("for url (")?.1;
    Some(&after[..after.find(')')?])
}

fn on_this_computer(host: &str) -> bool {
    host == "localhost" || host == "::1" || host == "[::1]" || host.starts_with("127.") || host == "0.0.0.0" || host == "host.docker.internal"
}

fn sentence(problem: Problem, p: &Parts<'_>) -> String {
    let model = p.model;
    let place = p.address.or_else(|| url_in(p.rest)).map(host);
    match problem {
        Problem::Key => {
            let service = service(p);
            let refused = if has(p.rest, &["expired"]) { "has expired" } else { "was not accepted" };
            match found_in(p.rest) {
                // Nobody entered this key in Heron: say where it came from, or the advice to "enter it again" misleads.
                Some(var) => format!("Heron used an API key it found on this computer (the variable {var}), not one you entered, and that key {refused} at {service}. Enter the key you want Heron to use in Settings, under Model; it is then used instead."),
                None => format!("Your API key {refused} at {service}. Enter a working key in Settings, under Model (or run `heron doctor`), and check with the provider that it is still active."),
            }
        }
        Problem::Credit => "The account behind your API key is out of credit or over its quota. Add credit with the provider, or choose another model in Settings.".to_string(),
        Problem::Busy => format!("The model service is limiting how fast you can use it right now, and waiting did not clear it. Try again in a minute. {KEPT}"),
        Problem::NoSuchModel => format!("The model service does not know the model \"{model}\". Check the model's name in Settings."),
        Problem::TooLong => "This conversation has grown longer than the model can read. Start a new conversation and tell Heron what to carry on with, or choose a model that reads more.".to_string(),
        Problem::Down => format!("The model service is having problems of its own, and trying again did not get through. Try again in a few minutes, or choose another model in Settings. {KEPT}"),
        Problem::Unreachable => match place {
            Some(h) if on_this_computer(&h) => format!("Heron could not reach the model on this computer ({h}). Check that the program serving it (Ollama, LM Studio or similar) is running. {KEPT}"),
            Some(h) => format!("Heron could not reach the model service ({h}). Check the internet connection, then try again. {KEPT}"),
            None => format!("Heron could not reach the model service. Check the internet connection, then try again. {KEPT}"),
        },
        Problem::Slow => format!("The model took too long to answer. Try again, or choose a faster model in Settings. {KEPT}"),
        Problem::CutOff => format!("The connection to the model dropped in the middle of its reply, so the reply is incomplete. {KEPT}"),
        Problem::Empty => format!("The model answered with nothing, more than once. Try again, or choose another model in Settings. {KEPT}"),
    }
}

/// The company a failed call was going to, by name where Heron knows it.
fn service(p: &Parts<'_>) -> String {
    let host = p.address.or_else(|| url_in(p.rest)).map(host).unwrap_or_default().to_ascii_lowercase();
    NEEDS_KEY.iter().find(|(h, _, _)| *h == host).map(|(_, name, _)| name.to_string()).unwrap_or_else(|| "the model service".to_string())
}

const FOUND_KEY: &str = "The key came from the environment variable ";

/// The line a transport adds to a refused call when the key it sent was one Heron found in the
/// environment. Empty when the owner entered the key in the app.
pub fn found_key_line(cfg: &crate::config::Config) -> String {
    match cfg.api_key_from() {
        Some((_, crate::config::KeyFrom::Environment(var))) => format!("\n{FOUND_KEY}{var}, not from Heron's settings."),
        _ => String::new(),
    }
}

/// The variable named by [`found_key_line`], cleaned for showing.
fn found_in(text: &str) -> Option<String> {
    let after = text.split_once(FOUND_KEY)?.1;
    let var: String = after.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '_').take(64).collect();
    (!var.is_empty()).then_some(var)
}

/// For a call, where a reply is heard and the screen is small: one sentence to say aloud and one
/// short line to show, with none of the provider's own text. `None` when the failure is not a
/// model call's.
pub fn for_call(raw: &str) -> Option<(String, String)> {
    let p = parts(raw)?;
    let service = service(&p);
    let (why, then) = match classify(&p)? {
        Problem::Key if has(p.rest, &["expired"]) => (format!("the API key for {service} has expired"), "Renew the key in Heron's settings on your Mac, under Model."),
        Problem::Key => (format!("{service} did not accept the API key"), "Enter a working key in Heron's settings on your Mac, under Model."),
        Problem::Credit => (format!("the account at {service} is out of credit"), "Add credit with the provider, or choose another model in Heron's settings on your Mac."),
        Problem::Busy => ("the model service is limiting how fast I can use it".to_string(), "Try again in a minute."),
        Problem::NoSuchModel => ("the model service does not know the model I am set to use".to_string(), "Check the model's name in Heron's settings on your Mac."),
        Problem::TooLong => ("this conversation has grown longer than the model can read".to_string(), "Start a new conversation."),
        Problem::Down => ("the model service is having problems of its own".to_string(), "Try again in a few minutes."),
        Problem::Unreachable => ("I could not reach the model service".to_string(), "Check the internet connection of your Mac."),
        Problem::Slow => ("the model took too long to answer".to_string(), "Try again."),
        Problem::CutOff => ("the connection to the model dropped in the middle of my answer".to_string(), "Ask again."),
        Problem::Empty => ("the model answered with nothing".to_string(), "Try again."),
    };
    Some((format!("I can't answer right now, because {why}."), then.to_string()))
}

/// The providers that answer nothing without a key, and the variable each key is read from.
const NEEDS_KEY: [(&str, &str, &str); 3] = [("openrouter.ai", "OpenRouter", "OPENROUTER_API_KEY"), ("api.openai.com", "OpenAI", "OPENAI_API_KEY"), ("api.anthropic.com", "Anthropic", "ANTHROPIC_API_KEY")];

/// What to say instead of calling a provider that is known to refuse a call with no key. `None` for
/// any other address: a model on this computer or a private server may well need none.
pub fn no_key(base_url: &str) -> Option<String> {
    let host = url::Url::parse(base_url).ok()?.host_str()?.to_ascii_lowercase();
    let (_, name, var) = NEEDS_KEY.iter().find(|(h, _, _)| *h == host)?;
    Some(format!("No model is connected yet, so Heron has nothing to answer with. Add your {name} API key in Settings (or set {var}), or connect a different model there. `heron providers` lists the ways to connect one, and the demo works with no key at all."))
}

/// Which kind of failure this is, when it is a model call's.
pub fn problem(raw: &str) -> Option<Problem> {
    classify(&parts(raw)?)
}

/// The plain sentence for a failed model call, or `None` when the text is not one this module knows.
pub fn plain(raw: &str) -> Option<String> {
    let p = parts(raw)?;
    Some(sentence(classify(&p)?, &p))
}

/// What to show the owner for an error: the plain sentence, then the original text as the detail.
/// Anything unrecognised comes back unchanged.
pub fn for_user(raw: &str) -> String {
    match plain(raw) {
        // The transports' own hint about the key says less than the sentence above it would.
        Some(said) => format!("{said}\n\nDetails: {}", preview(raw.replace("\nCheck your API key (see `heron doctor`).", "").trim(), 500)),
        None => raw.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_kind_of_failure_is_told_apart() {
        let cases: &[(&str, Problem)] = &[
            ("[gpt-5] 401 Unauthorized from https://api.openai.com/v1: {\"error\":{\"message\":\"Incorrect API key provided\"}}\nCheck your API key (see `heron doctor`).", Problem::Key),
            ("[m] 403 Forbidden from https://openrouter.ai/api/v1: nope", Problem::Key),
            ("all models failed; last error: [gpt-5] 429 Too Many Requests from https://api.openai.com/v1: {\"error\":{\"code\":\"insufficient_quota\",\"message\":\"You exceeded your current quota\"}}", Problem::Credit),
            ("all models failed; last error: [a/b] 402 Payment Required from https://openrouter.ai/api/v1: {}", Problem::Credit),
            ("all models failed; last error: [claude] 400 Bad Request from https://api.anthropic.com: Your credit balance is too low to access the API", Problem::Credit),
            ("all models failed; last error: [a/b] 429 Too Many Requests from https://openrouter.ai/api/v1: rate limited", Problem::Busy),
            ("all models failed; last error: [a/typo] 404 Not Found from https://openrouter.ai/api/v1: {\"error\":{\"message\":\"No endpoints found for a/typo\"}}", Problem::NoSuchModel),
            ("all models failed; last error: [gpt-9] 400 Bad Request from https://api.openai.com/v1: The model `gpt-9` does not exist", Problem::NoSuchModel),
            ("all models failed; last error: [m] 400 Bad Request from http://x/v1: This model's maximum context length is 8192 tokens", Problem::TooLong),
            ("all models failed; last error: [m] 529  from https://api.anthropic.com: overloaded", Problem::Down),
            ("all models failed; last error: [m] 500 Internal Server Error from http://127.0.0.1:1/v1: error", Problem::Down),
            ("all models failed; last error: [m] network error: error sending request for url (https://openrouter.ai/api/v1/chat/completions)", Problem::Unreachable),
            ("all models failed; last error: [m] network error: operation timed out", Problem::Slow),
            ("[m] the model's reply was cut off before it finished", Problem::CutOff),
            ("all models failed; last error: [m] empty response from model", Problem::Empty),
        ];
        for (raw, want) in cases {
            assert_eq!(problem(raw), Some(*want), "{raw}");
        }
    }

    /// The answer OpenRouter gave to a key that had run out, as a phone call showed it.
    const EXPIRED: &str = "[anthropic/claude-sonnet-5.5] 401 Unauthorized from https://openrouter.ai/api/v1: {\"error\":{\"message\":\"API key expired.\",\"code\":401,\"metadata\":{\"headers\":{\"WWW-Authenticate\":\"Bearer error=\\\"invalid_token\\\", error_description=\\\"API key expired\\\"\"}}}}\nCheck your API key (see `heron doctor`).";

    #[test]
    fn a_call_gets_one_sentence_to_say_and_one_line_to_show() {
        let (say, show) = for_call(EXPIRED).unwrap();
        assert_eq!(say, "I can't answer right now, because the API key for OpenRouter has expired.");
        assert_eq!(show, "Renew the key in Heron's settings on your Mac, under Model.");
        for text in [&say, &show] {
            assert!(!text.contains('{') && !text.contains("401") && !text.contains("doctor") && !text.contains("http"), "{text}");
        }
        let (say, _) = for_call("all models failed; last error: [m] 500 Internal Server Error from https://api.anthropic.com: x").unwrap();
        assert!(say.starts_with("I can't answer right now, because the model service is having problems"), "{say}");
        assert_eq!(for_call("the file is not there"), None);
    }

    #[test]
    fn a_refused_key_that_nobody_entered_is_named_as_found() {
        let shown = for_user(&format!("{EXPIRED}\n{FOUND_KEY}OPENROUTER_API_KEY, not from Heron's settings."));
        assert!(shown.starts_with("Heron used an API key it found on this computer (the variable OPENROUTER_API_KEY), not one you entered, and that key has expired at OpenRouter."), "{shown}");
        let entered = for_user(EXPIRED);
        assert!(entered.starts_with("Your API key has expired at OpenRouter."), "{entered}");
        // Only a plain variable name is ever repeated.
        assert_eq!(found_in(&format!("{FOUND_KEY}<b>x, not")), None);
    }

    #[test]
    fn the_sentence_comes_first_and_the_providers_words_stay() {
        let raw = "all models failed; last error: [a/b] 429 Too Many Requests from https://openrouter.ai/api/v1: rate limited";
        let shown = for_user(raw);
        assert!(shown.starts_with("The model service is limiting"), "{shown}");
        assert!(shown.contains("you can say \"continue\""), "{shown}");
        assert!(shown.ends_with(&format!("Details: {raw}")), "{shown}");
    }

    #[test]
    fn the_key_hint_is_not_said_twice() {
        let shown = for_user("[m] 401 Unauthorized from https://openrouter.ai/api/v1: missing\nCheck your API key (see `heron doctor`).");
        assert_eq!(shown.matches("heron doctor").count(), 1, "{shown}");
        assert!(shown.contains("Details: [m] 401 Unauthorized"), "{shown}");
    }

    #[test]
    fn a_model_on_this_computer_is_not_blamed_on_the_internet() {
        let local = plain("all models failed; last error: [llama] network error: error sending request for url (http://localhost:11434/v1/chat/completions)").unwrap();
        assert!(local.contains("on this computer (localhost)") && local.contains("Ollama"), "{local}");
        let far = plain("all models failed; last error: [m] network error: error sending request for url (https://openrouter.ai/api/v1/chat/completions)").unwrap();
        assert!(far.contains("(openrouter.ai)") && far.contains("internet connection"), "{far}");
    }

    #[test]
    fn a_wrong_model_name_is_named() {
        let said = plain("all models failed; last error: [a/typo] 404 Not Found from https://openrouter.ai/api/v1: No endpoints found").unwrap();
        assert!(said.contains("\"a/typo\""), "{said}");
    }

    #[test]
    fn other_errors_are_left_exactly_as_they_were() {
        for raw in [
            "Heron's risk notice has not been accepted yet. Accept it in the Mac app or by running `heron` in a terminal.",
            "Claude Code is not logged in. Run `claude auth login`.",
            "[m] the model used its whole reply allowance on thinking and gave no answer. Raise max_tokens in Settings, or choose a model that thinks less",
            "[m] 418 I'm a teapot from http://x: short and stout",
            "[] 500 x",
            "",
        ] {
            assert_eq!(for_user(raw), raw);
            assert!(plain(raw).is_none(), "{raw}");
        }
    }

    #[test]
    fn only_a_provider_known_to_need_a_key_is_stopped_for_lacking_one() {
        let said = no_key("https://openrouter.ai/api/v1").unwrap();
        assert!(said.starts_with("No model is connected yet") && said.contains("OpenRouter") && said.contains("OPENROUTER_API_KEY"), "{said}");
        assert!(no_key("https://API.OpenAI.com/v1").unwrap().contains("OPENAI_API_KEY"));
        assert!(no_key("https://api.anthropic.com").unwrap().contains("Anthropic"));
        for other in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "https://models.example.com/v1", "demo", ""] {
            assert!(no_key(other).is_none(), "{other}");
        }
        // The sentence is Heron's own and is shown as it is.
        assert_eq!(for_user(&said), said);
    }

    #[test]
    fn a_long_reply_from_the_provider_is_shortened() {
        let raw = format!("all models failed; last error: [m] 500 Internal Server Error from http://x/v1: {}", "x".repeat(5000));
        assert!(for_user(&raw).chars().count() < 900);
    }
}
