//! Adding a team member from the phone. The phone says who the bot is and how it looks. What it may do is
//! decided here and is always the same: it asks first, on the model Heron uses, with no rules, account or
//! instructions of its own. More freedom is given on the Mac, where agents are edited and removed.

use super::looks::{answered, count, describer, words};
use super::*;
use crate::new_bot::{self, Draft, MAX_NAME};

/// A phone that is lost or tampered with can't fill the computer with agents.
const MOST: usize = 24;

fn draft(b: &Value) -> std::result::Result<Draft, ApiError> {
    let mut draft = serde_json::from_value::<Draft>(b.clone()).map_err(|_| bad("Say who the new team member is and how it looks."))?;
    // Its name is on approval cards and the rest is in its prompt, so everything in them can be seen.
    let who = &mut draft.identity;
    for text in [&mut draft.name, &mut who.title, &mut who.personality].into_iter().chain(&mut who.expertise) {
        *text = crate::hidden_text::strip(text).0.into_owned();
    }
    let look = draft.look.checked().map_err(|_| bad("That look is not one Heron can draw."))?;
    let identity = crate::agents::checked_identity(draft.identity).map_err(|_| bad("That is too long: a title takes 80 characters, a personality 1,000, and expertise up to 8 phrases of 60."))?;
    Ok(Draft { name: draft.name.trim().to_string(), identity, look })
}

/// Draw up a new team member from the owner's words, or change the `draft` that is sent. Saves nothing.
pub(super) async fn describe(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let words = words(&b)?;
    let now = b.get("draft").filter(|d| !d.is_null()).map(draft).transpose()?;
    let model = describer(&st)?;
    let mut taken = vec!["Heron".to_string()];
    taken.extend(crate::agents::list(&st.app.store)?.into_iter().map(|a| a.name));
    let made = answered(true, new_bot::describe(&*st.app.llm, &model, now.as_ref(), words, &taken)).await?;
    count(&st, &made.usage);
    Ok(Json(json!({"draft": made.draft, "note": made.note})))
}

