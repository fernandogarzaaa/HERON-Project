use super::*;
use crate::model_policy::ModelPolicy;
use crate::spending::routes::{describe, identifier};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Preview {
    schedule: Option<i64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Update {
    expected: String,
    policy: ModelPolicy,
}

fn destination(store: &crate::store::Store, name: &str, provider: &str, model: &str) -> Result<Value> {
    let offline = matches!(provider, "demo" | "replay");
    let company = match provider.split_once(':') {
        Some((protocol @ ("http" | "anthropic"), host)) => super::phone_models::company(protocol, &format!("https://{host}")).unwrap_or_else(|| "This Mac".into()),
        _ if offline => "Offline".into(),
        _ => crate::accounts::maker(provider, ""),
    };
    let change = if !offline && crate::spend_guardrails::bills_dollars(provider, model) {
        describe(store, provider, model)?.1
    } else {
        None
    };
    Ok(json!({
        "name": format!("{name} · {company}"),
        "model": if model.trim().is_empty() || offline { None } else { Some(identifier(model)) },
        "retention": if offline { "offline" } else { "unknown" },
        "local_only": ModelPolicy::LocalOnly.allows(provider).is_ok(),
        "zero_retention": ModelPolicy::ZeroRetention.allows(provider).is_ok(),
        "change": change,
    }))
}

fn preview(store: &crate::store::Store, cfg: &Config, schedule: Option<crate::store::Schedule>) -> Result<Value> {
    let mut policy = ModelPolicy::Configured;
    let mut settings = cfg.clone();
    let mut inherited = ModelPolicy::Configured;
    if let Some(job) = schedule {
        policy = job.model_policy;
        let opts = crate::job_opts::JobOpts::from_stored(&job.workflow);
        if let Some(pin) = opts.model.filter(|pin| crate::job_opts::check_model_pin(pin).is_ok()) {
            settings = crate::job_opts::apply_pin(cfg, &pin);
        }
        if let Some(source) = opts.context_from.filter(|id| *id != job.id).and_then(|id| store.get_schedule(id)) {
            if source.last_result.is_some() {
                inherited = source.model_policy.max(source.result_model_policy);
            }
        }
    }
    let provider = crate::model_policy::provider(&settings);
    let mut models = if crate::cli_llm::is_cli_provider(&provider) {
        vec![settings.llm.cli_model.clone()]
    } else if provider == "demo" {
        Vec::new()
    } else {
        crate::router::fallback_chain(&settings, None)
    };
    if models.is_empty() {
        models.push(String::new());
    }
    let mut destinations = Vec::new();
    for (i, model) in models.iter().enumerate() {
        let name = if i == 0 { "Settings" } else { "Routing option" };
        destinations.push(destination(store, name, &provider, model)?);
    }
    let failover = crate::provider_failover::config(store)?;
    if failover.enabled {
        for (i, hop) in failover.chain.iter().enumerate() {
            let provider = crate::provider_failover::preview_provider(&settings, hop);
            destinations.push(destination(store, &format!("Fallback {}", i + 1), &provider, &hop.model)?);
        }
    }
    for account in crate::accounts::list(store)? {
        let provider = crate::model_policy::provider(&crate::accounts::config_for(cfg, &account, None));
        destinations.push(destination(store, &account.name, &provider, &account.model)?);
    }
    Ok(json!({"policy": policy, "inherited": inherited, "destinations": destinations}))
}

async fn inspect(
    State(st): S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Query(q): Query<Preview>,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let store = &st.app.store;
    let job = q.schedule.map(|id| store.get_schedule(id).ok_or_else(|| bad("That job is no longer available."))).transpose()?;
    Ok(Json(preview(store, &st.app.cfg(), job)?))
}

async fn update(
    State(st): S,
    Path(id): Path<i64>,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(body): Json<Update>,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let expected = match body.expected.as_str() {
        "unavailable" => ModelPolicy::Unavailable,
        _ => serde_json::from_value(json!(body.expected)).map_err(|_| bad("Reload this job’s AI privacy setting."))?,
    };
    if !st.app.store.set_job_model_policy(id, expected, body.policy)? {
        return Err(ApiError(StatusCode::CONFLICT, "This job changed. Reload its AI privacy setting before saving.".into()));
    }
    Ok(Json(json!({"policy": body.policy})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/model-policy", get(inspect))
        .route("/schedules/{id}/model-policy", post(update))
}
