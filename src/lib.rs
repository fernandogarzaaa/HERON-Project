//! Heron — a local-first personal AI agent.
pub mod agent;
pub mod agents;
pub mod ambient;
pub mod app;
pub mod brief;
pub mod browser;
pub mod channel;
pub mod channel_pair;
pub mod cli_llm;
pub mod computer;
pub mod config;
pub mod connectors;
mod credential_transaction;
pub mod egress;
pub mod embed;
pub mod eval;
pub mod events;
mod fieldcrypt;
pub mod journal;
pub mod kokoro;
pub mod llm;
pub mod mail;
pub mod mcp;
pub mod meeting;
pub mod memory;
pub mod oauth;
pub mod permissions;
pub mod pocket;
pub mod persona;
pub mod proactivity_events;
pub mod protect;
pub mod repeat;
pub mod runs;
pub mod run_undo;
pub mod risk_notice;
pub mod sandbox;
pub mod schedule;
pub mod service;
pub mod server;
pub mod skills;
pub mod sources;
pub mod speech;
pub mod store;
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
pub mod voice;
pub mod workflow;
