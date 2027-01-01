//! Read a line range of a tool result stored for this conversation.

use super::{arg_str, opt_i64, schema, FnTool, ToolCtx};
use crate::permissions::Effect;
use anyhow::Result;
use serde_json::{json, Value};

fn local_read(_: &Value, _: &ToolCtx) -> Effect {
    Effect::LocalRead
}

fn summary(args: &Value) -> String {
    let handle = super::opt_str(args, "handle").unwrap_or("?");
    let start = opt_i64(args, "start_line").unwrap_or(1).max(1);
    match opt_i64(args, "end_line") {
        Some(end) => format!("lines {start}-{end} of {handle}"),
        None => format!("from line {start} of {handle}"),
    }
}

async fn read(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let handle = arg_str(args, "handle")?;
    let start = opt_i64(args, "start_line").unwrap_or(1).max(1) as usize;
    let end = opt_i64(args, "end_line").map(|n| n.max(1) as usize).unwrap_or(0);
    let from = opt_i64(args, "start_char").unwrap_or(1).max(1) as usize;
    // The turn cuts a longer result in its middle.
    crate::context_arch::read_tool_page(&ctx.cfg.home, &ctx.session_id, handle, start, end, from, ctx.cfg.agent.max_tool_output_chars)
}

pub fn tool() -> FnTool {
    FnTool {
        name: crate::context_arch::READ_TOOL,
        description: "Read a line range of a tool result that was stored for this conversation. The preview names the handle, the total size and the line count. start_line and end_line are 1-based and inclusive; omit end_line to read a window from start_line. At most 200 lines come back. When a line is too long for one page, the page names the start_char to read on from. The stored result is unchanged.",
        parameters: schema(
            json!({
                "handle": {"type": "string", "description": "Handle from an offloaded tool result, such as out_0123abcd4567ef89"},
                "start_line": {"type": "integer", "description": "First line to read, 1-based. Default 1."},
                "end_line": {"type": "integer", "description": "Last line to read, inclusive. Omit for a short window from start_line."},
                "start_char": {"type": "integer", "description": "Character of start_line to begin at, 1-based. Default 1. Only for a line that goes on after a page."}
            }),
            &["handle"],
        ),
        summary,
        risk: local_read,
        detail: None,
        untrusted: false,
        target: None,
        run: |a, c| Box::pin(read(a, c)),
    }
}
