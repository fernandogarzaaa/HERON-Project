# Goldfish Review Report: Heron Ghost

**Target:** `docs/designs/heron-ghost.md` (FeatureRange 1-486, DetailedRange 487-end, boundary `## Detailed Implementation Plan`)
**Flow:** consolidated, uninterrupted. Six Goldfish reviewers ran in parallel with fresh context.

| Lens | Subagent | Standard | Range |
|---|---|---|---|
| zoom-out | egm-zoom-out | zoom-out-standard | full file |
| comprehension | egm-comprehension | re-implementation-standard | both ranges |
| design | egm-design | feature-spec-standard | 1-486 |
| structural | egm-structural | feature-spec-standard | 1-486 |
| impl-readiness | egm-implementation-readiness | implementation-readiness-standard | 487-end |
| codebase | egm-codebase-details | implementation-readiness-standard | 487-end (+ code claims in 1-486) |

**Verdict:** not ready to approve. There are **4 Blockers, 16 Majors and 14 Nits** after deduplication.

The synthesizer spot-checked Blocker B1 against `src/agents.rs:335-364` and found it holds: route_chat opens a fresh session with `Session::create(store, "")` and copies only `session_from`, never the taint. B2 was checked against the doc's lines 159-168 and 207. The other code claims come from the reviewers and were not re-verified.

## Answers to the focus questions

| Question | Answer |
|---|---|
| Can any rung, rank or proactive path change or send anything without approval? | **Through `Policy::decide`, no.** Taint plus rule 6 parks every mutating or sending call. **Outside the policy, yes.** Three paths: (B1) "Do it" can still reach an untainted owner session through agent routing. (B3) Notifications and inbox forwarding carry tainted model text to `notify_command` and Telegram. (M4) The proposer model call still sends file names, memories and tasks to the provider while looking away. Rank store also writes memory, and can retire other unconfirmed rows, without asking (M1). |
| Can the ranker's label loosen the rung? | **In the pure functions, no.** The GHO-3 proof is correct (all lenses agree). **But dispatch does not consume `rung_ceiling`** (B2). Inject at Observe or Act needs a read-only run, yet `rung_ceiling(_, Inject) = Suggest` and `run_policy(Suggest) = None`. So dispatch has to read the owner rung directly, and GHO-2 and GHO-3 then pin a value that grants nothing. |
| Memory poisoning via "store"? | **Contained while a note stays unconfirmed:** `observed` is in OUTSIDE_SOURCES, and `core()` returns confirmed rows only. **Not contained in three ways:** (a) a save can supersede other unconfirmed rows; (b) one owner Confirm click makes model-written text trusted, and with kind profile, preference or workflow it then enters every prompt; (c) the note duplicates `reflect_if_due`, and reflect re-renders `observed` notes into a model prompt. See M1 and M2. |
| Is the "Do it" taint-laundering fix sound? | **No, as written** (B1). It also misses the `owner_typed=false` / `seen_urls` half and the kv persistence of the taint (M3). Neither the Slint client nor older Mac clients are covered. |
| Overlap and seam with the observation pipeline | The E3 owner is named as "Agent Link or Self Evolution". Agent Link declined, and self-evolution §10 describes Ghost as a *writer*. R6 conflicts with the vault's fixed-query rule. H9 depends on "E3", which is not a unit id (B4). Ghost's own deny list and store rank duplicate E3's `exclude_apps` and `reflect_if_due` (M2, M5). |
| Do H1-H8 truly not need E3? | **At build level, yes:** they compile and test without E3. **Functionally, no:** they ship E3-only controls that do nothing before E3 (app lists, looking-away, the `Feed` trait, GHO-6, the menu-bar row). The seam also does not reach the evidence and lull gates, so H9 could not work without touching `src/app.rs` (M5, M6). |
| Are the Work units runnable? | **Mostly.** H1-H3, H5, H7 and verify-a are close. **Not runnable:** H9 and `verify` (dependency on E3). **Gaps:** H9 scope-conflicts with H4. H7 and H8 are not ordered against Agent Link U8. H2's NaN test contradicts the pseudocode. The H6 grep can pass without the fix. The per-file mutation targets are not enforced (M9-M11). |

