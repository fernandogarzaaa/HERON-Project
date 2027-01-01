# Claude Code or Codex in the lead, and work that is checked

A harness is the program that decides what to do next: which file to read, what to change, when to
stop. Heron has one of its own. You can also let Claude Code or Codex lead, for one bot or for one
conversation, and you can say which command has to pass before work counts as done.

## Who leads the work

| Choice | Needs | How it runs |
|---|---|---|
| Heron | any account | Heron's own agent, as before. This is the default. |
| Claude Code | an account with a Claude sign-in | `claude`, kept open for the whole turn |
| Codex | an account with a ChatGPT sign-in, and Codex 0.179 or later | `codex app-server`, kept open for the whole turn |

Set it for a bot, or for Heron itself, on the Agents page. Set it for one conversation with **Work**
at the top of the conversation. A conversation's own choice wins over its bot's. In a bot team, each
bot leads with what it is set to.

The lead has only Heron's tools. Its own tools, tool servers, hooks and project files are off. So
whichever one leads:

- the permission mode, your rules, the approval cards and the sandbox are the same;
- every step is in the conversation and in the activity log, and Undo works;
- spending limits and stop work as before, and a helper it starts is led by the same harness.

If an account changes and the choice no longer fits it, Heron's own agent does the work and says so.
When another account stands in for one that can't answer, it answers through Heron's own agent.
Heron stops the program if it ever uses a tool that is not Heron's.

## Done when a check passes

Give a bot or a conversation a command, such as `npm test` or `cargo test`. When a reply changed
something and says it is finished, Heron runs the command itself:

- it passes: the reply ends with "Checked: `npm test` passed.";
- it fails: the output goes back to the model, which goes on. After the number of tries you chose
  (3 unless you change it, at most 10) the reply ends with "Not done yet: ... still fails";
- it was not run, because you or a rule refused it: "Not checked: ...", never "done".

The command is a normal shell command. It asks for approval and runs in the sandbox like any other.
Only you can set it: no tool, web page or phone can. A reply that changed nothing is not checked.

## Limits

- A check says that the command passed, not that the work is right. A model that may edit the tests
  can make a bad test pass, so read what changed.
- A conversation's scheduled runs use the bot's choice, and only when unattended work may use that
  sign-in (Settings).
- A check does not move to another computer with a backup, because it is a command. Set it again there.
- Requests that need no tools, such as a title for a conversation, do not go through the harness.

## For developers

The code is in `src/harness/` and `src/done_check.rs`. The tests use a scripted stand-in for each
program. To run the real, installed programs against a stand-in for their company's servers (no
sign-in is used and nothing leaves the computer):

```sh
HERON_TEST_CLAUDE=$(which claude) HERON_TEST_CODEX=$(which codex) \
  cargo test --lib real_harness -- --ignored
```

They passed with Claude Code 2.1.358 and Codex 0.180.0 on Linux. The CI runs them on macOS too, inside
Heron's sandbox. There, install both programs outside `/Users`, as the CI does.
