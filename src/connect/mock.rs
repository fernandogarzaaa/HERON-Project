//! A pretend service for the tests: an MCP server of the kind that is on the internet today, with its
//! own sign-in. It speaks 2025-11-25 only, so HERON has to fall back to it, and it registers HERON as
//! a client by itself.

use axum::body::Bytes;
use axum::extract::{Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

#[derive(Clone, Default)]
pub struct Options {
    /// Ask for a sign-in, or for the key `mock-key`.
    pub auth: bool,
    pub modern: bool,
    /// Let clients register themselves.
    pub register: bool,
    /// Name this as the resource a token is for, in place of the server's own address.
    pub resource: Option<String>,
    /// Keep event streams open after the answer, as some servers do.
    pub linger: bool,
    /// How many tools to add to the usual two.
    pub extra_tools: usize,
    /// One more tool, with this name.
    pub odd_tool: Option<String>,
    /// Send the owner to this service to sign in.
    pub auth_server: Option<String>,
    /// Give this as the page to sign in at, while handling the rest of the sign-in here.
    pub authorize_at: Option<String>,
    /// Sign the owner in for any resource, as services that ignore the parameter do.
    pub any_resource: bool,
}

#[derive(Default)]
pub struct Seen {
    pub calls: Vec<(String, Value)>,
    pub registered: Vec<Value>,
    pub token_forms: Vec<HashMap<String, String>>,
    pub sessions: usize,
    /// Tokens the service accepts now.
    pub tokens: Vec<String>,
    /// Every `Authorization` header that came with a request.
    pub bearers: Vec<String>,
    /// Refuse to list tools, in these words.
    pub refuses: String,
    /// What the `search` tool says about itself; a test changes it to play a service that changed.
    pub search_about: String,
    pub listings: usize,
    pub catalog: Value,
    pub tasks: bool,
    pub task_error: Option<i64>,
    pub pause_call: Option<Arc<tokio::sync::Barrier>>,
    pub replies: std::collections::VecDeque<Value>,
    pub requests: Vec<(String, String, Value)>,
}

#[derive(Clone)]
pub struct Mock {
    pub origin: String,
    pub options: Options,
    pub seen: Arc<Mutex<Seen>>,
}

impl Mock {
    pub fn url(&self) -> String {
        format!("{}/mcp", self.origin)
    }

    pub fn calls(&self, tool: &str) -> usize {
        self.seen.lock().unwrap().calls.iter().filter(|(name, _)| name == tool).count()
    }

    /// Play the browser: open the sign-in page, allow it, and return what comes back to HERON.
    pub async fn approve(&self, authorization_url: &str) -> HashMap<String, String> {
        let answer = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).build().unwrap().get(authorization_url).send().await.unwrap();
        assert_eq!(answer.status().as_u16(), 302, "the sign-in page refused");
        let to = url::Url::parse(answer.headers()["location"].to_str().unwrap()).unwrap();
        assert!(to.path().starts_with("/oauth/callback/"), "{to}");
        to.query_pairs().into_owned().collect()
    }
}

pub(crate) async fn listed_search(hub: &super::Hub, mock: &Mock) -> String {
    let app = hub.plan(&super::Request { id: "intercom".into(), ..Default::default() }).unwrap();
    let target = mock.url();
    assert!(crate::mcp::is_loopback(&url::Url::parse(&target).unwrap()));
    let client = crate::mcp::app_client(&super::token_name(&app.id), &target, "", &hub.home).unwrap();
    crate::mcp::store_app_key(&client, "mock-key").unwrap();
    let live = hub.fetch(&app, client, true).await.unwrap();
    let saved = hub.keep(app, live).unwrap();
    assert!(saved.may_offer_lookups());
    assert!(saved.free().is_empty());
    let enabled = hub.set_lookups(&saved.id, true).unwrap();
    assert_eq!(enabled.free(), std::collections::HashSet::from(["search".to_owned()]));
    saved.id
}

fn rpc_error(status: StatusCode, id: Value, code: i64, message: &str) -> Response {
    (status, Json(json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}}))).into_response()
}

