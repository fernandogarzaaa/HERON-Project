# Goldfish Review Report: heron-bots.md (consolidated)

**Target:** `docs/designs/heron-bots.md` (FeatureRange 1-456, DetailedRange 457-569; boundary `## Detailed Implementation Plan`)
**Reviewers (Goldfish, fresh context, single instance each):** zoom-out (full file, zoom-out-standard), comprehension (both ranges, re-implementation-standard), design critic and structural (FeatureRange, feature-spec-standard), implementation-readiness and codebase-details (DetailedRange, implementation-readiness-standard).
**Code basis:** the doc cites `origin/main 425ad213` (with #189 and #190). Reviewers read the local checkout `28fa551b`, which is behind it. E1/E2 symbols (`Narrowing`, `decide_narrowed`, `narrowing_for_session`, `agents::narrowing`, `telegram::remote_approvable`) and the cited `agent.rs:911-923/972` and `app.rs:2004/2062` lines are **not verifiable locally**. Code line numbers below are local (28fa551b) unless marked. Pure line drift was not reported as a finding.

**Verdict:** not ready for approval. **6 Blockers, 22 Majors, 17 Nits** after deduplication.

Short answers to the focus questions:

| Question | Answer |
|---|---|
| Can a callee get more than its caller? | Scope, mode and never rules: no, by design (meet over the stack). **Grants: yes** (B1, M2). **web_search exception: yes at depth 2** (M1). **Parked asks bypass the callee narrowing** (B2). **"Always": no**, enforced in code (`agent.rs:968` ignores `Always` when `always_rule` is None). |
| Does taint flow both ways and survive reload? | Yes in today's code: callees share the `Arc` and the root session id (`agent.rs:295-297, 1086`), and the swap persists `tainted:{root}` (`agent.rs:1051-1052`). The doc's `RunTree::mark_tainted` hook is unspecified, and BOT-3 tests it instead of the real swap (M4, M16). |
| Are tainted cross-provider calls always asked? | At the call boundary, yes: tainted `NetworkEgress` asks in every mode (`permissions.rs:505-507`). **But "provider of a run" is ambiguous, so a call can be misclassified as same-provider and go out silently** (B3). |
| Are caps enforced in code, not prompts? | Count, depth, cycle and budget level: yes. **The token cap is not a hard limit** (M3). |
| Can a downgrade or a partial `/api/agents` edit widen grants? | A downgrade to a pre-doc build: no. Within the new build there are widening paths: a recreated bot inherits `pending` (M6), a corrupt `agent_profiles` at upgrade (M7), unspecified nested patch semantics (M8), and fail-open missing-profile states (M10). |
| Do the invariants call production code? | They call production **predicates**, not the agent-loop wiring that must use them (M4). |
| Are the Work units runnable? | No: new modules are never registered (B4), B3's and B6's scopes cannot compile (B5), and B12 and B16 overlap (M17). |

---

## Prioritized Findings (Blockers -> Major -> Nits)

### 🔴 B1. A callee can create a conversation grant that widens the caller - Severity: Blocker
* **Reviewer Lens:** `codebase-details` (Blocker), `comprehension` (Blocker), `design`, `zoom-out`, `structural`
* **Affected Scope:** lines 71, 292, 395 (T5 "none known"), 503, 505
* **Discrepancy Description:** "A callee never creates a grant" appears only in prose and in Open Question 1. No step implements it and no test checks it. `ApprovalRequest` gains only `bot_chain` (line 505). Today every card computes `can_session` from `may_grant_for_conversation` alone (`server.rs:827-828`), and the web, Mac and Slint UIs render it (`assets/index.html:726`, `Wire.swift:568`, `ui/chat.rs:93`). `POST /api/approve` accepts `"session"` from any client (`server.rs:1054-1057`). `agent.rs:979-983` then writes `grants:{ctx.session_id}`, and inside a call that is the **root** id, so the grant also covers the caller's later turns.
* **Rationale & Recommendation:** In the `Approval::Session` branch, set `grant_after_call` only when `self.call.is_none()` (the gated-call precedent is at `agent.rs:2581-2596`). Add `ApprovalRequest.can_session` (or `in_call`) and have `server.rs:828`, the Mac, the web UI and Telegram read it. Add a BOT invariant with a weakened twin, plus B12 turn tests `a_callee_session_answer_creates_no_grant` and `a_callee_card_offers_no_session`. Close OQ1 as decided.

### 🔴 B2. Callee asks are parked by "live" approvers, and parked rows lose the bot stack - Severity: Blocker
* **Reviewer Lens:** `design` (Blocker), `codebase-details`, `comprehension`
* **Affected Scope:** lines 285, 299, 397 (T7), 419 (BOT-9), 503, 560
* **Discrepancy Description:** The doc relies on `!approver.live()` to say "a callee's ask is never parked". Both live approvers park anyway:
  * `WebApprover::live()` is true (`server.rs:820-822`), yet on timeout it calls `park_approval` (`server.rs:839-850`).
  * `TelegramApprover::live()` is true (`telegram.rs:414-416`), yet tainted and high-risk asks go through `wait_for_the_mac`, which parks first (`telegram.rs:424-425, 479-502`). CUJ B-2's tainted cross-provider ask from a phone takes this path.

  A parked row has no bot chain (`store.rs:1402`). Its re-run decides by the root session alone (`app.rs:1970, 1987-2000`; doc's `app.rs:2004`), so the callee's ceiling, ask and never rules, allow-list and run caps are never applied, and the owner approves what looks like a root-bot action. A parked `delegate` row fails with "The tool 'delegate' is no longer available" (`app.rs:1970`). Root-level `delegate` asks in unwatched runs (line 260, step 4) are also unspecified.
* **Rationale & Recommendation:** Make `callee_verdict` (or the call frame's approver wrapper) turn every timeout or park outcome into Deny whenever `self.call.is_some()`, whatever `live()` says. Alternatively, store `bot_chain` on parked rows and re-check them with `narrowing_for_stack`. Specify what a parked `delegate` does. Add a lib test that drives a callee ask through `WebApprover` with timeout 0 and asserts nothing is parked.

### 🔴 B3. "Provider of a run" is defined two ways, so a tainted cross-provider call can go out silently - Severity: Blocker
* **Reviewer Lens:** `comprehension` (Blocker), `design`, `zoom-out`
* **Affected Scope:** lines 34, 257, 268, 442
* **Discrepancy Description:** Line 34 says a bot with no model ref is on the default model's provider. Line 268 says such a callee runs on the caller's `llm`. Example: root A on groq calls B (no model ref). B really runs on groq but is labelled with the default provider, openai. B, now tainted, calls C on openai: `call_effect(openai, openai)` returns LocalRead, so there is no ask, yet data moves from groq to openai. A run can also hop providers within a turn: the fast and main model switch (`agent.rs:772-774`), compaction uses the fast model (`agent.rs:1110+`), and F4's auto-router routes per task. This breaks owner Q4 and BOT-2.
* **Rationale & Recommendation:** Take the provider id from the `Arc<dyn Llm>` actually used, carry it in `CallFrame` (ideally as the set of providers this run has sent to), and compare frame against frame. Make a callee with no model ref inherit the caller's provider id. Either pin a callee's client, compaction included, to one provider, or name the C1 or auto-router dependency in Risks. Add a BOT-2 row for a nested callee with no model ref, using provider ids taken from the frame.

### 🔴 B4. `src/bots` and `src/calls` are never registered in `src/lib.rs` - Severity: Blocker
* **Reviewer Lens:** `implementation-readiness`, `codebase-details` (both Blocker)
* **Affected Scope:** lines 461, 491, 516-518, 549 (B1), 559 (B11), 561 (B13)
* **Discrepancy Description:** `src/lib.rs:2-65` lists every `pub mod`, and `main.rs` imports through `heron::`. No unit adds `pub mod bots;` or `pub mod calls;`. B1's scope is `src/bots/**` and B11's is `src/calls/**`, so neither may touch lib.rs. As a result `cargo test --lib bots::` matches nothing, and `tests/security_invariants.rs` (an external crate) cannot reach `bots::` or `calls::` for BOT-1, 2, 4, 5, 6, 8, 9, 10, 12 and 13.
* **Rationale & Recommendation:** Add `src/lib.rs` to B1's and B11's scope, limited to the one `pub mod` line each, or add a tiny first unit scoped to `src/lib.rs`.

### 🔴 B5. B3 and B6 cannot be built inside their scopes - Severity: Blocker
* **Reviewer Lens:** `implementation-readiness` (Blocker x2), `codebase-details`
* **Affected Scope:** lines 212-221, 473-475, 489, 551 (B3), 554 (B6)
* **Discrepancy Description:**
  * **B3 needs files outside its scope.** `claim_name(store, …)` must run inside `attach`, but `mcp::attach(registry, name, cfg, pinned, owner_trusted)` takes no `Store` (`mcp.rs:212`). Its only caller is `app.rs:798`, and the `[skipped]` status line (line 475) is also app.rs code, yet B3's scope is `src/mcp.rs`. The crate would not compile.
  * **B6 has no list of tool names per server.** `upgrade_profiles` needs each server's registered tool names, but `Attached` carries only `tools: usize`, `fingerprint` and `changed` (`mcp.rs:187-193`), and B6 (app.rs) cannot change it.
* **Rationale & Recommendation:** State the exact new `attach` signature and move the app.rs call-site change into B3, or pass in a claim closure. In B3, add `Attached.registered: Vec<(tool, full_name)>`, excluding skipped names, and say that B6 consumes it.

### 🔴 B6. Intersecting tools makes TEAM and the CUJs unworkable as written - Severity: Blocker
* **Reviewer Lens:** `design` (Blocker)
* **Affected Scope:** lines 80, 94, 104-106, 289, 342, 360
* **Discrepancy Description:** Call narrowing intersects the caller's tools with the callee's. The TEAM lead template has only `calls` and `memory` (line 360). So Lux gets no `web` under the lead, and Quill gets no `files`, which means the CUJ B-4 step "Quill asks to write brief.md" (line 106) is refused by step 2b. CUJ B-2 needs Mango to also hold Lux's `mcp__arxiv__search` grant. The only fix inside the current design is to give the lead the union of its specialists' tools, which widens the lead's own direct powers.
* **Rationale & Recommendation:** Decide this explicitly and add it to Alternatives. Either (a) add a separate "delegable scope" on the caller (what it may lend, distinct from what it may run) and intersect with that, or (b) keep strict intersection, give the TEAM template the union, and say so in the threat model. Fix CUJ B-2, CUJ B-4 and the BOT-1 sweep to match.

---

### 🟡 M1. The `web_search` exception can be laundered at depth 2 because "cross-provider" has no reference point - Severity: Major
* **Reviewer Lens:** `zoom-out`, `comprehension`
* **Affected Scope:** lines 257, 292, 415 (BOT-5)
* **Discrepancy Description:** Neither `call_effect` nor `may_grant_in_call(..., cross_provider)` says whether it compares against the immediate caller or the root. Take A on X calling B on Y, and B calling C (or a bot-less helper) on Y. C counts as same-provider, so under taint it gets the `web_search` grant back, which BOT-5 forbids. BOT-1 sweeps only one caller-callee axis.
* **Rationale & Recommendation:** Define cross-provider as "differs from the root, or from any frame on the stack", or make the flag sticky in the RunTree. Add one sentence on the threat it closes. Extend BOT-1 and BOT-5 to a depth-2 stack.

### 🟡 M2. A callee borrows the root's conversation grants across bots and providers - Severity: Major
* **Reviewer Lens:** `design`
* **Affected Scope:** lines 292, 395
* **Discrepancy Description:** An owner who granted Mango `write_file` for the conversation has thereby let Lux, a different model possibly on another provider, write with no ask whenever the run is untainted. Intersection limits which tools, not whose approval is reused.
* **Rationale & Recommendation:** Key grants by bot (`grants:{session}:{bot}`), or have calls ignore conversation grants (every callee ask is Allow once), at least for cross-provider callees.

### 🟡 M3. The call-token cap is a target, not a hard limit, and can double-count - Severity: Major
* **Reviewer Lens:** `design`, `zoom-out`, `comprehension`
* **Affected Scope:** lines 272-273, 310-311, 345, 455
* **Discrepancy Description:**
  * **Overshoot.** `token_limit` is checked against the run's own usage and only when `step > 0` (`agent.rs:756-764`), so step 0 always runs. Up to 4 parallel callees each start with the full remaining tree budget (about 4 x 300k plus nested calls).
  * **Double-counting.** "Adds its delta to the caller's counter and to the tree" double-counts at depth 2.
  * **Undefined.** Token units, whether root tokens count, and the behaviour on exhaustion are not stated.
* **Rationale & Recommendation:** Check the shared atomic tree counter before every callee step, step 0 included. Deny in `caps_decide` when the remainder is 0. Split the remainder between parallel siblings. Give the accounting as pseudocode. Otherwise, soften the NFR to "300k plus one step per callee" and record that in T6.

### 🟡 M4. The invariants test pure predicates, not the agent-loop wiring - Severity: Major
* **Reviewer Lens:** `design`, `codebase-details`, `implementation-readiness`, `zoom-out`
* **Affected Scope:** lines 56, 409-423, 493-504, 513-518, 560-561
* **Discrepancy Description:** BOT-1, 2, 4, 5, 6, 9, 10, 12 and 13 call pure functions. A step loop that never calls them still passes.
  * BOT-1 tests `calls::call_narrowing`, but the runtime uses `agents::narrowing_for_stack`, and the plan never says the second calls the first.
  * BOT-2 rebuilds the order `call_effect` then `decide_narrowed` inside the test.
  * BOT-3's twin tests `RunTree::mark_tainted`, while the real write is the swap at `agent.rs:1051-1052`.
  * No B12 turn test covers grants, Always, the budget level, the token cap or `web_search` reuse inside a call.
* **Rationale & Recommendation:** Add a production `calls::decide_call(...)` that `execute_call` must call, and have BOT-2 test it. Require `narrowing_for_stack` to call `call_narrowing`, and route the taint swap through the RunTree. Add `ScriptedLlm` real-turn tests (style of `agent.rs:1571, 2501`):
  * an out-of-intersection tool is refused;
  * a tainted cross-provider call asks, with provider ids taken from the frame;
  * an unwatched or parallel callee does not ask;
  * a callee card offers no Always and no Session;
  * a timeout does not park;
  * `budget_careful_removes_delegate_from_schema`;
  * `callee_token_cap_stops_the_call`;
  * `a_cross_provider_callee_under_taint_ignores_a_web_search_grant`.

### 🟡 M5. Automations and schedules let a narrowed bot get around its grants - Severity: Major
* **Reviewer Lens:** `design`
* **Affected Scope:** lines 50, 63, 163, 168, 184, 225
* **Discrepancy Description:** Automations and schedules run as `heron` (narrowing None), and their steps may call any `mcp__*` tool (`workflow.rs:361`). The upgrade gives every existing bot `admin` and `schedules`, and `save_automation` is allowed in yolo mode with no ask (`permissions.rs:550`). The card also says "Heron wants…" (`ui/chat.rs:295`). Line 184's claim that step 2b covers automation steps does not hold.
* **Rationale & Recommendation:** Record the creating bot stack on automations and schedules and run them under it. Otherwise, deny `admin` and `schedules` to named bots and callees and say on the card that the automation runs as Heron. Add a threat row and an invariant.

### 🟡 M6. The `pending` list widens grants: recreated bots, switched-off servers, and an orphan drop rule - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `design`, `comprehension`, `structural`
* **Affected Scope:** lines 111, 137, 141-147, 211-223, 445, 479, 489, 552, 554
* **Discrepancy Description:**
  * **Recreated bots inherit.** `pending` is keyed by bot id, and ids are derived from the name (`agents.rs:94-104`). `remove` never strips the id, so a deleted and recreated Lux inherits the pending server's tools.
  * **Switched-off servers count.** "Configured but not attached" includes servers the owner turned off on purpose (`mcp_off:{name}`, `app.rs:790-793`).
  * **The drop rule has no home.** The rule "pending entries for unconfigured servers are dropped at startup" exists only in Risks (line 445). It contradicts "never removes anything" (§3.4) and has no function, unit or check.
  * **Unaccepted tools are snapshotted.** Servers with `a.changed` (tool list awaiting acceptance) count as attached, so their unaccepted tools are snapshotted.
* **Rationale & Recommendation:** `remove` strips the id from `pending` and from other bots' `call_targets`. Limit `pending` to servers that failed to start. Move the drop rule into §1 and §3.4 under a named function in B4 or B6. Add the tests `remove_clears_pending_and_call_target_entries` and `a_recreated_bot_is_not_granted_a_pending_server` (BOT-8).

### 🟡 M7. Profile writes and the upgrade are neither atomic nor fail-closed - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `codebase-details`, `design`
* **Affected Scope:** lines 117, 381, 463, 465, 479, 489, 514
* **Discrepancy Description:**
  * **Lost updates.** `load_all`/`save_all` repeat the read-modify-write pattern of `agents.rs:95-104, 175-187`. Concurrent edits from the Mac and the web UI can lose an update and bring back a revoked grant.
  * **Double snapshot.** The upgrade runs in every `App::new` (including `heron mcp-serve`). Two processes can both see the marker unset and snapshot ALL MCP tools onto a newly created bot, which breaks BOT-8.
  * **Corrupt input.** An unreadable `agent_profiles` at upgrade is not specified, and treating it as empty widens grants.
  * **Partial writes.** `edit_named_agent` already writes twice with no rollback (`server.rs:1482-1485`).
* **Rationale & Recommendation:** Use `Store::kv_update` (`store.rs:2330`) and set the marker in the same closure. A corrupt value aborts the upgrade, leaves the marker unset and adds an mcp_status line. Validate everything, then write once. Add a test for each.

### 🟡 M8. Partial `/api/agents` edits are under-specified - Severity: Major
* **Reviewer Lens:** `comprehension`, `implementation-readiness`, `codebase-details`
* **Affected Scope:** lines 381, 463, 514, 522, 557 (B9)
* **Discrepancy Description:** "Absent keeps its value" settles only top-level fields. Undefined:
  * whether nested `tools` (`groups`, `mcp`, `call_targets`) merge or replace;
  * `null` versus absent (for example, clearing `model`);
  * unknown keys (heron's `{"all": true}` echoed onto a named bot);
  * whether a supplied `mode_ceiling` overrides a template's;
  * the `ProfilePatch` wire shape.

  Today there is no PUT or PATCH route (`server.rs:216-217`). The handler sends `""` and `[]` for absent fields, and `agents::update` overwrites instructions and ceiling (`agents.rs:143-145`). So `call_names` can never be cleared, and the test at `server.rs:3446` resets the ceiling silently.
* **Rationale & Recommendation:** Write out the patch JSON schema with null and absent semantics per field. Reject unknown keys. Add the tests `a_patch_of_groups_keeps_mcp_grants`, `a_patch_with_unknown_tool_keys_is_400` and `a_patch_cannot_target_heron`. Note the existing test whose expectations change.

### 🟡 M9. MCP name ownership: where `owners` comes from, a missing dependency, and tool-level collisions - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `codebase-details`, `comprehension`, `zoom-out`
* **Affected Scope:** lines 188, 196-203, 475, 479, 488, 551-552
* **Discrepancy Description:**
  * **No reader for `owners`.** `allowed_tools(profile, owners)` needs `mcp_tool_owner:*`. The store has no prefix scan (`store.rs:2250-2342`), the plan names no reader, and B4 does not depend on B3, which defines the key.
  * **Racy claim.** First-claim is a read then a write. Use `kv_update`.
  * **Tool-level collisions.** Ownership is per server only. Two tools of one server can collapse to the same name (`sanitize` and the 64-character cut, `mcp.rs:184, 220-221`), so a grant can resolve to the other tool.
  * **Simpler alternative.** Zoom-out notes that an in-memory server field on `McpTool`, plus skip-if-held, already stops the takeover. The kv adds availability, not safety.
* **Rationale & Recommendation:** Specify `mcp::owner_of(store, name)` in B3 and add B3 to B4's dependencies. Record `(server, tool)` and compare `grant.tool`. Say that a re-claim by the recorded owner on reconnect succeeds. State the kv-versus-in-memory trade-off in Alternatives.

### 🟡 M10. Fail-open profile states - Severity: Major
* **Reviewer Lens:** `zoom-out`, `comprehension`, `codebase-details`
* **Affected Scope:** lines 16, 136, 146, 188, 479, 552
* **Discrepancy Description:**
  * **Missing profile before the marker.** A missing profile before the marker is set means "no tool limit" (line 146), so a kv marker becomes a security input that fails open.
  * **Unreadable profile.** It yields `Narrowing::read_only()` (line 188), but the doc never says whether its `tools` is `None` (unlimited) or `Some(∅)`.
  * **Missing versus unreadable.** `kv_get` swallows errors (`store.rs:2250`), so it cannot tell the two apart. `kv_read` (`store.rs:2255`) can.
* **Rationale & Recommendation:** A missing profile always means Blank. Make B5 depend on B6 (or merge B4 and B6) so no build runs in between. `read_only()` uses `tools: Some(∅)`. Use `kv_read`.

### 🟡 M11. The frame-first lookup table is incomplete, so a callee can be judged on the root's rules - Severity: Major
* **Reviewer Lens:** `zoom-out`, `codebase-details`
* **Affected Scope:** lines 277-285, 454, 495, 503
* **Discrepancy Description:** The table omits:
  * **The `once_only` ask-rule gate** (`agent.rs:958-960`), which reads only global ask rules (`permissions.rs:374-377`). A root conversation grant could satisfy an ask rule that only the callee carries (conditional on how E1 keys agent ask rules, which is not verifiable locally).
  * **The journal gate's `session_origin`** (`agent.rs:1016`).
  * **The sandbox read-grant lookup** (`sandbox.rs:619-621`).
  * **Audit, egress and run-start attribution** (`server.rs:2742-2747`, `egress/mod.rs:53`, `app.rs:1291`). These go through `session_agent(root id)`, so every callee action is labelled with the caller bot, which breaks the Observability NFR (line 454).

  `may_grant_in_call` also takes no narrowing.
* **Rationale & Recommendation:** Add a row for each lookup, or state that each is derived from the stack narrowing. Pass the narrowing to `may_grant_in_call`. Write the callee id into audit and egress rows. Add a real-turn test where the callee has an ask rule the root lacks.

### 🟡 M12. Owner mentions, the `calls` group and `heron` as a callee are undefined - Severity: Major
* **Reviewer Lens:** `comprehension`, `codebase-details`, `design`, `zoom-out`
* **Affected Scope:** lines 28, 245-249, 323-328, 366, 497, 503
* **Discrepancy Description:**
  * **Mentions without `calls`.** It is not stated whether a mention grants `delegate` to a bot that lacks the `calls` group (most templates). If it does not, step 2b refuses it silently.
  * **Mention reach.** Also undefined: whether mention targets apply below depth 0 or are inherited by callees, what a self-mention or a mention of `heron` does, and what "call name" means.
  * **`heron` as callee.** It is not stated whether `heron` may be a call target: it has no profile, no NamedAgent record and no prompt block. `ToolRegistry::only(None)` is also undefined.
  * **Duplicated matching.** `call_names`/`match_name` are private (`agents.rs:244-309`), so `mention.rs` would duplicate them.
* **Rationale & Recommendation:** State each rule (the safer reading: a mention never adds `delegate`; it applies at depth 0 only; it is never inherited). Forbid `heron` as a target in `validate_profile` and `resolve_target`. Define `only(None)` as the full registry. Expose `match_name` as `pub(crate)`.

### 🟡 M13. Imported templates can pin a provider and are trusted as persona text - Severity: Major
* **Reviewer Lens:** `design`
* **Affected Scope:** lines 64, 247, 275, 403
* **Discrepancy Description:** C5 templates may carry a `model`. `heron` can call every named bot, and an untainted cross-provider call is silent even in read-only mode (line 447). So a plugin-chosen endpoint is a silent exfiltration path, and T3's residual assumes the owner chose the provider. The callee's instructions go into a trusted `PromptSource::Persona` block (line 275).
* **Rationale & Recommendation:** Imported bots get `model = None` until the owner edits them, are excluded from heron's automatic targets, and have their instructions and description wrapped as untrusted.

### 🟡 M14. Call-counter and fan-out semantics are unspecified; consider dropping parallel fan-out - Severity: Major
* **Reviewer Lens:** `comprehension`, `zoom-out`
* **Affected Scope:** lines 19, 55, 253-262, 300, 310, 315, 345-346, 423, 559, 565, 567
* **Discrepancy Description:**
  * **Counter timing.** It is not stated whether calls denied later still use a counter slot, or whether `fan_out_ok` runs `caps_decide` (which would double-increment).
  * **Unhandled cases.** Not covered: a step that mixes `delegate` with other tools, unnamed helpers in a fan-out, and more than 4 calls.
  * **Taint between siblings.** Taint can flip between siblings after verdicts are computed.
  * **YAGNI.** Zoom-out finds parallel fan-out the largest single source of complexity: BOT-13, the parallel half of `callee_verdict`, atomic counters, the overshoot in M3, B17 and the Mac badges. It has no measured need.
* **Rationale & Recommendation:** Either ship serial TEAM now and gate parallel on measured latency (which saves about 2-3 units and one invariant), or define: increments once per call that passes parse, denials count, `fan_out_ok` uses a side-effect-free preview, all verdicts are computed before any sibling starts, and a later ask is denied.

### 🟡 M15. Refusal and cap message contracts conflict - Severity: Major
* **Reviewer Lens:** `comprehension`, `structural`
* **Affected Scope:** lines 94 vs 181, 106 vs 300, 312 vs 317 (BOT-6)
* **Discrepancy Description:**
  * **Depth.** It is "checked as today", which returns `Error: maximum delegation depth reached` with no audit row (`agent.rs:1073-1075`). BOT-6 requires a `Permission denied` Deny with an audit row.
  * **Out-of-scope tool.** `ToolRegistry::only` makes an out-of-scope tool hit the unknown-tool error (line 192) before decide, so the CUJ B-2 text never appears.
  * **Wording.** The user-facing strings differ between sections.
* **Rationale & Recommendation:** Define one message per refusal, quote it identically everywhere, and say which path produces it.

### 🟡 M16. The timing and owner of `RunTree::mark_tainted` are unspecified - Severity: Major
* **Reviewer Lens:** `comprehension`, `zoom-out` (as YAGNI)
* **Affected Scope:** lines 290, 413 (BOT-3), 493, 559
* **Discrepancy Description:** The doc does not say who calls `mark_tainted`, when, how `session_ids` is filled, or which session BOT-3 reloads. Zoom-out notes that callees share the root id today, so the multi-id write is speculative.
* **Rationale & Recommendation:** Either drop `mark_tainted` and test BOT-3 through the existing swap reloading the root id, or specify that every taint set in a call goes through it and name the hook site.

### 🟡 M17. B12 and B16 can run in parallel on overlapping files - Severity: Major
* **Reviewer Lens:** `implementation-readiness`
* **Affected Scope:** lines 560 (B12 `src/**`), 564 (B16 `src/calls/**`)
* **Discrepancy Description:** B12's scope contains B16's. B16 depends only on B11, so the two can run concurrently. B12's "single glob" really covers 8 files (lines 503-510).
* **Rationale & Recommendation:** Chain B16 after B12 (or the reverse), or narrow B12's scope.

### 🟡 M18. Some unit checks are weak or can pass vacuously - Severity: Major
* **Reviewer Lens:** `implementation-readiness`
* **Affected Scope:** lines 563 (B15), 566 (B18), 568 (B20), 549-567
* **Discrepancy Description:**
  * **B15** greps strings, which a comment satisfies.
  * **B18:** `unittest discover` exits 0 with zero tests before Python 3.12, and the genesis exit-code contract is unstated.
  * **B20** has the scope "none", which is not a glob, and assumes a `testteeth` CLI.
  * **require-tests** matches names across the whole `--lib` listing, which includes `#[ignore]` tests, while the run uses a module filter. A required test can therefore exist and never run.
* **Rationale & Recommendation:** Add a headless JS test for B15. Pin Python 3.12+ or assert a test count for B18. Document the genesis exit code. Run the required names as exact filters and forbid `#[ignore]` in the new modules.

### 🟡 M19. Test seams and key signatures are missing - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `codebase-details`
* **Affected Scope:** lines 493-499, 504, 518, 551, 554, 560-561
* **Discrepancy Description:** Missing:
  * the `CallFrame` fields;
  * the input shapes of `caps_decide` and `CapVerdict`, and how a "pure" `caps_decide` squares with `fetch_add`;
  * the inputs to `fan_out_ok`;
  * the wire shape of `ModelRef`;
  * `Surface::BotCall`'s `remote()` and `ceiling()` and the new count (the harness hard-codes `[Surface; 6]` and 624, `security_invariants.rs:25, 152`);
  * a fake MCP server fixture for B3 and B6 tests;
  * a per-callee LLM injection point (`ScriptedLlm` is one shared queue, `llm.rs:753-761`);
  * the unit that removes `delegate` from the schema under a budget level.
* **Rationale & Recommendation:** Specify each of these. Under the Zero-Decision Rule, the implementer should not have to choose them.

### 🟡 M20. Open Questions are treated as decided - Severity: Major
* **Reviewer Lens:** `structural`
* **Affected Scope:** lines 69-73 vs 106, 257, 292, 310-311, 396, 455
* **Discrepancy Description:** OQ1, OQ2 and OQ3 give only recommendations, but CUJ B-4, §4.2, §4.4, §4.6, T6 and the NFRs state those recommendations as fact.
* **Rationale & Recommendation:** Get the owner's answers and move them to a decided list, or mark each dependent statement "(pending OQn)". This is a design-phase call for the owner.

### 🟡 M21. The "every rule has a BOT invariant" goal is not met, and names drift - Severity: Major
* **Reviewer Lens:** `structural`, `comprehension`, `zoom-out`
* **Affected Scope:** lines 6, 8, 33, 56, 281, 389-423, 495
* **Discrepancy Description:**
  * **Rules with no invariant:** T10 (partial edits), T12 (no tool writes profiles), the parallel limit of 4, and the pending drop.
  * **Threat rows that don't cite their invariant:** T3, T6, T8 and T11.
  * **Name drift:** BOT-1 names `calls::call_narrowing`, which the feature range never defines (§4.3 uses `narrowing_for_stack`), while the umbrella glossary, which line 6 makes binding, names `effective_scope`.
* **Rationale & Recommendation:** Add an Invariant column to the threat table. Name one scope function and use that name everywhere. Say that `effective_scope` is realised as `Narrowing::meet` over the stack, or amend the umbrella.

### 🟡 M22. Feature range has dangling work-unit ids and no verification section; pre-upgrade grants are untested - Severity: Major
* **Reviewer Lens:** `structural`, `implementation-readiness`
* **Affected Scope:** lines 21, 126, 146, 184, 186, 348, 383, 442-443, 48-57, 534, 552-553
* **Discrepancy Description:**
  * **Dangling ids.** Feature text depends on B4-B6, B8, B12 and B18, which are defined only at line 543+. Line 146's meaning depends on "B4-B5 merged, B6 not yet".
  * **No verification section.** There is none before the Detailed Plan.
  * **Untested pre-upgrade state.** No test covers stored allow rules, existing `grants:{session}` entries, or parked approvals made before the upgrade running an out-of-scope tool, although §3.1 (line 184) claims step 2b covers them.
  * **Unmapped umbrella fix.** "Umbrella fix" for `/api/agents` (line 383) maps to no unit.
* **Rationale & Recommendation:** Describe states in feature terms. Add a Verification subsection that maps each Goal to its check. Add the tests `a_parked_call_for_an_out_of_scope_tool_is_refused_on_approval`, `a_saved_allow_rule_cannot_run_a_tool_outside_scope` and `a_conversation_grant_cannot_run_a_tool_outside_scope`. Cite `server::OWNER_ONLY_ROUTES` and HUB-3, and name the unit that adds `/api/agents`.

---

### 🟢 Nits
1. **CUJ B-1 vs the template table (line 80 vs 356).** The Researcher template is "web, memory" in one and "web, memory, knowledge" in the other. *(structural, comprehension)*
2. **Mode ordering (line 289).** "Lowest mode" needs an order. Cite `cap_mode` (`permissions.rs:181`). *(comprehension)*
3. **Unnamed helpers (line 249).** Say whether an unnamed helper pushes a frame and inherits the `CallFrame` (narrowing, provider). Add the case to the BOT-1 sweep. *(comprehension, design)*
4. **Budget levels (line 314).** Gloss `Level::Careful/Minimal/Spent` and say whether the daily or monthly budget sets the level for a call. *(comprehension)*
5. **`Event::Nested` (lines 335, 506).** Say whether depth 2 nests or flattens. `inner` must be a `Box<Event>`. The enum is matched exhaustively at `events.rs:186-193`, `main.rs:~301`, `bin/desktop/models.rs:76` and `ui/chat.rs:715`. *(comprehension, codebase)*
6. **Validation caps (line 452 vs 366).** The 256-grant and 16-target caps appear only in the NFRs. List them in `validate_profile` and in a check. *(structural, comprehension)*
7. **Template ceiling (lines 357-363).** Say that `POST {template}` sets `NamedAgent.mode_ceiling`. The table also breaks the bullet list it sits in. *(comprehension, structural)*
8. **"Background" vs "unwatched" (line 316 vs 36).** These are two predicates. Say which one each rule uses. *(comprehension)*
9. **Undefined tools (lines 536-541).** skein, testteeth, genesis and EVE are not defined or linked. *(comprehension)*
10. **The callee's `delegate` (line 192 vs 269).** `delegate` is never in `ToolRegistry::only`. Say that its schema comes from `call_schema`. *(comprehension)*
11. **Wording (line 483).** "unless `calls`-free `heron` turn" is unclear. Say "only in heron's own turn, outside any call", and state that `delegate` never yields an always rule. *(comprehension, impl, codebase)*
12. **Observability vs §4.8 (line 454 vs 337).** The NFR says every call has one `runs` entry, but `runs::note` records only successful calls and is reached only at `agent.rs:1062-1065`. Name the new call site. *(structural, codebase)*
13. **Invariant table header (line 407).** BOT-3 and BOT-11 are lib tests, not `security_invariants.rs` tests. State the exception. *(structural, codebase)*
14. **Style and links (lines 23, 30, 385, 405, 435).** Heading case is inconsistent. Link the concepts brief and the record of owner answers (Q3-Q5, round 2). *(structural)*
15. **Delegate cite (line 41/186 vs umbrella:112).** The `delegate` cite differs from the umbrella's (`agent.rs:911` vs `:902`). Note which commit each was read at. *(structural)*
16. **Missing call sites and conformers (lines 503, 522).** `Agent` literals need `call: None` (`agent.rs:1211`, `app.rs:1246`, `workflow.rs:59`). B10 should list `CoreClientProtocol.swift:68/139`, `ManagedCoreClient.swift:158` and `PreviewCoreClient.swift:505`. `BotProfile` must not use `deny_unknown_fields`, and a B1-B7 `save_all` drops B8 fields. *(codebase, impl)*
17. **Swift checks and usage events (lines 558, 562, 567, 272).** The Swift checks count lines with `grep -c`. Fix the `test_` prefix in the unit text. Reuse the shared usage `Arc` (`agent.rs:786-789, 1080, 1091`) and track call tokens as a delta. *(impl, codebase)*

**Confirmed sound (no action):**
* Tainted `NetworkEgress` asks in every mode (`permissions.rs:505-507`).
* "Always" is closed in code (`agent.rs:968-976`).
* Ephemeral sessions set `owner_typed: false` (`agent.rs:296`).
* Config reload reloads rules only, and attach happens only in `App::new` (`app.rs:798, 1402-1409`).
* The §2 tool groups match the registered tools.
* The structural standard's required sections are all present.

---

## Traceability Matrix

| ID | Finding | Lenses | Doc lines | Focus question |
|---|---|---|---|---|
| B1 | Callee creates a conversation grant | CD, CO, DE, ZO, ST | 71, 292, 395, 503, 505 | callee > caller (grants) |
| B2 | Live approvers park callee asks | DE, CD, CO | 285, 299, 397, 419 | callee > caller; unwatched asks |
| B3 | Provider of a run ambiguous | CO, DE, ZO | 34, 257, 268 | tainted cross-provider always asked |
| B4 | Modules not registered in lib.rs | IR, CD | 461, 491, 549, 559 | Work units runnable |
| B5 | B3/B6 can't build inside their scopes | IR, CD | 475, 489, 551, 554 | Work units runnable |
| B6 | Intersection breaks TEAM and the CUJs | DE | 80, 106, 289, 360 | callee scope (design coherence) |
| M1 | web_search laundering at depth 2 | ZO, CO | 257, 292, 415 | web_search exception |
| M2 | Grants borrowed across bots | DE | 292, 395 | callee > caller (grants) |
| M3 | Token cap overshoot | DE, ZO, CO | 272-273, 311, 455 | caps in code |
| M4 | Invariants test predicates | DE, CD, IR, ZO | 409-423, 493-504 | invariants call production code |
| M5 | Automations run as heron | DE | 63, 184, 225 | callee > caller (scope) |
| M6 | `pending` widens grants | IR, DE, CO, ST | 137, 219-221, 445, 479 | downgrade/upgrade widening |
| M7 | Non-atomic, fail-open upgrade | IR, CD, DE | 465, 489, 514 | upgrade widening |
| M8 | Partial edit semantics | CO, IR, CD | 381, 514, 557 | partial `/api/agents` edit |
| M9 | MCP owner map and collisions | IR, CD, CO, ZO | 196-203, 475, 552 | scope (MCP grants); runnable |
| M10 | Fail-open profile states | ZO, CO, CD | 146, 188, 479 | downgrade/reload widening |
| M11 | Frame-first lookups incomplete | ZO, CD | 277-285, 495 | callee > caller (ask rules); attribution |
| M12 | Mentions, `calls`, heron callee | CO, CD, DE, ZO | 245-249, 328, 366 | scope |
| M13 | Imported template provider pin | DE | 64, 275, 403 | cross-provider egress |
| M14 | Counter and fan-out semantics / YAGNI | CO, ZO | 253-262, 300, 345 | caps in code |
| M15 | Message contracts conflict | CO, ST | 94, 181, 312, 317 | caps in code |
| M16 | `mark_tainted` unspecified | CO, ZO | 290, 413, 493 | taint survives reload |
| M17 | B12/B16 scope overlap | IR | 560, 564 | Work units runnable |
| M18 | Weak or vacuous checks | IR | 549-568 | Work units runnable |
| M19 | Missing signatures and seams | IR, CD | 493-504, 518, 560 | Work units runnable |
| M20 | OQs treated as decided | ST | 69-73 | design ownership |
| M21 | Invariant coverage and name drift | ST, CO, ZO | 56, 389-423, 495 | invariants |
| M22 | Dangling ids, verification, pre-upgrade grants | ST, IR | 146, 184, 383, 534 | structure; widening |

Lens key: ZO zoom-out, CO comprehension, DE design critic, ST structural, IR implementation-readiness, CD codebase-details.
