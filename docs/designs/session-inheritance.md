# Heron: session inheritance

*   **Author:** fernandogarzaaa (drafted with Claude)
*   **Status:** The first part (find sessions and continue one) is built with this document. Moving to another account builds on model accounts.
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
| What happens at a limit? | If the owner chose it, the thread resumes **on the same account** when the limit resets (`usageLimitRecovery.ts`). | Go on with another account, or ask first. |
| How does context move between providers? | A budget of 16,000 tokens. The last request, last answer and first request go in first, then the rest from the newest back (`handoffBudget.ts`). Tool state and reasoning do not move. | The same order, about 12,000 tokens. |

## Picking up work on Mac or iPhone

With discovery enabled, both apps group sessions by source ID. Two installations
can have the same display name. Selecting one imports only sessions from that source.
Import and Continue send text to the provider that takes over. Choose Ask first
before enabling discovery if you want to review account switches.

An idle pass can save redacted excerpts as unconfirmed outside memories. It
considers up to 80 changed sessions at a time. Unchanged sessions leave room for
older ones on the next pass. A memory and its import markers are saved together.
Retrying the same excerpt does not add another memory.

## The directive

`src/inherit/directive.toml` names each tool, its folders, what a session file is called, and which reader understands it. `~/.heron/session_sources.toml` changes an entry or adds one, such as a second Claude login.

Heron does not scan the whole Mac. The tools use known folders, a full scan would read private files that have nothing to do with sessions, and macOS would ask for permission folder by folder.

What was checked on the owner's Mac on 2026-12-22:

| Tool | Sessions | State |
| --- | --- | --- |
| Codex | `~/.codex/sessions/<y>/<m>/<d>/rollout-*.jsonl`, older ones `.jsonl.zst` | Reader built. Record shapes checked against the owner's files. |
| Claude Code | `~/.claude/projects/<project>/<id>.jsonl` | Reader built from T3 Code's reader and Claude Code's documentation. **Not checked against the owner's files**: the folder could not be opened from the session that built this. |
| OpenCode, Kilo Code | `~/.local/share/opencode/opencode.db` (`session_v2`, `session_message`, `session_part`), `~/.local/share/kilo/kilo.db`, and Kilo's `storage/session_diff/ses_*.json` | One reader for both 1.x and 2.0 stores. |
| Cline | `~/.cline/data/sessions/<id>/<id>.messages.json`, with `<id>.json` beside it, and `~/.cline/data/db/sessions.db` | Reader checked against Cline 3.0.77 files, and against the CLI database. |
| Muse Code | `~/.local/share/muse/sessions/<y>/<m>/<d>/<id>/session.jsonl` and `session-index.db` | Reader built from the published layout. Subagent logs are left out. |
| Cursor | `~/.cursor/projects/.../agent-transcripts`, `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`, `conversation-search.db`, and `workspaceStorage/*/state.vscdb` | Reader built from the transcript layout and the editor databases. Subagent transcripts are left out. |
| Grok Build | `~/.grok/sessions/<cwd>/<id>/` and `~/.grok/agent-host-daemon/data.sqlite` | Reader built from Grok Build's session folders and the agent-host store. Grok Bot's `.kblob` files are not read. |
| Claude Desktop | `~/Library/Application Support/Claude/claude-code-sessions/<org>/<user>/local_<uuid>.json` | Reader built from the Desktop session records. Files named `deleted_` are left out. |
| GitHub Copilot Chat | `~/Library/Application Support/Code/User/globalStorage/github.copilot-chat/session-store.db` | Reader built from the chronicle tables. Empty-window chats are JSON Lines beside it. |
| T3 Code | `~/.t3/userdata/statev2.sqlite` | Reader built from the projection tables. |
| Qodo | `~/.qodo/history/<sha>.json` | Reader built from Qodo's history files. |
| Axiom | `~/.axiom/journal/*.jsonl` | Reader for the owner's journal. |
| Gemini CLI | `~/.gemini/tmp/<project>/chats/session-*.jsonl` (older ones `.json`) | Reader built from Gemini CLI's recording format. Subagent sessions are left out. |
| Aider | `.aider.chat.history.md` in `~/.aider`, or a folder the owner names | Reader built from Aider's Markdown history. Heron does not search the rest of the disk for project copies. |
| Windsurf | `~/.codeium/windsurf/cascade/<id>.pb` | Reader opens Cascade files. Implicit trajectories and plans are left out. |
| Continue | `~/.continue/sessions/<id>.json` | Reader built from Continue's session files. The index `sessions.json` is not a session. |
| Zed | `~/Library/Application Support/Zed/threads/threads.db` | Reader built from Zed's thread store. Subagent threads are left out. |
| Copilot CLI | Folder found, with no transcripts in it | No reader yet. |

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
*   OpenCode and Kilo Code: an error in the last message, or how it finished. Cline: its own error message, then the state of the run. "Quota", "usage limit", "out of credits" and HTTP 402 or 429 count as a limit.
*   While a provider's limit makes OpenCode or Kilo Code wait and retry, they write nothing about it. Such a session looks like an open turn, and is listed as interrupted after 15 minutes, not as limited. It is then not continued by itself.
*   What the owner undid in OpenCode or Kilo Code is left out, and so are archived sessions.
*   Subagents' files, `codex exec` runs and Heron's own CLI calls are not sessions. On the owner's Mac, 236 of the older Codex files were Heron's own calls.

