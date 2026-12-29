//! Safe Mac settings mirrored on a paired phone: Heron's name and personality,
//! a few general preferences, and read-only usage/spending summaries.
//!
//! Security-sensitive settings (permissions, autonomy/modes, `phone_may_allow`,
//! API keys, provider accounts, subscriptions, workspaces, egress, VM, Agent Link)
//! stay strictly Mac-only and are never returned or accepted here.

use super::*;
use crate::accounts::shown;
use crate::phones::Phone;

/// Only these safe fields may be updated from a paired phone.
/// `deny_unknown_fields` ensures security-sensitive keys are structurally rejected.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct PhoneSettingsPatch {
    #[serde(default, deserialize_with = "supplied_name")]
    name: Option<String>,
    #[serde(default)]
    personality: Option<String>,
    #[serde(default)]
    reset_personality: Option<bool>,
    #[serde(default)]
    conversations_expire_after_days: Option<u32>,
    #[serde(default)]
    read_replies_aloud: Option<bool>,
    #[serde(default)]
    auto_memory: Option<bool>,
}

// Leaving the name out keeps it. Sending null with a personality edit is an invalid rename.
fn supplied_name<'de, D: serde::Deserializer<'de>>(value: D) -> Result<Option<String>, D::Error> {
    String::deserialize(value).map(Some)
}

fn snapshot(st: &ServerState) -> std::result::Result<Value, ApiError> {
    let cfg = st.app.cfg();
    let usage = crate::usage::report(&st.app.store, &cfg, st.app.background_budget().0);
    let mut spending = crate::spending::report(&st.app.store, &cfg)?;
    for change in &mut spending.model_changes {
        change.requested = shown(&change.requested).to_owned();
        change.reported = change.reported.as_deref().map(shown).map(str::to_owned);
        change.billable = change.billable.as_deref().map(shown).map(str::to_owned);
    }
    let days: Vec<Value> = usage
        .days
        .iter()
        .rev()
        .take(14)
        .map(|(day, tokens)| json!({"day": day, "tokens": tokens}))
        .collect();
    let models: Vec<Value> = usage
        .models
        .iter()
        .map(|(model, prompt, completion, _calls)| json!({"model": shown(model), "tokens": prompt + completion}))
        .collect();
    Ok(json!({
        "persona": {
            "name": cfg.agent.name,
            "text": crate::persona::load(&cfg),
            "is_default": crate::persona::is_default(&cfg),
            "max": crate::persona::MAX_CHARS,
        },
        "general": {
            "conversations_expire_after_days": cfg.conversations.expire_after_days,
            "read_replies_aloud": cfg.agent.read_replies_aloud,
            "auto_memory": cfg.agent.auto_memory,
        },
        "usage": {
            "today_tokens": usage.budget.today.used,
            "month_tokens": usage.budget.month.used,
            "daily_limit": usage.budget.today.limit,
            "monthly_limit": usage.budget.month.limit,
            "level": usage.level_label,
            "days": days,
            "models": models,
            "spending": {
                "today": spending.today,
                "today_unpriced_calls": spending.today_unpriced_calls,
                "month": spending.month,
                "unpriced_calls": spending.unpriced_calls,
                "day_limit": spending.day_limit,
                "month_limit": spending.month_limit,
                "model_changes": spending.model_changes,
            },
        },
    }))
}

pub(super) async fn get(State(st): S) -> ApiResult {
    Ok(Json(snapshot(&st)?))
}

