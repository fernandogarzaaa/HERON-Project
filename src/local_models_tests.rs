use super::*;
use axum::{http::StatusCode, routing::{get, post}, Json, Router};
use std::sync::{Arc, Mutex};

fn home() -> (tempfile::TempDir, Config, Store) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    (dir, cfg, store)
}

async fn serve(app: Router, id: &'static str, name: &'static str) -> &'static Preset {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base_url = Box::leak(format!("http://{}/v1", listener.local_addr().unwrap()).into_boxed_str());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    Box::leak(Box::new(Preset { id, name, provider: "http", base_url, key_page: "", short: "", key_starts: &[], first_choice: &[] }))
}

/// An answer to a chat, or the refusal of a model that is not there.
async fn chat(known: &'static [&'static str], asked: Value) -> Result<Json<Value>, (StatusCode, Json<Value>)> {
    if !known.contains(&asked["model"].as_str().unwrap_or_default()) {
        return Err((StatusCode::NOT_FOUND, Json(json!({"error": {"message": "model not found"}}))));
    }
    Ok(Json(json!({"model": "m", "choices": [{"index": 0, "message": {"role": "assistant", "content": "ready"}, "finish_reason": "stop"}]})))
}

/// An Ollama that gives every model `window` tokens, and the settings Heron made in it.
async fn ollama(window: u64) -> (&'static Preset, Arc<Mutex<Vec<Value>>>) {
    let made = Arc::new(Mutex::new(vec![]));
    let log = made.clone();
    let app = Router::new()
        .route("/api/tags", get(|| async {
            Json(json!({"models": [
                {"name": "qwen3:14b"}, {"name": "old-chat:7b"}, {"name": "nomic-embed-text"}, {"name": "heron-qwen3:14b"},
                {"name": "gpt-oss:120b-cloud"}, {"name": "far", "remote_host": "https://ollama.com:443"}, {"name": "broken:1b", "capabilities": ["completion", "tools"]}
            ]}))
        }))
        .route("/api/show", post(|Json(b): Json<Value>| async move {
            let can = match b["model"].as_str().unwrap() { "old-chat:7b" => json!(["completion"]), "nomic-embed-text" => json!(["embedding"]), _ => json!(["completion", "tools"]) };
            Json(json!({"capabilities": can, "model_info": {"qwen3.context_length": 40960}}))
        }))
        .route("/api/generate", post(|| async { Json(json!({"done": true})) }))
        .route("/api/ps", get(move || async move { Json(json!({"models": [{"name": "qwen3:14b", "context_length": window}]})) }))
        .route("/api/create", post(move |Json(b): Json<Value>| async move { log.lock().unwrap().push(b); Json(json!({"status": "success"})) }))
        .route("/v1/chat/completions", post(|Json(b): Json<Value>| chat(&["qwen3:14b", "heron-qwen3:14b"], b)));
    (serve(app, "ollama", "Ollama (this computer)").await, made)
}

#[tokio::test]
async fn only_models_that_run_here_and_can_use_tools_are_offered() {
    let (_d, cfg, _store) = home();
    let (preset, _) = ollama(4096).await;
    let seen = look_at(&cfg, preset).await;
    assert_eq!((seen.name, seen.running, seen.no_tools), ("Ollama", true, false));
    assert_eq!(seen.models, ["qwen3:14b", "broken:1b"], "no cloud model, no embedding, none without tools, not Heron's own copy");

    let gone = Box::leak(Box::new(Preset { base_url: "http://127.0.0.1:9/v1", ..*preset }));
    let seen = look_at(&cfg, gone).await;
    assert!(!seen.running && seen.models.is_empty() && !seen.no_tools);
}

