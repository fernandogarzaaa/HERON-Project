# Heron Self Evolution Cycle: concept brief

* **Author:** EGM synthesizer (six-lens Goldfish brainstorm: design, codebase details, zoom-out, comprehension, implementation readiness, structural)
* **Date:** 2026-12-10

## Overview

The concept: on a cycle the owner sets (every 12 or 24 h), Heron audits its own failures and behaviour and improves itself. It has four parts:

- **(A) Introspection.** A failure log, clustering, and lessons that stay unconfirmed until the owner confirms them.
- **(B) Evolution.** Self-written fixes built on Harness2, with full autonomy except for security-touching changes.
- **(C) Machine awareness.** The full Harness2 observation vault: app use, outside files, keystrokes and screen OCR, all treated as outside content.
- **(D) Self-knowledge.** Model, environment and token awareness, plus an automatic provider switch near rate limits.

The owner's success measures, after 2 weeks: fewer repeat failures, lower token use, and fewer repeat approvals.

**The six reviewers reached the same verdict.** As written, the concept cannot keep its own hard constraint ("security never loosens"). Parts B, C and D each depend on something that is unbuilt or unowned:

- B depends on Harness2 Phase 2, whose design has not been written.
- C depends on Harness2 graph 1c and the sealbox Pre-4 changes, and no design owns the observation pipeline.
- D depends on the model hub's per-provider ledger, which does not exist.

Part A can ship on its own, mostly built from data Heron already records. It is the only part that can move the three 2-week measures inside the window.

Limits of this brief:

- No reviewer could read branch `feat/harness2-1a`. Everything about reusing it comes from `docs/designs/heron-harness2.md` and its reviews.
- `heron-harness2.md` was written against commit `39dbdf5`, and its code line numbers have drifted. Code citations below are from `main` as read on 2026-12-10.
- The synthesizer re-checked these Blocker citations against the source: `src/llm.rs:121,124`, `tests/security_invariants.rs:104`, `src/memory.rs:19-59`, `src/app.rs:1598`, `src/permissions.rs:600`, `Cargo.toml:42`, and `heron-harness2.md:447-466`.

## Analysis

### Top risks

1. **Observation taints almost every cycle, so autonomy never fires.** Harness2's Phase 1 `origin_tainted` is a process-wide count of live tainted sessions. Part C and Agent Link keep tainted sessions alive nearly all the time.
2. **"Fewer repeat approvals" rewards loosening, and the security test can't see it.** The invariants suite only builds policies with no allow rules, so a cycle that adds allow rules keeps it green.
3. **The security fence is written as a denylist that can't be defined.** Security logic sits in about 31-35 of roughly 90 `src/` files and in 17 Swift files. Harness2's allowlist also leaves `tests/security_invariants.rs` auto-eligible, and its add-only rule R1 can be bypassed with `#[ignore]`.
4. **Auto-switching provider sends tainted and observed transcripts to a third party the owner never consented to.** It can also bypass the Q6 unattended-subscription hold.
5. **No one owns the observation pipeline or the provider switch.** The three sibling designs each defer to another. Four switch points exist or are planned.

### Answers to the six stress questions

**(1) Can any cycle input be trusted once observation taints? (Blocker. All six lenses agree.)**

Not if the cycle is one model run that reads everything. Several things make every cycle tainted today:

- **The taint counter is global.** In Harness2 Phase 1, `origin_tainted` is a process-wide count (`heron-harness2.md:415`, `:1094-1097`). Workflow-suggestion sessions are tainted by design (`:726`), and Agent Link listens whenever someone is present (`agent-link-hypothesis.md:12`). The count will rarely be zero, so every record lands in the "needs owner" row (`heron-harness2.md:189`, `:389`).
- **The concept's failure log carries outside text.** Untrusted tool error text is wrapped as outside content (`src/agent.rs:1044-1058`). `audit.result` holds a 300-character preview of tool output (`src/agent.rs:1061`). Approval rows keep model-written args and summaries (`src/store.rs:301-304`). Harness2 deliberately allowed no free text in failure records (`heron-harness2.md:116`, test `failure_record_has_no_free_text`).
- **Owner confirmation launders outside text.** A model-worded lesson drawn from tainted material becomes trusted when the owner clicks "confirm". This is the path Harness2 fact 4 warns about (`heron-harness2.md:46`, `from_note` at `:373`).

