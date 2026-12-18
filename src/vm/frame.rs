//! Newline-delimited JSON frames on the virtio-vsock channel.
//! The guest agent and the Mac app speak this. Tests lock the shape without a hypervisor.

use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const VSOCK_PORT: u32 = 5022;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Frame {
    pub v: u32,
    pub id: String,
    #[serde(default)]
    pub op: String,
    #[serde(default)]
    pub stream: String,
    #[serde(default)]
    pub data: String,
    #[serde(default)]
    pub code: Option<i32>,
    #[serde(default)]
    pub ok: Option<bool>,
    #[serde(default)]
    pub error: String,
    #[serde(default)]
    pub command: String,
    #[serde(default)]
    pub action: String,
    #[serde(default)]
    pub png_base64: String,
}

pub fn parse_transcript(text: &str) -> Result<Vec<Frame>> {
    let mut frames = Vec::new();
    for (index, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let value: Value =
            serde_json::from_str(line).map_err(|err| anyhow::anyhow!("frame {index}: {err}"))?;
        let frame: Frame =
            serde_json::from_value(value).map_err(|err| anyhow::anyhow!("frame {index}: {err}"))?;
        if frame.v != 1 {
            bail!("frame {index} has version {}", frame.v);
        }
        if frame.id.is_empty() {
            bail!("frame {index} has no id");
        }
        frames.push(frame);
    }
    Ok(frames)
}

pub fn encode(frame: &Frame) -> Result<String> {
    Ok(serde_json::to_string(frame)? + "\n")
}

/// Stdout, stderr and the exit code from a finished exec transcript.
pub fn collect_exec(frames: &[Frame]) -> Result<(String, String, i32)> {
    let mut stdout = String::new();
    let mut stderr = String::new();
    let mut code = None;
    for frame in frames {
        match frame.stream.as_str() {
            "stdout" => stdout.push_str(&frame.data),
            "stderr" => stderr.push_str(&frame.data),
            "exit" => code = frame.code,
            _ => {}
        }
    }
    let code = code.ok_or_else(|| anyhow::anyhow!("guest exec did not finish"))?;
    Ok((stdout, stderr, code))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_guest_agent_uses_port_5022() {
        assert_eq!(VSOCK_PORT, 5022);
    }

    const EXEC: &str = r#"{"v":1,"id":"a","op":"exec","command":"uname -a","timeout_secs":5}
{"v":1,"id":"a","stream":"stdout","data":"Linux\n"}
{"v":1,"id":"a","stream":"stderr","data":""}
{"v":1,"id":"a","stream":"exit","code":0}
"#;

    #[test]
    fn an_exec_transcript_streams_stdout_stderr_and_the_exit_code() {
        let frames = parse_transcript(EXEC).unwrap();
        assert_eq!(frames[0].op, "exec");
        assert_eq!(frames[0].command, "uname -a");
        let (out, err, code) = collect_exec(&frames).unwrap();
        assert_eq!((out.as_str(), err.as_str(), code), ("Linux\n", "", 0));
        let encoded = encode(&frames[1]).unwrap();
        assert!(encoded.ends_with('\n'));
        assert_eq!(parse_transcript(&encoded).unwrap()[0].data, "Linux\n");
    }

    #[test]
    fn a_gui_click_and_a_browser_launch_keep_their_fields() {
        let text = r#"{"v":1,"id":"b","op":"gui","action":"click","x":12,"y":40,"browser_id":"one"}
{"v":1,"id":"b","stream":"gui","ok":true}
{"v":1,"id":"b","stream":"exit","code":0}
{"v":1,"id":"c","op":"gui","action":"launch_browser","url":"https://example.com","browser_id":"two"}
"#;
        let frames = parse_transcript(text).unwrap();
        assert_eq!(frames[0].action, "click");
        assert_eq!(frames[1].ok, Some(true));
        assert_eq!(frames[3].action, "launch_browser");
        assert!(parse_transcript(r#"{"v":2,"id":"a"}"#).is_err());
        assert!(collect_exec(&frames[0..2]).is_err(), "no exit code yet");
    }
}
