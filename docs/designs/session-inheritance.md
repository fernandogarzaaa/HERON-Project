# Heron: session inheritance

*   **Author:** fernandogarzaaa (drafted with Claude)
*   **Status:** The first part (find sessions and continue one) is built with this document. Routing to another account is designed here and not built.
*   **Date:** 2026-12-22

## The problem

The owner works in several AI tools on one Mac. When a Claude account reaches its usage limit, the work stops there, although a ChatGPT account could go on. Heron should know where each session ended and why, and hand the task to another model.

## What T3 Code does

Read at commit `8e08b98` of [pingdotgg/t3code](https://github.com/pingdotgg/t3code) (MIT).

| Question | T3 Code | Heron |
| --- | --- | --- |
| Where does it look? | Fixed folders for Claude Code, Codex and Pi, moved by `CLAUDE_CONFIG_DIR` and `CODEX_HOME` (`AgentSessionScanner.ts`). It never searches the disk. | The same idea, as a file the owner can edit: the directive. |
| What does it import? | User and assistant text of the last 30 days: the first request and the newest 200 messages. | The same limits on messages, 14 days by default. |
| Does it know how a session ended? | Not for an imported session. It records limits only for turns that ran inside T3 Code. | Yes, read from the last turn's records. This is the part Heron adds. |
| What happens at a limit? | If the owner chose it, the thread resumes **on the same account** when the limit resets (`usageLimitRecovery.ts`). | Offer another account. |
| How does context move between providers? | A budget of 16,000 tokens. The last request, last answer and first request go in first, then the rest from the newest back (`handoffBudget.ts`). Tool state and reasoning do not move. | The same order, about 12,000 tokens. |

## The directive

`src/inherit/directive.toml` names each tool, its folders, what a session file is called, and which reader understands it. `~/.heron/session_sources.toml` changes an entry or adds one, such as a second Claude login.

Heron does not scan the whole Mac. The tools use known folders, a full scan would read private files that have nothing to do with sessions, and macOS would ask for permission folder by folder.

What was checked on the owner's Mac on 2026-12-22:

| Tool | Sessions | State |
| --- | --- | --- |
| Codex | `~/.codex/sessions/<y>/<m>/<d>/rollout-*.jsonl`, older ones `.jsonl.zst` | Reader built. Record shapes checked against the owner's files. |
| Claude Code | `~/.claude/projects/<project>/<id>.jsonl` | Reader built from T3 Code's reader and Claude Code's documentation. **Not checked against the owner's files**: the folder could not be opened from the session that built this. |
| OpenCode, Kilo Code, Muse Code, Cline, T3 Code | Folder found | No reader yet. |
| Copilot CLI, Cursor | Folder found, with no transcripts in it | No reader yet. |

The ChatGPT and Claude websites and apps keep chats on their servers, so there is no session on the Mac to read. Codex sessions are the ChatGPT account's work that can be inherited.

## How a session ended

| State | Codex | Claude Code | Offered |
| --- | --- | --- | --- |
| Limited | The last turn's error is `usage_limit_exceeded`, or HTTP 429. Reset time: the full window in the last `rate_limits` | Claude Code's own message with `error: rate_limit`, or "You've hit your … limit" | Yes |
| Interrupted | `turn_aborted`, or an open turn with no change for 15 minutes | "[Request interrupted by user", or the same open turn | Yes |
| Failed | Any other error | Any other error of its own | Yes |
| Refused | `cyber_policy` | `stop_reason: refusal` | **No** |
| Running | An open turn that changed in the last 15 minutes | The same | No |
| Finished | `task_complete` without an error | `stop_reason: end_turn` | No |

*   A limit without a full window, such as a workspace out of credits, has no reset time.
*   A refused request is not a limit. Heron never passes it to another provider.
*   Subagents' files, `codex exec` runs and Heron's own CLI calls are not sessions. On the owner's Mac, 236 of the older Codex files were Heron's own calls.

## Continuing a session

`POST /api/inherit/continue {"key": "codex:<id>"}` reads the file again, starts a conversation and returns it. A second call for the same, unchanged session returns the same conversation.

The first message holds Heron's fixed words, then the old session inside an outside-content block: title, folder, branch, why it stopped, changed files, and the messages that fit the budget. The model is told to look at the folder first, because files may have changed.

## Safety

1.  **Off by default.** Heron reads no session until the owner turns it on. Seeing that a tool's folder exists opens nothing.
2.  **Read-only.** Heron never writes to another tool's folder. Links are not followed, and a key is matched against ids, never used as a path.
3.  **Tainted from the start.** An old session can hold web pages and tool output. Changes and sends ask first, as in any conversation that read outside content.
4.  **Credentials removed.** Text that looks like a key, token or password is redacted before it reaches a model. This is pattern matching and can miss one.
5.  **Another provider sees the text.** Continuing a Claude session on ChatGPT sends that session's text to OpenAI. The owner's approval of the handoff covers it.

## Next: another account

Built on model accounts (`src/accounts.rs`, branch `claude/project-thread-2gh5ki`), once they land:

1.  `continue` takes an account and binds the conversation with `accounts::bind_session`.
2.  Without one, Heron picks the first of `accounts::available` whose provider is not the one that ran out.
3.  A limit read from a session is recorded with `accounts::note_limited` when the session's login is that account's login.
4.  A Heron conversation that reaches its own limit moves the same way.
5.  `[inherit] on_limit` is `ask` (a card with the chosen account, the default) or `auto`, which the owner turns on.
