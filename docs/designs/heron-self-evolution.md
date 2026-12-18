# Heron Self-evolution Cycle

*   **Author:** fernandogarzaaa (drafted with Claude)
*   **Status:** Draft, revision 2 (PR-first), revised after the 2026-12-18 Goldfish review (ledger: [reviews/heron-0.4.2/self-evolution/goldfish_review_report.md](reviews/heron-0.4.2/self-evolution/goldfish_review_report.md)). Waiting for owner approval. Nothing here is built.
*   **Date:** 2026-12-10, revised 2026-12-18.
*   **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers were re-grepped at that commit. Section names are the stable reference.
*   **What changed in revision 2 (owner decision 2026-12-18, D4).** Heron's own approval card is the single gate for any self-change. Self-evolution is PR-first: Heron opens draft PRs on `heron/self/*` branches and never merges or installs itself. The self-install path (install gate, `Effect::SelfInstall`, rule 6c, second signing certificate, swap and rollback) is removed. Learned grants move to a later phase that needs a new owner decision ([§6](#6-later-phase-learned-grants-not-built)). ADAM is added as a proposer only ([§12](#12-adam-proposals-through-adam-mcp)). Background capture is gated on stable code signing and a privacy floor ([§10](#10-observation-native-capture-e3)).
*   **What the review changed.** The card gate is specified as new code ([§5b](#5b-the-card-gate)), not reuse. The block list is now a short allow set plus discard and push rules. Tightening and workflow proposals, the `policy_sweep` move, the full-suite-in-Seatbelt check and the provider-switching contract left this doc (switching belongs to [heron-providers.md](heron-providers.md) C1.P7). `selfevo_proposals` is folded into the card row.
*   **Builds on:** [heron-harness2.md](heron-harness2.md) (approved 2026-11-22, never built). This doc replaces Harness2's Phase 1/Phase 2 split, its allow-list fence, its decision table and its observation consent text. [Risks and Mitigations](#risks-and-mitigations) lists each Harness2 mitigation as kept, changed or dropped.
*   **Related:** [heron-ghost.md](heron-ghost.md) (proactive policy, reads observations, never writes them); [heron-proactive-onboarding.md](heron-proactive-onboarding.md) (approved 2026-12-15; the suggestion cards, built as PR #224); [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) (unit F09, the capability lines); [heron-0.4.2-program.md](heron-0.4.2-program.md) (build order, gate lines, schema step numbers); [heron-model-hub.md](heron-model-hub.md) (the "umbrella": route classes U.R, collision X4, the per-launch-secret question D2).
*   **Terms from other docs.** *U04*: the coordinator's bug unit for the permission side of audit Item 3, which builds the D2 carve-out. *FX-U08*: the bug unit wiring the Mac client to the card routes. *Audit A1*: stable code signing (`heron-0.4.1-audit.md`). *C1.P5*: the per-provider usage tracker in [heron-providers.md](heron-providers.md). *genesis*: the owner's evaluator-audit tool (`genesis audit-evaluator <config>` exits 0 when an evaluator is sound). *skein*: runs each work unit as an agent in its own worktree, done when its check exits 0. *Seatbelt*: macOS's sandbox (`sandbox-exec` profiles), used by `src/sandbox.rs`. `eval/require-tests.sh <selection> -- <names>` fails unless every named test exists in that `cargo test` selection.

--------------------------------------------------------------------------------

## Overview

Asked "can you self evolve?", Heron 0.4.1 says no. That is the honest answer: nothing reads its own failures, `daemon.log` is write-only, failed `job_runs` only feed UI lists (`src/store.rs:1809`), and the system prompt (`src/agent.rs:621-640`) lists no such ability. This doc gives Heron a safe meaning for "self-evolve":

1.  **It finds its own bugs.** Every fault in its own runs goes into a failure log with a fixed schema and no free text. A job clusters the log on a cycle the owner sets (12, 24, 72 or 168 hours), separates repeats from noise, and saves lessons as unconfirmed until the owner confirms them.
2.  **It proposes fixes as draft PRs.** For a repeat failure that only the owner's own typed input caused, a repair run writes a fix and a regression test in a worktree. Heron checks it locally and shows a **fix card**. Only when the owner clicks **Open draft PR** does Heron create a `heron/self/*` branch on GitHub and open a draft PR. The owner reviews and merges on GitHub. Heron never merges, never installs a build, never pushes to `main`, and a repository ruleset makes GitHub refuse it if it tried.
3.  **It suggests actions on its own.** Lessons and ADAM's proposals become cards in the existing `suggestions` table, through one new accept path ([§5b](#5b-the-card-gate)). A card is the only way any of them changes anything.
4.  **It knows itself.** The capability lines (0.4.2 F09) tell the model what Heron can and cannot do; Graph 1 adds the self-evolution state, Graph 3 the provider, model, tokens and rate-limit warnings.
5.  **It may watch the machine (later, gated).** Native capture (E3) is off by default and waits for stable code signing (audit A1), the privacy floor in [§10](#10-observation-native-capture-e3), and the owner's answers on the store and keystrokes. Captured text is outside content and never shapes a code fix. Machine sources (E3-M, [§10.1](#101-machine-sources-e3-m)): installed apps, browser history and AI session history, imported by file from exact allow-listed paths into the same store, each source off by default, behind a fourth gate line.

## The Problem

*   **Heron does not learn from its own failures.** The audit log, effect journal, approvals and run list record what happened, but nothing reads them back. RepeatGuard stops and step-limit hits are only an on-screen notice (`src/agent.rs:888-897`). A run that errors is still marked `done` (`src/agent.rs:222`). HTTP retries and model fallbacks leave no record (`src/llm.rs:397-418`). There is no failure log.
*   **Fixes wait for a coding session.** Harness2 designed self-healing, but none of its Rust code exists. `feat/harness2-1a` holds only the eval replay suite, the gate script, the CI workflow and `build-app.sh` changes.
*   **Heron says it cannot improve, and it is right.** `self_model::describe` (`src/self_model.rs:129`) reports state, not abilities.
*   **Heron does not warn before a rate limit.** Token use is kept per day and per model (`usage` table); there is no provider column and no `x-ratelimit-*` parsing until C1.P5.
*   **Proposals have no one place to land.** The Hermes import stores proposals as a kv blob with no Mac UI (`src/hermes.rs:15`). Suggestion cards (#224) carry only mail and calendar ideas, accept only "run" cards (`src/server/cards.rs:68`), and the Mac app does not list them yet (FX-U08).
*   **The owner asked for ADAM** (owner item 7, 2026-12-18): a separate identity and memory layer (`fernandogarzaaa/ADAM`) whose evolution proposals are never applied by themselves. Heron has no way to show those proposals or record the owner's answer.

## Goals

*   **G1.** Every failure kind in [§1](#1-the-failure-log) produces a failure row within the same run, with the session's taint and influence bits.
*   **G2.** A cycle runs on the owner's chosen interval, catches up after sleep, and leaves one digest per cycle: what it found, what it proposed, or why it was held.
*   **G3.** Every proposal (fix, lesson, ADAM) is a card. Accepting the card is the only path to its effect. No tool, model call, MCP server or other device can reach the accept route; a local process outside Heron that holds the API token remains the residual every owner route has today (umbrella D2).
*   **G4.** A fix reaches GitHub only as a draft PR on `heron/self/*`, only after the owner's card click, and only if it passed the local checks and the push rules re-checked at click time. No outside content shapes a code fix.
*   **G5.** Lessons are unconfirmed until the owner confirms them, and keep their provenance after confirmation.
*   **G6.** Asked what it can do, Heron describes the failure log, cards and draft PRs when they are on (from Graph 1), and says plainly that it never merges or installs itself.
*   **G7.** Heron warns at 80% and 95% of any provider window the model hub's tracker reports (Graph 3).
*   **G8.** Measures against a baseline of at least 7 and at most 14 days of failure log before the first fix card: repeat failures per 100 runs and tokens per completed run, each with its counter-measure beside it, compared over the 14 days after the first release that contains a merged self-fix. Proposed targets: repeat failures down 25%, tokens per completed run not up more than 10%, completion rate not down. Repeat approvals are tracked with no target. Every scorer passes `genesis audit-evaluator`.
*   **G9.** `tests/security_invariants.rs` stays green, with the new rows in [§9](#9-security-invariants).
*   **G10.** With `[adam]` on, ADAM's proposals appear as cards marked as outside content, and the owner's Accept or Reject is passed to ADAM and recorded in Heron's audit log. Nothing in Heron's own memory, skills or code changes.

## Non-Goals

*   **Self-install, removed by owner decision 2026-12-18 (D4).** No install gate, no `Effect::SelfInstall`, no second signing certificate, no swap, rollback or "Auto-install". The owner installs a fix by merging its PR and updating Heron through the normal release path.
*   **Merging or pushing to `main`.** Heron creates only `heron/self/*` branches and draft PRs, only after a card click.
*   **Learned grants.** A later phase needing a new owner decision ([§6](#6-later-phase-learned-grants-not-built)).
*   **Tightening proposals and workflow proposals.** Nothing in this build produces them. Lessons are the tainted lane's only output.
*   **Repairing failures from scheduled, automation, Telegram or voice runs.** Only typed desktop input can start a repair; those failures become lessons.
*   **ADAM accepting anything,** and linking the `adam-*` crates into Heron (rusqlite 0.40 vs 0.43; [§12](#12-adam-proposals-through-adam-mcp)).
*   **Running GHOST-Chimera as a sidecar.** Its ideas are used in [heron-ghost.md](heron-ghost.md).
*   **Self-evolution on preview users' Macs.** They get the failure log, lessons, cards and self-knowledge only.
*   **Provider switching.** Owned by the model hub ([heron-providers.md](heron-providers.md) C1.P7, `select_provider`, `held_for`). This doc adds only self-knowledge lines and warnings.
*   **The scout, self-written connectors and "Report a problem"** (Harness2).
*   **An LLM judge for lessons.** Clustering and the lesson rule are pure functions, so `genesis` can audit them.
*   **New Rust or Swift dependencies.**

## Non-Functional Requirements

*   **Cost.** The trusted lane makes no model call except the repair run: at most one per cycle, capped at `selfevo.repair_max_steps` (default 40) and `selfevo.repair_max_tokens` (default 200,000). The tainted lane and the ADAM poller make none. All cycle tokens go through `spend_background` (`src/app.rs:2250`) and count against `background_tokens_per_day`.
*   **Privacy.** Nothing goes to GitHub without a card click. The repair run sends the cluster's rows, the owner's typed messages that caused them and Heron's source code to the configured model provider, with no click, as every chat turn does; Settings › Self-evolution says so. A pushed regression test may contain short owner text (the phrase that failed); K4 blocks runs of 6 or more words and secrets, and the card shows the full diff before the click.
*   **Reversibility.** A lesson can be deleted, a card dismissed and a draft PR closed. A pushed branch stays on GitHub until the owner deletes it (and is public if the repository is public). An ADAM accept changes ADAM's state. Text sent to a provider cannot be recalled.
*   **Observability.** One digest per cycle. The cycle record links cycle id, input row ids with taint and influence bits, lesson ids, frozen commit SHA, card id, PR URL and check verdict.

## Definitions

*   **SE0, SE1, …** Work units in [Work units](#work-units). **Graph** = one of the five build stages there.
*   **Cycle.** One run of the cycle job (`selfevo_cycle`): read failures, cluster, make lessons, pick at most one fix, build and check it, turn it into a card, report. Its id is the UTC start time, `YYYYMMDDTHHMM`.
*   **Session.** One conversation (`sessions.id`). A new desktop chat is a new session.
*   **Run.** One owner chat turn or one job run. Counted per day in `selfevo_run_counts`.
*   **Tainted.** The session's existing flag (`ToolCtx.tainted`): outside content entered through an untrusted tool result, an event trigger, MCP or Telegram.
*   **Influenced.** A new session flag (SE2b), set when the session is tainted; or ran an `OutsideRead` call; or retrieved a memory whose source is in `OUTSIDE_SOURCES` (`src/memory.rs:19-28`) into the relevant-memories band; or is a job whose schedule has `origin_tainted`; or read a task row written under the D2 carve-out (U04 marks those rows). The repair run's own prompt includes no memories. `Memory::core` (`src/memory.rs:526`) stops loading confirmed memories whose source is in `OUTSIDE_SOURCES` (today it loads confirmed `workflow` memories, including working-folder `observed` ones); they stay reachable through relevance retrieval, which sets the flag.
*   **Failure row.** One row in `failures` ([§1](#1-the-failure-log)): only values Heron's code chose, plus `detail_ref` pointers.
*   **Cluster.** Failure rows that share `cluster_key` = `kind` + `tool` + `effect` + `args_shape`.
*   **Window.** `[cycle_start - 7 days, cycle_start)`.
*   **Noise.** A cluster with fewer than 3 rows in the window, or whose rows come from one session on one calendar day. Checked first.
*   **Repeat failure.** A cluster that is not noise.
*   **Lesson.** A memory of kind `lesson`, with structured fields in `lessons`. Text from a template, never a model. A confirmed lesson is shown in the Self-evolution pane and can be retrieved into the relevant-memories band like any memory; `core()` never loads it.
*   **Trusted lane / tainted lane.** See [§2](#2-two-lanes-trusted-and-tainted).
*   **Allow set and rules K2-K6, P1-P3.** See [§4](#4-labels-discards-and-push-rules).
*   **TCC.** macOS's privacy permission system: Screen Recording, Accessibility, Input Monitoring, Full Disk Access.
*   **Q6.** An earlier owner decision: unattended work does not call a subscription CLI unless `allow_unattended_subscription` is on, and an unattended CLI run never falls through to an HTTP provider (`model_held`, `blocks_unattended_model`, `src/app.rs:1633-1661`).

**`Policy::decide` order** (`decide` at `src/permissions.rs:520`, `decide_narrowed` at `:526`, `decide_unreviewed` at `:537`; this design adds no rule):

| Step | What it does | Can an allow rule change it? |
|---|---|---|
| 1 | `Forbidden` → Deny | No |
| 2 | Deny rules → Deny | No |
| 3 | Read-only mode and a mutating effect → Deny | No |
| 4 | `Refused` → Deny | No |
| 4b | Ask rules → Ask | No |
| 4c | A spoken turn's change or send → Ask | No |
| 5 | `SensitiveRead`, `SensitiveWrite` → Ask | No |
| 6-D2 | (U04, owner decision D2) `Origin::Schedule` calling `task_add` (`LocalStateWrite`) when tainted → falls through to the later steps instead of Ask | No |
| 6 | Tainted and (mutates or sends out) → Ask | No |
| 6b | Computer actions when tainted or `Privileged` → Ask | No |
| 7 | `LocalRead` → Allow | n/a |
| 8 | Allow rules (skipped for high-risk effects) | This is the allow-rule step |
| 9 | Mode table, narrowed by a named agent's ceiling | n/a |
| after | `egress::gate::tighten` (`:529`), then the local reviewer `review::tighten`, may turn Allow into Ask | n/a |

## Owner decisions recorded in this doc

**Owner decisions 2026-12-18** (given directly by the owner; they win over the older rows below):

| id | Decision | Where it applies here |
|---|---|---|
| 2026-12-18 D1 | Public OAuth client IDs may be set in release CI as repository variables; client secrets never | Not used here |
| 2026-12-18 D2 | A tainted *scheduled* run may add to Heron's own task list (`LocalStateWrite`) without asking; it still asks before any send | Step 6-D2 above and SI-1. Built by U04. Proactive runs, repair runs and the tainted lane are excluded |
| 2026-12-18 D4 | Heron's own approval card is the single gate for any self-change. ADAM only proposes. PR-first. Self-install and learned grants leave the build | The whole doc |

**Owner decisions 2026-12-10.** Rows marked *superseded* no longer apply.

| id | Question | Owner's answer | Status |
|---|---|---|---|
| Q1 | Relation to Harness2 | "Build on it, full autonomy" | Kept for "build on it"; autonomy ends at a draft PR (D4) |
| Q2 | What Heron may change without asking | "Everything except security" | Superseded by D4: every change is a card, then a draft PR |
| Q3 | Observation | "Full Harness2 vault": apps, files, keystrokes, screen OCR | Kept, narrowed by the privacy floor and the A1 gate; keystrokes pending OQ5 |
| Q4 | Near a rate limit | "Switch provider on its own" | Moved to the model hub (C1.P7); this doc warns only |
| Q5 | Success after two weeks | Fewer repeat failures, lower token use, fewer repeat approvals | Kept (G8) |
| D1 (2026-12-10) | Autonomy rollout | "Self-install from day one" | **Superseded** by 2026-12-18 D4 |
| D2 (2026-12-10) | Fence shape | "Block list" | Kept as a label ([§4](#4-labels-discards-and-push-rules)), now computed from a short allow set |
| D3 (2026-12-10) | Observation and the cycle | "Let it feed in" | Kept, tainted lane only |
| D4 (2026-12-10) | Provider switch | "Always switch", any session | Moved to the model hub; X4 governs tainted sessions there |
| D5 (2026-12-10) | Repeat approvals | "Auto-grant after repeats" | **Moved to a later phase** (OQ2) |

## Owner choices vs. invariants

The invariants: only the owner is trusted; outside content taints a run; a tainted run can only ask; high-risk effects are approved at the desktop only; `tests/security_invariants.rs` stays green.

| # | Owner choice | Collision | What this doc does | What the owner does not get |
|---|---|---|---|---|
| C1 | D4: PR-first, card is the gate | None | Fix → local checks → card → owner click → push rules re-checked → draft PR. The owner merges on GitHub | Fixes that apply without the owner's review |
| C2 | D3: observation feeds self-improvement | Observation taints | Two lanes. Observation reaches only the tainted lane, which makes lessons, never code | Observation never shapes a code fix |
| C3 | D3: confirmed lessons feed evolution | A confirm click would turn outside text into trusted input | Provenance survives confirmation; `lesson_tainted` stays outside content | Same as C2 |
| C4 | D2: tainted scheduled runs may add tasks | "A tainted run can only ask" | Step 6-D2, built by U04; task rows written under it are marked and reading them sets `influenced` | Nothing; a send still asks |
| C5 | ADAM may propose changes | ADAM's text can include stored web-derived content | ADAM is an untrusted MCP server; its proposals are cards shown as outside content; accept and reject are called from Rust only | ADAM never changes Heron's memory, skills or code |

## Critical User Journeys (CUJs)

### CUJ 1: The owner turns on self-evolution

Settings › Self-evolution. The failure log has been on since install. The owner picks a cycle length (default 24 h) and turns on **Self-evolution**, which starts the cycle job. A second switch, **Propose code fixes**, is off by default. Turning it on asks for a fine-grained GitHub token (`contents: write`, `pull_requests: write`, this repository only) and checks, through the GitHub API, that the repository has a ruleset or branch protection on `main` that requires a pull request; without one the switch stays off and says why. Without the switch, cycles make lessons only and a repair waits.

### CUJ 2: A repeat failure becomes a draft PR

1.  On three days, in three new chats, the owner types "every other Tuesday"; each time `schedule_add` fails to parse it. Each failure writes a row with a typed `input_ref`.
2.  The cycle finds a repeat failure of kind `tool_error`. The rows are untainted and uninfluenced, so the repair run sees the phrase itself.
3.  The repair run changes `src/schedule.rs` and adds a test in its `#[cfg(test)]` module in a worktree of `origin/main`. Local checks pass: the new test fails on `main` and passes on the fix.
4.  A fix card appears: "Fix: `schedule_add` failed 3 times in 3 days". It shows the diff, the frozen SHA and the checks, with **Open draft PR**, **Show diff** and **Dismiss**.
5.  The owner clicks **Open draft PR**. Heron re-checks the push rules, creates `heron/self/<cycle id>` and opens a draft PR. CI runs on GitHub. The card shows the PR link. The owner merges when satisfied; the fix reaches Heron with the next release.

### CUJ 3: A fix touches a security-relevant file

As CUJ 2, but the fix changes `src/tools/shell.rs`, which is outside the allow set. The card and the PR carry **Security-sensitive: touches src/tools/shell.rs**. Nothing else changes: the owner still decides.

### CUJ 4: Asked "can you self evolve?"

With self-evolution off, Heron answers from its capability lines: "Not yet: self-evolution is off. When you turn it on in Settings, I record my own failures, group repeats into lessons, and propose fixes as draft pull requests for you to review. I never merge or install them myself." With it on, it adds the latest digest's counts.

### CUJ 5: A rate limit is near (Graph 3)

The model hub's tracker reports 82% of the claude-cli 5-hour window used. Heron shows a notice once. What happens at 100% is the model hub's switching rule.

### CUJ 6: An ADAM proposal (Graph 5, after OQ1)

ADAM's `adam_evolve`, called by Heron's daily poller, proposes `RetireSkill: weekly-digest (unused 60 days)`. A card appears marked **From ADAM (outside content)**, with ADAM's rationale as quoted text. The owner clicks **Accept**; Heron's core calls `adam_accept_mutation` and records the click in Heron's audit log. Heron's own skills are not touched.

### CUJ 7: The owner views and deletes captured data (after E3)

Settings › Observation › **View day** shows one day's app timeline and screen-text snippets. **Forget everything captured** runs the Forget in [§10](#10-observation-native-capture-e3).

### CUJ 8: The owner turns on one machine source (after E3-M)

Settings › Observation › Machine sources lists what exists on this Mac by bundle ID. The owner switches on **Chrome, Profile 1**; a sheet lists the two paths that will be read (`…/Profile 1/History` and its `-wal`) and the fields kept. After the first import, View shows the last 14 days with query strings removed. Asking "what was that article on Rust lifetimes I read Tuesday?" in a desk chat calls `machine_search`, which asks first; the answer session is marked tainted. **Delete this source's data** removes the rows and their memories.

## Technical Plan (Architecture)

### 0. Shape

```text
 runs: tools, approvals, llm calls
        │  (code-chosen values + taint and influence bits)
        ▼
  failures table ──► cycle job ──► trusted lane ──► repair run ──► freeze SHA ──► local checks ──► fix card
                         │                                                                      │ owner click
                         │                                                                      ▼
                         │                                          push rules again ──► heron/self/* + draft PR
                         └──────► tainted lane ──► lessons (unconfirmed) ──► lesson cards
  adam-mcp (untrusted) ◄── daily poller ──► ADAM proposal cards ──owner click──► adam_accept/reject (from Rust)
  machine sources (E3-M, gated) ──(copy-on-read importers, allow-listed paths)──► capture store
  capture store (E3, gated) ──(fixed queries, template)──► captured memories (unconfirmed) ──► tainted lane
                            └──(machine_search: SensitiveRead, desktop owner turn only)──► tainted session
  model hub tracker ──► self-knowledge lines, warnings
```

Every arrow that ends in a change passes through a card and the one accept path in [§5b](#5b-the-card-gate).

New code lives in `src/introspect/` (clustering, the lesson rule, measures: pure functions), `src/selfevo/` (cycle job, lanes, labels, repair, local checks, publish, cards), `src/adam/` (ADAM client and poller), `src/observe/` (E3 core side, after its gates), and `eval/selfevo/` (genesis config, verifier, labelled cases).

### 0b. What is built from Harness2

| Harness2 component | Here |
|---|---|
| Repair run (disposable home, worktree, tool filter, retries) | `src/selfevo/repair.rs` (SE8), `FailureCluster` trigger only; repair profile and Seatbelt rules in SE8w; a new journal resume handler `selfevo.repair` (the `selfheal.repair` string exists only in test fixtures, `src/journal/mod.rs:999-1038`) |
| `PromptSource::Repair` (trusted) | SE0 (`PromptSource::ALL` 11 → 12) |
| Local checks and R2 | `src/selfevo/checks.rs` (SE9): lane, discards, the regression test bites, invariants from `main`. Not the full suite (CI runs it on the PR) |
| Publishing | `src/selfevo/publish.rs` (SE9), GitHub REST only, `heron/self/*`, draft PRs, run only from the card accept |
| The fence (allow list, R1-R9) | Replaced by labels, discards and push rules ([§4](#4-labels-discards-and-push-rules)) |
| `selfheal.db` | Tables in `heron.db` |
| Swapper, smoke test, rollback | **Not built** (D4) |

### 1. The failure log

**Table `failures`** (SE0):

| Column | Type | Written by |
|---|---|---|
| `id` | integer primary key | store |
| `ts` | integer, unix seconds | store |
| `session_id`, `run_id` | text | caller |
| `commit` | text | the running build's commit, `option_env!("HERON_COMMIT")` (set by `build-app.sh`, SE0b), else `unknown` |
| `kind` | text, one of the kinds below | caller |
| `tool` | text, nullable | a built-in registry name, or `mcp:<first 8 hex of SHA-256 of the full name>` |
| `effect` | text, nullable | `Effect` of the call |
| `args_shape` | text, nullable | structural mask, below |
| `input_ref` | text, nullable | `msg:<id>` of the owner's message that started the run, only when its provenance is `typed`, the session is `Origin::User` on the desktop, and the session was neither tainted nor influenced when that message arrived |
| `action_kind` | text | `repair`, `lesson` or `measure` |
| `provider`, `model` | text, nullable | the active LLM |
| `tokens` | integer | tokens spent on the failed step |
| `tainted`, `influenced` | integer 0/1 | the session's flags when the row is written |
| `detail_ref` | text, nullable | `audit:<id>`, `effect:<id>`, `approval:<id>`. Never the text itself |

**Message provenance.** The chat request body (`POST /api/chat`) gains `"provenance": "typed" | "pasted" | "voice"`; the Mac composer sends `pasted` for a paste of more than 20 characters. A request without it is `unknown`; Telegram messages are `telegram`; notes are `from_note`. Stored in `message_provenance(message_id INTEGER PRIMARY KEY, provenance TEXT NOT NULL)` (SE0). `Session.owner_typed` (`src/agent.rs:310-319`) is left as is for its current uses.

**`args_shape`.** Walk the arguments' JSON with object keys sorted. A key in the tool's static argument schema is kept; any other key becomes `k:` plus the first 8 hex of its SHA-256. Each value becomes: string → `s` plus a length bucket (`0`, `1-8`, `9-32`, `33-128`, `>128`); number → `n`; bool → `b`; null → `z`; array → `a` plus its length bucket and the shape of its first element; object → recurse. Example: `schedule_add {"name":"standup","phrase":"every other Tuesday"}` → `{"name":"s1-8","phrase":"s9-32"}`. No column holds text that outside content chose.

**Error classes.** `crate::tools::ErrorClass { Internal, Remote, Exit }`, attached to a tool's `anyhow::Error` as context (`ClassedError`) and read by downcast. SE2b tags Heron's own parsing and validation errors `Internal`; MCP, connector and HTTP errors `Remote`; a non-zero `shell` exit `Exit`. An untagged error counts as `Remote`.

**Kinds:**

| Kind | Meaning | `action_kind` |
|---|---|---|
| `tool_error` | A tool returned an `Internal` error | `repair` |
| `run_error` | A run ended in error (the run status becomes `error`, new) | `repair` |
| `repeat_stop` | RepeatGuard stopped a loop | `repair` |
| `step_limit` | The step limit was reached | `repair` |
| `budget_stop` | The token allowance stopped the run (`src/agent.rs:825-827`) | `measure` |
| `tool_error_remote` | A `Remote` error | `lesson` |
| `tool_exit` | An `Exit` error | `lesson` |
| `denied_by_user`, `denied_by_policy` | The owner or the policy said no | `lesson` |
| `undo` | The owner undid a run | `lesson` |
| `llm_retry`, `llm_fallback`, `llm_limit` | Provider conditions | `measure` |
| `repeat_approval` | `is_repeat_approval` is true for an answer | `measure` |

A `repair` cluster becomes a lesson instead when any row lacks an `input_ref`, any row is tainted or influenced, or (**loop guard**) any row's `commit` is `unknown` or not an ancestor of `origin/main` in the cycle's fetched checkout (a build from an unmerged `heron/self/*` branch, or a local build).

**Capture points.** `agent.audit` (`src/agent.rs:939`); RepeatGuard and step-limit (`:801-897`); the run end (a new `in_run_result` beside `in_run`, `:211-226`, for the chat and job paths whose output is a `Result`); the HTTP retry loop and `SwappableLlm::chat` (`src/llm.rs:397-495`), which read the session and run from the task-local `crate::agent::current_run()` (`src/agent.rs:83`) and skip the row when there is none; CLI limit (`src/cli_llm.rs:1460`); `undo_run` (`src/run_undo.rs:223`); the approval path.

**Run counts.** `selfevo_run_counts(day TEXT, completed, abandoned, errored, tokens)` (SE0), incremented at each run end, so measures do not depend on the 500-record `run:` kv cap (`src/runs.rs`).

**Approvals.** `approval_answers(id, ts, tool, summary_norm, answer, desktop, tainted, effect)` (SE0), written for each answered approval. `is_repeat_approval(answers, new)`: true when `new` is a desktop, untainted Allow answer for an effect other than `Privileged`, `SensitiveRead` or `SensitiveWrite`, and 2 or more earlier rows in 30 days have the same `tool` and `summary_norm` (the summary lower-cased with digits replaced by `#`).

**Retention.** Rows: 90 days, pruned daily by the lesson job. Lessons: until deleted.

### 2. Two lanes: trusted and tainted

| | Trusted lane | Tainted lane |
|---|---|---|
| Reads | `failures` rows with `tainted = 0` and `influenced = 0`; `selfevo_run_counts`; confirmed lessons with provenance `trusted` | Everything else: tainted or influenced rows, `detail_ref` evidence, `lesson_tainted` lessons, confirmed `captured` memories |
| Model call | Only the repair run, under `PromptSource::Repair` | None |
| May produce | Fix candidates (a local commit plus a card), unconfirmed lessons | Unconfirmed lessons |
| May never | Read any tainted-lane input | Start a repair run, produce a code diff, push |

**The repair run's own taint.** While the task-local `selfevo::REPAIR` is set (no `ToolCtx` field, so no struct literal changes), `read_file`, `grep`, `list` and `shell` mark the repair session tainted when they read anything other than tracked files in the worktree outside `tests/fixtures/**`, `eval/**` and `**/*.patch` (which hold test injection strings). A tainted repair session's candidate is discarded.

**Lesson provenance** is `trusted` if every evidence row is trusted-lane, otherwise `tainted`, and survives confirmation. Source `lesson` or `lesson_tainted`; `lesson_tainted` is added to `OUTSIDE_SOURCES`. Both start unconfirmed. `lessons(memory_id INTEGER PRIMARY KEY, cluster_key TEXT UNIQUE, count, first_seen, last_seen, action_kind, evidence_ids TEXT, provenance)`; one lesson per `cluster_key`, its count and dates updated in place. Text: `"{tool} failed {count} times in {days} days ({kind_label})"`, with `days` = whole days from `first_seen` to `last_seen`, at least 1.

**Captured lessons are not made here.** E3's fixed-query sentences become unconfirmed memories with the new source `captured` (in `OUTSIDE_SOURCES`), kind `workflow`, by template. `App::reflect_if_due` (`src/app.rs:2180-2226`) keeps its `observed` memories for working-folder observations.

**Schedules made from tainted sessions.** SE2b adds `origin_tainted` to schedules. A schedule saved from a tainted session has it set; its runs start tainted, as model-drafted briefs already do (`src/app.rs:2409-2412`).

### 3. The cycle job

**Graph 1** runs a daily **lesson job**: prune, cluster, write or update lessons, make lesson cards. **Graph 2** replaces it with the cycle job, which does the same and then the repair step; the lesson job stops when the cycle job is on.

The cycle job, `App::selfevo_tick`, is called from `App::scheduler_loop` (`src/app.rs:2483`) in the process that runs the scheduler. Interval: `selfevo.cycle_hours` (12, 24, 72, 168), last start in kv `selfevo_cycle_at`, catching up after sleep. It reuses the skip chain of `card_tick` (`src/app/cards.rs:24`): skipped when Heron is paused, in demo, when `background_budget_left()` (`src/app.rs:2244`) is false, or when `App.runs` is not empty; a skipped cycle retries at most once an hour until the next interval. When the provider is held for unattended use (Q6), or **Propose code fixes** is off, the cycle still clusters and reports, and the digest offers one action, **Start repair**, which is a card.

**Per cycle:** at most one repair run, on the top-ranked `repair` cluster that has no card in status `new` or `snoozed`, and no card answered in the last 30 days. Clusters rank by row count in the window, then by latest row. The repair works in a fresh worktree of `origin/main` at `selfevo.checkout` (fetched at cycle start; if the fetch fails the repair waits), under the step and token caps. The candidate is one commit on a local branch `heron/self/<cycle id>`; its SHA is frozen when the repair exits.

**The digest:** up to 3 new lessons and up to 2 cards, ranked the same way, in the Self-evolution pane. **Snooze** (14 days, the card's own snooze), **Run cycle now** and **Pause cycles** are in the pane.

**Tables** (SE0): `selfevo_cycles(id TEXT PRIMARY KEY, started, ended, state, held_reason, rows_read, clusters, lessons_made, repair_cluster, frozen_sha, branch, check_verdict, card_id, pr_url)`; `state` is `ran`, `skipped`, `held` or `nothing`. There is no separate proposals table: a proposal is its card ([§5b](#5b-the-card-gate)).

### 4. Labels, discards and push rules

`src/selfevo/labels.rs`. The running binary's copy judges every candidate; the worktree's copy is never used.

*   **Discard** (no card): **K2**, test disabling: an added `#[ignore`, `#[cfg(`, `#[cfg_attr(`, `#[should_panic`, `if cfg!(`, any `return` inside a test function, or `XCTSkip`; any removed line in a test file (`tests/**`, `macos/HeronMac/Tests/**`, or a source file after its `#[cfg(test)]` line at base). **K3**, size: more than 400 changed lines, or any deleted, renamed, binary or mode-changed file.
*   **Label** "Security-sensitive: touches <paths>": any changed path outside the **allow set**, or a **K6** hit (an added line, comments stripped, naming `std::process`, `tokio::process`, `Command`, `std::net`, `reqwest`, `hyper`, `std::fs::write`, `std::fs::remove`, `std::fs::rename`, `unsafe`, `extern`, `include!`, `include_str!`, `#[path`, `env!`, or in Swift `Process`, `FileManager`, `URLSession`, `NSWorkspace`, `dlopen`). The allow set is short and fixed: `src/schedule.rs`, `src/ui_prefs.rs`, `src/voices.rs`, `macos/HeronMac/Sources/HeronUI/Tokens/**`, `docs/**`, `CHANGELOG.md`, and test files other than `tests/security_invariants.rs` and tests importing `heron::permissions` or `heron::review`. Everything else is labelled, so a new file needs no list update.
*   **Push rules** (a hit keeps the branch local; the card offers **Show diff** only): **P1** a **K4** hit (Heron's redaction, `src/util.rs`, finds a secret; or a run of 6 or more words from an `input_ref` message or a confirmed memory appears) in the diff, commit message or PR body; **P2** any changed path under `.github/**`, `scripts/**`, `packaging/**` or `eval/**`; **P3** a tainted repair session.

`heron selfevo check-labels <base> <sha>` prints the labels, discards and push-rule hits and exits non-zero on a discard; `selfheal.yml` runs it in CI.

**Replay (2026-12-10).** Of the last 30 `fix` commits on `main`, 29 touched a file now outside the allow set; under PR-first they become labelled draft PRs; none is lost.

### 5. Fix proposals: draft pull requests

**Freezing the commit.** When the repair process exits, Heron records the commit SHA, writes `git archive <sha>` to `~/.heron/selfevo/check/<sha>/` (a folder the repair sandbox cannot write), and runs the checks on that archive.

**Local checks before a card is shown:**

1.  The cluster is trusted-lane, and the repair session stayed untainted.
2.  No K2 or K3 hit.
3.  The regression test bites: `cargo test --locked -- --list` on the archive names at least one test that `main` does not; `cargo test --locked <that test>` fails on `main` and passes on the archive, both run in the repair profile.
4.  `cargo test --locked --test security_invariants` with the file from `origin/main` passes against the candidate.

The full suite and Swift tests run in GitHub CI on the draft PR. A candidate that fails a check is recorded in the cycle and the digest says which check failed.

**Publishing** (`selfevo::publish`, GitHub REST only, no `git push` and no credential on disk): the repository is `selfevo.repo` (`owner/name`, default read from the `origin` remote of `selfevo.checkout`). It creates blobs, a tree and a commit from the frozen archive's diff against `main` through the Git Data API, creates `refs/heads/heron/self/<cycle id>`, then `POST /repos/{repo}/pulls` with `draft: true` and a template body (cluster, counts, checks run, labels, frozen SHA). The token is a fine-grained token with `contents: write` and `pull_requests: write` on this repository only, stored in the Keychain (service `heron-selfevo-github`, account `heron`) through `POST /api/selfevo/github-token` (guarded by `local_connector_admin`, `src/server.rs:2129`). On save Heron reads `GET /repos/{repo}/rules/branches/main` (or branch protection) and refuses **Propose code fixes** unless `main` requires a pull request. That ruleset, not Heron's code, is what stops a stolen token from pushing to `main`.

**Where fixes live.** Each candidate is one commit on `main`'s tip at cycle time. Nothing stacks. If `main` moves before the owner clicks, GitHub shows any conflict.

### 5b. The card gate

Today's cards (`src/server/cards.rs`) accept only `run` cards whose kind is in `proactive::Kind`; `accept` changes status only; `add_card` hardcodes `origin = 'proactive'` (`src/store.rs:2384`); `CARD_COLUMNS` (`:2417`) has no `origin` or `result`. SE2a adds one designed path for cards that do something when accepted:

*   **Store.** `NewCard` gains `origin` (`'proactive'` default; `'selfevo'`, `'adam'`); `CARD_COLUMNS` gains `origin` and `result`; `Store::set_card_result(id, json)`; `class` gains `act`. `prompt` (NOT NULL) holds the template title. `evidence` uses the existing shape `[{source, account, ref, label, key}]` with `source = 'selfevo'` or `'adam'`, `ref = 'failure:<id>'` or ADAM's evidence id. Card kinds: `selfevo_lesson`, `selfevo_fix`, `selfevo_start_repair`, `adam_proposal`. None is added to `proactive::Kind`, so the proposer model never sees them.
*   **Separation from the proactive proposer.** `card_tick`'s open and daily caps (`src/app/cards.rs:50-52`, `:71-72`), `Store::card_answers` (`src/store.rs:2453`) and the `never` rules (`src/server/cards.rs:117-138`) filter to `origin = 'proactive'`.
*   **Actions** on `POST /api/suggestions/{id}` (`{action}`), dispatched by kind in one function, `server::cards::act`, for `class = 'act'` cards: `confirm` (lesson → memory confirmed), `start_repair`, `open_pr` (fix), `adam_accept`, `adam_reject`, plus the existing `dismiss` and `snooze`. Each runs only from status `new` (or `snoozed`) and writes its status before the effect; a second click gets the stored `result`. `GET /api/selfevo/diff/{card}` serves **Show diff**.
*   **`open_pr` at click time** reloads the card, re-reads the local branch, refuses if it no longer points at the frozen SHA, recomputes P1-P3 on the diff, commit message and the rendered PR body (ignoring the stored `push_allowed`), then calls `selfevo::cards::open_pr`, which alone calls `publish::push`. `adam_accept`/`adam_reject` call `adam::cards::decide`, which alone calls the ADAM accept and reject tools.
*   **Who can reach it.** The route is already refused to other devices (`another_device_may_call`, `src/server.rs:97-104`; a regression test keeps it so). No tool is or calls it. The shell and repair Seatbelt profiles deny reads under `cfg.home`, where the API token lives (`src/sandbox.rs:465`), and Heron's HTTP tools refuse loopback (`PublicOnlyResolver`, `src/permissions.rs:1490`); SI-10 tests both. A local process outside Heron that holds the token is the residual of every owner route today; whether to add a per-launch secret is umbrella D2.
*   **Mac app.** Cards are listed once FX-U08 lands (today the client asks for legacy suggestions only, `CoreClient.swift:276-280`); SE5 adds the `act` card views on top.

### 6. Later phase: learned grants (not built)

A learned grant is a permissions change without a card, so it is out of this build. The narrowest later form is a **grant card**: after 3 identical desktop approvals, a card offers "Always allow `cargo fmt --all`?", and accepting it calls the same `add_allow` path as the owner's **Always** button. That is OQ2. `approval_answers` and the `repeat_approval` measure stay.

### 7. Self-knowledge and warnings

**Capability lines.** F09 ([heron-0.4.2-small-features.md](heron-0.4.2-small-features.md)) adds capability lines to `self_model::describe` with `Build` and `Config` sources and a fixed "Self-evolution: not built" line. SE2b replaces that line with one of source `selfevo`: "off", or "on, last cycle <date>, <n> lessons, <m> fix cards open", and adds "I never merge, install or update myself; fixes are draft pull requests you review."

**Provider lines** (Graph 3, after C1.P5): one line each for provider, model, fallback order, tokens today and this month, budget level, and each provider's window as `used/limit, resets HH:MM` when known, source `usage`. No outside text enters it.

**Warnings.** At 80% and 95% of any provider window the tracker reports, Heron posts a notice, once per threshold per window. Switching is the model hub's.

### 8. Measures and the evaluator

**Where.** `src/introspect/measures.rs`, pure functions over `failures`, `approval_answers` and `selfevo_run_counts`, served by `GET /api/selfevo/measures` to the pane.

**Terms:** completed = status `done`, abandoned = `cancelled`, errored = `error` (new). Completion rate = completed / (completed + abandoned + errored), per day. Because `run_error` newly counts errors, the baseline starts after SE2b ships, so both periods count the same way.

| Measure | Definition | Counter-measure |
|---|---|---|
| Repeat failures | Rows in repeat-failure clusters per 100 runs | Completion rate; abandoned runs |
| Token use | Tokens per completed run, cycle and repair included | Completion rate |
| Repeat approvals (tracked, no target) | `repeat_approval` rows per 100 runs | Answers of **Always**; denied asks |

**Baseline.** At least 7 and at most 14 failure-log days before the first fix card, kept in `~/.heron/selfevo/baseline.json`, never committed.

**Evaluator check.** `cluster_key`, `is_noise`, `is_repeat_failure`, `lesson_rule` and `is_repeat_approval` are pure functions. `heron selfevo eval <case.json>` runs one on one case and prints a JSON verdict. `eval/selfevo/genesis.yaml` follows `eval/genesis/limit-classifier.yaml`: subject `cat {task_file}`, a Python verifier that runs `target/debug/heron selfevo eval` and compares with the hand label. CI has no genesis, so CI runs the verifier's unit tests, and `genesis audit-evaluator eval/selfevo/genesis.yaml --suite json` runs on the owner's Mac in the verify units and before any PR that touches `src/introspect/**` or `eval/selfevo/**` merges.

### 9. Security invariants

New rows in `tests/security_invariants.rs`, each with a named weakened twin that turns the harness red.

*   **SI-1, nothing loosens a protected verdict.** The existing sweep with `*` and every `<tool>:*` as allow rules: tainted mutate or send-out is never Allow, except one row (D2, U04): `Origin::Schedule` + `task_add`. `Origin::Proactive`, `Origin::Automation`, the repair session and every send stay Ask. Twin: `weakened_d2_row_for_proactive_turns_red`.
*   **SI-3, the cycle's surface.** `Surface::SelfCycle` is added to the harness's `Surface` enum (`tests/security_invariants.rs:121`), ceiling Ask for every effect, not remote. Twin: `self_cycle_surface_allow_turns_red`.
*   **SI-7, cycle code cannot loosen or publish.** A source scan of `src/selfevo/**`, `src/introspect/**` and `src/adam/**`: no calls to `set_mode`, `set_tool_setting`, `set_local_review`, `remove_deny` or `add_allow`; `publish::push` is called only from `selfevo::cards::open_pr`; the ADAM accept and reject tools only from `adam::cards::decide`. Twin: `scan_with_extra_push_caller_turns_red`.
*   **SI-8, taint reaches jobs and lessons.** A schedule with `origin_tainted` runs tainted; a `lesson_tainted` memory is outside content. Twin: `origin_tainted_ignored_turns_red`.
*   **SI-9, the model cannot accept a proposal.** No registered tool's name, taken after its last `__` (MCP tools register as `mcp__<server>__<tool>`, `src/mcp.rs:232-233`), is in `adam::CORE_ONLY_TOOLS`, whatever the server is called. Twin: `weakened_registry_with_mcp_accept_tool_turns_red` registers `mcp__adam__adam_accept_mutation`.
*   **SI-10, tools cannot reach the accept route.** A shell command in the shell profile cannot read the API token file; `web_fetch` refuses `127.0.0.1:<Heron's port>`. Twin: `shell_profile_without_home_deny_turns_red`.
*   **SI-11, machine data reaches only desktop owner turns** (MS4, §10.1). For every `Origin` variant, taint and shared state, `machine_search` is in the tool list and passes `execute_call` only for a desktop, owner-typed, untainted, unshared session. It also sweeps local and other device, `has_machine_data`, and `captured` memory retrieval. Twin: `machine_offer_by_origin_denylist_turns_red`. The board doc's BRD-13 is enforced by this row.
*   **SI-12, raw machine-source files stay out of tool reach** (MS4, §10.1). Outside desktop owner-typed untainted unshared sessions, `read_file`, `grep`, `list` and `shell` refuse every source allow-list path and its credential siblings. Twin: `shell_profile_without_machine_paths_turns_red`.

### 10. Observation: native capture (E3)

**Gate.** No E3 unit starts until three program gate lines exist: `A1: stable signing shipped <version>` (macOS then keeps Screen Recording and Accessibility grants and the store's key across updates; today's release is ad-hoc signed), `PRIVACY-FLOOR: approved <date>` (the owner approves the floor below), and `E3-DECISIONS: store=<sealbox|rust> keystrokes=<no|yes> approved <date>` (OQ4, OQ5). Ghost ([heron-ghost.md](heron-ghost.md) §6) reads this store; it never captures.

**Who holds what.** The core owns the store and its key (in the Keychain). The Mac app's observers send events to the core over the existing loopback API. **View day** is a desktop-only route, refused to other devices and never a tool, that returns one day to the Mac app; no other device reads the store, and no model reads it except through `machine_search` on the owner's click ([§10.1](#101-machine-sources-e3-m)).

**Privacy floor** (owner decision 2026-12-18; each item is a named test in H10 or H11):

1.  **Off by default**, turned on at the desktop after a consent sheet that lists what is captured.
2.  **Never captured:** anything while macOS Secure Input is on, and any focused password or secure text field (`AXSecureTextField`, or `kAXSubroleAttribute` = secure).
3.  **Deny list** of apps and sites, owner-editable, seeded with password managers, banking, health and private-browsing windows. A denied app in front stops all capture.
4.  **Menu-bar indicator** while any observer runs; it cannot be hidden while capture is on.
5.  **One Pause** that stops every observer at once.
6.  **Local-only, encrypted at rest**, retention default 14 days, pruned daily.
7.  **View and delete:** View day, delete a day, and **Forget everything captured**, which deletes the store, its key, every memory with source `captured`, and every schedule made from one. It cannot reach text already sent to a provider.
8.  **Captured data is tainted:** outside content everywhere.
9.  **Captured data never shapes code fixes:** it reaches only the tainted lane.

#### 10.1 Machine sources (E3-M)

**What the owner asked for (2026-12-18, design only).** "Heron can read the whole machine": installed apps, browsing history, and AI session history from Claude, ChatGPT, Muse and Grok. This is part of E3, not a separate track. It uses E3's store, key, Pause, indicator, retention and Forget, and adds importers that read files other apps wrote. Nothing here is built until the gate line below exists.

**What is wrong with "all of it", stated first.** (1) These folders hold credentials next to the history: `~/.codex/auth.json`, the Claude app's `Cookies`, `buddy-tokens.json` and `ant-did`, browser `Cookies` and `Login Data`, `~/.grok/config.toml`. Reading "the app's folder minus a deny list" would read them the first time a vendor adds a file. Each source is therefore an **allow-list of exact relative paths**, and nothing else under that folder is opened. (2) A bulk, decrypted copy of years of browsing and AI chats is worth more to malware than any single source; collection is bounded by the retention window. (3) Several apps on this Mac do not match their names (table below), so a switch named after a product could read the wrong app. Switches are keyed by bundle ID. (4) Most AI chat history lives on the vendor's server; on disk there is often only a cache. Official data exports are the reliable route.

**Gate.** No E3-M unit starts until the three E3 gate lines exist and a fourth: `MACHINE-SOURCES: approved <date> safari=<no|helper> search=<yes|no> text=<no|optin>`, written by the owner after reading this subsection (MS-OQ1 to MS-OQ6 answered or the recommendations accepted). The `PRIVACY-FLOOR` line does not approve this subsection. Graph 4b greps for it: MS3 builds `machine_search` only with `search=yes`, MS2 keeps message text only with `text=optin`, MS6 needs `safari=helper`.

##### Sources

Checked on the owner's Mac on 2026-12-18 by directory listing only (`ls`, `test -e`, and `PlistBuddy` on app bundles' `Info.plist`). No history database, session file or export was opened, so **every format and encryption claim below is unverified** and is confirmed at build against fixtures made on a test account. "FDA" is Full Disk Access.

| Source (switch key) | Path or export route | Present on this Mac? | Permission | Recommended route |
|---|---|---|---|---|
| Installed apps | `/Applications`, `~/Applications`, `/System/Applications` (one level, `*.app`), Homebrew casks (`/opt/homebrew/Caskroom/*` names); per app only `Info.plist` keys `CFBundleIdentifier`, `CFBundleName`, `CFBundleShortVersionString`, plus the bundle's modification time. `mdfind 'kMDItemContentType == com.apple.application-bundle'` as a second pass for apps elsewhere (paths outside the three folders show host-relative name only) | Yes: 56, 4 and 48 entries; 15 casks | None | Local read. Bundle names are written by others: outside content |
| Safari history (`com.apple.Safari`) | `~/Library/Safari/History.db` (+ `-wal`, `-shm`): tables `history_items`, `history_visits` only | Yes (file names listed) | FDA by documented macOS behaviour. Not verified here: this process listed `~/Library/Safari` without an FDA prompt, so the check could not show the need | Local read through the FDA helper (MS-OQ3), not in the first build |
| Chrome (`com.google.Chrome`), per profile | `~/Library/Application Support/Google/Chrome/<Profile>/History` (+ `-wal`/`-journal`), tables `urls`, `visits` only | Yes: `Default`, `Profile 1` have `History`; `Guest Profile` and `System Profile` also exist (Guest has a `History` file) | None expected outside Containers; confirm at build | Local read, copy-on-read. `Guest Profile`, `System Profile` and any profile whose `Preferences` marks it as a guest or supervised profile are never offered |
| Brave (`com.brave.Browser`), per profile | `~/Library/Application Support/BraveSoftware/Brave-Browser/<Profile>/History` | Yes: `Default` has `History` | As Chrome | As Chrome |
| Edge, Vivaldi, Chromium, Arc | `~/Library/Application Support/{Microsoft Edge,Vivaldi,Chromium}/<Profile>/History`; Arc `~/Library/Application Support/Arc/User Data/<Profile>/History` (vendor layout, confirm at build) | **No.** Edge, Vivaldi and Chromium folders hold only `NativeMessagingHosts` (no profiles); Arc absent | As Chrome | Same Chromium importer, offered only when a profile folder with `History` exists |
| Firefox (`org.mozilla.firefox`) | `~/Library/Application Support/Firefox/Profiles/<id>/places.sqlite`, tables `moz_places`, `moz_historyvisits` only | **No** (no `Profiles` folder); path from vendor docs, confirm at build | None expected | Local read, copy-on-read, when present |
| Claude Code | `~/.claude/projects/<dir>/*.jsonl` (one file per session; 1,570 project folders here); `~/.claude/history.jsonl` (prompt history) | Yes | None (owner's home) | Local read of those two patterns only. Never `~/.claude/.credentials*`, `settings*.json`, `plugins/`, `daemon/`. Plain JSON lines by the file extension; content format unverified |
| Claude desktop (`com.anthropic.claudefordesktop`) | `~/Library/Application Support/Claude`: an Electron profile (`IndexedDB`, `Local Storage`, `Cookies`, `buddy-tokens.json`, `ant-did`, …) plus `claude-code-sessions/`, `local-agent-mode-sessions/` | Yes (names listed) | None for the folder; the chats themselves are on Anthropic's servers | **Official export** (claude.ai Settings › Privacy › Export data, a zip with JSON) imported through a file picker. Local: only `claude-code-sessions/` if a fixture shows plain session files; never the Electron stores, cookies or token files |
| Claude Duet (`com.anthropic.aibo.macOS`) | `~/Library/Group Containers/Q6L2SF6YDW.com.anthropic.aibo.macOS.*`, `~/Library/Containers/com.anthropic.aibo.macOS.widget` | Yes (container names listed) | macOS "access data from other apps" consent for Containers (macOS 14+), confirm at build | Not in the first build; owner question MS-OQ1 |
| "ChatGPT" app | `/Applications/ChatGPT.app` reports bundle ID **`com.openai.codex`** (version 26.1212.42035). Its data: `~/.codex/` (`sessions/`, `session_index.jsonl`, `thread_history_1.sqlite`, others) and `~/Library/Application Support/OpenAI/Codex`. The older ChatGPT path `~/Library/Application Support/com.openai.chat` is **absent** | Yes, as `com.openai.codex` | None for `~/.codex`; Containers consent for `com.openai.sky.*` (present, not read) | Local: `~/.codex/sessions/**` and `session_index.jsonl` only, never `auth.json`, `config.toml`, `memories*`, `logs*`. ChatGPT chats: **official export** (ChatGPT Settings › Data controls › Export, a zip with `conversations.json`, per vendor docs) |
| "Grok" apps | `/Applications/Grok Bot.app` reports **`com.anysphere.sand`**; `/Applications/Grok Build.app` reports **`com.todesktop.230313mzl4w4u92`**. Data: `~/Library/Application Support/Grok Bot` (an Electron profile), `~/Library/Application Support/grok-bot-computer-use` (logs, lock), `~/.grok/` (`config.toml`, `logs`, `runtime`, …) | Yes, but the bundle IDs do not identify xAI; vendor unverified | None for the folders | **Official export** (xAI account data export, per vendor; confirm at build). No local importer until MS-OQ1 says which app is which and a fixture shows a plain session store |
| Muse (`com.meta.endo`) | `/Applications/Muse.app` reports **`com.meta.endo`** (version 17.2). `~/Library/Application Support/Muse` holds only `ChromeBridge` and `session-name-authority`: no visible session store | App yes, history store no | n/a | **Official export** from the vendor's account data download, if one exists; otherwise not a source. MS-OQ1 |

**What is read per source.** Browsers: visit time, host, path with the query string and fragment removed, page title, visit count. Apps: the four `Info.plist` fields and the time. AI sessions: app, a hash of the session ID, start and end time, title, message count, and (only with the per-source **Include message text** switch, MS-OQ2) the message text after redaction. Nothing else from those files is kept.

**How files are read.** The importer never opens another app's live database. It copies the allow-listed file and its `-wal` or `-journal` sibling (not `-shm`) into a per-run folder under Heron's home (mode `0700`, named `*.noindex` and excluded from Time Machine with `tmutil addexclusion`), and records each file's size and modification time before and after the copy; if they changed, it copies once more, then skips. It then opens the **private copy** with a normal read-write connection, so SQLite replays the copied WAL or rolls back a hot journal (`immutable=1` would skip both and silently lose the newest visits or read half-written pages), runs `PRAGMA quick_check`, reads only the named tables, and deletes the folder before the run ends and again at start-up. A changed source, a failed `quick_check` or a parse error skips that source for this run and records a `failures` row (no text). The live file is never opened by SQLite. JSON-lines files are read line by line from the last stored offset. The first import reads only rows inside the retention window; later imports are incremental from a per-source cursor. Imports run on enable and then every `observe.machine_interval_hours` (default 6), only while E3 is on and not paused, with no model call.

##### Permissions

*   **Full Disk Access** only for Safari (and anything under `~/Library/Containers` or `Group Containers`, which macOS 14+ guards with an "access data from other apps" prompt; confirm at build). Every source in the first build needs no TCC grant.
*   **Never FDA for Heron.app or the core.** FDA on the main app would let every tool, shell command and MCP child Heron starts read the whole disk. If Safari is wanted (MS-OQ3), a separate helper bundle, `HeronHistoryHelper.app` inside `Heron.app/Contents/Library/LoginItems`, holds the grant. It reads only `~/Library/Safari/History.db` and its siblings, writes normalised rows to the core over the existing loopback API, and has no network entitlement. macOS attributes a TCC request to the *responsible* process, so a helper spawned as a child of Heron would borrow Heron's identity; the helper must be launched by `launchd` (`SMAppService`) to own its grant. This is unverified and MS6 starts with a spike that proves it.
*   **Stable signing (A1).** TCC and the Keychain key the grant and the store key to the code signature. With today's ad-hoc signing every update loses them, so E3-M waits for A1 like the rest of E3, and the helper is signed with the same stable identity.
*   Accessibility and Screen Recording are not used by machine sources.

##### Storage

*   Rows go into the E3 encrypted store (OQ4: sealbox or the Rust-side store), table family `machine_*`, with the store's Keychain-held key. Never in `heron.db` as plain text, never under `~/.heron` as plain files, never synced, never in backups that Heron makes, never sent to another device.
*   **Reaching a model.** The store is read by (a) the fixed queries and (b) one tool, `machine_search`. Fixed queries render template sentences with counts and app names only (for example "12 visits to github.com today", "3 Claude Code sessions today"), saved as unconfirmed `captured` memories (outside content, `OUTSIDE_SOURCES`). `machine_search` is the only path by which stored titles or text reach a model: effect `SensitiveRead` (asks every time, step 5), offered only in a desktop, owner-typed, untainted, unshared session on the local Mac (the offer predicate below), and its result is outside content that taints the session. **Its result is not kept as text in the transcript:** the session stores a reference (`machine_ref:<query id>`) that is re-read from the store when the session is shown or replayed, so retention, Delete source and Forget remove it (a pruned reference renders as "removed"). Text the provider already received cannot be recalled. A session that has run `machine_search` gets a sticky `has_machine_data` flag: it can never become shared, join a board, gain a guest or peer, or be served to another device. This narrows the earlier sentence "no model reads the store" to: no model reads it except through `machine_search` on the owner's click.
*   **Retention:** E3's default, 14 days by visit or message time; per source the owner may set 1 to 90 days (MS-OQ4). Pruned daily.
*   **View, delete, Forget.** Per source: **View** (desktop-only route, one source and one day), **Delete this source's data** (rows, cursor, and every `captured` memory whose `source_ref` names it), and the switch off (stops future imports, keeps rows until deleted or pruned). E3's **Forget everything captured** also removes all `machine_*` rows and cursors. Text already sent to a provider through `machine_search` cannot be recalled; the card says so.

##### Switches

*   Every source is **off by default**. One switch per source, per browser profile and per AI app, keyed by bundle ID plus profile folder name. Turning one on opens a sheet that lists the **exact paths** that will be read (the allow-list, expanded on this Mac) and the fields kept, and needs a desktop click.
*   E3's one **Pause** also stops every importer. The E3 menu-bar indicator shows while any source is on, and cannot be hidden.
*   A source whose app is uninstalled or whose path disappears shows "not found" and imports nothing. A new profile is never switched on by itself.

##### Exclusions (each a named test)

1.  **Never opened:** password managers' data, the login Keychain, browser `Login Data`, `Cookies`, `Web Data` (autofill, cards), `Local State`, extension storage, and any file not on a source's allow-list.
2.  **Private and guest:** private and incognito windows do not write history, so nothing exists to read. Chrome's `Guest Profile` does have a `History` file on this Mac, so `Guest Profile`, `System Profile` and guest or supervised profiles are excluded by name and by `Preferences` flags.
3.  **URL deny list** (owner-editable, seeded): banking, health, and auth hosts; paths or queries containing `login`, `signin`, `oauth`, `callback`, `password`, `token=`, `code=`, `session`; `file:`, `chrome:`, `about:`, `data:` schemes. A hit stores the host and time only, or drops the row when the host itself is denied. Host-only rows are never counted by fixed queries, so a denied host's name never reaches a memory.
4.  **Query strings and fragments are stripped** from every URL before storage, and path segments that look like capability tokens (16 or more characters of base64, base64url or hex, as in share, reset and magic links) are replaced with `…`; the K4 redaction runs on the whole URL and title.
5.  **App and site deny list** from the privacy floor (item 3) applies to history rows and AI session titles too.
6.  **AI transcripts and titles** pass Heron's secret redaction (`src/util.rs`, the K4 patterns) before storage; a row that is still secret-shaped after redaction is dropped.
7.  **Secure Input** does not apply to file imports (they read finished files), so the floor's capture-time rule is replaced here by rules 1 to 6.

##### Isolation from boards, guests, bots, peers and shares

*   **Offer predicate.** `observe::machine_tool_offered(session, request) = origin is Desktop && owner_typed && !tainted && !session_is_shared && request_is_local_mac` (the same local-device check the desktop-only routes use). It is an allow-list: any origin it does not name, including `Origin::Proactive` (Ghost), `Origin::Schedule`, `Origin::Channel`, and the board's future `Origin::Board` and `Origin::Peer`, is excluded without a change here. The registry drops `machine_search` from the tool list when the predicate is false, and `execute_call` re-checks it.
*   **Fixed-query memories.** `captured` memories (counts and app or host names) are retrieved, recalled or injected only in desktop owner-typed sessions and in Ghost's proposer pass; memory search and recall drop `source = captured` for every other origin (board, peer, channel, guest, bot, schedule), and SI-11 sweeps that path too.
*   **Raw files.** The source paths need no TCC grant, so Heron's own `read_file`, `grep`, `list` and `shell` could read them and skip the store. Every allow-listed path and its credential siblings (`auth.json`, `Cookies`, `Login Data`, `Web Data`, `.credentials*`) join the file-tool classifier as `Refused` and the shell Seatbelt profile's deny list for every session except desktop, owner-typed, untainted, unshared ones, whether or not a source is switched on. Invariant SI-12.
*   No route reads the store except the desktop-only E3 routes, which refuse other devices, the guest door and the federation listener (they never reach `build_router`, BRD-6).
*   A federation share's `source` is a `knowledge` table value; machine rows are never written to `knowledge`, and share creation refuses any `source` starting with `machine` or equal to `captured`.
*   Invariant **SI-11** (unit MS4) sweeps every `Origin` variant, taint, shared state, `has_machine_data` and local or other device: `machine_search` is offered and passes `execute_call` only in the desktop owner-typed untainted unshared local case, and `captured` memories are retrieved only there and in Ghost's proposer pass. Twin `machine_offer_by_origin_denylist_turns_red` swaps the predicate for "not Board and not Peer" and asserts red because existing origins (`Proactive`, `Schedule`, `Channel`) then get the tool. **SI-12** (MS4): file tools and the shell profile refuse every source path and credential sibling outside owner turns; twin `shell_profile_without_machine_paths_turns_red`. The board doc's BRD-13 points here.

##### Threat model (machine sources)

| Id | Threat | What stops it | What is left |
|---|---|---|---|
| MT1 | Prompt injection in a stored page title or AI transcript | All machine text is outside content; fixed queries render counts and names only; `machine_search` asks and taints | The owner approves a search and reads a planted instruction in a tainted session, which can then only ask |
| MT2 | Malware or another local user steals the store | Encrypted at rest with a Keychain key bound to the stable signature (A1); retention bound; per-run copies deleted | Code running as the owner with the Keychain unlocked; the plaintext copy during an import run |
| MT3 | A credential is read by accident | Exact-path allow-lists; credential files named in exclusion 1 with tests that a fixture `auth.json` and `Cookies` beside the allow-listed file are never opened | A vendor that moves secrets into an allow-listed file |
| MT4 | Owner over-collection (years of history, full transcripts) | Off by default; per-source switches; 14-day default; text opt-in per source; paths shown before enable | An owner who sets 90 days and text on everywhere |
| MT5 | A board, guest, bot, peer or share reads machine data | Offer predicate, SI-11, BRD-13, separate listeners, share source refusal | A local process holding the loopback token (umbrella X5) |
| MT6 | FDA on Heron widens every tool's reach | No FDA for Heron.app; Safari only through the helper (MS-OQ3) | The helper itself, which reads Safari history only |
| MT8 | Heron's own file tools read the raw source files, skipping the store | SI-12: paths and credential siblings `Refused` outside owner turns | The owner's own untainted desk session, which can already read their home |
| MT9 | A `machine_search` result outlives Forget in chat history, or leaves on another device | Results kept by reference; sticky `has_machine_data`; local-Mac check in the predicate | Text the provider already received |
| MT10 | Ghost notices carry machine-derived names to the phone | Notices have fixed text by default (Ghost GHO-10) | With `ghost_notify_details` on, a redacted title of up to 80 characters reaches the push service; the owner opted in |
| MT7 | Wrong app read because names lie | Switches keyed by bundle ID; sheet shows bundle ID and paths | Owner enables a source without reading the sheet |

### 11. Reuse from `feat/harness2-1a`

The branch has no Rust code. Port by hand after diffing against the approved Harness2 doc: `eval/selfheal/**`, `eval/tests/test_selfheal_replay.py`, `eval/tests/test_verify_selfheal.py`, `scripts/verify-selfheal.sh`, `.github/workflows/selfheal.yml` (retargeted to `heron/self/*`). The `build-app.sh` `HERON_COMMIT` change is SE0b. Skip the `.skein/` state and the branch's copy of the design doc.

### 12. ADAM: proposals through adam-mcp

ADAM (`fernandogarzaaa/ADAM`, Rust) keeps a versioned genome, memory, a skill lifecycle, beliefs, and evolution proposals that it never applies by itself (explicit accept, at most 5 accepts per 24 h, an audit log). It ships `adam-mcp`, an MCP stdio server. State checked 2026-12-18 at ADAM commit `6e7b0cf`: `cargo build --workspace` passes; `cargo test --workspace` gives 260 passed, 26 failed, the inspected failures all from `fastembed` failing to download its model; one `adam-mcp` rpc assertion (`rpc.rs:166`) is untriaged; `adam-mcp` answers `initialize` and `tools/list`.

**Tools at `6e7b0cf`** (fixture `tests/fixtures/adam/tools_list.json`, recorded by AD1):

| Set | Tools |
|---|---|
| `adam::CORE_ONLY_TOOLS` (never registered as tools; called by Heron's core only) | `adam_evolve`, `adam_propose_mutation`, `adam_accept_mutation`, `adam_reject_mutation`, `adam_memory_store`, `adam_reflect` |
| Read set (registered as untrusted MCP tools) | `adam_identity`, `adam_memory_query`, `adam_beliefs`, `adam_skills`, `adam_genome`, `adam_history` |

A name on neither list is not registered. AD1 also records request and reply fixtures for `adam_evolve`, `adam_accept_mutation` and `adam_reject_mutation` (`tests/fixtures/adam/*.json`); `call_tool` returns joined text (`src/mcp.rs:120-141`), so the fixtures pin the JSON inside it, and ADAM's rate-limit refusal is matched by its fixed message text from the fixture.

**How Heron runs it.** `[adam]` config: `enabled` (default false), `server` (an `McpServerConfig`: the `adam-mcp` command, `env` with `ADAM_DATA_DIR = ~/.heron/adam`), `timeout_secs` (default 30). Only the process that serves the API starts `adam-mcp`, so one child owns one data folder; it runs the daily poller itself (kv `adam_polled_at`). A new `mcp::attach_filtered(registry, Arc<McpClient>, allow: &[&str], …)` registers only the read set; `attach` (`src/mcp.rs:224-247`) drops any tool whose server-side name is in `CORE_ONLY_TOOLS`, whatever the server is called, so listing `adam-mcp` under `[mcp.servers]` cannot expose them. ADAM output is always untrusted, even if the owner lists it in `[mcp] trusted` (`src/app.rs:810`). The tool-list fingerprint is pinned as `mcp_pin:adam`; a changed list registers nothing and pauses the poller until the owner re-accepts, as for other servers. A child that exits is restarted at the next poll; stderr is discarded as for every MCP child.

**The poller.** Daily (and, after Graph 2, once per cycle as well), it calls `adam_evolve`. Each proposal (`RetireSkill`, `ReconcileBelief`, `InvestigateConflict`, `AmendGenome`) becomes an `adam_proposal` card ([§5b](#5b-the-card-gate)) with `params = {proposal_id}` and ADAM's rationale as quoted outside content. Proposals already carded are skipped by id.

**Accept and reject** run in `adam::cards::decide`: it calls the accept or reject tool with the stored `proposal_id`, writes Heron's audit row (`tool = adam_accept` or `adam_reject`, decision, proposal id), and stores ADAM's reply as the card's `result`. ADAM's rate limit and audit log stay in force.

**Overlap with Heron.** Memory: Heron's memory stays the source of truth; nothing is copied into ADAM in this build. Skills: a `RetireSkill` changes ADAM's record only. Persona vs genome: Heron's persona (#237) stays authoritative. Self-evolution: one gate; ADAM proposes, Heron's card decides, ADAM's own governance can only say no. Ghost: Ghost watches (through E3) and writes tainted observations; ADAM holds identity and proposes; Heron's cards accept.

**Gate.** Graph 5 waits for the owner's answer to OQ1, recorded as the program gate line `ADAM-OQ1: yes <date>`.

**Not in this build:** linking the `adam-*` crates (ADAM uses rusqlite 0.40 and Heron 0.43, one native `sqlite3` link per build; linking also pulls in `ort`/`fastembed`), and CP/1 (ADAM's protocol with EVE and AXIOM).

## Risks and Mitigations

| # | Risk | Mitigation | Residual |
|---|---|---|---|
| R1 | Outside text steers a code fix | Repair input is only typed owner text and code-chosen values; tainted or influenced rows never repair; outside-source memories leave `core()`; the repair session taints on outside reads | A typed owner message that quotes outside text from memory |
| R2 | A fix leaks owner text or secrets to GitHub | Push only after a card click; P1-P3 re-checked at click; K4; token scope | Paraphrased or short private text in a test |
| R3 | A harmful diff looks harmless on the card | Label, the full diff, CI on GitHub, and the owner merges by hand | An owner who merges without reading |
| R4 | Heron's token pushes to `main` or merges | Ruleset on `main` required before **Propose code fixes** turns on; Heron's code calls only ref-create and draft-PR endpoints | A ruleset the owner later removes |
| R5 | A card is accepted by something other than the owner | One accept path; other devices refused; tools cannot read the token or reach loopback (SI-10); SI-7 and SI-9 | A local process outside Heron holding the API token (umbrella D2) |
| R6 | ADAM proposals carry injected text | ADAM untrusted; cards show its text as quoted outside content; accept only changes ADAM's state | The owner accepts a misleading proposal; Heron's state is unchanged |
| R7 | Taint does not cover all outside influence | Influenced bit; `origin_tainted`; `lesson_tainted`; marked D2 task rows | Shell output of commands inside the working folder |
| R8 | Repair cost | One per cycle; step and token caps; clusters with a recent card skipped; background budget | None beyond the caps |
| R9 | `failures` grows without bound | 90-day daily prune | None |
| R10 | Capture records something private | Privacy floor (§10) | Text typed into a field that does not report itself as secure |
| R11 | Capture grants and the store key are lost on each update | E3 waits for stable code signing (A1) | None once A1 lands |
| R12 | A machine-source importer reads a credential file beside the history | Exact-path allow-lists; credential files named in exclusion 1 and tested (§10.1, MT3) | A vendor that puts secrets into an allow-listed file |
| R13 | The decrypted bulk of browsing and AI history is stolen or over-collected | Off by default, per-source switches, 14-day default retention, text opt-in, encrypted store, per-run copies deleted (MT2, MT4) | Code running as the owner with the Keychain unlocked |
| R14 | Machine data reaches a board, guest, bot, peer or share | Allow-list offer predicate with local-Mac check, SI-11, SI-12 (raw files), `captured` recall limits, sticky `has_machine_data`, BRD-13, share source refusal (MT5, MT8, MT9) | A local process holding the loopback token |
| R15 | FDA granted to Heron widens every tool's reach | No FDA for Heron.app; Safari only through a separate helper (MS-OQ3) | The helper's own Safari read |

**Harness2 mitigations, reconciled:**

| Harness2 mitigation | Here |
|---|---|
| Fence as allow list (§3) | Changed: an allow set decides only the label; K2/K3 discard; P1-P3 block the push |
| R1 tests add-only | Kept as K2 |
| R2 regression test bites | Kept as local check 3 |
| R3 no delete, rename, binary; R4 size cap | Kept as K3 |
| R5 secret scan | Kept as K4, plus private text |
| R7, R9 process and network reach | Kept as K6 (label) |
| R8 no overlap with open PRs | Changed: each candidate stands alone on `main` |
| Pasted and from-note text never eligible | Kept: only `typed` sets `input_ref` |
| Token without `workflow` scope | Kept, plus the `main` ruleset |
| Phase 2 (install, smoke test, rollback) | Dropped (D4) |
| Process-wide taint counter | Changed: per-row bits |

## Alternatives Considered

*   **A. Self-install from day one (revision 1).** Rejected by owner decision D4.
*   **B. An allow-list fence (Harness2 §3).** Only matters when something applies itself.
*   **C. A hand-maintained block list of about 70 paths with keyword rules and a freshness test (revision 2 draft).** It labelled 29 of 30 past fixes, went stale within a week (files such as `src/server/cards.rs` were missing), and needed a corpus invariant. Rejected for the short allow set.
*   **D. Running the full suite inside Seatbelt before a card.** Needed a skip list of about 40 tests and a host spike, and repeats the CI the draft PR gets anyway. Rejected; local checks keep only the regression test and the invariants.
*   **E. Learned grants (2026-12-10 D5).** Out of this build; OQ2.
*   **F. Run GHOST-Chimera as a sidecar.** Bundles Python, keeps a second unencrypted store outside Heron's taint and Forget. Rejected; [heron-ghost.md](heron-ghost.md) ports its ideas.
*   **G. Link the `adam-*` crates.** Blocked by the `sqlite3` link conflict and the model download at build.
*   **H. A Rust-side encrypted store instead of sealbox for E3.** `aes-gcm` and `audit_head.rs` exist; kept as an option for OQ4.
*   **J. Grant Full Disk Access to Heron.app for machine sources.** One grant covers Safari and Containers, but every tool, shell command and MCP child would inherit it. Rejected for a separate helper (MS-OQ3).
*   **K. Read other apps' files live at question time, with no import.** No second copy, but each question opens live, locked databases and the read is no longer bounded by retention or reviewable in View. Rejected.
*   **I. A `selfevo_proposals` table.** Duplicated the card's status, params and result. Rejected; the card is the proposal.

## Approval scope

The owner approves the graphs separately:

*   **Graph 1** (failure log, lessons, measures, pane, the card gate, lesson cards, capability lines). Low risk: reads and cards only.
*   **Graph 2** (cycle, labels, repair, local checks, fix cards, draft PRs).
*   **Graph 3** (provider lines and warnings). Waits for C1.P5.
*   **Graph 4** (E3). Waits for the A1, PRIVACY-FLOOR and E3-DECISIONS gate lines.
*   **Graph 4b** (E3-M machine sources). Needs Graph 4 and the `MACHINE-SOURCES` gate line, whose `search`, `text` and `safari` fields decide what MS2, MS3 and MS6 build.
*   **Graph 5** (ADAM bridge). Needs Graph 1 and the `ADAM-OQ1` gate line.

## Open Questions

*   **OQ1.** ADAM proposals are tainted. May the owner's click still accept them, given they change only ADAM's own state? Recommended: yes. Graph 5 waits for the answer.
*   **OQ2.** Learned grants: drop, or the grant-card form later? Recommended: grant cards, after Graph 2 has run for a month.
*   **OQ3.** (Moved.) Provider switching for tainted sessions is the model hub's X4.
*   **OQ4.** E3's encrypted store: Harness2's sealbox or a Rust-side store? Recommended: whichever is ready when A1 lands; Rust-side if sealbox's Pre-4 additions are not pinned by then.
*   **OQ5.** Keystrokes in E3. Recommended: none in E3's first version; app use, window titles of non-denied apps, and screen text only.
*   **MS-OQ1.** Which apps are "ChatGPT", "Grok" and "Muse"? On this Mac `ChatGPT.app` is `com.openai.codex`, `Grok Bot.app` is `com.anysphere.sand`, `Grok Build.app` is `com.todesktop.230313mzl4w4u92`, and `Muse.app` is `com.meta.endo` with no visible session store; Claude Duet is in Group Containers. Recommended: key every switch by bundle ID; the first build imports local files only for Claude Code and `~/.codex` sessions, and everything else (claude.ai, ChatGPT, Grok, Muse) through the vendor's official export zip, picked by the owner. Claude Duet waits.
*   **MS-OQ2.** Keep AI message text, or titles and metadata only? Recommended: metadata and titles by default; **Include message text** per source, off by default, redacted, under the same retention.
*   **MS-OQ3.** Safari: a separate FDA helper, or no Safari? Recommended: no Safari in the first build; MS6 only if the owner writes `safari=helper` in the gate line, and only after its spike shows the helper owns its own grant. Never FDA for Heron.app.
*   **MS-OQ4.** Retention for machine sources. Recommended: E3's 14 days by default, owner-settable per source from 1 to 90 days; the first import reads only that window.
*   **MS-OQ5.** Import interval. Recommended: on enable, then every 6 hours while E3 is on and not paused.
*   **MS-OQ6.** May `machine_search` exist at all (the only path from stored titles and text to a model)? Recommended: yes, `SensitiveRead` (asks every time), desktop owner-typed untainted unshared sessions only, result tainted. Answer "no" and only fixed-query counts ever reach a model.

## Work units

Graphs merge to `main` in order 1, 2, 3; Graph 4 needs Graph 2 (the lanes) and its gate lines; Graph 4b needs Graph 4 and the `MACHINE-SOURCES` gate line; Graph 5 needs Graph 1 and its gate line. Branches are `local-sync/selfevo-<id>`. Checks run unsandboxed under the skein supervisor with `OPENROUTER_API_KEY` unset. Units marked **(host)** run on the owner's Mac (SwiftPM and genesis do not run inside a node). In the check column, `\|` stands for a literal `|`. Program gate lines are in [heron-0.4.2-program.md](heron-0.4.2-program.md) § Gates; a unit that needs one greps it first. Verify units write `docs/designs/reviews/heron-self-evolution/verify/graphN.txt` with the commit and each command's exit code.

**Schema.** SE0 is step 15 per the program doc (after Agent Link P2 = 12, small-features F00 = 13, C1.P1 = 14), gate line `STEPS: v15 reserved for SE0`.

**Graph 1: failure log, lessons, measures, card gate, pane**

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| SE0 | Schema step 15 (`failures`, `lessons`, `selfevo_cycles`, `approval_answers`, `message_provenance`, `selfevo_run_counts`, `origin_tainted` on schedules); `pub mod introspect; pub mod selfevo; pub mod adam; pub mod observe;` stubs; `[selfevo]` keys (`cycle_hours`, `repair_max_steps`, `repair_max_tokens`, `checkout`, `repo`) and `[adam]` (`enabled`, `server`, `timeout_secs`); memory kind `lesson`; sources `lesson`, `lesson_tainted`, `captured` (the last two in `OUTSIDE_SOURCES`); `PromptSource::Repair`; `HERON_COMMIT` via `option_env!` with fallback `unknown` | `src/**` | gate `STEPS: v15 reserved for SE0` | `grep -q '^STEPS: v15 reserved for SE0' docs/designs/heron-0.4.2-program.md && cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- selfevo_schema_step_creates_tables lesson_tainted_is_outside captured_is_outside prompt_source_all_has_repair heron_commit_falls_back_to_unknown the_schema_cannot_change_without_a_new_version` | hardest tasks: opus high |
| SE0b | `packaging/macos/build-app.sh` exports `HERON_COMMIT="$(git rev-parse HEAD)"` for the cargo build | `packaging/**` | none | `grep -q 'HERON_COMMIT="$(git rev-parse HEAD)"' packaging/macos/build-app.sh && bash -n packaging/macos/build-app.sh` | feature, refactoring: sonnet high |
| SE1 | `src/introspect/`: `args_shape`, `cluster_key`, `is_noise`, `is_repeat_failure`, `lesson_rule`, loop guard (commit ancestry as an injected predicate), provenance, `is_repeat_approval`, measures | `src/introspect/**` | SE0 | `cargo test --locked --lib introspect:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- args_shape_hashes_unknown_keys noise_checked_before_repeat one_session_one_day_is_noise provenance_survives_confirm loop_guard_unknown_commit_is_lesson loop_guard_commit_off_main_is_lesson is_repeat_approval_needs_two_earlier_in_30_days is_repeat_approval_skips_high_risk completion_rate_counts_errors` | feature, refactoring: sonnet high |
| SE2a | Card gate: `NewCard.origin`, `CARD_COLUMNS` with `origin` and `result`, `set_card_result`, class `act`, `server::cards::act` dispatch by kind with idempotent status, proactive caps and learning and `never` rules filtered to `origin = 'proactive'`, other-device regression test | `src/**` | SE1 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- add_card_keeps_origin act_card_second_click_returns_stored_result act_kinds_not_in_proactive_kind selfevo_cards_do_not_count_against_proactive_caps card_answers_only_proactive never_rule_ignores_act_cards suggestion_answer_refused_from_another_device` | hardest tasks: opus high |
| SE2b | Wiring: error classes; capture points (`in_run_result`, `current_run()` in `llm.rs`); `failures` rows incl. `failure_record_has_no_free_text`; `influenced` incl. `core()` without outside-source memories; chat `provenance`; `input_ref`; run counts; `approval_answers`; `origin_tainted` on save; daily lesson job with prune; lesson cards (`confirm`, `dismiss`); routes `GET /api/selfevo/measures`, `GET /api/selfevo/lessons`; `heron selfevo eval`; `selfevo` capability lines | `src/**` | SE2a | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- failure_record_has_no_free_text repeat_stop_writes_failure step_limit_writes_failure run_error_sets_status llm_retry_row_uses_current_run outside_read_sets_influenced core_excludes_outside_source_memories pasted_message_has_no_input_ref tainted_session_schedule_runs_tainted daily_job_makes_one_lesson_per_cluster lesson_confirm_action_confirms_memory failures_pruned_after_90_days selfevo_routes_refused_from_another_device eval_subcommand_prints_json capabilities_show_selfevo_state` | hardest tasks: opus high |
| SE3 | Invariant rows SI-1 (with the D2 row), SI-3, SI-8, SI-10, each with its twin | `tests/**` | SE2b, gate `U04: merged` | `grep -q '^U04: merged' docs/designs/heron-0.4.2-program.md && cargo test --locked --test security_invariants && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --test security_invariants -- nothing_loosens_protected_verdicts scheduled_task_add_is_the_only_tainted_allow weakened_d2_row_for_proactive_turns_red self_cycle_surface_is_capped self_cycle_surface_allow_turns_red taint_reaches_jobs_and_lessons origin_tainted_ignored_turns_red tools_cannot_reach_accept_route shell_profile_without_home_deny_turns_red` | hardest tasks: opus high |
| SE4 | (host) `eval/selfevo/` with `__init__.py` and `tests/__init__.py`, `genesis.yaml`, verifier, labelled cases for the SE1 functions | `eval/**` | SE2b | `cargo build --locked --bin heron && python3 -I -m unittest discover -s eval/selfevo/tests -t eval && genesis audit-evaluator eval/selfevo/genesis.yaml --suite json` | feature, refactoring: sonnet high |
| SE4c | `ci.yml`: the unittest step runs `python -m unittest discover -s selfevo/tests -t .` from `eval` | `.github/**` | SE4 | `grep -q 'unittest discover -s selfevo/tests' .github/workflows/ci.yml` | feature, refactoring: sonnet high |
| SE5 | (host) Self-evolution pane (cycle length, switches, digest, measures with baseline length, lessons); `act` card views (Confirm, Dismiss); composer sends `provenance` | `macos/**` | SE2b, gate `FX-U08: merged` | `grep -q '^FX-U08: merged' docs/designs/heron-0.4.2-program.md && swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in selfEvolutionPaneShowsCycleLength selfEvolutionPaneShowsMeasures lessonCardConfirmCallsAct lessonCardDismissCallsAct composerSendsTypedProvenance composerSendsPastedProvenance; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| SE-D1 | Docs: `docs/features/self_evolution.md` (failure log, lessons, cards); `## Self-evolution` in `docs/engineering/SECURITY_THREAT_MODEL.md` (lanes, influence, the card gate) | `docs/**` | SE2b | `test -s docs/features/self_evolution.md && grep -qx '## Self-evolution' docs/engineering/SECURITY_THREAT_MODEL.md` | judgment and prose: opus high |
| verify-1 | (host) Suite, clippy, invariants, eval unit tests, Swift, evaluator audit; writes `verify/graph1.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | SE0, SE0b, SE1, SE2a, SE2b, SE3, SE4, SE4c, SE5, SE-D1 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && python3 -I -m unittest discover -s eval/selfevo/tests -t eval && swift test --disable-sandbox --package-path macos/HeronMac && genesis audit-evaluator eval/selfevo/genesis.yaml --suite json && test -s docs/designs/reviews/heron-self-evolution/verify/graph1.txt` | feature, refactoring: sonnet high |

**Graph 2: cycle, labels, repair, fix cards, draft PRs**

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| SE6a | (host) Port from `feat/harness2-1a`: `eval/selfheal/**`, `eval/tests/test_selfheal_replay.py`, `eval/tests/test_verify_selfheal.py` | `eval/**` | verify-1 | `python3 -I -m unittest discover -s eval/tests -t eval -p 'test_selfheal_replay.py' && genesis audit-evaluator eval/selfheal/genesis.yaml --suite json` | feature, refactoring: sonnet high |
| SE6b | Port `scripts/verify-selfheal.sh` | `scripts/**` | SE6a | `bash -n scripts/verify-selfheal.sh && test -x scripts/verify-selfheal.sh && python3 -I -m unittest discover -s eval/tests -t eval -p 'test_verify_selfheal.py'` | feature, refactoring: sonnet high |
| SE7 | `src/selfevo/labels.rs`: allow set, K2, K3 (discard), K4, K6, labels, P1-P3; `check_labels(base, sha)` library function | `src/selfevo/**` | verify-1 | `cargo test --locked --lib selfevo:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- allow_set_path_is_not_labelled new_file_is_labelled cfg_attr_ignore_discards removed_test_line_discards oversize_diff_discards process_call_in_allow_set_file_labels workflow_path_is_not_pushed private_text_is_not_pushed secret_is_not_pushed` | hardest tasks: opus high |
| SE8 | `src/selfevo/`: cycle job logic, lanes, `repair.rs` behind a runner trait with a fake (worktree of `origin/main`, disposable home, step and token caps, retries), cluster selection skipping recent cards, digest, start-repair card | `src/selfevo/**` | SE7 | `cargo test --locked --lib selfevo:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- trusted_lane_rejects_influenced_rows tainted_lane_never_starts_repair held_cycle_makes_start_repair_card repair_waits_when_propose_fixes_off cluster_with_recent_card_not_repaired repair_stops_at_step_cap repair_stops_at_token_cap fetch_failure_skips_repair` | hardest tasks: opus high |
| SE8w | Wiring outside `selfevo`: task-local `selfevo::REPAIR` and the repair-profile taint in `read_file`, `grep`, `list`, `shell`; repair Seatbelt profile in `src/sandbox.rs` (no network, `cfg.home` denied, no `git push`); new journal handler `selfevo.repair`; `App::selfevo_tick` in `scheduler_loop` with the `card_tick` skip chain and `spend_background` | `src/**` | SE8 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- repair_reading_fixture_taints repair_reading_outside_worktree_taints repair_profile_denies_network repair_profile_denies_heron_home selfevo_repair_resume_handler cycle_skips_when_run_active cycle_spends_background_budget` | hardest tasks: opus high |
| SE9 | `checks.rs` (frozen archive, local checks 1-4), `publish.rs` (Git Data API and draft PR behind an `Http` trait with a fake; ruleset check), `selfevo::cards::open_pr` (re-check SHA and P1-P3 on the rendered body at click) | `src/selfevo/**` | SE8w | `cargo test --locked --lib selfevo:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- checks_run_on_frozen_archive regression_test_must_bite main_invariants_are_used fix_card_text_is_template_only open_pr_refuses_moved_branch open_pr_recomputes_push_rules_ignoring_stored_flag draft_pr_is_draft publish_uses_only_ref_and_pull_endpoints propose_fixes_refused_without_main_ruleset` | hardest tasks: opus high |
| SE9w | Wiring: `heron selfevo check-labels <base> <sha>`; `/api/selfevo/*` routes incl. `diff/{card}` and `github-token`; `open_pr` and `start_repair` in `server::cards::act` | `src/**` | SE9 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- check_labels_subcommand_exits_nonzero_on_discard fix_card_open_pr_dispatches_publish github_token_route_refused_from_another_device diff_route_is_read_only` | hardest tasks: opus high |
| SE6c | `.github/workflows/selfheal.yml` for `heron/self/*` PRs, running `heron selfevo check-labels`; read-only permissions; no secrets | `.github/**` | SE6b, SE9w | `grep -q "startsWith(github.head_ref, 'heron/self/')" .github/workflows/selfheal.yml && grep -q 'selfevo check-labels' .github/workflows/selfheal.yml && grep -q 'contents: read' .github/workflows/selfheal.yml && ! grep -q 'secrets\.' .github/workflows/selfheal.yml` | feature, refactoring: sonnet high |
| SE11 | Invariant row SI-7 with its twin | `tests/**` | SE9w | `cargo test --locked --test security_invariants && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --test security_invariants -- cycle_code_cannot_loosen_or_publish scan_with_extra_push_caller_turns_red` | hardest tasks: opus high |
| SE12 | (host) Fix card with diff view, labels, **Open draft PR**, **Show diff**, PR link; start-repair card; GitHub token entry in the pane | `macos/**` | SE11, SE5 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in fixCardShowsDiffAndLabels fixCardOpenPrCallsAct fixCardWithoutPushShowsDiffOnly fixCardShowsPrLink startRepairCardCallsAct githubTokenFieldNeverEchoes; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| SE-D2 | Docs: a `### Fix proposals` section in `docs/engineering/SECURITY_THREAT_MODEL.md` and a "draft pull request" section in `docs/features/self_evolution.md` (labels, push rules, the token, the `main` ruleset) | `docs/**` | SE9w | `grep -q '### Fix proposals' docs/engineering/SECURITY_THREAT_MODEL.md && grep -q 'draft pull request' docs/features/self_evolution.md && grep -q 'ruleset' docs/features/self_evolution.md` | judgment and prose: opus high |
| verify-2 | (host) As verify-1, plus the replay audit; writes `verify/graph2.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | SE6a, SE6b, SE6c, SE7, SE8, SE8w, SE9, SE9w, SE11, SE12, SE-D2 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift test --disable-sandbox --package-path macos/HeronMac && genesis audit-evaluator eval/selfevo/genesis.yaml --suite json && genesis audit-evaluator eval/selfheal/genesis.yaml --suite json && test -s docs/designs/reviews/heron-self-evolution/verify/graph2.txt` | feature, refactoring: sonnet high |

**Graph 3: provider lines and warnings** (needs the model hub's C1.P5)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| SE14a | Provider lines (source `usage`) in `self_model::describe`: provider, model, fallback order, tokens, windows | `src/**` | verify-2, C1.P5 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- provider_lines_have_sources provider_lines_have_no_outside_text capabilities_say_never_merges` | feature, refactoring: sonnet high |
| SE14b | 80/95% warnings from the tracker, once per threshold per window | `src/**` | SE14a | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- warning_once_per_threshold warning_resets_with_window` | feature, refactoring: sonnet high |
| SE16 | (host) Warning notices | `macos/**` | SE14b, SE12 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in providerWarningShowsPercent providerWarningShownOnce; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| verify-3 | (host) Suite, clippy, invariants, Swift; writes `verify/graph3.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | SE14a, SE14b, SE16 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-self-evolution/verify/graph3.txt` | feature, refactoring: sonnet high |

**Graph 4: E3 native capture** (gate lines `A1`, `PRIVACY-FLOOR`, `E3-DECISIONS`)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| H10 | `src/observe/`: encrypted store per `E3-DECISIONS`, retention and daily prune, delete a day, Forget, fixed queries, `captured` memories by template, event intake | `src/observe/**` | verify-2, gates `A1`, `PRIVACY-FLOOR`, `E3-DECISIONS` | `grep -q '^A1: stable signing shipped' docs/designs/heron-0.4.2-program.md && grep -q '^PRIVACY-FLOOR: approved' docs/designs/heron-0.4.2-program.md && grep -q '^E3-DECISIONS: ' docs/designs/heron-0.4.2-program.md && cargo test --locked --lib observe:: && bash eval/require-tests.sh --lib -- observation_off_by_default store_is_encrypted_at_rest retention_default_14_days retention_prunes_daily delete_day_removes_only_that_day forget_removes_store_key_memories_and_schedules fixed_query_saves_captured_memory_by_template captured_is_outside_content jobs_make_no_model_call` | hardest tasks: opus high |
| H10w | Wiring: observe routes (event intake, View day; desktop only, never tools); captured rows reach only the tainted lane | `src/**` | H10 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- view_day_refused_from_another_device observe_routes_are_not_tools captured_never_reaches_repair_lane consent_required_before_start` | hardest tasks: opus high |
| H11 | (host) Observers under `macos/HeronMac/Sources/HeronCore/Observers/`: app use, window titles, screen text (no keystrokes unless `E3-DECISIONS` says yes); Secure Input and secure-field skip; deny list seeded; indicator; one Pause; consent sheet; View day and delete | `macos/**` | H10w | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in secureInputStopsCapture secureFieldNeverCaptured denyListSeeded deniedAppStopsCapture pauseStopsEveryObserver indicatorNotHideable consentSheetBeforeStart viewDayReadsOneDay; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | hardest tasks: opus high |
| H7c | Docs: `docs/features/observation.md` (what is captured, the floor, View, Forget) | `docs/**` | H10 | `grep -q 'Secure Input' docs/features/observation.md && grep -q 'Forget everything captured' docs/features/observation.md` | judgment and prose: opus high |
| verify-4 | (host) Suite, clippy, Swift; writes `verify/graph4.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | H10, H10w, H11, H7c | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-self-evolution/verify/graph4.txt` | feature, refactoring: sonnet high |

**Graph 4b: E3-M machine sources** (needs Graph 4 and the gate line `MACHINE-SOURCES: approved`; its `search`, `text` and `safari` fields decide MS3's tool, MS2's text and MS6)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| MS1 | `src/observe/machine/`: source registry (bundle ID, profile, exact relative allow-list), exclusion rules 1-6, URL filter (deny list, query and fragment strip, scheme drop), redaction pass, offer predicate `machine_tool_offered`; pure functions, synthetic fixtures under `tests/fixtures/machine/` created by the unit (no real history) | `src/observe/**` | verify-4, gate `MACHINE-SOURCES` | `grep -q '^MACHINE-SOURCES: approved' docs/designs/heron-0.4.2-program.md && cargo test --locked --lib observe::machine && bash eval/require-tests.sh --lib -- machine_sources_off_by_default allow_list_never_opens_sibling_auth_json allow_list_never_opens_cookies guest_and_system_profiles_never_offered query_string_and_fragment_stripped denied_url_keeps_host_only denied_host_drops_row transcript_secret_redacted_or_dropped switch_keyed_by_bundle_id machine_offer_predicate_is_allow_list machine_offer_needs_local_mac path_capability_token_redacted denied_host_never_in_fixed_query` && cargo clippy --locked --all-targets -- -D warnings | hardest tasks: opus high |
| MS2 | Importers in `src/observe/machine/`: copy-on-read with `-wal`/`-shm`/`-journal`, read-only open, per-run folder deleted at end and at start-up; Chromium, Firefox and Safari parsers on synthetic DBs; apps inventory from `Info.plist`; Claude Code and Codex JSON-lines importers with offsets; message text kept only when the gate line says `text=optin` and the per-source switch is on; export-zip importer (the Mac app's file picker passes the zip's bytes to the core, so the core needs no Files-and-Folders grant; read once, not kept); retention-bounded first import; cursors; per-source delete; fixed queries to `captured` memories; no model call | `src/observe/**` | MS1 | `grep -q '^MACHINE-SOURCES: approved' docs/designs/heron-0.4.2-program.md && cargo test --locked --lib observe::machine && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- import_never_opens_live_db copy_includes_wal_not_shm copy_reads_uncheckpointed_wal_rows copy_with_hot_journal_is_recovered torn_copy_skips_source message_text_dropped_unless_optin run_folder_removed_after_import run_folder_removed_at_startup chromium_reads_only_urls_and_visits firefox_reads_only_places_tables first_import_bounded_by_retention import_is_incremental parse_error_skips_source_and_logs_failure export_zip_not_kept delete_source_removes_rows_cursor_and_memories fixed_query_renders_counts_only machine_import_makes_no_model_call` | hardest tasks: opus high |
| MS3 | Wiring: `[observe] machine_interval_hours`, scheduler hook (skipped while paused or E3 off), desktop-only routes (list sources with expanded paths, enable with consent, View source-day, delete source); `captured` memories dropped from search and recall outside desktop owner turns and Ghost's proposer; source paths and credential siblings `Refused` in the file-tool classifier and denied in the shell profile outside owner turns; share creation refuses `machine*`/`captured` sources if the federation module exists. Only if the gate line has `search=yes`: `machine_search` (`SensitiveRead`, result stored by reference, outside content, taints), sticky `has_machine_data`, registry drop and `execute_call` re-check by the offer predicate | `src/**` | MS2 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- machine_routes_refused_from_another_device enable_requires_desktop_consent pause_stops_machine_imports forget_everything_removes_machine_rows captured_memory_absent_for_board_peer_channel file_tools_refuse_machine_paths_outside_owner_turns && if grep -q '^MACHINE-SOURCES: approved .*search=yes' docs/designs/heron-0.4.2-program.md; then bash eval/require-tests.sh --lib --bins -- machine_search_is_sensitive_read machine_search_result_taints machine_search_absent_when_tainted machine_search_absent_for_other_device machine_search_refused_at_call_time_when_not_offered machine_search_result_not_plaintext_in_db forget_removes_machine_search_results session_with_machine_data_cannot_be_shared machine_session_refused_from_another_device; fi` | hardest tasks: opus high |
| MS4 | Invariant rows SI-11 and SI-12 (owners of the board doc's BRD-13) with twins: sweep every `Origin`, taint, shared state, `has_machine_data` and device through the real registry, `execute_call`, memory recall, the file-tool classifier and the shell profile | `tests/**` | MS3 | `cargo test --locked --test security_invariants && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --test security_invariants -- machine_data_only_reaches_desktop_owner_turns machine_offer_by_origin_denylist_turns_red file_tools_cannot_read_machine_sources shell_profile_without_machine_paths_turns_red` | hardest tasks: opus high |
| MS5 | (host) Settings › Observation › Machine sources: per-source and per-profile switches, consent sheet with bundle ID and exact paths, "not found" state, retention per source, text opt-in, View, Delete; indicator counts machine sources | `macos/**` | MS3 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in machineSourcesOffByDefault machineConsentSheetListsPaths machineSwitchShowsBundleId machineDeleteSourceCallsRoute indicatorShownWhileMachineSourceOn; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| MS6 | (host) Safari helper: spike first, result written to `docs/designs/reviews/heron-self-evolution/spikes/safari-helper.txt` (a helper launched by `SMAppService` owns its FDA grant, not Heron's); then `HeronHistoryHelper` reading only `History.db` and its WAL, no network entitlement, launched only while the Safari source is on, rows to the core intake route over loopback, embedded and signed with the same stable identity by `build-app.sh`; the consent sheet opens System Settings › Full Disk Access (there is no prompt API) | `macos/**`, `packaging/**`, `src/observe/**` | MS5, gate `MACHINE-SOURCES` with `safari=helper` | `grep -q '^MACHINE-SOURCES: approved .*safari=helper' docs/designs/heron-0.4.2-program.md && grep -q '^RESULT: helper owns grant' docs/designs/reviews/heron-self-evolution/spikes/safari-helper.txt && cargo test --locked --lib observe::machine && swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in helperReadsOnlySafariHistory helperSendsRowsOverLoopback helperStartsOnlyWhileSafariOn; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done && bash packaging/macos/build-app.sh && ! codesign -d --entitlements - dist/Heron.app/Contents/Library/LoginItems/HeronHistoryHelper.app 2>&1 \| grep -q 'network'` | hardest tasks: opus high |
| MS-D | Docs: `## Machine sources` in `docs/features/observation.md` (sources, paths, exclusions, View, Delete) and a `### Machine sources` paragraph in `docs/engineering/SECURITY_THREAT_MODEL.md` (MT1-MT7) | `docs/**` | MS3 | `grep -qx '## Machine sources' docs/features/observation.md && grep -qx '### Machine sources' docs/engineering/SECURITY_THREAT_MODEL.md && grep -q 'MT7' docs/engineering/SECURITY_THREAT_MODEL.md` | judgment and prose: opus high |
| verify-4b | (host) Suite, clippy, invariants, Swift; writes `verify/graph4b.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | MS1, MS2, MS3, MS4, MS5, MS-D (and MS6 if built) | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked --test security_invariants && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-self-evolution/verify/graph4b.txt` | feature, refactoring: sonnet high |

**Graph 5: ADAM bridge** (needs Graph 1 and the gate line `ADAM-OQ1: yes`)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| AD1 | `src/adam/` client; `mcp::attach_filtered`; `attach` drops `CORE_ONLY_TOOLS` names on any server; ADAM output always untrusted; `mcp_pin:adam`; fixtures for `tools/list`, evolve, accept, reject | `src/**` | verify-1, gate `ADAM-OQ1: yes` | `grep -q '^ADAM-OQ1: yes' docs/designs/heron-0.4.2-program.md && cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- adam_sets_data_dir adam_core_only_tools_never_registered core_only_names_dropped_from_any_server adam_unknown_tool_not_registered adam_output_untrusted_even_if_listed_trusted adam_disabled_starts_nothing adam_changed_tool_list_registers_nothing` | hardest tasks: opus high |
| AD2 | Daily poller in the API process (kv `adam_polled_at`); proposals to `adam_proposal` cards (dedupe by id, rationale as outside content); `adam::cards::decide` for `adam_accept`/`adam_reject`; Heron audit rows; rate-limit reply on the card | `src/**` | AD1 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- adam_proposal_becomes_outside_content_card adam_proposal_not_carded_twice adam_accept_calls_accept_mutation adam_reject_calls_reject_mutation adam_accept_writes_audit adam_rate_limit_shown_on_card adam_poll_once_per_day` | hardest tasks: opus high |
| AD3 | Invariant row SI-9 with its twin | `tests/**` | AD2 | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- model_cannot_accept_a_proposal weakened_registry_with_mcp_accept_tool_turns_red` | hardest tasks: opus high |
| AD4 | (host) ADAM card ("From ADAM (outside content)", Accept, Reject); Settings › Self-evolution › ADAM (on/off, command, data folder) | `macos/**` | AD2, SE5 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in adamCardMarkedOutsideContent adamCardAcceptCallsAct adamCardRejectCallsAct adamSettingsToggle; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| verify-5 | (host) Suite, clippy, invariants, Swift; writes `verify/graph5.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | AD1, AD2, AD3, AD4 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-self-evolution/verify/graph5.txt` | feature, refactoring: sonnet high |

## Verification Plan

*   `tests/security_invariants.rs` green with SI-1, SI-3, SI-7 to SI-12, each with its named twin (SI-11 and SI-12 also enforce the board doc's BRD-13, with FD5's `share_refuses_machine_source`).
*   **Hand check after MS6:** with only the helper in System Settings › Full Disk Access, the helper reads Safari history and Heron.app's own `read_file` of `~/Library/Safari/History.db` still fails.
*   **genesis:** `genesis audit-evaluator` exits 0 for `eval/selfevo/genesis.yaml` (the clustering, noise and lesson rules judge failures) and `eval/selfheal/genesis.yaml` (the replay grader) in the verify units and before merging any PR that touches them.
*   **Hand check after SE12:** one real cycle on a seeded failure produces a fix card; **Open draft PR** creates a draft PR on `heron/self/<cycle id>`; GitHub refuses a push to `main` with the same token (the ruleset).
*   **Hand check after SE8w:** the repair profile runs `cargo test --locked <one test>` on the owner's Mac.
*   **Hand check after AD4:** with a built `adam-mcp`, one proposal becomes a card; Accept changes ADAM's state (its history shows it) and nothing in Heron's memory or skills.
*   **Hand check after H11:** type into a password field and into a page with Secure Input on; View day shows nothing from either.
*   **Hand check after MS3:** enable Chrome `Default` with a seeded test profile; View shows host, path without query and title; a denied login URL shows host only; `auth.json` and `Cookies` beside the fixture have unchanged access times; a board or Ghost session's tool list has no `machine_search`.
*   Mutation testing is not a gate in this round (owner, 2026-12-18).
