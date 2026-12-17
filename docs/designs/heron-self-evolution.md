# Heron Self-evolution Cycle

*   **Author:** fernandogarzaaa (drafted with Claude)
*   **Status:** Draft, revision 2 (PR-first), waiting for owner approval. Nothing here is built.
*   **Date:** 2026-12-10, revised 2026-12-18.
*   **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers were refreshed to that commit where the cited line still exists; a few that could not be matched by text keep their `28fa551b` numbers. Section names are the stable reference.
*   **What changed in revision 2 (owner decision 2026-12-18, D4).** Heron's own approval card is the single gate for any self-change. Self-evolution is PR-first: Heron opens draft PRs on `heron/self/*` branches and never merges or installs itself. The self-install path (install gate, `Effect::SelfInstall`, rule 6c, second signing certificate, swap and rollback) is removed and listed under [Non-Goals](#non-goals). Learned grants move to a later phase that needs a new owner decision ([§6](#6-later-phase-learned-grants-not-built)). ADAM is added as a proposer only ([§12](#12-adam-proposals-through-adam-mcp)). Background capture is gated on stable code signing and a privacy floor ([§10](#10-observation-native-capture-e3)).
*   **Builds on:** [heron-harness2.md](heron-harness2.md) (approved 2026-11-22, never built). This doc replaces Harness2's Phase 1/Phase 2 split, its allow-list fence, its decision table and its observation consent text. Everything else in Harness2 stands unless a section here says otherwise; [Risks and Mitigations](#risks-and-mitigations) lists each Harness2 mitigation as kept, changed or dropped.
*   **Related:** [heron-ghost.md](heron-ghost.md) (proactive policy, reads observations, never writes them); [heron-proactive-onboarding.md](heron-proactive-onboarding.md) (approved 2026-12-15; the suggestion cards this doc reuses, built as #224); [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) (the static capabilities prompt, unit F09); [heron-0.4.2-program.md](heron-0.4.2-program.md) (build order).
*   **Brainstorm:** [heron-self-evolution-brief.md](heron-self-evolution-brief.md). **Review reports:** `docs/designs/reviews/heron-self-evolution/`.
*   **Depends on:** the model hub's per-provider tracker (C1.P5, `select_provider`, `held_for`) for Graph 3 only.

--------------------------------------------------------------------------------

## Overview

Asked "can you self evolve?", Heron 0.4.1 says no. That is the honest answer: nothing reads its own failures, `daemon.log` is write-only, failed `job_runs` only feed UI lists (`src/store.rs:1809`), and the system prompt (`src/agent.rs:621-640`) lists no such ability. This doc gives Heron a safe meaning for "self-evolve":

1.  **It finds its own bugs.** Every fault in its own runs goes into a failure log with a fixed schema and no free text. A job clusters the log on a cycle the owner sets (12, 24, 72 or 168 hours), separates repeats from noise, and saves lessons as unconfirmed until the owner confirms them.
2.  **It proposes fixes as draft PRs.** For a repeat failure that only the owner's own typed input caused, a repair run writes a fix and a regression test in a worktree. Heron checks it locally and shows a **fix card**. Only when the owner clicks **Open draft PR** on that card does Heron push a `heron/self/*` branch and open a draft PR. The owner reviews and merges on GitHub. Heron never merges, never installs a build, never pushes to `main`.
3.  **It suggests actions on its own.** Lessons, workflow ideas, tightening proposals and ADAM's proposals all become suggestion cards in the existing `suggestions` table. A card is the only way any of them changes anything.
4.  **It knows itself.** The capabilities prompt (0.4.2 F09) tells the model what Heron can and cannot do, so "can you self evolve?" gets the true answer. Graph 3 adds which provider and model it runs on, tokens used, and warnings before a rate limit.
5.  **It may watch the machine (later, gated).** Native capture of app use and screen text (E3) is off by default and waits for stable code signing (audit A1) and the privacy floor in [§10](#10-observation-native-capture-e3). Observations are outside content and never shape a code fix.

## The Problem

*   **Heron does not learn from its own failures.** The audit log, effect journal, approvals and run list record what happened, but nothing reads them back. RepeatGuard stops and step-limit hits are only an on-screen notice (`src/agent.rs:888-897`). A run that errors is still marked `done` (`src/runs.rs`). HTTP retries and model fallbacks leave no record (`src/llm.rs:397-418`). There is no failure log.
*   **Fixes wait for a coding session.** Harness2 designed self-healing, but none of its Rust code exists. `feat/harness2-1a` holds only the eval replay suite, the gate script, the CI workflow and `build-app.sh` changes.
*   **Heron says it cannot improve, and it is right.** Nothing tells the model what it can do beyond its tools, so it cannot describe a failure log or a fix proposal even once they exist.
*   **Heron does not know its rate limits.** Token use is kept per day and per model (`usage` table). There is no provider column and no `x-ratelimit-*` parsing, and CLI limit errors (`ErrorClass::Limit`, `src/cli_llm.rs`) are not timed.
*   **Proposals have no one place to land.** The Hermes import stores proposals as a kv blob with no Mac UI (`src/hermes.rs:15`); suggestion cards (#224) exist but only carry mail and calendar ideas.

## Goals

*   **G1.** Every failure kind in [§1](#1-the-failure-log) produces a failure row within the same run, with the session's taint and influence bits.
*   **G2.** A cycle runs on the owner's chosen interval, catches up after sleep, and leaves one digest per cycle: what it found, what it proposed, or why it was held.
*   **G3.** Every proposal (fix, lesson, workflow, tightening, ADAM) is a suggestion card. Accepting the card is the only path to its effect, and only the owner's click at the Mac can accept it (owner decision 2026-12-18, D4).
*   **G4.** A fix reaches GitHub only as a draft PR on `heron/self/*`, only after the owner's card click, and only if it passed the local checks and the push rules. No outside content shapes a code fix.
*   **G5.** Lessons are unconfirmed until the owner confirms them, and keep their provenance after confirmation.
*   **G6.** Asked what it can do, Heron describes the failure log, cards and draft PRs when they are on, and says plainly that it never merges or installs itself.
*   **G7.** Heron warns at 80% and 95% of any known provider window, and at the limit switches as in [§7](#7-self-knowledge-and-provider-switching) and tells the owner.
*   **G8.** Measures against a baseline of the failure-log days before the first fix card, at most 14: repeat failures per 100 runs down, tokens per completed run down, repeat approvals per 100 runs down, each with its counter-measure beside it. Every scorer passes `genesis audit-evaluator`.
*   **G9.** `tests/security_invariants.rs` stays green, with the new rows in [§9](#9-security-invariants).

## Non-Goals

*   **Self-install, removed by owner decision 2026-12-18 (D4).** No install gate, no `Effect::SelfInstall`, no rule 6c, no `GateVerdict`, no second signing certificate or self-build keychain, no swap, health check, rollback or Undo, no "Auto-install" switch. The owner installs a fix by merging its PR and updating Heron through the normal release path.
*   **Merging or pushing to `main`.** Heron pushes only `heron/self/*` branches, opens only draft PRs, and only after a card click.
*   **Learned grants** (old D5, auto-grant after 3 approvals). Moved to a later phase that needs a new owner decision, because it overrides "permission changes are proposals" ([§6](#6-later-phase-learned-grants-not-built)).
*   **ADAM accepting anything.** ADAM only proposes; Heron's card is the gate ([§12](#12-adam-proposals-through-adam-mcp)). Linking the `adam-*` crates into Heron is a Non-Goal until ADAM moves to rusqlite 0.43.
*   **Running GHOST-Chimera as a sidecar.** Its ideas are used in [heron-ghost.md](heron-ghost.md); no Python process, no second store.
*   **Self-evolution on preview users' Macs.** They get the failure log, lessons, cards and self-knowledge only. Repair runs and pushes happen on the owner's Mac.
*   **A second token tracker.** The model hub owns per-provider tracking and `select_provider`.
*   **The scout, self-written connectors and "Report a problem"** (Harness2). Not part of this build.
*   **An LLM judge for lessons.** Clustering and the lesson rule are pure functions, so `genesis` can audit them.
*   **New Rust or Swift dependencies.**

## Non-Functional Requirements

*   **Cost.** The trusted lane makes no model call except the repair run, at most one per cycle. The tainted lane and the ADAM poller make none. All cycle tokens count against `background_tokens_per_day` and the token measure.
*   **Privacy.** Nothing leaves the Mac without a card click. Nothing pushed to GitHub contains a secret, or a run of 6 or more words from an owner message or a confirmed memory (push rules, [§5](#5-fix-proposals-draft-pull-requests-behind-a-card)).
*   **Reversibility.** Every effect is a draft PR the owner can close, a lesson the owner can delete, or a card result recorded in the audit log.
*   **Observability.** One digest per cycle. The cycle record links cycle id, input row ids with taint and influence bits, lesson ids, frozen commit SHA, card id, PR URL and check verdict.

## Definitions

## Definitions

*   **SE0, SE1, …** Work units in [Work units](#work-units). **Graph** = one of the five build stages there, each merged before the next starts.
*   **Cycle.** One run of the cycle job (`selfevo_cycle`): read failures, cluster, make lessons, pick at most one fix, build and check it, turn it into a card, report.
*   **Run.** One record in `src/runs.rs`: one owner chat turn, or one job run. All measures count runs.
*   **Tainted.** The session's existing flag (`ToolCtx.tainted`): outside content entered through an untrusted tool result, an event trigger, MCP or Telegram.
*   **Influenced.** A new session flag (SE2), set when the session is tainted, or ran an `OutsideRead` call (a read outside the working folder), or retrieved a memory whose source is in `OUTSIDE_SOURCES` for a message (the relevant-memories band, confirmed or not), or it is a job whose schedule has `origin_tainted` set. Influenced is wider than tainted: it marks sessions that outside text may have steered without tripping the taint rule. Confirmed memories in the standing core block (`core()`) do not set it: the owner confirmed them, and counting them would mark every session influenced after one confirm click and stop self-repair for good. The repair run's own prompt includes no memories at all.
*   **Failure row.** One row in the `failures` table ([§1](#1-the-failure-log)). It holds only values Heron's own code chose, plus `detail_ref` pointers to evidence that may contain outside text.
*   **Cluster.** Failure rows that share a `cluster_key` = `kind` + `tool` + `effect` + `args_shape`.
*   **Window.** `[cycle_start - 7 days, cycle_start)`.
*   **Noise.** A cluster whose rows in the window number fewer than 3, or all come from one session. Noise is checked first.
*   **Repeat failure.** A cluster that is not noise: 3 or more rows in the window, from 2 or more sessions. A repeat failure whose rows have no typed `input_ref` becomes a lesson, not a repair ([§1](#1-the-failure-log)).
*   **Lesson.** A memory of kind `lesson` (never loaded by `core()`), with structured fields in the `lessons` table. Text comes from a template, not a model.
*   **Trusted lane / tainted lane.** See [§2](#2-two-lanes-trusted-and-tainted).
*   **Block list.** The paths and content rules in [§4](#4-the-block-list).
*   **Tightening.** A data-only change after which `Policy::decide` returns an equal or stricter verdict for every mode × taint × `Effect` combination. The allowed kinds are: add a deny or ask rule, remove an allow rule, lower the mode or a channel ceiling. `is_tightening(before, after)` checks it with the sweep in `src/policy_sweep.rs`, which SE0 copies from `tests/security_invariants.rs` (SE3 then removes the test's own copy) and which uses `review::verdict_rank` (`src/review.rs:29`).
*   **TCC.** macOS's privacy permission system (Transparency, Consent and Control): Screen Recording, Accessibility, Input Monitoring, Full Disk Access.
*   **Q6.** An earlier owner decision, the unattended-subscription hold: unattended work does not call a subscription CLI unless `allow_unattended_subscription` is on (default off), and an unattended run on a CLI never falls through to an HTTP provider (`model_held`, `blocks_unattended_model`, `src/app.rs:1633-1661`).
*   **AC.** The agent-ceiling fix (named agents' ceilings, rules and instructions apply to their runs). Merged as #189; no longer a gate.

**`Policy::decide` rule order** (`src/permissions.rs:530-634`, as on `main` at `d6ce86d0`; this design adds no rule):

| Rule | What it does | Can an allow rule change it? |
|---|---|---|
| 1 | `Forbidden` → Deny | No |
| 2 | Deny rules → Deny | No |
| 3 | Read-only mode and a mutating effect → Deny | No |
| 4 | `Refused` → Deny | No |
| 4b | Ask rules → Ask | No |
| 5 | `SensitiveRead`, `SensitiveWrite` → Ask | No |
| 6 | Tainted and (mutates or sends out) → Ask | No |
| 6b | Computer actions when tainted or `Privileged` → Ask | No |
| 7 | `LocalRead` → Allow | n/a |
| 8 | Allow rules (skipped for high-risk effects) | This is the allow-rule step |
| 9 | Mode table | n/a |

After `decide_unreviewed`, the local reviewer (`review::tighten`) may turn Allow into Ask for mutating and send-out effects.


## Owner decisions recorded in this doc

**Owner decisions 2026-12-18** (given directly by the owner; they win over the older rows below):

| id | Decision | Where it applies here |
|---|---|---|
| 2026-12-18 D1 | Public OAuth client IDs may be set in release CI as repository variables; client secrets never | Not used here (see [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md)) |
| 2026-12-18 D2 | A tainted *scheduled* run may add to Heron's own task list (`LocalStateWrite`) without asking; it still asks before any send | §9 SI-1 carve-out. Built by bug unit U04, not here. Proactive runs, repair runs and the tainted lane are excluded |
| 2026-12-18 D4 | Heron's own approval card is the single gate for any self-change. ADAM only proposes. Self-evolution is PR-first: draft PRs on `heron/self/*`, never merge, never self-install. Self-install and learned grants leave the build | The whole doc. Supersedes 2026-12-10 D1 and D5 below, and the "Auto-install" parts of Q1, Q2 and D2 |

**Owner decisions 2026-12-10** (relayed by the parent session "HERON 3.3.3"). Rows marked *superseded* no longer apply.

| id | Question | Owner's answer | Status |
|---|---|---|---|
| Q1 | Relation to Harness2 | "Build on it, full autonomy" | Kept for "build on it"; autonomy now ends at a draft PR (2026-12-18 D4) |
| Q2 | What Heron may change without asking | "Everything except security" | Superseded by 2026-12-18 D4: every change is a card, then a draft PR |
| Q3 | Observation | "Full Harness2 vault": apps, files, keystrokes, screen OCR, in sealbox. Secure input excluded, observation taints, owner can view and delete | Kept, narrowed by the privacy floor and the A1 gate ([§10](#10-observation-native-capture-e3)) |
| Q4 | Near a rate limit | "Switch provider on its own", tell the owner after | Kept ([§7](#7-self-knowledge-and-provider-switching)); OQ3 for tainted sessions |
| Q5 | Success after two weeks | Fewer repeat failures, lower token use, fewer repeat approvals | Kept (G8) |
| D1 (2026-12-10) | Autonomy rollout | "Self-install from day one" | **Superseded** by 2026-12-18 D4 |
| D2 (2026-12-10) | Fence shape | "Block list": anything except permissions, rules, security tests, taint, approvals | Kept as a label on cards and PRs ([§4](#4-the-block-list)) |
| D3 (2026-12-10) | Observation and the cycle | "Let it feed in" | Kept, tainted lane only |
| D4 (2026-12-10) | Provider switch | "Always switch", any session | Kept; OQ3 asks whether the umbrella's X4 narrows it for tainted sessions |
| D5 (2026-12-10) | Repeat approvals | "Auto-grant after repeats" | **Moved to a later phase** needing a new decision (OQ2) |
| Q6 | (earlier) Unattended-subscription hold | Kept; see Definitions | Kept |

## Owner choices vs. invariants

The invariants: only the owner is trusted; outside content taints a run; a tainted run can only ask or tighten; high-risk effects are approved at the desktop only; `tests/security_invariants.rs` stays green.

| # | Owner choice | Collision | What this doc does | What the owner does not get |
|---|---|---|---|---|
| C1 | 2026-12-18 D4: PR-first, card is the gate | None. This matches the original task: "changes to its code, policy, rules, permissions or `tests/security_invariants.rs` are proposals with a diff that I approve" | Fix → local checks → card → owner click → draft PR. The owner merges on GitHub | Fixes that apply without the owner's review |
| C2 | D3: observation feeds self-improvement | Observation taints; a tainted run may only ask | Two lanes ([§2](#2-two-lanes-trusted-and-tainted)). Observation reaches only the tainted lane, which makes lessons and workflow proposals, never code | Observation never shapes a code fix |
| C3 | D3: confirmed lessons feed evolution | A confirm click would turn outside text into trusted input | Provenance survives confirmation; tainted lessons stay outside content | Same as C2 |
| C4 | 2026-12-18 D2: tainted scheduled runs may add tasks | "A tainted run can only ask or tighten" | One narrow carve-out in `Policy::decide`, built by U04: `Origin::Schedule`, tool `task_add` (Heron's own task list), `Effect::LocalStateWrite`, never a send. SI-1 lists it as the only exception | Nothing; a send still asks |
| C5 | D4 (2026-12-10): always switch | A switch resends the transcript, tainted content included, to another provider | Configured providers only; each switch logged and shown ([§7](#7-self-knowledge-and-provider-switching)). OQ3 | No switch Q6 would hold |
| C6 | ADAM may propose changes | ADAM's text can include stored web-derived content | ADAM is an untrusted MCP server; its proposals are tainted cards; accept and reject are called from Rust only ([§12](#12-adam-proposals-through-adam-mcp)) | ADAM never changes Heron's memory, skills or code |

## Critical User Journeys (CUJs)

### CUJ 1: The owner turns on self-evolution

Settings › Self-evolution. The failure log has been on since install. The owner picks a cycle length (default 24 h) and turns on **Self-evolution**, which starts the cycle job. A second switch, **Propose code fixes**, is off by default; it needs a GitHub token with `contents: write` and `pull_requests: write` on this repository only, saved in the Keychain. Without it, the cycle makes lessons and workflow cards only.

### CUJ 2: A repeat failure becomes a draft PR

1.  The owner types "every other Tuesday" into chat three times over three days; each time `schedule_add` fails to parse it. Each failure writes a row with a typed `input_ref`.
2.  The cycle finds a repeat failure of kind `tool_error` (`action_kind = repair`). The rows are untainted and uninfluenced, so the repair run sees the phrase itself.
3.  The repair run changes `src/schedule.rs` and adds a test in its `#[cfg(test)]` module in a worktree of `origin/main`. Local checks pass; the new test fails on `main` and passes on the fix.
4.  A fix card appears: "Fix: `schedule_add` rejects 'every other Tuesday' (3 failures in 3 days)". It shows the diff, the frozen SHA and the checks, with **Open draft PR**, **Show diff** and **Dismiss**.
5.  The owner clicks **Open draft PR**. Heron pushes `heron/self/<cycle>-1` and opens a draft PR. CI runs on GitHub. The card shows the PR link. The owner merges when satisfied; the fix reaches Heron with the next release.

### CUJ 3: A fix touches the block list

As CUJ 2, but the fix changes `src/tools/shell.rs`, which is block-listed. The card and the PR carry **Security-sensitive: touches src/tools/shell.rs**, and the PR body lists the rules that fired. Nothing else changes: the owner still decides.

### CUJ 4: Asked "can you self evolve?"

With self-evolution off, Heron answers from the capabilities block (0.4.2 F09): "Not yet: self-evolution is off. When you turn it on in Settings, I record my own failures, group repeats into lessons, and propose fixes as draft pull requests for you to review. I never merge or install them myself." With it on, it adds the latest digest's counts.

### CUJ 5: A rate limit is near

The model hub's tracker reports 82% of the claude-cli 5-hour window used. Heron shows a notice. At 100%, or on an `ErrorClass::Limit` error, `select_provider` returns the next eligible provider. The chat continues there, an `egress_log` row is written, and the owner sees: "Switched to OpenRouter (Claude usage window full until 15:40)". A background cycle in the same state stops and waits (Q6).

### CUJ 6: An ADAM proposal

ADAM's `adam_evolve`, called by Heron's poller, proposes `RetireSkill: weekly-digest (unused 60 days)`. A card appears marked **From ADAM (outside content)**, with ADAM's rationale shown as quoted text. The owner clicks **Accept**; Heron's core calls `adam_accept_mutation` and records the click in Heron's audit log. Heron's own skills are not touched (ADAM's skill list is its own record).

### CUJ 7: The owner views and deletes observations (after E3)

Settings › Observation › **View day** shows one day's app timeline and screen-text snippets, read in the app process. **Forget everything observed** runs the Forget in [§10](#10-observation-native-capture-e3).

## Technical Plan (Architecture)

### 0. Shape

```text
 runs: tools, approvals, llm calls
        │  (code-chosen values + taint and influence bits)
        ▼
  failures table ──► cycle job ──► trusted lane ──► repair run ──► freeze SHA ──► local checks ──► fix card
                         │                                                                      │ owner click
                         │                                                                      ▼
                         │                                                    push heron/self/* + draft PR
                         └──────► tainted lane ──► lessons (unconfirmed), workflow and tightening cards
  adam-mcp (untrusted) ◄── poller ──► ADAM proposal cards ──owner click──► adam_accept/reject (from Rust)
  observation store (E3, gated) ──(fixed queries, template)──► observed memories (unconfirmed) ──► tainted lane
  model hub tracker ──► self-knowledge lines, warnings, select_provider
```

Every arrow that ends in a change passes through a card in the `suggestions` table. The card's accept handler lives in Rust; no tool, model call, MCP server or remote device can reach it.

New code lives in:

*   `src/introspect/`: capture helpers, clustering, the lesson rule, the measures (pure functions).
*   `src/selfevo/`: the cycle job, lanes, block list, repair, local checks, publish, card bridge.
*   `src/adam/`: the ADAM client and poller ([§12](#12-adam-proposals-through-adam-mcp)).
*   `src/observe/`: E3 core side, only after its gate.
*   `src/policy_sweep.rs`: the mode × taint × `Effect` sweep, shared by the invariants test and the cycle checks: `pub fn sweep(policy: &Policy, decide: &dyn Fn(&ToolCtx, Mode, bool, Effect) -> Verdict) -> Vec<Violation>`, with its `ToolCtx` built on `Store::in_memory()` and a placeholder working folder.
*   `eval/selfevo/`: genesis config, verifier and labelled cases.

### 0b. What is built from Harness2

Harness2's Rust code was never written; only its eval, script, CI and packaging files exist on `feat/harness2-1a`.

| Harness2 component | Here |
|---|---|
| Repair run (Harness2 §2: disposable home, worktree, tool filter, allow rules, retries) | Built as `src/selfevo/repair.rs` (SE8), `FailureCluster` trigger only; the tool filter, the repair-profile taint and the Seatbelt profile are wired in SE8w. Its journal resume handler `selfheal.repair` (`src/journal/mod.rs`) is renamed `selfevo.repair` |
| `PromptSource::Repair` (trusted) | Built in SE0 (`PromptSource::ALL` 11 → 12) |
| Local checks and R2 (Harness2 §3-§4) | Built as `src/selfevo/checks.rs` (SE9) |
| Publishing (Harness2 §5) | Built as `src/selfevo/publish.rs` (SE9), branches `heron/self/*`, draft PRs only, push rules P1-P3, run only from a card accept |
| The fence (Harness2 §3, allow list, R1-R9) | Replaced by `src/selfevo/blocklist.rs` ([§4](#4-the-block-list)), now a label. R7 and R9 survive as content rule K6 |
| Trust rules and decision table (Harness2 §1) | Replaced by the two lanes, `action_kind`, typed `input_ref` and the push rules |
| `selfheal.db` | Replaced by tables in `heron.db` ([§3](#3-the-cycle-job)) |
| Swapper, smoke test, health check, rollback (Harness2 §9, Phase 2) | **Not built** (2026-12-18 D4) |
| Report a problem, the scout, connectors | Not built here |

### 1. The failure log

**Table `failures`** (new schema step, numbered at merge time):

| Column | Type | Written by |
|---|---|---|
| `id` | integer | store |
| `ts` | text | store |
| `session_id`, `run_id` | text | caller |
| `commit` | text | the running build's commit (`HERON_COMMIT`) |
| `kind` | enum text | caller (table below) |
| `tool` | text, nullable | a built-in registry name, or `mcp:<first 8 hex of SHA-256 of the full name>` |
| `effect` | enum text, nullable | `Effect` of the call |
| `args_shape` | text, nullable | structural mask, algorithm below |
| `input_ref` | text, nullable | `msg:<id>` of the owner's message that started the run, only when its provenance is `typed` and the session was neither tainted nor influenced at that message |
| `action_kind` | enum text | `repair`, `lesson` or `measure`, from the kind table |
| `provider`, `model` | text, nullable | the active LLM |
| `tokens` | integer | tokens spent on the failed step |
| `tainted`, `influenced` | bool | the session's flags at write time |
| `detail_ref` | text, nullable | `audit:<id>`, `effect:<id>`, `approval:<id>`. Never the text itself |

**Message provenance.** The Mac composer sends a new chat request field, `provenance`: `typed` (no paste), `pasted` (a paste of more than 20 characters), or `voice`. A request without the field counts as `unknown`; Telegram messages are `telegram`; notes are `from_note`. Only `typed` text in a desktop session (`Origin::User`) is trusted input for a repair, as in Harness2 §1. The existing `Session.owner_typed` (`src/agent.rs:310-319`), which also covers Telegram, is left as is for its current uses.

**`args_shape` algorithm.** Walk the arguments' JSON with object keys sorted. A key that is in the tool's static argument schema is kept; any other key becomes `k:` plus the first 8 hex of its SHA-256. Replace each value: string → `s` plus a length bucket (`0`, `1-8`, `9-32`, `33-128`, `>128`); number → `n`; bool → `b`; null → `z`; array → `a` plus its length bucket and the shape of its first element; object → recurse. Serialize compactly. Examples:

*   `schedule_add {"name":"standup","phrase":"every other Tuesday"}` → `{"name":"s1-8","phrase":"s9-32"}`
*   `read_file {"path":"/Users/x/a.numbers"}` → `{"path":"s9-32"}`
*   `task_add {"title":"Call Sam","due":null,"tags":["a","b"]}` → `{"due":"z","tags":"a1-8s1-8","title":"s1-8"}`

So no column holds text that outside content chose. `failure_record_has_no_free_text` checks every column against these rules.

**Kinds and what each may lead to:**

| Kind | Meaning | `action_kind` |
|---|---|---|
| `tool_error` | A tool returned `Err` of class `Internal`: Heron's own parsing or validation failed. SE2 tags each tool's error paths `Internal`, `Remote` or `Exit`; an untagged path counts as `Remote` | `repair` |
| `run_error` | A run ended in error (`in_run` now sets `error`) | `repair` |
| `repeat_stop` | RepeatGuard stopped a loop | `repair` |
| `step_limit` | The step limit was reached | `repair` |
| `tool_error_remote` | Class `Remote`: an outside service, connector or MCP server returned an error | `lesson` |
| `tool_exit` | Class `Exit`: a program run by `shell` exited non-zero | `lesson` |
| `denied_by_user`, `denied_by_policy` | The owner or the policy said no | `lesson` |
| `undo` | The owner undid a run | `lesson` |
| `llm_retry`, `llm_fallback`, `llm_limit` | Provider conditions (429, `ErrorClass::Limit`, fallbacks) | `measure` |
| `repeat_approval` | `is_repeat_approval` is true for an answer (a measure only; learned grants are a later phase, see [§6](#6-later-phase-learned-grants-not-built)) | `measure` |

A `repair` cluster becomes a lesson instead when: none of its rows has an `input_ref`; or any row is tainted or influenced; or (**loop guard**) its rows come from a build of an unmerged `heron/self/*` branch (`HERON_COMMIT` names it; the owner may have built one by hand) and its tool is defined in a file that branch changed (SE1 keeps a static map from tool name to source file). In the loop-guard case the digest says which `heron/self/*` build the rows came from. Outside-service errors are lessons because they are mostly bad input, not bugs (Harness2 §1).

**What the repair run sees.** The cluster's rows and, for each `input_ref`, the owner's typed message text.

**Capture points** (all existing): `agent.audit` (`src/agent.rs:939`), RepeatGuard and step-limit (`src/agent.rs:801-897`), `SwappableLlm::chat` and the retry loop (`src/llm.rs:397-495`), CLI limit (`src/cli_llm.rs:1459`), `in_run` end (`src/agent.rs:203-222`), `undo_run` (`src/run_undo.rs:223`), and the approval path.

**Retention.** Rows: 90 days, pruned daily. Lessons: until deleted. Failure rows never come from observation.

### 2. Two lanes: trusted and tainted

| | Trusted lane | Tainted lane |
|---|---|---|
| Reads | `failures` rows with `tainted = false` and `influenced = false`; `usage` and the model hub's ledger; confirmed lessons with provenance `trusted` | Everything else: tainted or influenced rows, `detail_ref` evidence, lessons with provenance `tainted`, confirmed `observed` memories |
| Model call | Only the repair run, under `PromptSource::Repair` | None. Text comes from templates. A workflow proposal is drafted by a model only when the owner clicks **Draft**, in a tainted session |
| May produce | Fix proposals (a local candidate branch plus a card, [§5](#5-fix-proposals-draft-pull-requests-behind-a-card)), unconfirmed lessons | Unconfirmed lessons, workflow proposals, tightening proposals (data only, `is_tightening` checked) |
| May never | Read any tainted-lane input | Start a repair run, produce a code diff, push, add a grant, loosen anything |

The lanes run as separate sessions with separate flags. Harness2's process-wide taint counter is replaced by the per-row bits.

**The repair run's own taint.** In the repair profile, `read_file`, `grep`, `list` and `shell` mark the repair session tainted when they read anything other than tracked files in the worktree, or tracked files under `tests/fixtures/**`, `eval/**` or `**/*.patch` (which hold test injection strings). A tainted repair session's candidate is discarded: it never becomes a card and is never pushed (push rule P3).

**Lesson provenance** is `trusted` if every evidence row is trusted-lane, otherwise `tainted`. It survives confirmation. A lesson is a memory of kind `lesson`, which `core()` never loads. Its source is `lesson` when trusted and `lesson_tainted` when tainted; `lesson_tainted` is added to `OUTSIDE_SOURCES` (`src/memory.rs:19-28`), so it is outside content everywhere. Both sources start unconfirmed. Structured fields live in `lessons(memory_id, cluster_key, count, first_seen, last_seen, action_kind, evidence_ids, provenance)`. Text: `"{tool} failed {count} times in {days} days ({kind_label})"`.

**Observation lessons are not made here.** Harness2 requires observation jobs to make no model call (its test `jobs_make_no_model_call`). So the vault's fixed-query sentences ("about 40 minutes a day on 'Q-report' in Numbers") are saved directly as unconfirmed memories with source `observed`, kind `workflow`, by a template, with no model call. `App::reflect_if_due` (`src/app.rs:2180-2226`) keeps its model-based path for working-folder observations only, as today. The cycle reads confirmed `observed` memories in the tainted lane only.

**Schedules made from tainted sessions.** SE2 adds `origin_tainted` to schedules and workflows. A schedule saved from a tainted session, or drafted from a tainted-lane proposal, has it set; its runs start tainted, as model-drafted briefs already do (`src/app.rs:2409-2412`).

### 3. The cycle job

The cycle job, `selfevo_cycle`, is a scheduler job in the daemon (`src/service.rs` login item) with catch-up. Interval: `selfevo.cycle_hours` (12, 24, 72, 168).

A cycle is skipped, and says so in the digest, when Heron is paused, when an approval is waiting, when a run is active, or when `Budget::background_allowed()` is false. A skipped cycle retries at the next quiet moment, at most once an hour, until the next interval. When the provider is held for unattended use (Q6), the cycle still clusters and reports; the repair run waits for the owner's **Start** button in the digest.

**Per cycle:** at most one repair run, on the top-ranked `repair` cluster. Clusters rank by row count in the window, then by latest row. The repair works in a fresh worktree of `origin/main` (fetched at cycle start; if the fetch fails the repair waits for the next cycle). The candidate is one commit on a local branch `heron/self/<cycle>-1`; its SHA is frozen when the repair exits ([§5](#5-fix-proposals-draft-pull-requests-behind-a-card)). Nothing stacks: each candidate stands alone on `main`.

**The digest:** up to 3 new lessons and up to 2 proposals, ranked the same way. Every proposal is also a suggestion card ([§5](#5-fix-proposals-draft-pull-requests-behind-a-card)); the digest links to the cards and offers no action of its own. The rest rolls forward, deduplicated by `cluster_key`. **Snooze cluster** (14 days), **Run cycle now** and **Pause cycles** are in the Self-evolution pane.

**Tables** (in `heron.db`, SE0):

*   `selfevo_cycles(id, started, ended, state, held_reason, rows_read, clusters, lessons_made, repair_cluster, frozen_sha, branch, check_verdict, pr_url)`. `state` is `ran`, `skipped`, `held` or `nothing`. `id` is the UTC start time, `YYYYMMDDTHHMM`.
*   `selfevo_proposals(id, cycle_id, kind, cluster_key, frozen_sha, branch, status, snooze_until, suggestion_id)`. `kind` is `fix`, `tighten` or `workflow`. `suggestion_id` links the card the owner answers. `status` reuses the Hermes import's vocabulary (`proposed`, `accepted`, `dismissed`, `src/hermes.rs:20-28`) plus `snoozed`, The Hermes import has no Mac UI and stores proposals as a kv blob (`src/hermes.rs:15`), so SE5 builds the proposal list view new; `selfevo_proposals` is its own type.

### 4. The block list

`src/selfevo/blocklist.rs` holds the path list and the content rules. The running binary's copy judges every candidate; the worktree's copy is never used.

**What the block list decides now (PR-first, owner decision 2026-12-18, D4).** Nothing installs, so the block list no longer chooses between "install" and "propose". It decides three things:

1.  A K2 (test disabling) or K3 (size) hit discards the candidate, and the digest says why.
2.  Any other hit labels the card and the draft PR **Security-sensitive: touches <paths>**, and the PR body lists every rule that fired.
3.  A push-rule hit (P1-P3, [§5](#5-fix-proposals-draft-pull-requests-behind-a-card)) keeps the branch local; the card then offers **Show diff** only, never **Open draft PR**.

So permissions, rules, taint, approvals and `tests/security_invariants.rs` change only through a PR the owner reviews and merges on GitHub.

**Block-listed paths:**

*   **Grep-generated (2026-12-10):** `src/agent.rs`, `src/agents.rs`, `src/alerts.rs`, `src/ambient.rs`, `src/app.rs`, `src/brief.rs`, `src/browser.rs`, `src/channel.rs`, `src/cli_llm.rs`, `src/computer.rs`, `src/config.rs`, `src/connectors.rs`, `src/egress/**`, `src/journal/**`, `src/llm.rs`, `src/main.rs`, `src/mcp.rs`, `src/meeting.rs`, `src/memory.rs`, `src/oauth.rs`, `src/oauth/**`, `src/permissions.rs`, `src/persona.rs`, `src/proactivity_events.rs`, `src/review.rs`, `src/run_undo.rs`, `src/sandbox.rs`, `src/server.rs`, `src/service.rs`, `src/session_search.rs`, `src/skills.rs`, `src/sources.rs`, `src/store.rs`, `src/telegram.rs`, `src/tools/**`, `src/ui/**`, `src/voice.rs`, `src/wake.rs`, `src/workflow.rs`, and the Swift files the second grep finds.
*   **Hand-added, keyword-free but security-relevant:** `src/protect/**`, `src/repeat/**`, `src/toolchain/**`, `src/audit_head.rs`, `src/fieldcrypt.rs`, `src/snapshot.rs`, `src/lib.rs`, `src/util.rs` (redaction), `src/credential_transaction.rs`, `src/login_fill.rs`, `src/channel_pair.rs`, `src/risk_notice.rs`, `src/events.rs` (risk labels), `src/embed.rs` and `src/speech.rs` (model downloads and SHA-256 pins), `src/hermes.rs`, `src/profile_card.rs`, `src/mail.rs`, `src/webhook.rs`, `src/eval.rs`, `src/test_isolation.rs`, `src/kokoro.rs` and `src/pocket.rs` (they run processes), `src/job_opts.rs` (`ensure_script_only`, `context_from`, and soon `origin_tainted`).
*   **Read by the gate or the measures:** `src/usage.rs`, `src/runs.rs`.
*   **New in this design:** `src/selfevo/**`, `src/adam/**`, `src/observe/**`, `src/introspect/**`, `src/policy_sweep.rs`.
*   **App:** `macos/HeronMac/Sources/HeronCore/**`, `macos/HeronMac/Sources/HeronUI/Stores/**`, `macos/HeronMac/Sources/HeronUI/Views/**`, `macos/HeronMac/Sources/HeronUI/Voice/**`, `macos/HeronMac/Sources/HeronUI/Avatar/**`, `macos/HeronMac/Sources/Heron/**`.
*   **Tests and gate:** `tests/security_invariants.rs`, any test file that imports `heron::permissions`, `heron::review` or `heron::policy_sweep`, `eval/**`, `scripts/**`.
*   **Build and supply chain:** `packaging/**`, `.github/**`, `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml`, `build.rs`, `Package.swift`, `Package.resolved`, `*.plist`, `*.entitlements`, `connectors/**`.

The grep commands, which the freshness test also runs: `git ls-files 'src/*.rs' 'src/**/*.rs' | xargs grep -lE "tainted|Effect::|Policy|Verdict|approv|can_always|PromptSource|is_outside|ceiling"` and `git ls-files 'macos/HeronMac/Sources/**/*.swift' | xargs grep -lE "tainted|permissionMode|approv|riskNotice|setMode|allowRule"`.

**Content rules** (any hit means "needs owner"):

*   **K1, keywords.** An added or removed line in a `.rs` or `.swift` file matching the grep keywords above, or `Surface`, `allow_rule`, `deny`, `ask_rule`, `local_review`, `model_held`, `egress`, `Keychain`, `SecItem`, `codesign`, `script_only`, `context_from`, `origin_tainted`, `influenced`.
*   **K2, test disabling.** An added `#[ignore`, `#[cfg(`, `#[cfg_attr(`, `#[should_panic`, `if cfg!(`, any `return` inside a test function, or `XCTSkip`. Any removed line in a test file: anything under `tests/` or `macos/HeronMac/Tests/`, or the part of a source file after its `#[cfg(test)]` line at base.
*   **K3, size.** More than 400 changed lines, or any deleted, renamed, binary or mode-changed file.
*   **K4, secrets and private text.** `src/util.rs` redaction over the diff, commit message and PR body; and any 6-word run from an `input_ref` message or a confirmed memory appearing in them.
*   **K5, reach into the block list.** An added `use` of, or path into (`crate::tools::…`), a block-listed module, in any file.
*   **K6, process, network and file reach** (Harness2 R7 and R9, extended to every eligible file). After stripping comments, an added line naming `std::process`, `tokio::process`, `Command`, `std::net`, `reqwest`, `hyper`, `std::fs::write`, `std::fs::remove`, `std::fs::rename`, `unsafe`, `extern`, `include!`, `include_str!`, `#[path`, `env!`, or in Swift `Process`, `FileManager`, `URLSession`, `NSWorkspace`, `dlopen`.

**Not on the block list (no security label) on 2026-12-10:** `src/schedule.rs`, `src/ui_prefs.rs`, `src/voices.rs`; new submodules of those files that pass K5 and K6 (a new top-level file would need a block-listed `mod` line in `src/lib.rs`); `macos/HeronMac/Sources/HeronUI/Tokens/**`; `macos/HeronMac/Tests/**` and `tests/**` except the security tests named above. Docs and `CHANGELOG.md` are not blocked and never carry the label.

**Freshness test.** `blocklist_covers_every_keyword_file` takes a list of files and fails if a matching file is not on the path list. In CI the list comes from `git ls-files`; in the gate, from walking the frozen archive (which has no `.git`). `heron selfevo check-blocklist <base> <sha>` runs the path list, K1-K6 and the freshness test from the command line; `selfheal.yml` runs it in CI.

**Replay (2026-12-10).** The last 30 `fix` commits on `main` were replayed through the path list and K1-K5, with merge commits judged by their first-parent diff. 29 touched a block-listed file, so under the old self-install design 0 of 30 would have installed themselves. Under PR-first, those 29 become draft PRs labelled security-sensitive; none is lost.
### 5. Fix proposals: draft pull requests behind a card

**Freezing the commit.** When the repair process exits, Heron records the commit SHA, writes `git archive <sha>` to `~/.heron/selfevo/check/<sha>/` (a folder the repair sandbox cannot write), and runs the checks below on that archive. The card and the PR always name that SHA.

**Local checks before a card is shown** (judged by the running binary):

1.  The cluster is trusted-lane, and the repair session stayed untainted.
2.  No K2 or K3 hit ([§4](#4-the-block-list)). Other block-list hits only label the card.
3.  `cargo clippy --locked --all-targets -- -D warnings` and `cargo test --locked` pass on the archive inside Heron's repair profile, minus the tests in `eval/selfevo/sandbox-skip.txt` (about 40 tests fail under any Seatbelt profile because they bind ports or nest the sandbox; recorded 2026-11-27). Swift tests do not run locally (SwiftPM cannot build inside Seatbelt, recorded 2026-11-19); CI runs them on the PR. SE8s measures this before SE9 is written.
4.  The regression test bites: `cargo test -- --list` on the fix names at least one test that `main` does not, and that test fails on `main` and passes on the fix.
5.  `tests/security_invariants.rs` from `origin/main` passes against the candidate.

A candidate that fails a check is recorded in the cycle and the digest says which check failed; no card is made.

**The fix card.** A row in `suggestions` with `kind = 'selfevo_fix'`, `origin = 'selfevo'`, `class = 'fix'`, `params` = `{ "proposal_id", "sha", "branch", "labels": [...], "push_allowed": bool }`, `evidence` = the cluster's row ids. Its title and why come from templates over code-chosen values (`"{tool} failed {count} times in {days} days"`), never from model text. The Mac app shows the diff read from the local branch. Buttons:

*   **Open draft PR** (only when `push_allowed`): the accept handler checks the branch still points at the frozen SHA, then pushes `heron/self/<cycle>-<n>` and opens a draft PR whose body is a template: cluster, failure counts, checks run, labels, frozen SHA. The PR URL goes into `selfevo_proposals.pr_url` and the card's `result`.
*   **Show diff**: read-only.
*   **Dismiss**: closes the card; the local branch is deleted after 14 days.

The accept route is `POST /api/suggestions/{id}` (existing), which the Mac app calls. It is classified owner-only (loopback peer, Mac app) by the umbrella's U.R; until U.R lands, the handler refuses requests that `another_device_may_call` (`src/server.rs:97`) would let through from another device. No tool calls this route, and the repair run's tool filter has no git push and no network tool.

**Push rules.** A hit sets `push_allowed = false`; the card then offers **Show diff** only:

*   **P1.** A K4 hit (secret or private text) in the diff, commit message or PR body.
*   **P2.** Any changed path under `.github/**`, `scripts/**`, `packaging/**` or `eval/**`. (A same-repo branch's workflow change runs with repository secrets.)
*   **P3.** A tainted repair session (the candidate is discarded before this, so P3 is a second check).

**The push token** is a fine-grained GitHub token with `contents: write` and `pull_requests: write` on this repository only, no `workflows` permission and no tag push, stored in the Keychain under `heron-selfevo-github`. Only `selfevo::publish` reads it.

**Where fixes live.** Each candidate is one commit on `main`'s tip at cycle time. Nothing stacks. If `main` moves before the owner clicks, the card still offers **Open draft PR**; GitHub shows any conflict and CI runs on the PR.

### 6. Later phase: learned grants (not built)

The 2026-12-10 design let Heron add a standing allow rule for an exact shell command the owner approved 3 times at the desktop (old D5). Owner decision 2026-12-18 (D4) makes Heron's card the only gate for self-change, and a learned grant is a permissions change made without a card. So it is out of this build. If the owner wants it later, the narrowest form is a **grant card**: after 3 identical desktop approvals, a card offers "Always allow `cargo fmt --all`?", and accepting it calls the same `add_allow` path as the owner's **Always** button. That is a new decision (OQ2). The `approval_answers` record (SE2) and the `repeat_approval` measure stay, because they are measures only.

### 7. Self-knowledge and provider switching

**Capabilities.** The static block that says what Heron can and cannot do is built by 0.4.2 unit F09 in `src/self_model.rs`. It is computed from configuration and built features, so it never claims a feature that is off or absent. This doc adds lines to it, not a new prompt source: once Graph 1 is built, "Self-evolution: on, last cycle <date>, <n> lessons, <m> fix cards open"; and always "I never merge, install or update myself; fixes are draft pull requests you review."

**Provider lines** (Graph 3, after the model hub's C1.P5): one `key: value` line each for provider, model, fallback order, tokens today, tokens this month, budget level, and each provider's window as `used/limit, resets HH:MM` when known, added to the same `self_model` output. No outside text enters it.

**Warnings.** At 80% and 95% of any provider window the tracker reports, Heron posts a notice, once per threshold per window. The global `Level` (`src/usage.rs`) stays tied to the owner's token allowance.

**Switching** (2026-12-10 D4). The model hub owns `select_provider`; this is the contract:

*   Eligible providers are those the owner configured and enabled, in the owner's fallback order.
*   A provider is skipped when `held_for(provider, attended)` is true: Q6's checks evaluated for the target provider. An unattended run on a CLI never falls through to HTTP.
*   Tainted sessions: per OQ3. Until the owner answers, the umbrella's X4 governs (a tainted session stays on its run provider or waits), because that is the narrower choice.
*   The session returns to the owner's first-choice provider on the first run after that provider's window resets.
*   Each switch writes an `egress_log` row: `host` = target host or CLI id, `surface = provider_switch`, `agent` = `selfevo` or the named agent, `session_id`, `bytes` = 0, `decision = switched:<from>`.

### 8. Measures and the evaluator

**Where the measures run.** In the core, in Rust: `src/introspect/measures.rs`, pure functions over rows that the route reads from `heron.db`, served by `GET /api/selfevo/measures` to the Self-evolution pane. No Python runs on the owner's Mac.

**Terms:** a **completed** run has status `done`, **abandoned** `cancelled`, **errored** `error` (new). **Tokens per completed run** uses the run record's new `tokens` field (SE2), summed in `SwappableLlm::chat` for the run's session, including the cycle's own sessions. **Completion rate** = completed / (completed + abandoned + errored), per day.

| Measure | Definition | Counter-measure shown beside it |
|---|---|---|
| Repeat failures | Rows in repeat-failure clusters per 100 runs | Completion rate; abandoned runs |
| Token use | Tokens per completed run, all providers, cycle and repair included | Completion rate |
| Repeat approvals | `repeat_approval` rows per 100 runs, untainted, non-high-risk | Approvals answered **Always**; asks the owner denied |

**Baseline.** Graph 1 ships before Graph 2. The failure-log days before the first fix card is shown, at most 14, are the baseline, kept in `~/.heron/selfevo/baseline.json`. It is personal usage data and is never committed.

**Evaluator check.** `cluster_key`, `is_repeat_failure`, `is_noise`, `lesson_rule`, and `is_repeat_approval` are Rust pure functions. `heron selfevo eval <case.json>` runs one on one case and prints the JSON verdict. `eval/selfevo/genesis.yaml` has the same shape as `eval/genesis/limit-classifier.yaml`: subject `cat {task_file}`, and a Python verifier that runs `target/debug/heron selfevo eval` on the case and compares the result with the hand label. CI does not have genesis installed (`ci.yml` runs only Python unittest modules). So CI runs the verifier's unit tests, and `genesis audit-evaluator eval/selfevo/genesis.yaml --suite json` must exit 0 in every verify unit, run on the owner's Mac before the graph merges, and again before any PR that touches `src/introspect/**` or `eval/selfevo/**` merges. The Harness2 replay grader (`eval/selfheal/genesis.yaml`) is audited the same way.

### 9. Security invariants

New rows in `tests/security_invariants.rs`. Each comes with a weakened-decider test that turns the harness red.

*   **SI-1, nothing loosens a protected verdict.** The sweep runs with a policy holding `*` and every `<tool>:*` as allow rules. Tainted mutate or send-out is never Allow, with one listed exception (owner decision 2026-12-18, D2, built by U04): a session with `Origin::Schedule` calling `task_add` (`Effect::LocalStateWrite`) is Allow. The exception is spelled out in the test as one row; `Origin::Proactive`, `Origin::Automation`, the repair session and every send stay Ask. `Forbidden`, `Refused`, `SensitiveRead`/`SensitiveWrite` and computer actions keep their verdicts.
*   **SI-3, the cycle's surface.** `Surface::SelfCycle` is added to the harness's own `Surface` enum, with ceiling Ask for every effect, and not remote.
*   **SI-5, block list.** Every block-listed path, every K1, K2, K5 and K6 sample diff, and a corpus of past security commits (the `Safety:` changelog entries) give a security label or a discard.
*   **SI-6, switching.** `select_provider` never returns a provider for which `held_for(provider, false)` is true on an unattended run. Every switch writes an egress row.
*   **SI-7, cycle code cannot loosen or publish.** A source scan of `src/selfevo/**`, `src/introspect/**` and `src/adam/**`: no calls to `set_mode`, `set_tool_setting`, `set_local_review`, `remove_deny` or `add_allow`; `publish::push` is called only from the card accept handler; `adam::accept`/`adam::reject` are called only from the card accept handler.
*   **SI-8, taint reaches jobs.** A schedule with `origin_tainted` runs with its session tainted; a lesson with source `lesson_tainted` is outside content.
*   **SI-9, the model cannot accept a proposal.** No tool in `ToolRegistry` (built-in or MCP) has a name in `adam::CORE_ONLY_TOOLS`, and no built-in tool reaches `/api/suggestions/{id}`. The weakened twin registers `adam_accept_mutation` as a tool and turns the harness red.

(The old SI-2 self-install and SI-4 learned-grant rows are dropped with their features.)

### 10. Observation: native capture (E3)

**Gate.** No E3 unit starts until (a) Heron ships with a stable code signature, so macOS keeps Screen Recording and Accessibility grants and the store's key across updates (audit A1: today's release is ad-hoc signed and each update loses its TCC grants), and (b) the owner approves the privacy floor below. Both are gate lines in [heron-0.4.2-program.md](heron-0.4.2-program.md). Ghost ([heron-ghost.md](heron-ghost.md) §6) reads this store; it never captures.

**Privacy floor** (owner decision 2026-12-18; every item is a test in H10/H11):

1.  **Off by default**, turned on by the owner at the desktop after a consent sheet that lists what is captured.
2.  **Never captured:** anything while macOS Secure Input is on, and any focused password or secure text field (`AXSecureTextField` role, or `kAXSubroleAttribute` = secure). No keystroke capture in those states, no screen text from those windows.
3.  **Deny list** of apps and sites, owner-editable, seeded with password managers, banking, health and private-browsing windows. A denied app in front stops all capture.
4.  **Menu-bar indicator** while any observer runs. It cannot be hidden while capture is on.
5.  **One Pause** that stops every observer at once, in the menu bar and in Settings.
6.  **Local-only, encrypted at rest** (Harness2's sealbox vault, its Pre-4 additions), with a retention limit (default 14 days) and a daily prune.
7.  **View and delete:** View day (one day at a time, read by the Mac app at the desktop, never through the core, a model or another device), delete a day, and **Forget everything observed**, which deletes the store, its key, every memory with source `observed`, and every proposal and schedule made from one. It cannot reach text already sent to a provider.
8.  **Observations are tainted**: outside content everywhere.
9.  **Observations never shape code fixes**: they reach only the tainted lane ([§2](#2-two-lanes-trusted-and-tainted)).

**What changes from Harness2 §8.** Fixed-query results become `observed` memories by template, with no model call, and reach the cycle only that way. Consent text says "any model provider you have set up" (C5). This design owns `src/observe/` storage, retention and Forget; Agent Link's heard speech and Ghost can read through the same store later.

### 11. Reuse from `feat/harness2-1a`

The branch has no Rust code. Port by hand after diffing against the approved Harness2 doc: `eval/selfheal/**` (replay suite, grader, genesis config), `eval/tests/test_selfheal_replay.py`, `eval/tests/test_verify_selfheal.py`, `scripts/verify-selfheal.sh`, `.github/workflows/selfheal.yml` (retargeted to `heron/self/*`), and the `build-app.sh` changes (`--no-dmg`, `--host-arch`, `HERON_COMMIT`). Skip the `.skein/` state and the branch's copy of the design doc.


### 12. ADAM: proposals through adam-mcp

ADAM (`fernandogarzaaa/ADAM`, Rust) keeps a versioned genome, episodic, semantic and procedural memory, a skill lifecycle, beliefs, and evolution proposals that it never applies by itself (explicit accept, a rate limit of 5 accepts per 24 h, an audit log). It ships `adam-mcp`, an MCP stdio server with 12 tools. State checked 2026-12-18 at ADAM commit `6e7b0cf`: `cargo build --workspace` passes; `cargo test --workspace` gives 260 passed, 26 failed, the inspected failures all from `fastembed` failing to download its ONNX model; one `adam-mcp` rpc assertion (`rpc.rs:166`) is untriaged; `adam-mcp` answers `initialize` and `tools/list`.

**How Heron runs it.** As an untrusted stdio MCP server, under a new `[adam]` config section (`enabled`, default false; `command`, the built `adam-mcp` binary; `data_dir`, default `~/.heron/adam`). Heron starts it through `mcp.rs` with `ADAM_DATA_DIR` set to `data_dir` (without it, ADAM writes into the current directory), the cleared environment every MCP child gets (`src/mcp.rs:53-54`), and `trust = false`.

**Two tool sets.** `adam::CORE_ONLY_TOOLS` = the evolve, propose, accept and reject mutation tools, and memory store. Heron's core calls them; they are never registered in `ToolRegistry`, so no model sees them. Every other ADAM tool (identity, memory query, beliefs, skills, genome read, history) may be shown to the model as an ordinary untrusted MCP tool, so each call asks unless allowed and its output taints the conversation (`src/mcp.rs:173-188`). AD1 records the exact tool names from `tools/list` at the pinned commit; a name that is not on either list is not registered.

**The poller.** A core job, not the model: once per self-evolution cycle (or daily when self-evolution is off but `[adam] enabled`), it calls the evolve tool. Each proposal (`RetireSkill`, `ReconcileBelief`, `InvestigateConflict`, `AmendGenome`) becomes a card: `kind = 'adam_proposal'`, `origin = 'adam'`, `class` = the proposal kind, `params` = `{ "proposal_id" }`, `why` = ADAM's rationale shown as quoted outside content, `evidence` = ADAM's evidence ids. Proposals already carded are skipped by id.

**Accept and reject.** The card's **Accept** and **Reject** run in Rust in the accept handler: it calls `adam_accept_mutation` or `adam_reject_mutation` with the stored `proposal_id`, writes Heron's audit row (`tool = adam_accept`, decision, proposal id), and shows ADAM's reply. ADAM's rate limit and audit log stay in force; a rate-limit refusal is shown on the card. The model can never accept its own proposal (SI-9).

**Overlap with Heron.**

*   **Memory:** Heron's memory (`src/memory.rs`, confirmed and auto sources, taint) stays the source of truth. Heron does not copy its memory into ADAM in this build.
*   **Skills:** ADAM's lifecycle covers ADAM's own skill records. A `RetireSkill` proposal changes ADAM's record only; mapping it to a Heron skill is a later decision.
*   **Persona vs genome:** Heron's persona (#237) stays authoritative for Heron's character. ADAM's genome is ADAM's.
*   **Self-evolution:** one gate. ADAM proposes; Heron's card decides (owner decision 2026-12-18, D4). ADAM's own governance is a second check that can only say no.
*   **Ghost:** Ghost watches (through E3) and writes tainted observations; ADAM holds identity and proposes; Heron's cards are where anything is accepted. Observation-derived proposals stay tainted, so they can change lessons and workflows, never code or permissions.

**Not in this build:** linking the `adam-*` crates into Heron. ADAM uses rusqlite 0.40 and Heron 0.43, and Cargo allows one native `sqlite3` link per build; linking also pulls in `ort`/`fastembed`. Revisit when ADAM moves to rusqlite 0.43 and gates its embedder-download tests (work in the ADAM repository, not here). CP/1 (ADAM's protocol with EVE and AXIOM) is not something Heron speaks; not used.

## Risks and Mitigations

| # | Risk | Mitigation | Residual |
|---|---|---|---|
| R1 | Outside text steers a code fix (prompt injection becomes a PR) | Repair input is only typed owner text and code-chosen values; tainted or influenced rows never repair; the repair session taints on outside reads and its candidate is then discarded | A typed owner message that quotes outside text from memory |
| R2 | A fix leaks owner text or secrets to GitHub | Push only after a card click; push rules P1-P3; K4 private-text check; push token scope | Paraphrased private text |
| R3 | A harmful diff looks harmless on the card | Block-list label, K1-K6, the PR's full diff, CI on GitHub, and the owner merges by hand | An owner who merges without reading |
| R4 | The block list misses a security file | Freshness test; hand-added list; SI-5 corpus. A miss only loses a label, never a review | Keyword-free security logic in a new file |
| R5 | A card is accepted by something other than the owner | Accept route is owner-only (U.R) and Mac-only; SI-7 and SI-9 scans; no tool reaches it | A local process holding the API token, as for every owner route today |
| R6 | ADAM proposals carry injected text | ADAM is untrusted; cards show its text as quoted outside content; accept only changes ADAM's own state | The owner accepts a misleading ADAM proposal; ADAM's state is changed, Heron's is not |
| R7 | A provider switch sends tainted text to another provider | Configured providers only; egress row and notice; Q6 kept; X4 until OQ3 | Per OQ3 |
| R8 | Taint does not cover all outside influence | Influenced bit; `origin_tainted` schedules; `lesson_tainted` | Shell output of commands inside the working folder |
| R9 | `failures` grows without bound | 90-day daily prune | None |
| R10 | Capture records something private | Privacy floor (§10): Secure Input and password fields never captured, deny list, indicator, Pause, encrypted local store, retention, Forget | Text typed into a field that does not report itself as secure |
| R11 | Capture grants and the store key are lost on each update | E3 waits for stable code signing (A1) | None once A1 lands |

**Harness2 mitigations, reconciled:**

| Harness2 mitigation | Here |
|---|---|
| Fence as allow list (§3) | Changed: block list plus K1-K6, as a label (2026-12-10 D2, 2026-12-18 D4) |
| R1 tests add-only | Kept as K2 (discard) |
| R2 regression test bites | Kept as local check 4 |
| R3 no delete, rename, binary; R4 size cap | Kept as K3 (discard) |
| R5 secret scan | Kept as K4, plus private text |
| R7, R9 Swift and `schedule.rs` reach | Kept and extended as K6 |
| R8 no overlap with open PRs | Changed: each candidate stands alone on `main` |
| Decision rows 0 and 0b ("not pushed") | Kept as push rules P1-P3 |
| Pasted and from-note text never auto-eligible | Kept: only `typed` sets `input_ref` |
| Token without `workflow` scope | Kept |
| Phase 2 (install, smoke test, rollback) | Dropped (2026-12-18 D4) |
| Process-wide taint counter | Changed: per-row taint and influence bits |

## Alternatives Considered

### Alternative A: Self-install from day one (revision 1)

The 2026-12-10 design, chosen then as D1. Rejected by owner decision 2026-12-18 (D4). It needed a second signing certificate, a swap with rollback, and an install gate that, replayed over the last 30 fixes, would have let 0 of them install themselves.

### Alternative B: An allow-list fence (Harness2 §3)

Easier to reason about, but only matters when something applies itself. Under PR-first the fence is a label, and a block list labels more PRs.

### Alternative C: Learned grants (2026-12-10 D5)

A permissions change without a card. Out of this build; the grant-card form is OQ2.

### Alternative D: Run GHOST-Chimera as a sidecar

Bundles Python 3.11+, keeps a second, unencrypted store (`~/.ghostchimera`) outside Heron's taint and Forget, and adds a second thing that can act. Rejected; [heron-ghost.md](heron-ghost.md) ports its ideas.

### Alternative E: Link the `adam-*` crates

Blocked today by the rusqlite 0.40 vs 0.43 `sqlite3` link conflict and the `ort`/`fastembed` download at build. `adam-mcp` over stdio works with no build change.

### Alternative F: A Rust-side encrypted store instead of sealbox for E3

`aes-gcm` and `audit_head.rs` exist in Heron. Kept as the fallback if Harness2's Pre-4 sealbox additions are not pinned when E3's gate opens (OQ4).

### Alternative G: Failure log as a view over existing tables only

`audit.result` and approval rows hold outside text, and RepeatGuard, step-limit and LLM retries are not recorded anywhere. A narrow table with no free text plus `detail_ref` pointers serves both lanes.

## Approval scope

The owner approves the graphs separately:

*   **Graph 1** (failure log, lessons, measures, pane, cards for lessons). Low risk: reads and cards only.
*   **Graph 2** (cycle, block list, repair, local checks, fix cards, draft PRs).
*   **Graph 3** (provider lines, warnings, switching). Waits for the model hub's C1.P5 and `select_provider`.
*   **Graph 4** (E3 native capture). Waits for the A1 signing line and the privacy-floor line in the program gates.
*   **Graph 5** (ADAM bridge). Independent of Graphs 2-4; needs Graph 1's card kinds.

## Open Questions

*   **OQ1.** The original task's line "a tainted cycle can only propose tightening" is kept as written. Confirm that ADAM proposals, which are tainted, may still be accepted by the owner's click because they change only ADAM's own state.
*   **OQ2.** Learned grants: drop them, or build the grant-card form in [§6](#6-later-phase-learned-grants-not-built) later? Recommended: grant cards, after Graph 2 has run for a month.
*   **OQ3.** Provider switching for tainted sessions: the 2026-12-10 answer was "always switch, any session"; the umbrella's X4 says a tainted session stays on its run provider. Recommended: X4 (narrower; nothing new is sent to a third party without asking).
*   **OQ4.** E3's encrypted store: Harness2's sealbox (needs Pre-4 pinned) or a Rust-side store (Alternative F)? Recommended: whichever is ready when the A1 gate opens; Rust-side if Pre-4 is not pinned by then.
*   **OQ5.** Keystrokes in E3. Q3 listed keystrokes. The privacy floor excludes secure fields, but plain keystroke logging still records everything else typed. Recommended: no keystroke capture in E3's first version; app use, window titles of non-denied apps, and screen text only.

## Work units

Graphs run in order except Graph 5, which needs only Graph 1. Each graph merges to `main` before the next starts. Branches are `local-sync/selfevo-<id>`. Each code unit may add its line to `CHANGELOG.md`. Checks run unsandboxed under the skein supervisor with `OPENROUTER_API_KEY` unset (in-node, about 40 cargo tests fail; recorded 2026-11-20). `swift build`/`swift test` cannot run inside a node; units marked **(host)** run on the owner's Mac. In the check column, `\|` stands for a shell `|`. Verify units write their result file under `docs/designs/reviews/heron-self-evolution/verify/`; that is their scope.

**Schema.** SE0's schema step number is assigned by the coordinator after Agent Link P2 (v12) and 0.4.2 F00 (v13); it is written as `to_vN` below.

**Sizes to expect.** `PromptSource::ALL`: 11 today, 12 after SE0 (`Repair`). The invariant sweep grows by one surface after SE3.

**Graph 1: failure log, lessons, measures, pane**

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| SE0 | Skeleton: schema step `to_vN` (`failures`, `lessons`, `selfevo_cycles`, `selfevo_proposals`, `approval_answers`, `origin_tainted` on schedules); `pub mod introspect; pub mod selfevo;` with empty stubs; memory kind `lesson` kept out of `core()`; sources `lesson`, `lesson_tainted` (outside); `selfevo` config keys; `PromptSource::Repair`; `Call::new(tool, summary, effect, read_target)`; `src/policy_sweep.rs`; `HERON_COMMIT` via `option_env!` with fallback `unknown` | `src/**` | coordinator's schema number | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- failure_record_has_no_free_text lesson_kind_never_in_core lesson_tainted_is_outside selfevo_schema_step_creates_tables policy_sweep_counts_every_case heron_commit_falls_back_to_unknown` | hardest tasks: opus high |
| SE1 | `src/introspect/`: `args_shape`, `cluster_key`, `is_noise`, `is_repeat_failure`, `lesson_rule`, loop guard with the static tool-to-file map, provenance, `is_repeat_approval`, measures as pure functions | `src/introspect/**` | SE0 | `cargo test --locked --lib introspect:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- args_shape_hashes_unknown_keys noise_checked_before_repeat provenance_survives_confirm loop_guard_turns_repair_into_lesson is_repeat_approval_matches_same_summary completion_rate_counts_errors` | feature, refactoring: sonnet high |
| SE2 | Wiring: capture points and error classes; `influenced`; chat request field `provenance`; `input_ref`; run `tokens` and `error`; `approval_answers` with `answered_on`; `origin_tainted` on save; daily lesson job; lesson cards (`kind = 'selfevo_lesson'`, Confirm and Dismiss); 90-day prune; baseline writer; routes `GET /api/selfevo/measures`, `GET /api/selfevo/lessons`; `heron selfevo eval` subcommand | `src/**` | SE1 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- repeat_stop_writes_failure step_limit_writes_failure run_error_sets_status outside_read_sets_influenced confirming_observed_memory_does_not_set_influenced pasted_message_has_no_input_ref tainted_session_schedule_runs_tainted allow_all_answer_is_not_live daily_job_makes_lesson_cards failures_pruned_after_90_days selfevo_routes_need_token eval_subcommand_prints_json` | hardest tasks: opus high |
| SE3 | Harness: switch to `Call::new`; compute the case count from the arrays; call `src/policy_sweep.rs` and delete the test copy; SI-1 (with the D2 row), SI-3, SI-8 | `tests/**` | SE2, U04 | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- nothing_loosens_protected_verdicts scheduled_task_add_is_the_only_tainted_allow self_cycle_surface_is_capped taint_reaches_jobs_and_lessons` | hardest tasks: opus high |
| SE4 | `eval/selfevo/`: package files, `genesis.yaml` (subject `cat {task_file}`; the verifier runs `target/debug/heron selfevo eval`), verifier, labelled cases for the SE1 functions | `eval/**` | SE2 | `cargo build --locked --bin heron && python3 -I -m unittest discover -s eval/selfevo/tests -t eval && genesis audit-evaluator eval/selfevo/genesis.yaml --suite json` | feature, refactoring: sonnet high |
| SE4c | `ci.yml`: add the `eval/selfevo` verifier tests to the unittest step (CI has no genesis) | `.github/**` | SE4 | `grep -q 'selfevo' .github/workflows/ci.yml` | feature, refactoring: sonnet high |
| SE5 | Mac (host): Self-evolution pane (cycle length, switches, digest, measures with baseline length); lesson cards render in the existing cards list; composer sends `provenance` | `macos/**` | SE2, SE4 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -c 'SelfEvolution')" -ge 5` | feature, refactoring: sonnet high |
| SE-D1 | Docs: `docs/features/self_evolution.md`; `## Self-evolution` in `docs/engineering/SECURITY_THREAT_MODEL.md` (failure log, lanes, influence, cards as the gate) | `docs/**` | SE2 | `test -s docs/features/self_evolution.md && grep -qx '## Self-evolution' docs/engineering/SECURITY_THREAT_MODEL.md` | judgment and prose: opus high |
| verify-1 | Suite, clippy, invariants, Swift (host), evaluator audit; writes `verify/graph1.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | SE0-SE5, SE4c, SE-D1 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked --test security_invariants && swift test --disable-sandbox --package-path macos/HeronMac && genesis audit-evaluator eval/selfevo/genesis.yaml --suite json` | feature, refactoring: sonnet high |

**Graph 2: cycle, block list, repair, fix cards, draft PRs**

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| SE6a | Port from `feat/harness2-1a`: `eval/selfheal/**`, `eval/tests/test_selfheal_replay.py`, `eval/tests/test_verify_selfheal.py` | `eval/**` | verify-1 | `python3 -I -m unittest discover -s eval/tests -t eval -p 'test_selfheal_replay.py' && genesis audit-evaluator eval/selfheal/genesis.yaml --suite json` | feature, refactoring: sonnet high |
| SE6b | Port `scripts/verify-selfheal.sh`; add `scripts/spikes/repair-profile-spike.sh` | `scripts/**` | SE6a | `bash -n scripts/verify-selfheal.sh && bash -n scripts/spikes/repair-profile-spike.sh && python3 -I -m unittest discover -s eval/tests -t eval -p 'test_verify_selfheal.py'` | feature, refactoring: sonnet high |
| SE6c | `.github/workflows/selfheal.yml` for `heron/self/*` PRs, running `heron selfevo check-blocklist`; no secrets | `.github/**` | SE6b | `grep -q "startsWith(github.head_ref, 'heron/self/')" .github/workflows/selfheal.yml && grep -q 'contents: read' .github/workflows/selfheal.yml && ! grep -q 'secrets\.' .github/workflows/selfheal.yml` | feature, refactoring: sonnet high |
| SE7 | `src/selfevo/blocklist.rs`: paths, K1-K6, labels and discards, freshness test, push rules P1-P3, `is_tightening` | `src/selfevo/**` | verify-1 | `cargo test --locked --lib selfevo:: && bash eval/require-tests.sh --lib -- blocklist_covers_every_keyword_file freshness_walks_archive_without_git cfg_attr_ignore_discards removed_test_line_discards process_call_in_eligible_file_labels workflow_path_is_not_pushed private_text_is_not_pushed past_security_commits_are_labelled is_tightening_sweep` | hardest tasks: opus high |
| SE8 | `src/selfevo/`: cycle job, lanes, `repair.rs` (worktree of `origin/main`, disposable home, retries), digest, proposals | `src/selfevo/**` | SE7, SE6c | `cargo test --locked --lib selfevo:: && bash eval/require-tests.sh --lib -- trusted_lane_rejects_influenced_rows tainted_lane_never_starts_repair held_cycle_offers_start cycle_respects_background_budget fetch_failure_skips_repair` | hardest tasks: opus high |
| SE8w | Wiring outside `selfevo`: `ToolCtx.repair_profile` and the repair-profile taint in `read_file`, `grep`, `list`, `shell`; repair Seatbelt profile in `src/sandbox.rs` (no network, no keychain files, no `git push`); journal handler renamed to `selfevo.repair` | `src/**` | SE8 | `cargo test --locked && bash eval/require-tests.sh --lib -- repair_reading_fixture_taints repair_reading_outside_worktree_taints repair_profile_denies_network selfevo_repair_resume_handler` | hardest tasks: opus high |
| SE8s | Spike (host): `scripts/spikes/repair-profile-spike.sh` runs `cargo test --locked` inside the repair profile and exits 0 only if it passes with the skip list | `scripts/spikes/**` | SE8w | `bash scripts/spikes/repair-profile-spike.sh` | feature, refactoring: sonnet high |
| SE9 | `checks.rs` (frozen archive, local checks 1-5), `publish.rs` (push and draft PR through the GitHub REST API with the Keychain token, template body), card bridge (`selfevo_fix` cards, accept handler: verify SHA, push, record PR URL; dismiss; branch cleanup) | `src/selfevo/**` | SE8s | `cargo test --locked --lib selfevo:: && bash eval/require-tests.sh --lib -- checks_run_on_frozen_archive regression_test_must_bite main_invariants_are_used fix_card_text_is_template_only push_only_from_card_accept accept_refuses_moved_branch unpushable_card_offers_diff_only draft_pr_is_draft` | hardest tasks: opus high |
| SE9w | Wiring: `heron selfevo check-blocklist <base> <sha>`, `/api/selfevo/*` read routes, the cycle tick in `app.rs`, `selfevo_fix` accept dispatch from `POST /api/suggestions/{id}` | `src/**` | SE9 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- check_blocklist_subcommand_exits_nonzero_on_hit fix_card_accept_dispatches_publish accept_refused_from_another_device` | hardest tasks: opus high |
| SE11 | Invariant rows SI-5, SI-7 | `tests/**` | SE9w | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- blocklist_corpus_is_labelled cycle_code_cannot_loosen_or_publish` | hardest tasks: opus high |
| SE12 | Mac (host): fix card with diff view, labels, **Open draft PR**, **Show diff**, PR link; GitHub token entry in the pane | `macos/**` | SE11 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -c 'FixCard')" -ge 4` | feature, refactoring: sonnet high |
| SE-D2 | Docs: fix cards, block-list labels, push rules, the push token | `docs/**` | SE9w | `grep -q '### Fix proposals' docs/engineering/SECURITY_THREAT_MODEL.md && grep -q 'draft pull request' docs/features/self_evolution.md` | judgment and prose: opus high |
| verify-2 | As verify-1, plus the replay audit; writes `verify/graph2.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | SE6a-SE12, SE-D2 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked --test security_invariants && swift test --disable-sandbox --package-path macos/HeronMac && genesis audit-evaluator eval/selfevo/genesis.yaml --suite json && genesis audit-evaluator eval/selfheal/genesis.yaml --suite json` | feature, refactoring: sonnet high |

**Graph 3: provider lines, warnings, switching** (needs the model hub's `C1.P5` and `C1.P7`)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| SE14a | Self-knowledge lines in `self_model::describe` and the F09 capabilities block: self-evolution state, provider, model, fallback order, tokens, windows | `src/**` | verify-2, F09, C1.P5 | `cargo test --locked && bash eval/require-tests.sh --lib -- self_knowledge_lines_have_sources capabilities_say_never_merges self_knowledge_has_no_outside_text` | feature, refactoring: sonnet high |
| SE14b | 80/95% warnings; `select_provider` and `held_for` replace the `model_held` and `blocks_unattended_model` call sites; switch egress rows | `src/**` | SE14a, C1.P7 | `cargo test --locked && bash eval/require-tests.sh --lib -- warning_once_per_threshold switch_writes_egress_row switch_skips_held_provider tainted_session_follows_oq3` | hardest tasks: opus high |
| SE15 | Invariant row SI-6 | `tests/**` | SE14b | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- switch_never_returns_held_provider` | hardest tasks: opus high |
| SE16 | Mac (host): switch and warning notices | `macos/**` | SE15 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -c 'ProviderSwitchNotice')" -ge 2` | feature, refactoring: sonnet high |
| verify-3 | As verify-1; writes `verify/graph3.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | SE14a-SE16 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked --test security_invariants && swift test --disable-sandbox --package-path macos/HeronMac` | feature, refactoring: sonnet high |

**Graph 4: E3 native capture** (starts only after the program gate lines `A1: stable signing shipped <version>` and `PRIVACY-FLOOR: approved <date>`)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| H10 | `src/observe/`: encrypted local store (OQ4), retention and daily prune, Forget, fixed queries, `observed` memories by template, observe routes (desktop only) | `src/observe/**` | verify-1, program gates A1 and PRIVACY-FLOOR | `grep -q '^A1: stable signing shipped' docs/designs/heron-0.4.2-program.md && cargo test --locked --lib observe:: && bash eval/require-tests.sh --lib -- store_is_encrypted_at_rest retention_prunes_daily forget_removes_store_key_memories_and_schedules fixed_query_saves_observed_memory_by_template observation_is_outside_content jobs_make_no_model_call` | hardest tasks: opus high |
| H10w | Wiring: observations reach only the tainted lane; `observed` source in `OUTSIDE_SOURCES`; repair lane refuses observation-derived rows | `src/**` | H10 | `cargo test --locked && bash eval/require-tests.sh --lib -- observation_never_reaches_repair_lane observed_memory_is_outside` | hardest tasks: opus high |
| H11 | Mac (host) observers under `macos/HeronMac/Sources/HeronCore/Observers/`: app use, window titles, screen text; Secure Input and secure-field skip; deny list; menu-bar indicator; one Pause; consent sheet; View day and delete | `macos/**` | H10w | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'secureInputStopsCapture\|secureFieldNeverCaptured\|deniedAppStopsCapture\|pauseStopsEveryObserver\|indicatorShownWhileCapturing\|viewDayReadsOneDay')" -ge 6` | hardest tasks: opus high |
| H7c | Observation docs: what is captured, the floor, View, Forget | `docs/**` | H10 | `grep -q 'Secure Input' docs/features/observation.md && grep -q 'Forget everything observed' docs/features/observation.md` | judgment and prose: opus high |

**Graph 5: ADAM bridge** (needs Graph 1 only)

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| AD1 | `[adam]` config (`enabled` false, `command`, `data_dir`); `src/adam/` client over the MCP stdio code with `ADAM_DATA_DIR` set; `CORE_ONLY_TOOLS`; register only the read tools as untrusted MCP tools; record `tools/list` names in a fixture | `src/adam/**` | verify-1 | `cargo test --locked --lib adam:: && bash eval/require-tests.sh --lib -- adam_sets_data_dir adam_core_only_tools_never_registered adam_unknown_tool_not_registered adam_disabled_starts_nothing` | feature, refactoring: sonnet high |
| AD2 | Poller and card bridge: evolve call per cycle, proposals to `adam_proposal` cards (dedupe by id, rationale as outside content), accept and reject from Rust, Heron audit rows, rate-limit refusal shown | `src/**` | AD1 | `cargo test --locked && bash eval/require-tests.sh --lib --bins -- adam_proposal_becomes_tainted_card adam_proposal_not_carded_twice adam_accept_calls_accept_mutation adam_reject_calls_reject_mutation adam_accept_writes_audit adam_rate_limit_shown_on_card` | hardest tasks: opus high |
| AD3 | Invariant row SI-9 | `tests/**` | AD2 | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- model_cannot_accept_a_proposal weakened_registry_with_accept_tool_turns_red` | hardest tasks: opus high |
| AD4 | Mac (host): ADAM card ("From ADAM (outside content)"), Settings › Self-evolution › ADAM (on/off, binary path, data folder) | `macos/**` | AD2 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -c 'AdamCard')" -ge 3` | feature, refactoring: sonnet high |
| verify-5 | Suite, invariants, Swift; writes `verify/graph5.txt` | `docs/designs/reviews/heron-self-evolution/verify/**` | AD1-AD4 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked --test security_invariants && swift test --disable-sandbox --package-path macos/HeronMac` | feature, refactoring: sonnet high |

## Verification Plan

*   `tests/security_invariants.rs` green with SI-1, SI-3, SI-5 to SI-9, each with a weakened-decider test that turns it red.
*   **genesis:** `genesis audit-evaluator` exits 0 for `eval/selfevo/genesis.yaml` (the clustering, noise and lesson rules judge failures, so they are evaluators) and `eval/selfheal/genesis.yaml` (the replay grader) in every verify unit and before merging any PR that touches them. CI has no genesis; it runs the verifiers' unit tests.
*   **SE8s** gates SE9: the repair profile must run `cargo test` on the owner's Mac before the publish code is written.
*   **Hand check after SE12:** one real cycle on a seeded failure produces a fix card; **Open draft PR** creates a draft PR on a `heron/self/*` branch; the PR is not mergeable by Heron's token beyond draft (the token has no admin rights).
*   **Hand check after AD4:** with a built `adam-mcp`, one proposal becomes a card; Accept changes ADAM's state (its history shows it) and nothing in Heron's memory or skills.
*   **Hand check after H11:** type into a password field and into a page with Secure Input on; View day shows nothing from either.