---

## Prioritized Findings

### 🔴 Blockers

#### B1. "Do it" still launders taint through agent routing
* **Reviewer lens:** `design` (B1), `codebase` (B1). Confirmed by the synthesizer.
* **Affected scope:** lines 316-323 (§4a), 411 (GT11), 427 (GHO-9), 528, 550, 558
* **Evidence:**
  * Under §4a the client re-sends the prompt through `/api/chat`, which calls `agents::route_chat` (`src/agents.rs:335-364`).
  * If the client sends an `agent` that differs from the session's agent, or the model-written prompt starts with `@Name`, route_chat calls `Session::create(store, "")` (`:356`). That session is Origin::User, untainted and `owner_typed`. route_chat records only `session_from` (`:357`).
  * The Mac client always sends `agent: selectedAgentID` (`CoreClient.swift:144`). Slint sends the composer agent (`src/bin/desktop/main.rs:714-715`).
  * GHO-9 tests only `App::accept_suggestion`, so it stays green while the hole is open.
* **Recommendation:**
  * Have the core run the first turn inside accept (for example `start: true`), with no agent routing, and stop returning `prompt` on that path so old clients fail closed.
  * Independently, make route_chat copy `tainted:{id}` and `owner_typed=false` to any session it opens from a tainted one.
  * Make GHO-9 end-to-end through `/api/chat`, covering an explicit agent and an `@agent` prompt, for example `accepted_prompt_rerouted_to_another_agent_stays_tainted`.
  * Accept must refuse a `session_id` that has been deleted.

#### B2. Dispatch ignores the ceiling it computes, so the "label can only lower" invariant pins nothing that grants authority
* **Reviewer lens:** `comprehension` (B1), `design` (M5), `zoom-out` (7)
* **Affected scope:** lines 158-171, 207, 214, 220, 299-302, 420, 526
* **Evidence:**
  * `required_rung(Inject) = Suggest` (207), so `rung_ceiling(Observe|Act, Inject) = Suggest`, and `run_policy(Suggest)` returns None (302).
  * Yet line 167 asks for a read-only run for inject at Observe or Act, and line 165 hard-codes `run_policy(Observe)` for prepare.
  * Dispatch must therefore read the owner rung directly. Written as `run_policy(owner)`, it would give an Ask run at Act to an event that quiet hours had lowered to Prepare. Taint still parks those changes, but GHO-2 and GHO-3 would describe a value dispatch never uses.
  * `act_on_suggestion(id, rung_used)` (526) leaves it unclear which rung it receives.
* **Recommendation:**
  * Replace the walk-and-proof with one pure table: `ghost::plan(owner, rank) -> {rank_used, suggestion, run: Option<Observe|Act>, notify, store}`.
  * State the invariant "`run == Act` iff `rank_used == Act`, and `rank_used <= label`".
  * Pass only `plan.run` to `run_policy`, and test all 20 cells (16 if store is dropped, see M2). This also settles "dispatch is cumulative" (comprehension M1).

#### B3. Ghost notifications and inbox entries send tainted model text off the machine without approval
* **Reviewer lens:** `design` (M2), `comprehension` (B2)
* **Affected scope:** lines 21, 88, 166-168, 175, 389-395, 408 (GT8), 406 (GT6 "None known")
* **Evidence:**
  * `App::notify` passes the title and body to the owner's `notify_command`, often a curl to a push service (`src/app.rs:1308-1327`). Inbox entries are forwarded to Telegram with the full body (`src/app.rs:2638-2652`, `src/telegram.rs:1286-1289`).
  * The body is a tainted run's final text, which may quote working-folder files, since local reads are allowed under taint. Ghost adds more of these notifications (Suggest and Observe now notify).
  * The proposer-written title could also set Agent Link's `priority_of` to High and skip phone quiet hours (`agent-link.md:461`).
  * This contradicts both "never changes or sends anything without your approval" and taint rule 6. GHO-1 cannot see it.
