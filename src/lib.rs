//! Heron — a local-first personal AI agent.
pub mod agent;
pub mod alerts;
pub mod ask_rules;
pub mod audit_head;
pub mod agents;
pub mod ambient;
pub mod app;
pub mod bot_channel;
pub mod brief;
pub mod browser;
pub mod channel;
pub mod channel_pair;
pub mod cli_llm;
pub mod install;
pub mod code_mode;
pub mod computer;
pub mod config;
pub mod connectors;
pub mod discord_bot;
mod credential_transaction;
pub mod egress;
pub mod email_bot;
pub mod embed;
pub mod grant_usage;
pub mod eval;
pub mod evolution;
pub mod hermes;
pub mod events;
mod fieldcrypt;
pub mod job_opts;
pub mod intelligence;
pub mod journal;
#[cfg(kani)]
mod kani_proofs;
#[cfg(test)]
mod invariants;
pub mod kokoro;
pub mod link;
pub mod llm;
pub mod login_fill;
pub mod mail;
pub mod mcp;
pub mod meeting;
pub mod memory;
pub mod oauth;
pub mod permissions;
pub mod pocket;
pub mod recipes;
pub mod persona;
pub mod profile_card;
pub mod proactive;
pub mod proactivity_events;
pub mod protect;
pub mod repeat;
pub mod review;
pub mod runs;
pub mod run_diff;
pub mod run_undo;
pub mod risk_notice;
pub mod sandbox;
pub mod self_model;
pub mod schedule;
pub mod service;
pub mod server;
pub mod session_search;
pub mod skills;
pub mod slack_bot;
pub mod snapshot;
pub mod sources;
pub mod speech;
pub mod store;
pub mod teams_bot;
pub mod telegram;
pub mod test_isolation;
pub mod toolchain;
pub mod tools;
/// Slint view logic: the Chat and Views lane state machines.
/// These are pure Rust (no Slint dependency) so `cargo test --lib`
/// covers them. The desktop binary's `views_slint.rs` glue drives
/// them through the generated MainWindow.
pub mod ui;
pub mod ui_prefs;
pub mod usage;
pub mod util;
pub mod voices;
pub mod wake;
pub mod webhook;
pub mod voice;
pub mod workflow;
#[cfg(test)]
#[path = "bug_props/gen.rs"]
pub(crate) mod prop_gen;