pub(super) async fn update(
    State(st): S,
    axum::Extension(phone): axum::Extension<Phone>,
    Json(patch): Json<PhoneSettingsPatch>,
) -> ApiResult {
    let mut changed: Vec<&'static str> = vec![];

    // Validate every field before mutating anything.
    if let Some(days) = patch.conversations_expire_after_days {
        if !matches!(days, 0 | 7 | 30 | 90) {
            return Err(bad("conversations_expire_after_days must be 0 (never), 7, 30 or 90."));
        }
    }

    if let Some(ref text) = patch.personality {
        if text.chars().count() > crate::persona::MAX_CHARS {
            return Err(ApiError(StatusCode::BAD_REQUEST, format!("Personality must be at most {} characters.", crate::persona::MAX_CHARS)));
        }
    }

    if patch.name.is_some() {
        changed.push("name");
    }
    if patch.conversations_expire_after_days.is_some() {
        changed.push("conversations_expire_after_days");
    }
    if patch.read_replies_aloud.is_some() {
        changed.push("read_replies_aloud");
    }
    if patch.auto_memory.is_some() {
        changed.push("auto_memory");
    }
    let general = |c: &mut Config| {
        if let Some(days) = patch.conversations_expire_after_days {
            c.conversations.expire_after_days = days;
        }
        if let Some(aloud) = patch.read_replies_aloud {
            c.agent.read_replies_aloud = aloud;
        }
        if let Some(auto_mem) = patch.auto_memory {
            c.agent.auto_memory = auto_mem;
        }
    };
    let settings = (!changed.is_empty()).then_some(&general as &dyn Fn(&mut Config));
    super::settings::save_persona(&st.app, patch.name.as_deref(), settings, |cfg| {
        if patch.reset_personality == Some(true) {
            crate::persona::reset_to_default(cfg, &st.app.store, crate::persona::Requester::settings())?;
            changed.push("personality.reset");
        } else if let Some(text) = patch.personality {
            let change = crate::persona::Change {
                text: Some(text),
                note: "edited from phone".into(),
                ..Default::default()
            };
            crate::persona::apply(cfg, &st.app.store, &change, crate::persona::Cause::Edit, crate::persona::Requester::settings())?;
            changed.push("personality");
        }
        Ok(())
    })?;

    if !changed.is_empty() {
        st.app.store.audit("", "phone.settings", &changed.join(", "), "phone", &phone.name);
    }

    Ok(Json(snapshot(&st)?))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::mac;
    use super::*;

    #[tokio::test]
    async fn phone_reads_safe_settings_and_never_secrets_or_permissions() {
        let mac = mac(vec![], |cfg| {
            cfg.agent.name = "Heron".into();
            let _ = cfg.store_api_key("sk-super-secret-key");
            cfg.llm.base_url = "https://private.internal.example/v1".into();
            cfg.llm.model = "vendor/custom-model".into();
            cfg.conversations.expire_after_days = 30;
            cfg.agent.read_replies_aloud = true;
            cfg.agent.auto_memory = false;
        })
        .await;
        let phone = mac.pair().await;
        crate::spending::routes::observe(&mac.st.app.store, "http:private.internal.example", "vendor/custom-model", "vendor/other-model").unwrap();

        let got = phone.json("GET", "/computer-settings", Value::Null).await;
        assert_eq!(got["persona"]["name"], "Heron");
        assert_eq!(got["usage"]["spending"]["model_changes"][0]["reported"], crate::accounts::shown("vendor/other-model"));
        assert!(got["persona"]["max"].as_u64().unwrap_or(0) >= 500);
        assert_eq!(got["general"]["conversations_expire_after_days"], 30);
        assert_eq!(got["general"]["read_replies_aloud"], true);
        assert_eq!(got["general"]["auto_memory"], false);
        assert!(got["usage"]["month_tokens"].is_u64());
        assert!(got["usage"]["spending"]["month"].is_number());

        let raw = got.to_string();
        for forbidden in [
            "sk-super-secret",
            "private.internal.example",
            "api_key",
            "base_url",
            "phone_may_allow",
            "unrestricted",
            "daemon_mode",
            "allow_rules",
            "agent_link",
            "workspace",
        ] {
            assert!(!raw.contains(forbidden), "phone settings leaked {forbidden}: {raw}");
        }
    }

    #[tokio::test]
    async fn phone_receives_unpriced_counts_without_bot_details() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let day = crate::usage::day_key(chrono::Local::now().date_naive());
        mac.st.app.store.record_spending(&day, "private-bot", None).unwrap();
        let got = phone.json("GET", "/computer-settings", Value::Null).await;
        let amounts = &got["usage"]["spending"];
        assert_eq!(amounts["today_unpriced_calls"], 1);
        assert_eq!(amounts["unpriced_calls"], 1);
        assert!(amounts.get("bots").is_none());
        assert!(!got.to_string().contains("private-bot"));
    }

    #[tokio::test]
    async fn phone_updates_safe_settings_and_validates_limits() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;

        let updated = phone
            .json(
                "POST",
                "/computer-settings",
                json!({
                    "name": "River",
                    "personality": "Warm, direct, and concise.",
                    "conversations_expire_after_days": 7,
                    "read_replies_aloud": true,
                    "auto_memory": false
                }),
            )
            .await;

        assert_eq!(updated["persona"]["name"], "River");
        assert_eq!(updated["persona"]["text"], "Warm, direct, and concise.");
        assert_eq!(updated["persona"]["is_default"], false);
        assert_eq!(updated["general"]["conversations_expire_after_days"], 7);
        assert_eq!(updated["general"]["read_replies_aloud"], true);
        assert_eq!(updated["general"]["auto_memory"], false);

        // Reset personality back to default.
        let reset = phone.json("POST", "/computer-settings", json!({"reset_personality": true})).await;
        assert_eq!(reset["persona"]["is_default"], true);

        // Reject invalid values without mutating saved config.
        let too_long_name = "a".repeat(41);
        let too_long_persona = "x".repeat(crate::persona::MAX_CHARS + 1);
        for bad_body in [
            json!({"name": "   "}),
            json!({"name": too_long_name}),
            json!({"personality": too_long_persona}),
            json!({"conversations_expire_after_days": 15}),
        ] {
            let resp = phone.send("POST", "/computer-settings", bad_body.clone()).await;
            assert_eq!(resp.status(), 400, "expected 400 for {bad_body}");
        }

        assert_eq!(mac.st.app.cfg().agent.name, "River");
        assert_eq!(mac.st.app.cfg().conversations.expire_after_days, 7);
    }

    #[tokio::test]
    async fn phone_cannot_modify_security_sensitive_settings() {
        let mac = mac(vec![], |cfg| {
            cfg.llm.base_url = "https://keep-me.example/v1".into();
            cfg.agent.agent_link = false;
        })
        .await;
        let phone = mac.pair().await;
        let mode_before = mac.st.app.policy.mode().name().to_string();

        for forbidden_body in [
            json!({"phone_may_allow": true}),
            json!({"mode": "autonomous"}),
            json!({"unrestricted": true}),
            json!({"api_key": "sk-attacker"}),
            json!({"base_url": "https://evil.example/v1"}),
            json!({"workspace": "/"}),
            json!({"agent_link": true}),
            json!({"egress": "allow_all"}),
            json!({"allow_rules": ["*"]}),
            json!({"daemon_mode": true}),
            json!({"name": "OkName", "mode": "autonomous"}),
        ] {
            let resp = phone.send("POST", "/computer-settings", forbidden_body.clone()).await;
            assert!(
                resp.status().is_client_error(),
                "expected 4xx for forbidden payload {forbidden_body}, got {}",
                resp.status()
            );
        }

        assert_eq!(mac.st.app.policy.mode().name(), mode_before);
        assert!(!mac.st.app.policy.unrestricted());
        assert_eq!(mac.st.app.cfg().llm.base_url, "https://keep-me.example/v1");
        assert_eq!(mac.st.app.cfg().stored_api_key(), None);
        assert!(!mac.st.app.cfg().agent.agent_link);
    }
}