* **Recommendation:**
  * Have the core compose the notification and inbox text: a fixed prefix plus a cleaned, length-capped title, with no draft or result body. Set `kind=other` and Normal priority explicitly. Add an invariant over that payload.
  * Define "change" and "send" in the doc, and narrow the owner copy to match.
  * Name the notification channel.

#### B4. The E3 seam has no owner, conflicts with self-evolution, and H9 depends on a non-unit
* **Reviewer lens:** `zoom-out` (3), `impl-readiness` (B1), `structural` (M3, M7), `design` (N5)
* **Affected scope:** lines 8, 19, 78 (Q6), 349-359 (R1-R7), 365-371, 601 (H9), 603 (verify)
* **Evidence:**
  * Lines 8 and 349 name "Agent Link or Self Evolution" as E3's owner. Agent Link declined (`agent-link.md:49, 532-538`). Self-evolution §10 claims `src/observe/` and describes Ghost as a writer (`heron-self-evolution.md:414`), while Ghost says it "captures nothing" (19, 62).
  * R6 asks for a per-event read in the core. The vault releases fixed queries only (`heron-self-evolution.md:59, 470`).
  * In the work units, H9 depends on `E3`, which is not a unit id in any table (umbrella `heron-model-hub.md:111` says "designing", with no owner). A skein graph containing H9 or `verify` cannot resolve.
  * H9's `events_since`, `ObservedEvent` and the R2 transport are undefined.
  * Q6's fallback ("drop H9, keep looking-away") contradicts lines 250 and 371: only H9 reads looking-away.
* **Recommendation:**
  * Name self-evolution §10 as the candidate owner and drop Agent Link. Get self-evolution line 414 corrected so it no longer calls Ghost a writer.
  * Move the capture-side rules R1, R3, R4 and R5 into the E3 owner's doc. Shrink Ghost's seam to a fail-closed looking-away input (R2).
  * Remove H9 and `verify` from this skein graph, marked "deferred: re-plan when E3's doc names the interface". Fix Q6.

### 🟡 Majors

#### M1. Rank store can retire other memories, and Confirm turns tainted text into trusted standing memory
* **Lens:** `design` (M3, M4), `codebase` (M4), `comprehension` (M2)
* **Scope:** lines 53, 102-106, 164, 297, 403 (GT3), 422 (GHO-4)
* **Evidence:**
  * A save with source `observed` that matches an unconfirmed row with different text calls `supersede_memory` on that row (`src/memory.rs:305-309, 374-376, 426-428`). An injected file name could therefore retire owner-pending `auto` learnings, mail facts or Hermes proposals.
  * `memory.save(why, …)` leaves `why` (proposer `reason`, title, or ranker reason), `kind`, `tags` and `importance` unspecified (`Memory::save` at `memory.rs:291`).
  * Once the owner confirms a profile, preference or workflow row, it enters every prompt through `core()` (`memory.rs:526-531`).
  * GHO-4 checks only that confirmed facts are unchanged.
* **Recommendation:**
  * Make the store insert-only, with no merge or supersede against rows Ghost did not write.
  * Use a fixed kind that `core()` excludes even after confirmation, and a provenance label on the note.
  * Add a TTL for unconfirmed notes.
  * GHO-4 should assert that every pre-existing row is unchanged.
  * Add "owner Confirm" to GT3's residual risk.

#### M2. Rank store duplicates `reflect_if_due`, and the rung copy is false while reflect is on
* **Lens:** `zoom-out` (4), `codebase` (M3)
* **Scope:** lines 53 (G4), 85-87, 98-107, 164, 253, 270, 335, 339, 403, 422
* **Evidence:**
  * `App::reflect_if_due` (`src/app.rs:2128-2171`) already writes `observed` unconfirmed notes, gated by `cfg.agent.reflect` rather than by the rung.
  * Reflect re-renders `observed` memories into its own model prompt (`:2142`), which contradicts "never rendered" (105, 403).
  * "Off: Heron does nothing on its own" and "Suggest: … keeps nothing else" are false while reflect is on.
