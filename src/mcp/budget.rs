//! Per-tool call and byte budgets for one remote MCP server.
//!
//! Each tool has its own counter. A call that would pass the count or the rate
//! window is refused before any request is sent. A result over the byte cap is
//! refused and is not returned. A result under that cap but over the
//! conversation's offload threshold is stored through the tool-output seam.

use crate::config::McpServerConfig;
use anyhow::{bail, Result};
use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub const DEFAULT_MAX_CALLS: u32 = 32;
pub const DEFAULT_MAX_PER_WINDOW: u32 = 8;
pub const DEFAULT_WINDOW_SECS: u64 = 60;
/// One quarter of a megabyte. Larger remote results are refused outright.
pub const DEFAULT_MAX_OUTPUT_BYTES: usize = 256 * 1024;

#[derive(Clone, Debug)]
pub struct Limits {
    pub max_calls: u32,
    pub max_per_window: u32,
    pub window: Duration,
    pub max_output_bytes: usize,
}

impl Limits {
    pub fn from_server(cfg: &McpServerConfig) -> Self {
        Self {
            max_calls: nonzero(cfg.max_calls, DEFAULT_MAX_CALLS),
            max_per_window: nonzero(cfg.max_calls_per_window, DEFAULT_MAX_PER_WINDOW),
            window: Duration::from_secs(if cfg.budget_window_secs == 0 {
                DEFAULT_WINDOW_SECS
            } else {
                cfg.budget_window_secs
            }),
            max_output_bytes: if cfg.max_output_bytes == 0 {
                DEFAULT_MAX_OUTPUT_BYTES
            } else {
                cfg.max_output_bytes
            },
        }
    }
}

fn nonzero(value: u32, default: u32) -> u32 {
    if value == 0 {
        default
    } else {
        value
    }
}

struct Counter {
    total: u32,
    window_started: Instant,
    window_calls: u32,
}

pub struct Book {
    limits: Limits,
    tools: Mutex<HashMap<String, Counter>>,
}

impl Book {
    pub fn new(limits: Limits) -> Self {
        Self {
            limits,
            tools: Mutex::new(HashMap::new()),
        }
    }

    pub fn limits(&self) -> &Limits {
        &self.limits
    }

    /// Reserve one call for `tool`. The reservation stands even if the server later fails.
    pub fn admit(&self, tool: &str) -> Result<()> {
        let mut tools = self.tools.lock().unwrap_or_else(|e| e.into_inner());
        let now = Instant::now();
        let counter = tools.entry(tool.to_string()).or_insert(Counter {
            total: 0,
            window_started: now,
            window_calls: 0,
        });
        if now.duration_since(counter.window_started) >= self.limits.window {
            counter.window_started = now;
            counter.window_calls = 0;
        }
        if counter.total >= self.limits.max_calls {
            bail!(
                "MCP tool '{tool}' is out of calls ({})",
                self.limits.max_calls
            );
        }
        if counter.window_calls >= self.limits.max_per_window {
            bail!(
                "MCP tool '{tool}' is out of calls for this window ({})",
                self.limits.max_per_window
            );
        }
        counter.total += 1;
        counter.window_calls += 1;
        Ok(())
    }

    /// Refuse a result this large. The message does not contain the result.
    pub fn output_allowed(&self, bytes: usize) -> Result<()> {
        if bytes > self.limits.max_output_bytes {
            bail!(
                "MCP tool output exceeded the byte budget ({} bytes)",
                self.limits.max_output_bytes
            );
        }
        Ok(())
    }
}
