//! Loopback checks, the per-launch token, and what another device may call.

use super::*;

/// A request from another device: the server listens beyond this computer, and the peer is not this
/// computer. A peer the server could not name counts as another device.
pub(super) fn from_another_device(st: &super::ServerState, peer: Option<&ConnectInfo<std::net::SocketAddr>>) -> bool {
    !st.loopback_only && peer.is_none_or(|p| !is_this_computer(p.0) && st.listens_on.get() != Some(&p.0.ip().to_canonical()))
}

/// A loopback peer, including 127.0.0.1 reaching a dual-stack listener as `::ffff:127.0.0.1`.
pub(super) fn is_this_computer(peer: std::net::SocketAddr) -> bool {
    peer.ip().to_canonical().is_loopback()
}

/// What another device may call: the phone package's three requests. Settings, modes, rules, agents,
/// trust and everything else that changes what Heron may do are for this computer only.
pub(super) fn another_device_may_call(method: &axum::http::Method, path: &str) -> bool {
    let path = path.strip_prefix("/api").unwrap_or(path);
    match *method {
        axum::http::Method::GET => path == "/approvals",
        axum::http::Method::POST => path == "/ask" || path.strip_prefix("/approvals/").is_some_and(|id| !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit())),
        _ => false,
    }
}

pub(super) fn approve_at_the_mac() -> super::ApiError {
    super::ApiError(StatusCode::FORBIDDEN, "Approve this at the Mac. Another device can allow only a local note or a file in the working folder, once, from a run that read no outside content.".into())
}

/// Privileged mutations stay on this computer, in Heron's own window.
pub(super) fn owner_at_the_computer(
    st: &super::ServerState,
    peer: Option<axum::extract::ConnectInfo<std::net::SocketAddr>>,
    headers: &HeaderMap,
) -> std::result::Result<(), super::ApiError> {
    if from_another_device(st, peer.as_ref()) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "Approve this at the Mac.".into()));
    }
    if headers.contains_key(header::ORIGIN) || headers.contains_key("sec-fetch-site") {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "Approve this in the Heron window, not from a web page.".into()));
    }
    Ok(())
}

pub(super) fn constant_time_eq(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub(super) fn host_only(value: &str) -> &str {
    let v = value.trim();
    if v.starts_with('[') {
        return v.find(']').map(|i| &v[..=i]).unwrap_or(v);
    }
    v.rsplit_once(':').map(|(h, _)| h).unwrap_or(v)
}

pub(super) fn is_loopback_name(host: &str) -> bool {
    matches!(host.to_lowercase().as_str(), "127.0.0.1" | "localhost" | "[::1]")
}

/// Defence in depth against other websites and DNS rebinding: besides the token, the request must be
/// addressed to this computer by a loopback name, and any Origin must be the app's own page.
pub(super) fn request_is_local(headers: &HeaderMap) -> bool {
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok()).unwrap_or("");
    if !is_loopback_name(host_only(host)) {
        return false;
    }
    match headers.get(header::ORIGIN).and_then(|v| v.to_str().ok()) {
        None => true,
        Some(origin) => origin.strip_prefix("http://").map(|o| o.eq_ignore_ascii_case(host)).unwrap_or(false),
    }
}

pub(super) async fn auth(State(st): super::S, headers: HeaderMap, req: Request, next: Next) -> Response {
    if st.loopback_only && !request_is_local(&headers) {
        return super::ApiError(StatusCode::FORBIDDEN, "Heron only answers requests made to this computer from its own window.".into()).into_response();
    }
    let supplied = headers
        .get("x-heron-token")
        .and_then(|v| v.to_str().ok())
        .or_else(|| headers.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("Bearer ")))
        .unwrap_or("");
    if !constant_time_eq(supplied, &st.token) {
        return super::ApiError(StatusCode::UNAUTHORIZED, "missing or invalid token — open Heron from the link it printed at startup".into()).into_response();
    }
    if from_another_device(&st, req.extensions().get::<ConnectInfo<std::net::SocketAddr>>()) && !another_device_may_call(req.method(), req.uri().path()) {
        return super::ApiError(StatusCode::FORBIDDEN, "Do this at the Mac. Another device can ask Heron and answer waiting approvals, nothing else.".into()).into_response();
    }
    next.run(req).await
}