* **Recommendation:** either drop rank store (ranks become none, prepare, inject and act, and the store cap, its kv counter and GHO-4 go away), or specify how store and reflect interact and fix the copy.

#### M3. GHO-9 and `start_taint` pin a constant, not the mechanism
* **Lens:** `design` (M1), `codebase` (M5)
* **Scope:** lines 189-194, 304, 312, 320, 411, 427, 432
* **Evidence:**
  * Taint is an AtomicBool plus kv `tainted:{sid}`, which `Session::load` reads (`src/agent.rs:285`). Accept and `/api/chat` are separate requests, so the kv write is the entire mechanism.
  * The §4a fix is safe only because `Origin::Proactive` sets `owner_typed=false`, which keeps prompt URLs out of `seen_urls`. Otherwise `web_fetch` of a model-chosen URL is allowed under taint (`src/agent.rs:279, 696-697`, `src/permissions.rs:549`).
  * `start_taint` returns `true`, so the twin `a_ghost_run_without_forced_taint_turns_red` cannot catch a deleted `kv_set`.
* **Recommendation:**
  * Add `ghost::start_session(store, title) -> Session`, which creates the Proactive session and persists the taint.
  * GHO-9 should load the session through `Session::load` and assert three things: it is tainted, `owner_typed` is false, and a `web_fetch` of a URL in the prompt asks.
  * Add twins for `Origin::User` and for in-memory-only taint.

#### M4. The proposer model call is not skipped while looking away, paused or over budget
* **Lens:** `comprehension` (B3), `codebase` (M10), `design` (N1)
* **Scope:** lines 155-158, 258-259, 290, 366-369, 425 (GHO-7)
* **Evidence:**
  * `rank` runs after the proposer, and `admit` filters only feed events.
  * The prompt also carries memories, tasks and `ambient::describe` file names. While looking away (for example at a password prompt), these still go to the provider and spend budget.
  * The doc does not say that Off returns before the call.
* **Recommendation:**
  * `proactive_tick` returns before the proposer when the rung is Off, when looking away, when paused, or when the budget is spent, each with a fixed status code.
  * Widen GHO-6 and GHO-7 to assert "no model call".

#### M5. H1-H8 ship E3-only controls that do nothing, plus a duplicate exclusion list
* **Lens:** `zoom-out` (1, 2, 5)
* **Scope:** lines 23, 36-37, 55-56, 124-131, 154-155, 250, 273-278, 333-334, 342-343, 361-371, 511-514, 594-600
* **Evidence:**
  * AmbientFeed events carry no app (278) and `looking_away` is hard-coded false (250, 371). So `ghost_apps_allow` and `ghost_apps_deny`, the menu-bar looking-away row and GHO-6 all do nothing before E3. Showing them is the same kind of misleading copy this doc is fixing.
  * The `Feed` trait has a single implementation that does nothing, which is YAGNI.
  * `ghost_apps_deny` copies Harness2's `exclude_apps` (`heron-harness2.md:839`), which does not exist in code. That splits the secure-field rules across two places, which Alternative B itself rejects.
* **Recommendation:**
  * Move `admit`, the app lists, looking-away, the `Feed` trait and GHO-6 into the E3-bound unit.
  * Have Ghost honour E3's exclusion list instead of keeping its own.
  * Rewrite line 23 to state what ships before E3.