What would make autonomy real, as every lens proposed in some form:

- **A trusted lane.** It reads only enum and number fields that Heron's code writes: kind, tool id, `Effect`, decision label, `args_hash`, count, commit, and a per-entry taint bit taken from the session's own flag. Clustering in this lane is deterministic, with no model call.
- **A tainted lane.** It reads error text, approval summaries and any observation. It may only produce unconfirmed lessons or data-only tightening proposals.
- **Lesson provenance.** Every lesson records where it came from. A lesson from the tainted lane is never auto-eligible, even after the owner confirms it.
- **Per-task taint scope first.** Harness2 planned per-task scope for Phase 2. It becomes a precondition for any autonomy, not a later step.
- **No observation in the evolution lane.** The zoom-out lens adds that observation cannot help any of the three measures. Outside prompt blocks are dropped (`src/agent.rs:493-497`). Observed data reaches the model only as a tool result, which taints the turn and adds asks (`src/permissions.rs:502-507`).

**(2) Does "fewer repeat approvals" push towards looser permissions? (Blocker. Four lenses rate it Blocker, two Major.)**

Yes. Several facts in the code combine:

- In tainted sessions, rule 6 forces asks (`src/permissions.rs:505-507`).
- The local reviewer only turns Allow into Ask (`src/review.rs:38-45`).
- "Always" is offered only for untainted, non-high-risk requests (`can_always`, `src/permissions.rs:600`).

So the only ways to lower the count are loosening ones:

- `add_allow`, `set_tool_setting` and `set_mode` (`src/permissions.rs:314-334`, `:408-419`);
- conversation grants;
- turning the reviewer off;
- reclassifying a tool's `Effect`, for example in `classify_shell`.

`tests/security_invariants.rs:104` builds `Policy::new(mode, &[], &[])` with no rules, and it checks only that each tool has some `Effect`, not the right one. An added allow rule or a reclassified effect keeps it green.

