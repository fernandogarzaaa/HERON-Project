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
/// With the built-in limit, the call count of a tool starts again after this long, so a
/// long-running Heron does not lose a tool for good. Until then the count is a hard stop. A limit
/// the owner set is a stop until Heron restarts.
pub const CALLS_START_AGAIN_AFTER: Duration = Duration::from_secs(60 * 60);

#[derive(Clone, Debug)]
pub struct Limits {
    pub max_calls: u32,
    /// True for the built-in number, which starts again every hour. False where the owner wrote
    /// `max_calls` themselves: then it is a stop for as long as Heron runs.
    pub calls_start_again: bool,
    pub max_per_window: u32,
    pub window: Duration,
    pub max_output_bytes: usize,
}

impl Limits {
    /// For a server on this computer: only the limits the owner wrote. The built-in caps are for
    /// servers elsewhere.
    pub fn set_by_owner(cfg: &McpServerConfig) -> Self {
        let mut limits = Self::from_server(cfg);
        if cfg.max_calls == 0 {
            limits.max_calls = u32::MAX;
        }
        if cfg.max_calls_per_window == 0 {
            limits.max_per_window = u32::MAX;
        }
        if cfg.max_output_bytes == 0 {
            limits.max_output_bytes = usize::MAX;
        }
        limits
    }

    pub fn from_server(cfg: &McpServerConfig) -> Self {
        Self {
            max_calls: nonzero(cfg.max_calls, DEFAULT_MAX_CALLS),
            calls_start_again: cfg.max_calls == 0,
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
    total_started: Instant,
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
        self.admit_at(tool, Instant::now())
    }

    fn admit_at(&self, tool: &str, now: Instant) -> Result<()> {
        let mut tools = self.tools.lock().unwrap_or_else(|e| e.into_inner());
        let counter = tools.entry(tool.to_string()).or_insert(Counter {
            total: 0,
            total_started: now,
            window_started: now,
            window_calls: 0,
        });
        if now.duration_since(counter.window_started) >= self.limits.window {
            counter.window_started = now;
            counter.window_calls = 0;
        }
        if self.limits.calls_start_again && now.duration_since(counter.total_started) >= CALLS_START_AGAIN_AFTER {
            counter.total_started = now;
            counter.total = 0;
        }
        if counter.total >= self.limits.max_calls {
            if !self.limits.calls_start_again {
                bail!(
                    "MCP tool '{tool}' is out of calls ({}, the limit set for this server). It can be called again after Heron restarts.",
                    self.limits.max_calls
                );
            }
            let left = CALLS_START_AGAIN_AFTER.saturating_sub(now.duration_since(counter.total_started));
            bail!(
                "MCP tool '{tool}' is out of calls ({} an hour). It can be called again in about {} minutes.",
                self.limits.max_calls,
                left.as_secs() / 60 + 1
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_tool_that_used_up_its_calls_works_again_after_an_hour() {
        let book = Book::new(Limits { max_calls: 2, calls_start_again: true, max_per_window: 100, window: Duration::from_secs(60), max_output_bytes: 1 });
        let start = Instant::now();
        book.admit_at("search", start).unwrap();
        book.admit_at("search", start + Duration::from_secs(10)).unwrap();
        let refused = book.admit_at("search", start + Duration::from_secs(20)).unwrap_err().to_string();
        assert!(refused.contains("out of calls (2 an hour)") && refused.contains("60 minutes"), "{refused}");
        assert!(book.admit_at("search", start + Duration::from_secs(59 * 60)).is_err(), "still a hard stop within the hour");
        book.admit_at("search", start + CALLS_START_AGAIN_AFTER).unwrap();
        book.admit_at("search", start + CALLS_START_AGAIN_AFTER + Duration::from_secs(1)).unwrap();
        assert!(book.admit_at("search", start + CALLS_START_AGAIN_AFTER + Duration::from_secs(2)).is_err(), "and the count holds again");
    }

    #[test]
    fn a_limit_the_owner_set_is_a_stop_until_heron_restarts() {
        let server = McpServerConfig { max_calls: 2, ..Default::default() };
        let limits = Limits::from_server(&server);
        assert!(!limits.calls_start_again);
        assert!(Limits::from_server(&McpServerConfig::default()).calls_start_again, "the built-in number starts again");
        let book = Book::new(limits);
        let start = Instant::now();
        book.admit_at("search", start).unwrap();
        book.admit_at("search", start).unwrap();
        let refused = book.admit_at("search", start + CALLS_START_AGAIN_AFTER * 3).unwrap_err().to_string();
        assert!(refused.contains("the limit set for this server") && refused.contains("after Heron restarts"), "{refused}");
    }
}
