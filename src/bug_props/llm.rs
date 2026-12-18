//! Property test for audit D1: OpenAI's newer models refuse `max_tokens`.

use super::*;
use crate::prop_gen::Rng;

/// One cap field per request, named for the host: `max_completion_tokens` for api.openai.com and
/// only for it, `max_tokens` for every other host, look-alikes and userinfo tricks included. The
/// cap is never below the floor.
#[test]
fn prop_the_token_cap_is_named_for_the_host_it_goes_to() {
    let hosts = ["api.openai.com", "API.OPENAI.COM", "api.openai.com.", "api.openai.com.evil.example", "xapi.openai.com", "openai.com", "openrouter.ai", "api.anthropic.com", "localhost", "127.0.0.1", "[::1]", "api.openai.com@evil.example", "evil.example@api.openai.com"];
    let schemes = ["https://", "http://"];
    let tails = ["", "/v1", "/api/v1", ":11434/v1", ":8443", "/v1?host=api.openai.com", "/api.openai.com/v1"];
    let mut llm = HttpLlm::from_config(&Config::default()).unwrap();
    for seed in 0..1200u64 {
        let mut r = Rng::new(seed);
        let url = format!("{}{}{}", r.pick(&schemes), r.pick(&hosts), r.pick(&tails));
        let ask = r.chance(2).then(|| r.below(40_000) as u32);
        let req = ChatRequest { messages: vec![Message::user("hi")], max_tokens: ask, ..Default::default() };
        llm.base_url = url.clone();
        llm.max_tokens = 1 + r.below(30_000) as u32;
        let body = llm.chat_body("m", &req);
        let want = ask.unwrap_or(llm.max_tokens).max(MIN_REPLY_TOKENS);
        let openai = url::Url::parse(&url).ok().and_then(|u| u.host_str().map(|h| h.eq_ignore_ascii_case("api.openai.com"))) == Some(true);
        let (used, other) = if openai { ("max_completion_tokens", "max_tokens") } else { ("max_tokens", "max_completion_tokens") };
        assert_eq!(body[used], want, "seed {seed}: {url} -> {body}");
        assert!(body.get(other).is_none(), "seed {seed}: {url} sent both caps: {body}");
    }
}