The metric also conflicts with the tighten-only reviewer (#184). The other measures can be gamed too. Stopping earlier cuts "repeat failures". Usage effort levels already cut steps (`src/usage.rs:130-136`), which lowers tokens.

**(3) Is a file-level security fence definable? (Blocker or Major, depending on the lens.)**

Only as a default-deny allowlist. The concept's wording, "everything EXCEPT changes that touch permissions…", is a semantic denylist, and a path matcher cannot enforce it.

How far security logic spreads:

- **Rust.** 31-35 of about 91 `src/*.rs` files carry taint, `Effect`, `Policy` or trust logic. The heaviest are `agent.rs`, `app.rs`, `server.rs`, `tools/fs.rs`, `browser.rs`, `telegram.rs` and `mcp.rs`.
- **Swift.** 17 Swift files mention taint, mode or approval.
- **Security tests.** Inline security tests sit in `permissions.rs`, `review.rs`, `memory.rs` and `journal/`.
- **Runtime state.** Allow and deny rules, mode, channel ceilings and memory confirmation live in config, kv and SQLite, not in files.

Harness2's allowlist (`heron-harness2.md:447-460`) is the only fence that can be defined. Under it, 0 of the last 30 fixes would have qualified (`:35`). The allowlist has two holes that this feature must close:

- `tests/**` is auto-eligible (`:452`), so `tests/security_invariants.rs` is too.
- R1, "tests are add-only" (`:464`), forbids only removed lines. Adding `#[ignore]`, `#[cfg(any())]` or an early `return;` disables a test without removing a line.

**(4) Does auto-switching move tainted or observed data to a provider the owner did not pick? (Blocker. All six agree.)**

Yes:

- **Today data stays with one provider.** The fallback changes the model on one `base_url` (`src/llm.rs:121`, `:124`).
- **A switch to another provider is new egress.** It resends the whole transcript, tainted content included, to a new third party.
- **It breaks the consent screen.** Harness2's consent says observation sentences go to "the user's model provider", singular (`heron-harness2.md:257`, `:889`). The model hub itself lists "delegation is egress" as an open question (`heron-model-hub-hypothesis.md:82`).
- **It bypasses Q6.** An unattended switch onto a subscription CLI skips the hold at `src/app.rs:1598`.
- **Weaker models are riskier.** The auto-router refuses its quick tier for tainted sessions for this reason (`heron-auto-router.md:90`).

"Tell the owner afterwards" is not consent for egress.

**(5) What to cut for a first shippable slice. (All six agree on the shape.)**

Ship:

- **Part A, read-only.** It changes no code and no rules.
- **The trusted-lane failure record.** It has no free text and holds a per-entry session taint bit.
- **Deterministic clustering.** No model call, so the cycle is not held by Q6 and does not spend tokens.
- **One inbox digest per cycle, with a cap.**
- **Lessons as unconfirmed proposals the owner accepts one at a time.**
- **A genesis-audited scorer**, after a 14-day log-only baseline.
- **Part D, read-only.** It reports model and usage from `usage::report` (`src/usage.rs:239-257`).

Cut:

- Self-install (B).
- All of observation (C).
- Automatic provider switching (D).
- The scout and connectors.
- Any model-written code change outside Harness2 Phase 1 PRs.

**(6) How much of `feat/harness2-1a` to reuse vs redo. (Major. Unverified: no reviewer could read the branch.)**

Port these pure, low-coupling modules by hand, after diffing the branch against the approved doc:

- `trust.rs`: decision table and provenance;
- `fence.rs`: the allowlist and R1-R8, with R1 fixed first;
- `checks.rs` and `publish.rs`;
- the replay suite and its genesis grader;
- `scripts/verify-selfheal.sh` and `selfheal.yml`.

Redo against current `main`:

- **H0 skeleton and H2 wiring.** The panic hook is now `src/main.rs:791`. Schema steps have reached v7 (`src/store.rs:273`). `memory::is_outside` already exists (`src/memory.rs:32`). The Pre-5 parts are merged (`src/journal`, `src/repeat`, `src/protect`, `src/toolchain`). Pre-1's `ContentEntry` does not exist; content trust is now `PromptSource` (`src/agent.rs:426-460`).
- **The 1c sealbox decision.** Reopen it. Alternative N was rejected for "needing a new cipher crate", but `aes-gcm` is now at `Cargo.toml:42` and used by `src/fieldcrypt.rs`. `src/audit_head.rs` already provides a signed head over a hash-chained log.

Two further reasons not to trust the branch as it stands:

- The Harness2 re-audit fixes were never reviewed again (`reviews/heron-harness2/consolidated_review_report.md:26`).
- The branch's copy of the doc may differ from the approved revision (`reviews/heron-harness-safety/consolidated_review_report.md:18`).

### Blocker

- **B1. Taint makes autonomy moot.** See answer (1). Without two lanes, per-entry taint and lesson provenance, Part B produces only proposals.
- **B2. The approvals measure rewards loosening, and the invariants test is blind to it.** See answer (2). Requirements:
  - Count only untainted, non-high-risk repeat asks where `can_always()` was true.
  - The only remedy is an owner-clicked "Always" proposal at the desktop.
  - Add an invariant that cycle code cannot call `add_allow`, `set_tool_setting`, `set_mode` or `set_local_review(false)`.
  - Add an invariant test with allow rules present.
  - Report allow rules added and policy or classifier diffs merged as counter-metrics.
- **B3. Denylist fence, plus an auto-eligible security test.** See answer (3). Requirements:
  - Adopt Harness2's allowlist unchanged.
  - Remove `tests/security_invariants.rs`, and any test that imports `heron::permissions` or `heron::review`, from AUTO.
  - Extend R1 so an added `#[ignore`, `#[cfg(` or `#[should_panic` gives "needs owner".
  - Add a regression corpus: past security commits must all give "needs owner".
- **B4. "Tightening" has no checkable meaning for a code diff.** Limit tainted-cycle proposals to data: add a deny or ask rule, remove an allow rule, lower a mode or channel ceiling. Check each one with a pure `is_tightening(before, after)` sweep over modes × taint × `Effect::ALL`, shaped like `src/review.rs:72-113`. A code diff from a tainted cycle is refused. (Readiness, structural and comprehension lenses.)
- **B5. Self-install depends on a phase that does not exist.** Install is Harness2 Phase 2. Its design is "still to be written" (`heron-harness2.md:751`). Its entry criteria (replay ≥6/10, PT2/PT3, 3 merged auto-eligible PRs in 30 days; `:196-199`) cannot be met in a 2-week window. It also contradicts approved non-goals: no self-optimizer before a 50+ task suite (`:100`), and no unreviewed installs touching trust-relevant code (`:104`).
- **B6. The provider switch moves data without consent, and four switch points exist or are planned.** See answer (4). The four are `fallback_models`, the auto-router's non-goal of switching providers (`heron-auto-router.md:77`, Alternative E at `:408-412`), the model hub's claimed routing, and Harness2 HQ6's codex-cli fallback (`heron-harness2.md:208`). This concept would add another. Requirements:
  - The model hub owns one `select_provider`.
  - Each provider carries an owner-set data-class allowlist: owner text, tainted, observation.
  - Tainted or observation sessions pause and ask instead of switching.
  - Every switch passes Q6 and is written to `egress_log` (`src/store.rs:661-677`).
- **B7. The observation pipeline has no owner.**
  - The model hub defers to Agent Link and Self Evolution (`heron-model-hub-hypothesis.md:21`, `:33`).
  - Agent Link defers to Harness2 §8 (`agent-link-hypothesis.md:25`).
  - This concept says it "must share".
  - The only spec is Harness2 §8, which is unbuilt and blocked on Pre-4 (`heron-harness2.md:1074-1082`).

  Agent Link's wish to trust verified face-and-voice speech (`agent-link-hypothesis.md:11`) also conflicts with "everything observed is outside content".

### Major

- **M1. Most of the failure log already exists.** Reuse it or derive from it rather than build a new subsystem:
  - `audit.decision` values (`src/store.rs:315-317`, `src/agent.rs:945-991`);
  - the `approvals` table;
  - effect journal rows with `args_hash` and `tainted`, kept 30 days (`src/journal/sql.rs:5-16`, `src/journal/mod.rs:28`);
  - `repeat::is_failure` and `mask_digits` (`src/repeat/mod.rs:35-66`);
  - run status (`src/runs.rs:153-158`);
  - the `usage` table.

  **What is missing:** RepeatGuard stops and step-limit hits are only `Event::Notice` (`src/agent.rs:824-833`). HTTP retries and model fallbacks (`src/llm.rs:397-418`) and CLI `ErrorClass::Limit` (`src/cli_llm.rs:1459`) leave no record. `audit` has no taint column. RepeatGuard is recreated every turn (`src/agent.rs:737`), so nothing sees a repeat across turns.
- **M2. Undefined terms.** "Lesson", "noise", "cluster", "cycle", "tainted cycle", "touches permissions", "repeat approval", "wasted tokens" and "tightening" need definitions as predicates over named tables. Proposed lesson shape: `{cluster_key, count, first_seen, last_seen, proposed_action_kind, evidence_ids, provenance}`. It should not be model prose.
- **M3. The measures have no baseline and can be gamed.**
  - Repeat failures have no history.
  - `usage` is keyed only by `(day, model)` (`src/store.rs:625`), with no per-run or per-provider column.
  - The auto-router changes models on purpose.
  - The cycle's own token spend must count against "lower token use". Harness2's caps alone allow about 1.5M tokens a day (`heron-harness2.md:209-215`).

  Requirements:
  - A 14-day log-only baseline committed as `eval/selfevo/baseline.json`.
  - Normalise per completed task or turn.
  - Guard metrics: task completion rate and abandoned tasks.
  - Metric code lives in fenced paths (`eval/**`), so the cycle cannot change its own scorecard.
- **M4. The scope of the genesis audit is undefined.** genesis audits pure functions against labelled cases (`genesis audit-evaluator <yaml> --suite json`; `heron-harness2.md:1337-1341`, `:1583`; precedent `eval/genesis/limit-classifier.yaml`). An LLM judge that separates lessons from noise cannot be audited deterministically. Make `is_repeat_failure`, `is_redundant_approval` and the cluster-to-lesson rule pure functions, with a hand-labelled cases file. Plain SQL counts need ordinary tests, not genesis (zoom-out lens).
- **M5. The cycle will usually be held.** On the owner's `claude-cli` setup, unattended model calls are held unless `allow_unattended_subscription` is set (`src/app.rs:1598`, default false). Background work also stops below `Level::Normal` (`src/usage.rs:149-151`). Requirements: deterministic analysis, a stated held-cycle behaviour (an inbox note with Start, like Harness2 row 6), and obedience to `background_tokens_per_day`.
- **M6. Where lessons live.**
  - A memory saved by `agent` or `about` starts confirmed (`src/memory.rs:49`). A lesson saved that way would skip the unconfirmed state the concept promises.
  - A confirmed `workflow` or `preference` memory enters every system prompt through `core()` (`src/memory.rs:527-529`). That is a behaviour change with no fence.
  - The reviewers disagree on the fix (see Key Decisions, D6).
- **M7. The new surface has no ceiling in the invariants.** `tests/security_invariants.rs:14-25` lists six surfaces. Requirements: add `SelfCycle` capped at read-only or Ask, or reuse `DaemonJob` (Ask). Coordinate the enum edit with the model hub. Approve proposals at the desktop only.
- **M8. Owner review burden.** A 12 h cycle can bring unconfirmed lessons, fenced diffs, tightening proposals and switch notices twice a day. Requirements:
  - One digest per cycle, capped (for example 3 lessons and 1 diff).
  - Unreviewed items roll forward deduplicated.
  - "Snooze this cluster", "Run cycle now" and "Pause cycles" controls.
  - A cycle-state enum with one inbox line per cycle (skipped, held, nothing to propose).
  - Tainted tightening proposals are rate-limited and never accepted in bulk. Injected text could otherwise flood the owner with deny rules.
- **M9. Data ownership collides across sibling designs.**
  - **Failure logs.** There are three logs with three retention rules: Harness2 `selfheal.db`, the journal (30 days) and runs (500 records).
  - **The `usage` table.** It has three would-be writers: the auto-router's `deep_left`, the hub's provider column, and this feature.
  - **Schema step numbers.** They collide: the auto-router claims `to_v4`, which is already the journal.

  Requirements: one failure-record schema, of which Harness2's record is a subset. The hub owns the ledger, and this feature reads a read-only `usage::snapshot()`. Number schema steps at merge time.
- **M10. "View" in the vault breaks containment.** Harness2's vault releases only fixed-job counts (`heron-harness2.md:714-724`) and has no raw view. Say exactly what the owner can view. Extend Forget to cover lessons and failure rows derived from observation.
- **M11. No triage trail.** Link cycle id, input entry ids with their taint bits, lesson ids, PR or proposal, and fence verdict in one record. Extending Harness2's `selfheal.db` `runs` table is the obvious place.
- **M12. No alternatives section** (required by `feature-spec-standard.md`). At minimum weigh:
  - proposal-only (Harness2 Alternative D);
  - a derived view vs a new log;
  - one lane vs two lanes;
  - per-provider consent vs auto-switch.

### Nit

- **N1.** Two names for one outside source: `observed` on main (`src/memory.rs:20`) and `observation` in Harness2 (`heron-harness2.md:649`). Pick one.
- **N2.** Reuse the Hermes accept-one-item proposal pattern (`src/hermes.rs:1-5`, `:57-135`) or `Store::add_inbox` rather than adding a third proposal store.
- **N3.** "Runs" already means three things: the heron.db `runs` table, `runs.rs` kv records, and Harness2's `selfheal.db` runs. Name new tables distinctly.
- **N4.** Self-knowledge facts should be a new trusted `PromptSource` that Heron computes itself, not more ambient data. Ambient is Outside-class (`src/agent.rs:457`). Part D reads from the router and the hub and never routes on its own.
- **N5.** Use one "Self-improvement" timer and settings pane shared with the Harness2 scout (24/72/168 h), or say why the cycle differs.
- **N6.** Part B is builder-Mac-only (`heron-harness2.md:887-890`). On preview Macs, A and D are local report-only.
- **N7.** The command is `genesis audit-evaluator`, not `genesis audit`.

## Goals vs. Non-Goals

**Goals (first slice)**

- A failure record with no free text, a fixed schema and a per-entry session taint bit. Retention is at least 42 days (14-day baseline, 14-day measurement, slack) and covered by Forget.
- Writers for the events that leave no record today: RepeatGuard stop, step limit, LLM retry, fallback and limit.
- Deterministic clustering with no model call. Lessons are saved unconfirmed with provenance, and the owner accepts them one at a time.
- A capped digest per cycle, with stated skipped and held states.
- An "Always?" proposal for repeat approvals, only where `can_always()` holds. The owner applies it at the desktop.
- Pure scorers that pass `genesis audit-evaluator`, scored against a 14-day log-only baseline, with counter-metrics.
- Read-only self-knowledge built from `usage::report`.
- New invariants:
  - a `SelfCycle` surface;
  - a test with allow rules present;
  - cycle code cannot call loosening APIs.

**Non-Goals (first slice)**

- Self-install (waits for the Harness2 Phase 2 design and HQ22 criteria).
- Autonomous code changes outside Harness2 Phase 1 PRs.
- Any observation capture (C).
- Automatic provider switching (D).
- Owning or extending the `usage` schema.
- Designing the observation pipeline.
- A second router.
- Any loosening path that originates from a cycle.

## Key Decisions & Staging for Next Steps

### Owner calls: the reviewers conflict with stated owner decisions

- **D1. Autonomy.** The owner chose full Harness2 autonomy. All six lenses find it cannot apply within 2 weeks (B1, B5) and that the fence makes it near-zero in practice (B3). Decide: accept "B means PRs and proposals until Phase 2", or fund the Phase 2 design delta and per-task taint first.
- **D2. Fence form.** Replace the concept's denylist wording with Harness2's default-deny allowlist, and add the B3 fixes. Every lens recommends this.
- **D3. Observation in the cycle.** The owner chose the full vault. Reviewers recommend that observation never feeds the evolution lane, and that (C) be deferred until one pipeline owner exists. Decide who owns the pipeline. Candidates are a Harness2 §8 design delta, Agent Link, or a standalone observation doc. Also decide whether Agent Link's verified speech may carry a non-outside trust class.
- **D4. Provider switch.** The owner wants switch-then-tell. Reviewers require per-provider data-class consent, and ask-first for tainted or observation sessions. Decide whether "tell afterwards" is limited to untainted sessions.
- **D5. Repeat-approval measure.** Accept the narrowed definition (untainted, non-high-risk, `can_always()` true) and the counter-metrics. Decide which wins when it conflicts with the tighten-only local reviewer.

### Design calls where reviewers disagree

- **D6. Where lessons live.**
  - The zoom-out lens says: reuse memory with a new untrusted `lesson` source, so nothing new is built.
  - The readiness lens says: use a separate Hermes-style store, so confirmed lessons never reach prompts through `core()`.

  A middle option is a memory source excluded from `core()`.
- **D7. How to build the failure log.**
  - Structural and zoom-out lenses: a derived view over `audit`, `effects`, `approvals` and `runs`, plus one narrow event row.
  - Readiness lens: its own database with its own `user_version` (like `selfheal.db`), so an app rollback never touches heron.db.
- **D8. Model call in the cycle.** Deterministic only (zoom-out), or one capped call in the tainted lane. Deterministic avoids the Q6 hold and the genesis question.
- **D9. Whether to reopen sealbox vs a Rust vault.** Two of sealbox's justifications are gone (`aes-gcm`, `audit_head.rs`).

### Staging

1. **Design doc.** Write it as a delta on `heron-harness2.md` ("Builds on"), not as a standalone doc. Sections:
   - definitions;
   - an ownership table (pipeline → Harness2 §8 delta; ledger and switch → model hub; tiers → auto-router; fence → Harness2 §3);
   - a trust table for cycle inputs;
   - a decision table for cycle outcomes;
   - metric queries;
   - alternatives;
   - risks;
   - the Work units table.
2. **Slice 1 work units, on disjoint scopes.** The readiness lens drafted runnable checks for each unit; reuse them in the doc.
   - SE0: thin wiring in `src/**`, first and small;
   - SE1: `src/introspect/**`;
   - SE2: `eval/selfevo/**`;
   - SE3: `tests/**`;
   - SE4: `macos/HeronMac/Sources/HeronUI/SelfEvolution/**`;
   - SE5: `docs/**`.
3. **Baseline.** Run 14 days log-only before any proposal is turned on.
4. **Slice 2.** Harness2 graph 1a as Phase 1 (PR-only), with "confirmed lesson" and "failure cluster" as trigger kinds. Behavioural clusters such as denials yield proposals only, never repair triggers (Harness2 excluded API errors on purpose, `heron-harness2.md:404`). Port the pure modules from `feat/harness2-1a` after someone who can read the branch diffs it against the approved doc.
5. **Later.**
   - (D) switching, after the hub's ledger PR merges;
   - (C), after the pipeline owner's delta and Pre-4;
   - self-install, after the Phase 2 design and HQ22.
6. **Verification.** genesis for every scorer. testteeth on the new tests. `tests/security_invariants.rs` green, plus the new invariant rows.