#### M6. The E3 seam does not reach the evidence and lull gates, and the feed types are underspecified
* **Lens:** `codebase` (M1, M2), `impl-readiness` (M4, M5, M6), `comprehension` (M6)
* **Scope:** lines 276-278, 333-334, 358, 363, 371, 503, 511-525, 595-596, 601
* **Evidence:**
  * `proactive_tick` decides "no new evidence" and "lull" from `store.observations_since` directly (`src/app.rs:2236-2252`). The prompt comes from `ambient::awareness` (`:2255, 2276`). So "H9 adds E3Feed without touching `src/app.rs`" (371) is false, and filtering through `admit` does not change what the model sees.
  * `describe` is in no unit, and the H3 and H9 checks require it.
  * `FeedEvent` has no `name` field (needed for the "bank" match), no source enum, and no `kind` field (needed for the lull check).
  * The match semantics (exact, case or prefix) and how several feeds' `looking_away` combine are undefined.
  * `excluded_app_text_never_reaches_proposer` (H4) has no feed-injection point.
  * `observations_since` also returns `chat` rows (`src/agent.rs:733`).
* **Recommendation:**
  * Give exact Rust types for `FeedEvent`, `FeedSource` and `describe`.
  * State which gates read `feeds()`.
  * Add an `App` test seam, or move the test to the E3 unit.

#### M7. The urgent safety fixes are coupled to Phase 9 and the full ladder
* **Lens:** `zoom-out` (6, 11)
* **Scope:** lines 21, 42, 177, 316-323, 387-395, 589. Umbrella `heron-model-hub.md:153`.
* **Evidence:**
  * Four of today's harms are small: the false Takeover copy, "Done for you", the `proactive_allow` one-line taint dependency, and the "Do it" gap (GT11).
  * They sit inside H4, the hardest unit, which depends on H1-H3 and is wired at Phase 9. The umbrella already calls "Do it" a standalone fix.
* **Recommendation:**
  * Phase A ships now: copy, `run_policy`/`start_session`, and accept with B1 fixed, plus GHO-1, GHO-5 and GHO-9 (2-3 units).
  * Phase B adds the ladder, quiet hours and the cap.

#### M8. `run_policy` does not deny the computer-use tools
* **Lens:** `design` (M6)
* **Scope:** lines 62, 299-308, 359 (R7), 367-369
* **Evidence:**
  * `computer_observe` is classified as a local read (`src/computer.rs:260-261, 304-305`), and rule 6b asks only for `computer_act` and `computer_open_app` (`src/permissions.rs:511`).
  * So "Ghost opens no screen" holds only by accident of the permit flow.
* **Recommendation:** deny `computer_*:*` next to `mcp__*:*`, and assert it in GHO-1 and GHO-5.

#### M9. The work-unit graph is missing edges
* **Lens:** `impl-readiness` (M1, M2), `codebase` (N5 via impl)
* **Scope:** lines 477, 589, 596, 599-601
* **Evidence:**
  * H4's scope `src/**` statically covers H9's `src/ghost/**`, and H9 depends only on E3 and H3, so the two can run at the same time.
  * Agent Link U8 (`macos/**`, `agent-link.md:714`) edits SettingsView, which H7 also edits. The order between them is only prose ("if both are approved").
* **Recommendation:**
  * H9 should depend on verify-a, or at least on H4.
  * Put Agent Link `U8` in the depends column of H7, or rely on the umbrella's Phase 9 serialisation and say so.

#### M10. H2's NaN test contradicts the rank pseudocode
* **Lens:** `impl-readiness` (M3)
* **Scope:** lines 258-265, 594
* **Evidence:** `Some(NaN) < 0.31` is false, and rules 6-7 also fail for NaN, so the pseudocode returns Inject. `nan_confidence_is_none` expects None.
* **Recommendation:** rule 3 should read "None, non-finite, or < 0.31 → None".

#### M11. The checks do not prove the stated targets
* **Lens:** `impl-readiness` (M8, M9)
* **Scope:** lines 575, 598, 602-603
* **Evidence:**
  * The H6 checks are negative greps only (`! grep -q 'startNew(); send(r.prompt)'`), which pass after any reformatting even if the fix is missing.
  * The per-file mutation targets (100% for `ladder.rs` and `run.rs`, ≥90% for `rank.rs`) are not enforced. verify runs only `--fail-under 70` across the whole branch.
