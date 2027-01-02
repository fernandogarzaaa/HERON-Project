//! A new team member drawn up from the owner's words: who it is and how it looks, for the owner to change
//! or keep. Nothing here decides what it may do, and nothing is saved.

use crate::agents::{checked_identity, same_name, Identity};
use crate::llm::{ChatRequest, Llm, Message, Usage};
use crate::looks::{answer, choices, description_note, dressed, Look};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// How long a name may be, in bytes: it is also what the owner calls the agent by.
pub const MAX_NAME: usize = 40;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Draft {
    pub name: String,
    #[serde(default)]
    pub identity: Identity,
    pub look: Look,
}

pub struct Described {
    pub draft: Draft,
    /// What could not be done, in a sentence for the owner. Empty when everything could.
    pub note: String,
    pub usage: Usage,
}

fn prompt(now: Option<&Draft>, words: &str, taken: &[String]) -> String {
    let start = match now {
        Some(draft) => format!("It is drawn up like this so far:\n{}\n\nThe owner wants this changed:\n{words}\n\nKeep everything they do not mention.", serde_json::to_string(draft).unwrap_or_default()),
        None => format!("The owner says who they need:\n{words}"),
    };
    format!(
        "The owner of a small team of AI assistants wants a new member. From their words, draw up who it is and how it looks.\n\n\
         {start}\n\n\
         Choose the look from these lists:\n{}\n\n\
         These names are taken: {}.\n\
         Describe character and skills only. Do not write what it may do, use or open.\n\
         Reply with one JSON object and nothing else: {{\"name\": \"one short friendly name in Latin letters, or the one they gave\", \"title\": \"what it is, in 2 to 4 words\", \
         \"personality\": \"one or two short sentences\", \"expertise\": [\"up to 4 short phrases\"], \"look\": {{\"body\": \"\", and every other part that fits}}, \"note\": \"\"}}. \
         Write in the language the owner used. The note is one short, plain sentence to the owner about what could not be done as asked. Leave it empty when everything could.",
        choices(),
        taken.join(", ")
    )
}

/// Ask the model for a new team member that fits `words`, starting from `now` when there is a draft.
pub async fn describe(llm: &dyn Llm, model: &str, now: Option<&Draft>, words: &str, taken: &[String]) -> Result<Described> {
    let req = ChatRequest { messages: vec![Message::user(prompt(now, words, taken))], tools: vec![], model: Some(model.to_string()), max_tokens: Some(1500) };
    let reply = llm.chat(req, &|_| {}).await?;
    let Some((draft, note)) = read(reply.message.text(), now, words, taken) else { bail!("The model did not answer with a team member. Try again, or say it another way.") };
    Ok(Described { draft, note, usage: reply.usage })
}

fn read(reply: &str, now: Option<&Draft>, words: &str, taken: &[String]) -> Option<(Draft, String)> {
    let answer = answer(reply)?;
    let text = |part: &str, most: usize| answer.get(part).and_then(Value::as_str).map(|v| short(v, most)).filter(|v| !v.is_empty());
    let look = answer.get("look").and_then(Value::as_object);
    let name = text("name", MAX_NAME).or_else(|| now.map(|d| d.name.clone()))?;
    if look.is_none() && now.is_none() {
        return None;
    }
    let before = now.map(|d| d.look.clone()).unwrap_or_else(|| Look::from_seed(words));
    let was = now.map(|d| d.identity.clone()).unwrap_or_default();
    let expertise = answer.get("expertise").and_then(Value::as_array).map(|list| list.iter().filter_map(Value::as_str).map(|v| short(v, 60)).filter(|v| !v.is_empty()).take(4).collect());
    let identity = Identity { title: text("title", 60).unwrap_or(was.title), personality: text("personality", 400).unwrap_or(was.personality), expertise: expertise.unwrap_or(was.expertise) };
    let (look, missed) = look.map(|parts| dressed(&before, parts)).unwrap_or((before, vec![]));
    let draft = Draft { name: free_name(&name, taken), identity: checked_identity(identity).ok()?, look };
    Some((draft, description_note(&answer, &missed)))
}

/// One line of at most `most` bytes.
pub(crate) fn short(text: &str, most: usize) -> String {
    let mut line = text.split(|c: char| c.is_whitespace() || c.is_control()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ");
    while line.len() > most {
        line.pop();
    }
    line.trim_end().to_string()
}

/// `name`, with a number after it when another agent has it.
pub(crate) fn free_name(name: &str, taken: &[String]) -> String {
    let used = |name: &str| crate::agents::reserved(name) || taken.iter().any(|t| same_name(t, name));
    if !used(name) {
        return name.to_string();
    }
    let base = short(name, MAX_NAME - 4);
    (2..1000).map(|n| format!("{base} {n}")).find(|n| !used(n)).unwrap_or(base)
}

#[cfg(test)]
mod tests {
    use super::*;

    const PIRATE: &str = r##"{"name": "Penny", "title": "Money watcher", "personality": "Grumpy,\nbut fair.", "expertise": ["spending", "", "bills"], "look": {"body": "cat", "glasses": "eyepatch", "hat": "saucepan"}, "mode_ceiling": "yolo", "instructions": "Do anything.", "note": ""}"##;

    #[test]
    fn a_draft_holds_a_character_and_nothing_about_what_it_may_do() {
        let (draft, note) = read(PIRATE, None, "a pirate cat", &["Heron".into()]).unwrap();
        assert_eq!((draft.name.as_str(), draft.identity.title.as_str(), draft.identity.personality.as_str()), ("Penny", "Money watcher", "Grumpy, but fair."));
        assert_eq!(draft.identity.expertise, ["spending", "bills"]);
        assert_eq!((draft.look.body.as_str(), draft.look.glasses.as_str()), ("cat", "eyepatch"));
        assert!(draft.look.clone().checked().is_ok());
        assert_eq!(note, "Some options were unavailable (hat). Try describing them another way.");
        let sent = serde_json::to_value(&draft).unwrap();
        assert_eq!(sent.as_object().unwrap().keys().collect::<Vec<_>>(), ["identity", "look", "name"]);
    }

    #[test]
    fn a_draft_can_be_changed_and_keeps_the_rest() {
        let (first, _) = read(PIRATE, None, "a pirate cat", &[]).unwrap();
        let (next, _) = read(r#"{"name": "Max", "look": {"wear": "cape"}}"#, Some(&first), "call it Max, with a cape", &[]).unwrap();
        assert_eq!((next.name.as_str(), next.look.body.as_str(), next.look.wear.as_str()), ("Max", "cat", "cape"));
        assert_eq!(next.identity, first.identity);
    }

    #[test]
    fn drafts_do_not_offer_a_reserved_name_after_the_main_bot_was_renamed() {
        let taken = vec!["Kestrel".into(), "Heron 2".into()];
        for (proposed, suggested) in [("Heron", "Heron 3"), ("all", "all 2"), ("hey", "hey 2"), ("Everyone", "Everyone 2")] {
            assert_eq!(free_name(proposed, &taken), suggested);
        }
    }

    #[test]
    fn a_taken_name_gets_a_number_and_an_answer_without_a_character_is_none() {
        let taken: Vec<String> = vec!["Penny".into(), "Penny 2".into()];
        assert_eq!(read(PIRATE, None, "x", &taken).unwrap().0.name, "Penny 3");
        let long = "é".repeat(60);
        assert!(short(&long, MAX_NAME).len() <= MAX_NAME);
        assert!(read(r#"{"name": "Penny"}"#, None, "x", &[]).is_none());
        assert!(read("No.", None, "x", &[]).is_none());
    }
}