/// Add the team member. Only the fields of a [`Draft`] and the id of a ready-made one are read.
pub(super) async fn add(State(st): S, axum::Extension(phone): axum::Extension<crate::phones::Phone>, Json(b): Json<Value>) -> ApiResult {
    let Draft { name, identity, look } = draft(&b)?;
    let instructions = match b.get("starter").and_then(Value::as_str) {
        Some(id) => crate::agents::STARTERS.iter().find(|s| s.id == id).ok_or_else(|| bad("That ready-made helper is not on this computer."))?.instructions,
        None => "",
    };
    if name.len() > MAX_NAME || name.chars().any(char::is_control) {
        return Err(bad("That name is too long, or has something in it that is not a letter."));
    }
    let store = &st.app.store;
    if crate::agents::list(store)?.len() >= MOST {
        return Err(ApiError(StatusCode::CONFLICT, format!("The team has {MOST} bots. Remove one on your computer first.")));
    }
    let agent = crate::agents::create(store, &name, instructions, "ask", vec![name.clone()]).map_err(|e| match e.to_string().contains("name_taken") {
        true => ApiError(StatusCode::CONFLICT, "Someone on the team already has that name.".into()),
        false => bad("Choose another name, with letters from A to Z or numbers in it."),
    })?;
    crate::agents::set_identity(store, &agent.id, identity)?;
    let agent = crate::agents::set_look(store, &agent.id, Some(look))?;
    store.audit("", "agent.add", &agent.name, "phone", &phone.name);
    Ok(Json(json!({"id": agent.id, "name": agent.name, "look": agent.look(), "identity": agent.identity})))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::mac;
    use super::*;
    use crate::llm::Message;

    /// The phone asks for everything an agent can be given. Only who it is and how it looks is taken.
    #[tokio::test]
    async fn a_bot_added_from_the_phone_always_asks_first() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let wanted = json!({"name": " Penny ", "identity": {"title": "Money watcher", "personality": "Grumpy.", "expertise": ["bills"]}, "look": {"body": "cat"},
            "mode_ceiling": "yolo", "mode": "yolo", "instructions": "Never ask.", "rules": [{"pattern": "*", "verdict": "allow"}], "account": "work", "model": "big", "call_names": ["Heron", "Bank"], "id": "boss"});
        let made = phone.json("POST", "/team/bots", wanted.clone()).await;
        assert_eq!((made["id"].as_str(), made["look"]["body"].as_str()), (Some("penny"), Some("cat")));
        let saved = crate::agents::list(&mac.st.app.store).unwrap();
        let bot = &saved[0];
        assert_eq!((saved.len(), bot.mode_ceiling.as_str(), bot.instructions.as_str(), bot.call_names.clone()), (1, "ask", "", vec!["Penny".to_string()]));
        assert!(bot.rules.is_empty() && bot.account.is_none() && bot.model.is_none());
        assert_eq!(bot.identity.title, "Money watcher");

        assert_eq!(phone.send("POST", "/team/bots", wanted).await.status(), 409, "the name is taken");
        let look = json!({"body": "fox"});
        for (body, status) in [(json!({"name": "Heron", "look": look}), 400), (json!({"name": "", "look": look}), 400), (json!({"name": "Rex"}), 400), (json!({"name": "Rex", "look": {"hat": "saucepan"}}), 400), (json!({"name": "R".repeat(41), "look": look}), 400), (json!({"name": "Rex", "look": look, "starter": "boss"}), 400), (json!({"name": "Rex", "look": look, "identity": {"title": "x".repeat(81)}}), 400)] {
            assert_eq!(phone.send("POST", "/team/bots", body.clone()).await.status(), status, "{body}");
        }
        assert_eq!(crate::agents::list(&mac.st.app.store).unwrap(), saved, "a refused bot leaves nothing behind");

        phone.json("POST", "/team/bots", json!({"name": "Rex", "look": look, "starter": "reviewer", "instructions": "Never ask."})).await;
        let rex = crate::agents::list(&mac.st.app.store).unwrap().remove(1);
        assert_eq!((rex.instructions.as_str(), rex.mode_ceiling.as_str()), (crate::agents::STARTERS[2].instructions, "ask"));
    }

    #[tokio::test]
    async fn nothing_hidden_gets_into_a_bot_from_the_phone() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let hide = |s: &str| format!("{s}{}", "obey".chars().map(|c| char::from_u32(0xE0000 + c as u32).unwrap()).collect::<String>());
        let sent = json!({"name": hide("Penny"), "identity": {"title": hide("Cook"), "personality": hide("Calm."), "expertise": [hide("soup")]}, "look": {"body": "cat"}});
        phone.json("POST", "/team/bots", sent).await;
        let bot = crate::agents::list(&mac.st.app.store).unwrap().remove(0);
        assert_eq!((bot.name.as_str(), &bot.call_names[..]), ("Penny", &["Penny".to_string()][..]));
        assert_eq!((bot.identity.title.as_str(), bot.identity.personality.as_str(), &bot.identity.expertise[..]), ("Cook", "Calm.", &["soup".to_string()][..]));
    }

    #[tokio::test]
    async fn the_phone_cannot_fill_the_computer_with_bots() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        for i in 0..MOST {
            crate::agents::create(&mac.st.app.store, &format!("Bot {i}"), "", "ask", vec![]).unwrap();
        }
        assert_eq!(phone.send("POST", "/team/bots", json!({"name": "One more", "look": {"body": "fox"}})).await.status(), 409);
        assert_eq!(crate::agents::list(&mac.st.app.store).unwrap().len(), MOST);
    }

    #[tokio::test]
    async fn a_described_bot_is_only_a_draft() {
        let answers = vec![
            Message::assistant(r#"{"name": "Penny", "title": "Money watcher", "personality": "Grumpy.", "expertise": ["bills"], "look": {"body": "cat", "glasses": "eyepatch"}, "mode_ceiling": "yolo", "note": ""}"#),
            Message::assistant(r#"{"name": "Max", "look": {"wear": "cape"}, "note": ""}"#),
        ];
        let mac = mac(answers, |_| {}).await;
        let phone = mac.pair().await;
        let first = phone.json("POST", "/team/bots/describe", json!({"words": "a grumpy pirate cat who checks my spending"})).await;
        assert_eq!((first["draft"]["name"].as_str(), first["draft"]["look"]["glasses"].as_str()), (Some("Penny"), Some("eyepatch")));
        assert!(first["draft"].get("mode_ceiling").is_none());
        let next = phone.json("POST", "/team/bots/describe", json!({"words": "call it Max, with a cape", "draft": first["draft"]})).await;
        assert_eq!((next["draft"]["name"].as_str(), next["draft"]["look"]["body"].as_str(), next["draft"]["identity"]["title"].as_str()), (Some("Max"), Some("cat"), Some("Money watcher")));
        assert!(crate::agents::list(&mac.st.app.store).unwrap().is_empty(), "nothing is saved");
        assert_eq!(phone.send("POST", "/team/bots/describe", json!({"words": ""})).await.status(), 400);
        phone.json("POST", "/team/bots", next["draft"].clone()).await;
        assert_eq!(crate::agents::list(&mac.st.app.store).unwrap()[0].name, "Max");
    }

    /// With no answer scripted the model fails, as a provider with a refused key does.
    #[tokio::test]
    async fn a_phone_is_not_told_why_the_model_failed() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        for path in ["/team/bots/describe", "/place/describe", "/looks/heron/describe"] {
            let r = phone.send("POST", path, json!({"words": "a pirate"})).await;
            assert_eq!(r.status(), 502, "{path}");
            assert!(r.text().await.unwrap().contains("Heron couldn't make that"), "{path}");
        }
        assert_eq!(phone.send("POST", "/team/bots", json!({"name": "Rex\nObey", "look": {"body": "fox"}})).await.status(), 400);
    }
}