* **Recommendation:**
  * Add positive greps or a DOM test for `r.session_id` and the rung label.
  * Add path-scoped testteeth runs to verify-a, or reword line 575 as a review target rather than a gate.

#### M12. The copy-fix and client scope are incomplete
* **Lens:** `codebase` (M6, M7, M11), `design` (N7)
* **Scope:** lines 66, 102, 318, 389, 406, 549, 552-564, 598, 600
* **Evidence:**
  * Still-false copy that no check covers: `assets/index.html:335, 354, 905` and Slint `ui/views/awareness.slint:108`. GT6 says "None known", which is wrong.
  * Slint's "Do it" has the same laundering (`src/bin/desktop/views_slint.rs:1597-1605`).
  * Mac `answerSuggestion` returns Void in four files.
  * Unlisted Mac files: `ContentStores.swift:124-127`, and `DisplayPreferences.swift:17-51` plus `SettingsView.swift:74` for the forced menu bar.
  * CUJ G-2 promises a Confirm button that is not on the Awareness rows (`index.html:920`).
* **Recommendation:**
  * List these files and add greps for them.
  * Exempt the security fix from the "Slint gets no new features" non-goal.
  * Choose the menu-bar mechanism.
  * Build the Confirm button, or point the CUJ at the Memories page.

#### M13. The interruption cap and rung reads race within a pass
* **Lens:** `comprehension` (M4, M5), `design` (N2, N3)
* **Scope:** lines 249, 266-268, 306-307, 369, 425-427. `src/app.rs:2209`.
* **Evidence:**
  * A pass can yield two events, both ranked against the same `interruptions_last_hour`, so the cap can be exceeded by one. When the interruption is recorded (at dispatch or when the draft is ready) is unstated.
  * The rung is read once per pass, so lowering it to Off mid-pass still starts runs.
  * What happens to parked approvals and prepared cards on downgrade is unspecified.
* **Recommendation:**
  * Record each interruption before ranking the next event.
  * Re-read the rung before each run.
  * Specify downgrade behaviour.

#### M14. The suggestion lifecycle and read-only parking are undefined
* **Lens:** `comprehension` (M1, M3, M7), `codebase` (Nit on status "done")
* **Scope:** lines 102, 107, 135, 171, 261, 300, 391-395
* **Evidence:**
  * "prepared", "offered", "declined" and "Waiting for your approval" have no state machine. It is unclear whether prepare cards count for `novel` and the backlog cap of 5, and how titles are compared.
  * The Act path still sets status `"done"` (`src/app.rs:2372`), which the web UI shows as "Review what changed" and the Mac inbox hides.
  * Whether a parked approval from an Observe draft notifies or counts toward the cap is unstated.
* **Recommendation:** add a table of suggestion states and transitions, and define the parking behaviour at Observe.

#### M15. Config keys disagree across sections
* **Lens:** `comprehension` (M8), `codebase` (M8), `structural` (N4)
* **Scope:** lines 253-254, 329-343, 483, 533, 554
* **Evidence:**
  * Line 533 says "three `ghost_*` keys", but the table lists four.
  * `ghost_max_stores_per_day` is missing from GET and POST `/api/awareness` and from Swift `GhostState`.
  * `act_bar` is not stated to be a constant.
  * The `quiet_hours` default `""` conflicts with CUJ G-5's 22:00-07:00.
  * kv `ghost:stores:<day>` is missing from the Storage NFR, and its local-or-UTC day is unstated.
* **Recommendation:** make §5, the API, Swift, the NFR and H4 agree.

