//! "How well I know you": Heron guesses how the owner answers its questions, and counts how often it is
//! right. The first step towards Heron standing in for the owner.
//!
//! A guess is made without the answer: the model sees the question, earlier questions with their answers,
//! and facts from before the question. Nothing in Heron acts on a guess. It is never an approval, a
//! memory or part of another prompt, so a wrong guess costs nothing but the model call.
//!
//! Off until the owner turns it on, because their past answers then go to their AI model.

pub mod guess;
pub mod questions;
pub mod run;
pub mod score;
#[cfg(test)]
mod tests;

use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

const SETTINGS: &str = "stand_in:settings";
/// The most guesses in a day the owner can allow.
pub const MOST_A_DAY: u32 = 500;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub on: bool,
    /// The most questions Heron guesses in a day.
    pub daily: u32,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { on: false, daily: 100 }
    }
}

/// Off when what is stored can't be read.
pub fn settings(store: &Store) -> Settings {
    store.kv_get(SETTINGS).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

pub fn save_settings(store: &Store, s: &Settings) -> Result<()> {
    if !(1..=MOST_A_DAY).contains(&s.daily) {
        bail!("Choose between 1 and {MOST_A_DAY} guesses a day.");
    }
    store.kv_set(SETTINGS, &serde_json::to_string(s)?)
}

/// One guess, as kept. The question itself stays where it was asked.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Guess {
    /// The question's id ([`questions::Question::id`]).
    pub id: String,
    pub yes: bool,
    /// How sure the model said it was, from 50 to 100.
    pub sure: u8,
    pub why: String,
    pub at: i64,
    /// Made while the question was still open. Otherwise it was made later, without the answer.
    pub before: bool,
}

pub fn guesses(store: &Store) -> Result<Vec<Guess>> {
    Ok(store.guesses()?.iter().filter_map(|t| serde_json::from_str(t).ok()).collect())
}

/// Delete every guess, and what is kept to make them.
pub fn forget(store: &Store) -> Result<()> {
    store.forget_guesses()?;
    run::start_over(store)
}