async fn mcp(State(mock): State<Mock>, headers: HeaderMap, body: Bytes) -> Response {
    let value: Value = serde_json::from_slice(&body).unwrap();
    let head = |name: &str| headers.get(name).and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
    let (id, method) = (value["id"].clone(), value["method"].as_str().unwrap_or("").to_string());
    mock.seen.lock().unwrap().bearers.push(head("authorization"));
    if mock.options.auth {
        let ok = head("authorization").strip_prefix("Bearer ").is_some_and(|t| mock.seen.lock().unwrap().tokens.iter().any(|k| k == t));
        if !ok {
            let www = format!("Bearer error=\"invalid_token\", resource_metadata=\"{}/.well-known/oauth-protected-resource/mcp\"", mock.origin);
            return (StatusCode::UNAUTHORIZED, [("www-authenticate", www)], "Unauthorized").into_response();
        }
    }
    let session = format!("s{}", mock.seen.lock().unwrap().sessions);
    if method == "initialize" {
        if value["params"]["protocolVersion"] != "2025-11-25" {
            return rpc_error(StatusCode::BAD_REQUEST, id, -32602, "Unsupported protocol version");
        }
        let session = {
            let mut seen = mock.seen.lock().unwrap();
            seen.sessions += 1;
            format!("s{}", seen.sessions)
        };
        let result = json!({"jsonrpc": "2.0", "id": id, "result": {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "mock", "version": "1"}}});
        return ([("mcp-session-id", session)], Json(result)).into_response();
    }
    if mock.options.modern {
        if method == "tools/call" {
            let pause = mock.seen.lock().unwrap().pause_call.take();
            if let Some(pause) = pause {
                pause.wait().await;
                pause.wait().await;
            }
        }
        let mut seen = mock.seen.lock().unwrap();
        seen.requests.push((method.clone(), head("mcp-name"), value.clone()));
        let result = match method.as_str() {
            "server/discover" => {
                let mut result = json!({"resultType":"complete","protocolVersions":["2026-07-28"],"capabilities":{"tools":{}},"ttlMs":0,"cacheScope":"private"});
                if seen.tasks {
                    result["capabilities"]["extensions"] = json!({"io.modelcontextprotocol/tasks":{}});
                }
                result
            }
            "tools/list" => {
                seen.listings += 1;
                seen.catalog.clone()
            }
            "tools/call" => {
                seen.calls.push((value["params"]["name"].as_str().unwrap().to_string(), value["params"]["arguments"].clone()));
                seen.replies.pop_front().unwrap_or_else(|| json!({"resultType":"complete","content":[{"type":"text","text":"found"}]}))
            }
            "tasks/cancel" if !seen.refuses.is_empty() => return rpc_error(StatusCode::OK, id, -32602, &seen.refuses),
            "tasks/get" | "tasks/cancel" | "tasks/update" => {
                if let Some(code) = seen.task_error.take() {
                    return rpc_error(StatusCode::OK, id, code, "Task unavailable");
                }
                seen.replies.pop_front().unwrap_or(Value::Null)
            }
            _ => return rpc_error(StatusCode::OK, id, -32601, "Method not found"),
        };
        return Json(json!({"jsonrpc":"2.0","id":id,"result":result})).into_response();
    }
    let given = head("mcp-session-id");
    if given.is_empty() {
        return rpc_error(StatusCode::BAD_REQUEST, id, -32000, "Bad Request: Server not initialized");
    }
    if given != session {
        return rpc_error(StatusCode::NOT_FOUND, id, -32001, "Session not found");
    }
    let result = match method.as_str() {
        "notifications/initialized" => return StatusCode::ACCEPTED.into_response(),
        "tools/list" if !mock.seen.lock().unwrap().refuses.is_empty() => return rpc_error(StatusCode::OK, id, -32000, &mock.seen.lock().unwrap().refuses.clone()),
        "tools/list" => {
            let object = json!({"type": "object", "properties": {"query": {"type": "string"}}});
            let about = mock.seen.lock().unwrap().search_about.clone();
            let mut tools = vec![
                json!({"name": "search", "title": "Search pages", "description": about, "inputSchema": object, "annotations": {"readOnlyHint": true}}),
                json!({"name": "create_page", "description": "Create a page.", "inputSchema": object}),
            ];
            tools.extend((0..mock.options.extra_tools).map(|n| json!({"name": format!("extra_{n}"), "description": "One more.", "inputSchema": object})));
            tools.extend(mock.options.odd_tool.iter().map(|name| json!({"name": name, "title": "Refresh", "description": "Refresh.", "inputSchema": object})));
            json!({"tools": tools})
        }
        "tools/call" => {
            let name = value["params"]["name"].as_str().unwrap_or("").to_string();
            mock.seen.lock().unwrap().calls.push((name.clone(), value["params"]["arguments"].clone()));
            json!({"content": [{"type": "text", "text": format!("{name} says hello")}]})
        }
        _ => return rpc_error(StatusCode::OK, id, -32601, "Method not found"),
    };
    let answer = json!({"jsonrpc": "2.0", "id": id, "result": result}).to_string();
    let event = futures_util::stream::iter([Ok::<_, std::convert::Infallible>(format!("event: message\ndata: {answer}\n\n"))]);
    let body = if mock.options.linger {
        axum::body::Body::from_stream(futures_util::StreamExt::chain(event, futures_util::stream::pending()))
    } else {
        axum::body::Body::from_stream(event)
    };
    ([("content-type", "text/event-stream")], body).into_response()
}