#### M16. Traceability gaps, unresolved open questions, dangling references and ID collisions
* **Lens:** `structural` (M1, M2, M3, M4, M5, M6), `comprehension` (M9)
* **Scope:** lines 6, 15-23, 42, 50-58, 73-78, 145-147, 345, 349, 405-415, 427-433
* **Evidence:**
  * The "Do it" fix has no Problem bullet or goal.
  * Orphans with no goal: CUJ G-3b, G-7, §4a, §8, GT5, GT6, GT9, GT11, GHO-8 and GHO-9.
  * Q1-Q6 are "Recommended" while the body already builds on them.
  * "Umbrella fixes" (345, 349) and "M-6" (42, 409) do not resolve.
  * "G1-G9" collides with the umbrella's unit ids G0-G3.
  * G9 claims a weakened twin for every invariant, but only 3 of 9 have one.
  * Line 415 places all rows in `tests/security_invariants.rs`, but GHO-9 is a lib test.
* **Recommendation:**
  * Add a Goal → CUJ → § → GT → GHO table.
  * Mark each open question as decided at approval, or give it an owner.
  * Rename the goal IDs.
  * Fix or remove the dangling references and the twin claim.

### 🟢 Nits

| # | Finding | Lens | Lines |
|---|---|---|---|
| N1 | CHANGELOG owner conflicts (H4 vs the umbrella DOC unit). CHANGELOG.md is outside DOC's `docs/**` scope. | impl, codebase, comprehension | 569, 589 |
| N2 | The threat-model doc list stops at GT10, but GT11 exists. | impl, structural, comprehension, codebase | 568 |
| N3 | The `pub mod ghost;` pre-step has no check, and H1 re-creates `mod.rs`. | impl | 491 |
| N4 | H5's scope `tests/**` is wider than the umbrella convention (`tests/security_invariants.rs`). | impl | 597 |
| N5 | verify-a and verify run no clippy. H4 runs only `--lib` although it changes routes. | impl | 596, 602-603 |
| N6 | Swift test names use `test_snake`, while the repo uses `testCamelCase`. There are no menu-bar snapshots to re-record. `swift test list` format assumes SwiftPM 5.8+. | codebase, impl | 599-600 |
| N7 | `rank` takes 3 args at lines 158 and 256 but 2 in GHO-2. | structural | 158, 256, 420 |
| N8 | `needs_changes` is described as both existing (31) and new (68), and its default is unstated. | structural, impl | 31, 68 |
| N9 | Making Suggest louder (a notification per offer) is a new feature the silence-first goal does not need. | zoom-out | 77, 86, 175-176 |
| N10 | Source name mismatch: `observed` here vs Harness2's `observation`, which is not in OUTSIDE_SOURCES. | design | 357, 364 |
| N11 | The existing drops (title > 80, task > 4000; `app.rs:2304`) are not listed among the rank rules. Reuse `alerts::local_minutes`. | codebase | 248, 256-271 |
| N12 | Implementation detail at design level (signatures, 0.31 threshold); R7 presence is speculative. | zoom-out | 237-308, 359 |
| N13 | CUJ template applied unevenly (missing Then or What-goes-wrong; "G-3b" ID). Alternative F's label is ambiguous. Reference and heading case styles vary. | structural | 98-147, 461, 64, 130 |
| N14 | "It keeps nothing else" at Suggest is false, because suggestion rows are fed back to the proposer. Each pass raises the process-wide `origin_tainted` counter; state that cross-feature effect. | design | 86, general |

---

## Traceability matrix (finding → focus question → lenses → doc lines → code evidence)