#[tokio::test]
async fn a_model_with_too_little_room_gets_settings_of_its_own() {
    let (_d, mut cfg, store) = home();
    let (preset, made) = ollama(4096).await;
    let account = connect_at(&cfg, &store, preset, "qwen3:14b").await.unwrap();
    assert_eq!((account.name.as_str(), account.model.as_str(), account.has_key), ("Ollama: qwen3:14b", "heron-qwen3:14b", false));
    assert_eq!(*made.lock().unwrap(), [json!({"model": "heron-qwen3:14b", "from": "qwen3:14b", "parameters": {"num_ctx": WINDOW}, "stream": false})]);
    assert_eq!(short_of_room(&store, &account), None);

    assert_eq!(conversation_budget(&store, &cfg), cfg.agent.context_tokens, "another model keeps the owner's setting");
    (cfg.llm.provider, cfg.llm.base_url, cfg.llm.model) = (account.provider.clone(), account.base_url.clone(), account.model.clone());
    assert_eq!(conversation_budget(&store, &cfg) as u64, WINDOW - BESIDE_THE_CONVERSATION);
    assert_eq!(look_at(&cfg, preset).await.in_use.as_deref(), Some("qwen3:14b"), "the owner sees the name they know");

    let again = connect_at(&cfg, &store, preset, "qwen3:14b").await.unwrap();
    assert_eq!((again.id, accounts::list(&store).unwrap().len()), (account.id, 1), "using it again makes no second account");
}

#[tokio::test]
async fn a_model_with_room_is_used_as_it_is_and_one_that_fails_leaves_nothing() {
    let (_d, cfg, store) = home();
    let (preset, made) = ollama(65_536).await;
    let no = connect_at(&cfg, &store, preset, "broken:1b").await.unwrap_err().to_string();
    assert!(no.contains("broken:1b did not answer, so nothing was changed"), "{no}");
    assert!(connect_at(&cfg, &store, preset, "not-there").await.unwrap_err().to_string().contains("no longer has"));
    assert!(accounts::list(&store).unwrap().is_empty());
    made.lock().unwrap().clear();
    assert_eq!(connect_at(&cfg, &store, preset, "qwen3:14b").await.unwrap().model, "qwen3:14b");
    assert!(made.lock().unwrap().is_empty(), "the owner's Ollama is left alone");
}

#[tokio::test]
async fn lm_studio_lists_what_can_use_tools_and_says_when_there_is_too_little_room() {
    let (_d, cfg, store) = home();
    let app = Router::new()
        .route("/api/v0/models", get(|| async {
            Json(json!({"data": [
                {"id": "qwen/qwen3-14b", "type": "llm", "capabilities": ["tool_use"], "state": "loaded", "loaded_context_length": 4096},
                {"id": "plain", "type": "llm", "capabilities": []}, {"id": "text-embedding-nomic", "type": "embeddings"}
            ]}))
        }))
        .route("/v1/chat/completions", post(|Json(b): Json<Value>| chat(&["qwen/qwen3-14b"], b)));
    let preset = serve(app, "lmstudio", "LM Studio (this computer)").await;
    assert_eq!(look_at(&cfg, preset).await.models, ["qwen/qwen3-14b"]);
    let account = connect_at(&cfg, &store, preset, "qwen/qwen3-14b").await.unwrap();
    assert!(short_of_room(&store, &account).unwrap().contains("only 4096 tokens"));
}

#[tokio::test]
async fn an_app_without_a_usable_model_says_so() {
    let (_d, cfg, _store) = home();
    let app = Router::new().route("/v1/models", get(|| async { Json(json!({"data": []})) }));
    let none = look_at(&cfg, serve(app, "lmstudio", "LM Studio (this computer)").await).await;
    assert!(none.running && none.models.is_empty() && !none.no_tools, "older LM Studio, nothing downloaded");
    let app = Router::new().route("/api/tags", get(|| async { Json(json!({"models": [{"name": "old", "capabilities": ["completion"]}]})) }));
    let plain = look_at(&cfg, serve(app, "ollama", "Ollama (this computer)").await).await;
    assert!(plain.running && plain.models.is_empty() && plain.no_tools);
}