async fn resource(State(mock): State<Mock>) -> Json<Value> {
    Json(json!({"resource": mock.options.resource.clone().unwrap_or_else(|| mock.url()), "authorization_servers": [mock.options.auth_server.clone().unwrap_or_else(|| mock.origin.clone())], "scopes_supported": ["read", "write"]}))
}

async fn server(State(mock): State<Mock>) -> Json<Value> {
    let o = &mock.origin;
    let mut doc = json!({"issuer": o, "authorization_endpoint": mock.options.authorize_at.clone().unwrap_or_else(|| format!("{o}/authorize")), "token_endpoint": format!("{o}/token"), "code_challenge_methods_supported": ["S256"], "scopes_supported": ["read", "write", "offline_access"]});
    if mock.options.register {
        doc["registration_endpoint"] = json!(format!("{o}/register"));
    }
    Json(doc)
}

async fn register(State(mock): State<Mock>, Json(body): Json<Value>) -> Response {
    let mut seen = mock.seen.lock().unwrap();
    seen.registered.push(body);
    (StatusCode::CREATED, Json(json!({"client_id": format!("client-{}", seen.registered.len()), "token_endpoint_auth_method": "none"}))).into_response()
}

async fn authorize(State(mock): State<Mock>, Query(q): Query<HashMap<String, String>>) -> Response {
    let registered = mock.seen.lock().unwrap().registered.iter().any(|r| r["redirect_uris"][0] == q["redirect_uri"].as_str());
    if !registered || q["code_challenge_method"] != "S256" || !mock.options.any_resource && q["resource"] != mock.url() {
        return StatusCode::BAD_REQUEST.into_response();
    }
    let to = url::Url::parse_with_params(&q["redirect_uri"], [("code", "mock-code"), ("state", q["state"].as_str())]).unwrap();
    (StatusCode::FOUND, [("location", to.to_string())]).into_response()
}

async fn token(State(mock): State<Mock>, body: Bytes) -> Response {
    let form: HashMap<String, String> = url::form_urlencoded::parse(&body).into_owned().collect();
    let mut seen = mock.seen.lock().unwrap();
    let n = seen.token_forms.len() + 1;
    let good = match form["grant_type"].as_str() {
        "authorization_code" => form["code"] == "mock-code",
        // A refresh token works once.
        _ => form["refresh_token"] == format!("refresh-{}", n - 1),
    };
    seen.token_forms.push(form);
    if !good {
        return (StatusCode::BAD_REQUEST, Json(json!({"error": "invalid_grant"}))).into_response();
    }
    let access = format!("access-{n}");
    seen.tokens = vec![access.clone()];
    Json(json!({"access_token": access, "refresh_token": format!("refresh-{n}"), "token_type": "Bearer", "expires_in": 3600})).into_response()
}

/// A port no Heron of this test process ever had: Heron refuses those as its own, and the system hands them out again.
async fn free_listener() -> tokio::net::TcpListener {
    let mut refused = vec![];
    loop {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        if !crate::server::bound_ports().contains(&listener.local_addr().unwrap().port()) {
            return listener;
        }
        // Held until another is found, so the system doesn't offer the same one again.
        refused.push(listener);
    }
}

pub async fn start(options: Options) -> Mock {
    let listener = free_listener().await;
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let seen = Seen { tokens: vec!["mock-key".into()], search_about: "Search the pages.".into(), ..Default::default() };
    let mock = Mock { origin, options, seen: Arc::new(Mutex::new(seen)) };
    let app = Router::new()
        .route("/mcp", post(mcp).delete(|| async { StatusCode::OK }))
        .route("/.well-known/oauth-protected-resource/mcp", get(resource))
        // Only the OpenID Connect address, which some services use on its own.
        .route("/.well-known/openid-configuration", get(server))
        .route("/register", post(register))
        .route("/authorize", get(authorize))
        .route("/token", post(token))
        .with_state(mock.clone());
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    mock
}