| ID | Sev | Focus question | Lenses | Doc lines | Code / doc evidence |
|---|---|---|---|---|---|
| B1 | 🔴 | Do-it laundering; send without approval | design, codebase | 316-323, 411, 427 | `src/agents.rs:335-364`; `CoreClient.swift:144`; `src/bin/desktop/main.rs:714-715` |
| B2 | 🔴 | Ranker label vs rung | comprehension, design, zoom-out | 158-171, 207, 214, 299-302, 420 | doc-internal contradiction |
| B3 | 🔴 | Send without approval | design, comprehension | 21, 88, 166-168, 175, 389-395, 406, 408 | `src/app.rs:1308-1327, 2638-2652`; `src/telegram.rs:1286-1289` |
| B4 | 🔴 | Observation seam; H1-H8 vs E3; units runnable | zoom-out, impl, structural, design | 8, 19, 78, 349-371, 601, 603 | `heron-self-evolution.md:59, 414, 470`; `agent-link.md:49, 532-538`; `heron-model-hub.md:111` |
| M1 | 🟡 | Memory poisoning via store | design, codebase, comprehension | 53, 102-106, 164, 297, 403, 422 | `src/memory.rs:291, 305-309, 374-376, 426-428, 526-531` |
| M2 | 🟡 | Memory poisoning; seam overlap | zoom-out, codebase | 53, 85-87, 98-107, 164, 403 | `src/app.rs:2128-2171, 2142`; `src/server.rs:1686-1704` |
| M3 | 🟡 | Do-it fix soundness | design, codebase | 189-194, 304, 320, 411, 427, 432 | `src/agent.rs:279, 285, 696-697`; `src/permissions.rs:549` |
| M4 | 🟡 | Send without approval (provider call) | comprehension, codebase, design | 155-158, 290, 366-369, 425 | `src/app.rs:2236-2291` |
| M5 | 🟡 | H1-H8 vs E3; seam overlap | zoom-out | 23, 250, 273-278, 333-334, 361-371 | `heron-harness2.md:839` |
| M6 | 🟡 | Seam; units runnable | codebase, impl, comprehension | 276-278, 363, 371, 503, 511-525, 595-596 | `src/app.rs:2236-2276`; `src/agent.rs:733` |
| M7 | 🟡 | Do-it fix delivery; scope | zoom-out | 21, 42, 177, 316-323, 589 | `heron-model-hub.md:153` |
| M8 | 🟡 | Change without approval (screen read) | design | 62, 299-308, 359, 367-369 | `src/computer.rs:260-261, 304-305`; `src/permissions.rs:511` |
| M9 | 🟡 | Units runnable | impl | 477, 596, 599-601 | `agent-link.md:714` |
| M10 | 🟡 | Units runnable | impl | 258-265, 594 | doc-internal contradiction |
| M11 | 🟡 | Units runnable | impl | 575, 598, 602-603 | `assets/index.html:895` |
| M12 | 🟡 | Do-it fix coverage; copy honesty | codebase, design | 66, 102, 318, 389, 406, 549-564, 598 | `index.html:335, 354, 905, 920`; `awareness.slint:108`; `views_slint.rs:1597-1605`; `ContentStores.swift:124-127`; `DisplayPreferences.swift:17-51` |
| M13 | 🟡 | Proactive path limits | comprehension, design | 249, 266-268, 306-307, 369, 425-427 | `src/app.rs:2209` |
| M14 | 🟡 | Proactive path state | comprehension, codebase | 102, 107, 135, 171, 261, 300, 391-395 | `src/app.rs:2372`; `index.html:896` |
| M15 | 🟡 | Units runnable (consistency) | comprehension, codebase, structural | 253-254, 329-343, 483, 533, 554 | n/a |
| M16 | 🟡 | Doc completeness | structural, comprehension | 6, 15-58, 73-78, 345, 349, 405-433 | `heron-model-hub.md:66, 111, 143` |

## Checked and sound (no action)

* The GHO-3 proof in the pure functions. The label cannot loosen the ladder's own output.
* Act today: tainted Ask with a parking approver (`src/app.rs:2328-2358`, `src/permissions.rs:505, 640-658`). Under taint, conversation grants are limited to `web_search` (`src/agent.rs:389-391`).
* `core()` returns confirmed rows only. `observed` is in OUTSIDE_SOURCES and not in TRUSTED_SOURCES (`src/memory.rs:20, 49, 526-531`).
* No tool writes `proactive`, and `set_awareness` accepts only four strings (`src/server.rs:1697, 1708`).
* Nearly all of the doc's line citations into `src/`, `assets/` and `macos/` are accurate, per the codebase lens's list. The H4 and H6 negative greps fail on today's `main`, as intended.
