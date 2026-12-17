# Resolution ledger: heron-bots.md (C3)

Resolves `consolidated_review_report.md` (6 Blockers, 22 Majors, 17 Nits). The doc keeps citing `origin/main` `425ad213` (holds #189 and #190), stated once in its metadata; reviewers read `28fa551b`. Status set to "Draft, revised after Goldfish review".

Totals: 43 fixed, 2 partly contested (M18, M22 placement), 0 fully contested. New owner questions: OQ2 (providers used before taint count as used), OQ4 (scope vs own tools), OQ5 (`schedules`/`admin` not grantable to named bots), OQ6 (serial TEAM this round), OQ7 (callees neither use nor create conversation grants; creation is ruled out, use is the recommendation). Caps moved to OQ3.

| id | decision | what changed / why contested |
|---|---|---|
| B1 | PROPOSE FIX | §4.4: callees never use or create conversation grants. `ApprovalRequest.call` + `can_session()` replaces `may_grant_for_conversation` at `server.rs:857`; Session answer = Once inside a call (`agent.rs:991-995`). BOT-5 rewritten, lib tests `a_callee_session_answer_creates_no_grant`, Mac/web hide the button (B14). Old OQ1 closed for creation; use is OQ7. |
| B2 | PROPOSE FIX | §4.5: `ApprovalRequest::may_park()` is false inside a call and for `delegate`; `WebApprover` (timeout), `TelegramApprover` (off-phone) and `ParkingApprover` deny (R7/R8) instead of parking. BOT-9 with lib tests on both live approvers. |
| B3 | PROPOSE FIX | One definition: "providers used" set per run tree, provider = `ModelRef::parse(request.model)` as C1's pool resolves it, recorded at every model request (turn, closing, compaction). A callee with no model ref is pinned to its caller's ref and provider. Cross-provider = not in the set. BOT-2 adds the depth-2 no-model-ref row; its twin labels a model-less callee with the default provider. A provider used before taint is not asked about: T3 residual and OQ2. |
| B4 | PROPOSE FIX | B1 adds `pub mod bots;`, B11 `pub mod calls;` (umbrella rule); stated in Invariants and Plan. |
| B5 | PROPOSE FIX | B3 adds `attach_claiming` with a claim closure and `Attached.registered/skipped`, keeping old `attach` so it compiles alone; B6 (app.rs) switches to it and feeds the upgrade the per-server names. Upgrade store functions moved into `src/bots` so B6 depends on B1 and B3 only. |
| B6 | PROPOSE FIX | Scope (what a bot's run tree may use) split from own tools (what its model is offered). Call narrowing = caller scope ∩ callee own tools; scope passed down = intersection. TEAM lead own = calls+memory, scope = union of specialists. CUJ B-2/B-4, BOT-1, Alternatives updated; owner confirms as OQ4. `call_narrowing` uses `Narrowing::meet` for ceiling and rules only, then sets tools = passed scope ∩ callee own. |
| M1 | PROPOSE FIX | Providers-used set is tree-wide, so a hop cannot reset; and callees never use grants, so the `web_search` exception cannot return at any depth. BOT-1/BOT-2 sweep a depth-2 stack. |
| M2 | PROPOSE FIX | Callees neither create (B1) nor use conversation grants; use is pending OQ7. Per-bot grant keys listed in Alternatives. |
| M3 | PROPOSE FIX | §4.6: `RunTree::try_reserve(estimate + max_tokens)` before every callee request, step 0 included, settled after; callee shares the caller's usage `Arc` (no double counting); units and root exclusion stated; overshoot bounded by one estimate. |
| M4 | PROPOSE FIX | `calls::decide_call` is the production entry `execute_call` must use; `narrowing_for_stack` calls `call_narrowing`; BOT-3 tests the real swap. Each key invariant has a named lib real-turn test (list in Invariants and B12 check). |
| M5 | PROPOSE FIX | `schedules`/`admin` not grantable to named bots; upgrade drops them (BOT-16, T13). Owner confirms as OQ5. |
| M6 | PROPOSE FIX | `pending` = servers that failed or changed, not `mcp_off`; `remove` strips pending and call targets; drop rules inside `bots::upgrade`; tests `remove_clears_pending_and_call_target_entries`, `a_recreated_bot_is_not_granted_a_pending_server`, `upgrade_skips_switched_off_servers`. |
| M7 | PROPOSE FIX | One `ProfilesDoc` value with the marker inside, always via `kv_update`; unreadable value aborts the upgrade, holds bots read-only, reports in `mcp_status`; API writes validated then written once with restore. |
| M8 | PROPOSE FIX | §7 patch table (absent/null/value per field, nested parts replace whole, unknown keys 400, heron 409); names the existing test at `server.rs:3489` that changes; BOT-14. |
| M9 | PROPOSE FIX | `mcp::owners` reader; ownership by `(server, tool)`; `claim_name` in one transaction; reconnect re-claim succeeds; B4 depends on B6 (after B3). In-memory alternative stated in Alternatives. |
| M10 | PROPOSE FIX | Missing profile is always Blank; unreadable = `read_only()` with `tools: Some(∅)`; `kv_read` used; B4 depends on B6 so the marker is set before narrowing reads profiles. |
| M11 | PROPOSE FIX | Lookup table now covers `once_only`, prompt mode line, grants, Always, parking, attribution (callee id via C1 `CALL_ORIGIN` and audit text), journal origin and sandbox read grants (unchanged, reason given). Test `a_callee_ask_rule_applies_though_the_root_lacks_it`. |
| M12 | PROPOSE FIX | §4.7: mention never adds `delegate`, depth 0 only, not inherited, self/heron ignored; `heron` never a target; `only(None)` = full registry; `match_name` `pub(crate)`. |
| M13 | PROPOSE FIX | §6.3 import rule for C5 (no model, no MCP, readonly, not a heron target, text wrapped untrusted); BOT-17. |
| M14 | PROPOSE FIX | Parallel fan-out dropped this round (Non-Goals, OQ6); counter semantics stated (a call that passes parsing takes a slot, atomically). BOT-13 removed. |
| M15 | PROPOSE FIX | §4.9 message table R1-R11 with paths; depth cap is now a Deny with audit; out-of-scope in a callee's own registry explained. |
| M16 | PROPOSE FIX | `mark_tainted` dropped; BOT-3 tested through the existing swap and a reload of the root id. |
| M17 | PROPOSE FIX | B16 now depends on B12. |
| M18 | PARTLY CONTESTED | Fixed: `#[ignore]` forbidden in new modules (grep in checks); B18 asserts a test count; genesis exit 0 = TRUSTED stated. Contested: B15 stays a grep (anchored regex) because the repo has no JS test harness (`assets/` holds only `index.html`) and adding one is outside this doc; B20 scope "none (read-only)" is the umbrella's own convention (U.VERIFY). |
| M19 | PROPOSE FIX | `CallFrame`, `RunTree`, `CapState/CapRequest/CapVerdict`, `ModelRef` (C1 shape), `Surface::BotCall` (remote false, total from U.G0), `register_claimed` test seam, and per-callee model asserted through `ScriptedLlm` request `model` text (C1 pool resolves it, no second client). |
| M20 | PROPOSE FIX | Dependent statements marked "(pending OQn)"; OQ1 closed by B1 fix. |
| M21 | PROPOSE FIX | Threat table gains an Invariant column; new BOT-14..17 for T10, T12, T13, T14; one name `calls::call_narrowing` used throughout and tied to the umbrella's `effective_scope`. |
| M22 | PARTLY CONTESTED | Fixed: feature text no longer depends on unit ids for meaning; pre-upgrade grant tests added (B5, B6); `/api/agents` tied to `OWNER_ONLY_ROUTES` (U.R) and HUB-3, templates route in `ORDINARY_ROUTES`. Contested: the Verification Plan stays after the Detailed Plan, the house order the brief requires; it now maps every Goal to its check. |
| N1 | FIX | CUJ B-1 Researcher groups match the template table. |
| N2 | FIX | `cap_mode` cited for "lowest". |
| N3 | FIX | Unnamed helper pushes a frame with the caller's bot, scope, own and provider. |
| N4 | FIX | Budget levels glossed with owner-visible names and source line. |
| N5 | FIX | `Event::Nested` flat with `parent_call_id`; `Box<Event>`; every exhaustive match listed. |
| N6 | FIX | 256/16 caps in `validate_profile`. |
| N7 | FIX | Template sets ceiling and instructions unless supplied; table moved out of the bullet list. |
| N8 | FIX | Only "unattended" (origin) is used; "watched" via `live()` removed. |
| N9 | FIX | skein, testteeth, genesis, EVE defined in one line, pointing at the umbrella. |
| N10 | FIX | `delegate` schema always from `call_schema`. |
| N11 | FIX | Always wording clarified; `delegate` never yields an always rule. |
| N12 | FIX | `runs::note` at call return, ok or not, new call site named. |
| N13 | FIX | Lib-test exception stated in the Invariants preamble. |
| N14 | FIX | Links to the concepts brief and the umbrella's record of owner answers. |
| N15 | FIX | Metadata notes the umbrella's `:902` was read at `28fa551b`. |
| N16 | FIX | `call: None` literal sites, Swift conformers, no `deny_unknown_fields`, `extra` map keeps B8 fields. |
| N17 | FIX | Swift checks keep `grep -c` (one test per line in `swift test list`); callee reuses the shared usage `Arc`; call tokens tracked in the tree. |