## Continuing a session

`POST /api/inherit/continue {"key": "codex:<id>"}` reads the file again, starts a conversation and returns it. A second call for the same, unchanged session returns the same conversation.

A session the owner continues on the page is an ordinary conversation in the chat history. One Heron offered on a card, or picked up by itself, has origin `proactive`: it is held to the rules for work Heron proposed and is listed in the activity log. Both are tainted.

A **finished** session is continued only when the owner picks it. Heron then says what was done and what is open, and asks what comes next. `"copy": true` gives the conversation its own copy of the session's project, from the session's branch (docs/features/project-copies.md). Files that were never committed are not in it.

When a tool summarized a long session, its summary goes in first (up to 24,000 characters), and the messages fill the rest of the budget.

The first message holds Heron's fixed words, then the old session inside an outside-content block: title, folder, branch, why it stopped, changed files, and the messages that fit the budget. The model is told to look at the folder first, because files may have changed.

## Safety

1.  **Off by default.** Heron reads no session until the owner turns it on. Seeing that a tool's folder exists opens nothing.
2.  **Read-only.** Heron never writes to another tool's folder. It opens another tool's database for reading only; while the tool is running, SQLite notes the reader in the side file it shares with it. Links are not followed, a key is matched against ids, never used as a path, and files that hold keys, tokens or `.env` secrets are never opened.
3.  **Tainted from the start.** An old session can hold web pages and tool output. Changes and sends ask first, as in any conversation that read outside content.
4.  **Credentials removed.** Text that looks like a key, token or password is redacted before it reaches a model. This is pattern matching and can miss one.
5.  **Another provider sees the text.** Continuing a Claude session on ChatGPT sends that session's text to OpenAI. The owner agrees to it by turning inheritance on, or by each approval with `on_limit = "ask"`.

## Moving to another account

Built on model accounts (`src/accounts.rs`). Nothing here happens while `[inherit] enabled` is off.

`[inherit] on_limit` says what Heron does at a usage limit (since 2026-12-25 `auto` happens without a notice, inside the model call, see `src/llm/standby.rs`; only `ask` still moves the conversation):

*   `auto` (the default once inheritance is on): go on with another account at once and tell the owner, in the conversation, the inbox and a notification.
*   `ask`: ask in the conversation first. No answer is a no. Heron starts nothing by itself.

Set it with `heron inherit on-limit auto|ask` or `POST /api/inherit {"on_limit": "ask"}`.

**Which account** (`src/inherit/route.rs`). Every account on the login that ran out is out too. OpenCode, Kilo Code and Cline have logins of their own, so for them no account is ruled out, and only the company whose models they used comes last. Of the rest, another company's come first; within those, the model in Settings, then the owner's order. `continue` also takes an `account`.

**A Heron conversation at its limit** goes on in the same conversation. If nothing was done yet, the same request is asked again. Otherwise the next model sees the finished steps and is told to check before repeating one. One turn moves at most four times. When the first account has room again, the conversation goes back to it at the next turn, unless the owner chose another account since. Teams have their own handover (`src/server/team.rs`).

**A session in another tool at its limit** is noticed within about a minute and continued in a new Heron conversation, under these rules:

1.  Only a limit reached after the owner turned this on, less than two hours old, and not yet reset.
2.  Each session once, and at most one new conversation a minute.
3.  Not while Heron is paused, or when the daily allowance runs low.
4.  It never runs looser than `ask`, uses only the standing grants given to self-started work, uses no connected apps, and has a token allowance. A request nobody answers waits in the approvals list.
5.  It uses a subscription login only if the owner set `llm.allow_unattended_subscription`. **Without that, a ChatGPT subscription is used only when the owner approves the handover.** An API key account needs no such setting.

## Sessions in the cloud

Claude Code's cloud sessions are not files on this computer. The official way to bring one over is `claude --teleport`, run in a checkout of the same repository, with the same Claude account. It copies the conversation and checks out the branch. If the session was summarized in the cloud, only the summary and the messages after it come along. The copy is then an ordinary Claude Code session here, which Heron reads like any other. Heron uses no private address and no sign-in of the owner's to get at a cloud session. The page shows the steps.

Not checked: whether a thread of a Claude Code project can be brought over this way, and that the copied session is saved before a first message is sent in it.

## In the Mac app

**AI sessions**, under "Heron's work" in the sidebar, is the place for all of this. Its first switch turns the feature on, after a sheet that says what is read and that a session's text can go to another provider. Two more switches ask before a move, and let Heron use a subscription login by itself (the same setting as in Settings, under Model). Below them is every unfinished session, with why it stopped. **Continue** lets Heron choose the account; **More…** lets the owner choose it, or start in a copy of the project. Either one opens the new conversation.

## Not built

*   A reader for Copilot CLI, which the directive still only knows by place.
*   The move in Telegram, Slack and other channels, schedules, and the command line. They report the limit as before.

AI use runs on your own provider account. No credits are included.
