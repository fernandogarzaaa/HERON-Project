Status: resolved

# Goldfish Annotated Review Report

**Target:** `docs/designs/heron-self-evolution.md` (full file, revision 2)
**Date:** 2026-12-18. **Base:** `main` = `d6ce86d0`.

**How the review ran.** Stages 5, 6, 7 and 9 ran in parallel as fresh Goldfish reviewers (zoom-out, comprehension, design critic, implementation readiness, codebase details), each given only the doc, its persona and standard, and the repository. Stage 8, the structural and style reviewers and the re-audit were skipped for time. Two reviewers from an earlier interrupted run (codebase details, implementation readiness) were relayed by the coordinator and merged; duplicates are folded. The resolve gate ran as auto-accept under the task's instruction. Findings were advisory; the owner's fixed decisions (card as the only gate, PR-first, ADAM only proposes, no self-install, no second certificate, no learned grants, E3 gated on A1 and the privacy floor, D2, no mutation gate) were not reopened. The SI-9 naming finding was verified in code (`src/mcp.rs:232-233` builds `mcp__<server>__<tool>`; `src/app.rs:802-811` attaches every `[mcp.servers]` entry with `owner_trusted` from `caller_is_pinned`).

**Totals:** 7 reviewer reports, about 95 raw findings, 52 after de-duplication. **Fixed: 46. Contested or dismissed: 6.** The doc was rewritten in place; work units went from 36 to 37.

## Fixed (PROPOSE FIX, applied)

| # | Sev | Finding (reviewers) | Fix |
|---|---|---|---|
| 1 | High | The card gate is new code: cards accept only `run` kinds, `accept` sets status only, `add_card` hardcodes `origin`, no `result` column (zoom-out, codebase x2, IR) | New §5b: `origin` and `result` columns, class `act`, one dispatch `server::cards::act`, idempotent clicks, named actions; new unit SE2a |
| 2 | High | Heron's own shell or HTTP tools could call the accept route with the API token; G3 overclaimed (design) | §5b and SI-10: shell and repair profiles deny `cfg.home`, web tools refuse loopback, twin; G3 reworded; residual tied to umbrella D2 |
| 3 | High | SI-9 compares bare names; MCP tools register as `mcp__<server>__<tool>`; listing adam-mcp in `[mcp.servers]` registers accept; taint follows `[mcp] trusted` (codebase x2) | SI-9 checks the suffix after the last `__`; `attach` drops CORE_ONLY names on any server; ADAM output always untrusted; twin uses `mcp__adam__adam_accept_mutation` |
| 4 | High | `attach` cannot register a subset; one process must own the ADAM child (codebase) | `attach_filtered`; ADAM runs only in the API process with its own daily poll; pin, timeout, restart stated; AD1 scope `src/**` |
| 5 | High | The token can push to `main` and merge; "never pushes to main" is enforced only by Heron's code; verification line wrong (design) | `main` ruleset required before **Propose code fixes**; checked on token save; publish uses ref and draft-PR endpoints only; hand check fixed |
| 6 | High | AD1/H10 scopes too narrow; module lines missing (IR x2) | SE0 adds all module stubs and config; AD1 and H10w scopes widened |
| 7 | High | `sandbox-skip.txt` has no owner; SE8s check vacuous; full suite in Seatbelt repeats CI (IR, zoom-out) | Local check 3 (full suite) dropped; SE8s and the skip list removed; hand check after SE8w |
| 8 | High | Mac app has no cards list (codebase x2) | FX-U08 gate on SE5; SE5 builds `act` card views; "existing" dropped |
| 9 | High | Selfevo/ADAM cards share proactive caps, learning and `never` rules (codebase x2) | Filtered to `origin = 'proactive'`; test `selfevo_cards_do_not_count_against_proactive_caps` |
| 10 | Med | `core()` loads confirmed outside-source memories without setting `influenced` (design, codebase) | `core()` stops loading `OUTSIDE_SOURCES` memories; E3 uses new source `captured` so Forget does not hit working-folder `observed` |
| 11 | Med | D2 carve-out not placed in the rule table; tainted task rows launder taint (design) | Row 6-D2 in the table; marked task rows set `influenced` (U04 marks them) |
| 12 | Med | Rule table misses 4c and the egress gate; line numbers (comprehension, codebase) | Table updated, lines re-grepped |
| 13 | Med | Repair cost unbounded; same cluster repaired every cycle (design) | Step and token caps; clusters with a card in the last 30 days skipped; tests |
| 14 | Med | NFR privacy and reversibility overclaim (design) | Rewritten to state what goes to the provider and what persists on GitHub |
| 15 | Med | "Session" undefined; CUJ 2 could be noise in one chat (design) | Session defined; noise = one session on one day; CUJ 2 uses three chats |
| 16 | Med | G8 not falsifiable (design) | Baseline at least 7 days, measured after the first release with a merged fix, proposed targets; repeat approvals tracked only |
| 17 | Med | ADAM has no problem or goal; CUJ 6 depends on OQ1 (design, late IR) | Problem bullet and G10; Graph 5 gated on `ADAM-OQ1: yes` |
| 18 | Med | Block list stale on day one and too heavy for a label (zoom-out, codebase) | Short fixed allow set; everything else labelled; K1/K5, freshness test and SI-5 dropped; Alternative C records why |
| 19 | Med | `selfevo_proposals` duplicates the card and lacks `pr_url` (zoom-out, comprehension, codebase) | Table dropped; `card_id` and `pr_url` on `selfevo_cycles`; Alternative I |
| 20 | Med | Tightening proposals have no producer, yet drive a harness rewrite; `policy_sweep` drops `Surface` (zoom-out, codebase) | Tightening and workflow proposals moved to Non-Goals; `policy_sweep` move dropped; SE3 uses the existing harness |
| 21 | Med | Provider switching belongs to the model hub; SE14b conflicts with C1.P7 (zoom-out, IR) | Switching removed; Graph 3 keeps lines and warnings; SI-6 dropped |
| 22 | Med | `HERON_COMMIT` is never set; loop guard needs a tool-to-file map (codebase, zoom-out) | SE0b sets it in `build-app.sh`; loop guard = commit `unknown` or not on `main` |
| 23 | Med | Capture points: `in_run` generic, LLM paths have no session (codebase) | `in_run_result`; `current_run()` task-local; `budget_stop` kind |
| 24 | Med | Run records are capped kv blobs (codebase) | `selfevo_run_counts` table |
| 25 | Med | Schemas missing: `approval_answers`, provenance storage, `lessons` keys (comprehension, codebase, late IR) | All given; `message_provenance` table |
| 26 | Med | `is_repeat_approval` and "high-risk" undefined (comprehension, late IR) | Rule and effect list given |
| 27 | Med | Error classes undefined (comprehension) | `ErrorClass` as `anyhow` context, tagging rules |
| 28 | Med | Daily lesson job vs cycle not reconciled; "days" undefined (comprehension, late IR) | Graph 1 lesson job, replaced by the cycle; one lesson per cluster; days defined |
| 29 | Med | Scheduler location wrong; "run active" needs `ServerState.running`; budget check incomplete (codebase) | `selfevo_tick` in `scheduler_loop`, `App.runs`, `card_tick` skip chain, `spend_background` |
| 30 | Med | `ToolCtx.repair_profile` breaks 48 struct literals (codebase) | Task-local `selfevo::REPAIR` instead |
| 31 | Med | Capability lines arrive only in Graph 3 (codebase x2) | `selfevo` lines in SE2b (Graph 1); provider lines in SE14a |
| 32 | Med | `open_pr` trusts stored `push_allowed` (late IR) | Recomputed at click on the rendered body; test |
| 33 | Med | Publishing mechanism, repo source, Keychain names, token route undefined (late IR) | Git Data API, `selfevo.repo`, service and account, guarded route |
| 34 | Med | E3: OQ4/OQ5 must be settled first; key holder; View day vs routes (late IR) | `E3-DECISIONS` gate line; who holds what stated |
| 35 | Med | Privacy floor tests not one per item; H10 greps only A1; Graph 4 no verify (IR, late IR) | One named test per item, checked one by one; three gate greps; verify-4 |
| 36 | Med | H10 could run before the lanes exist (IR) | H10 depends on verify-2 |
| 37 | Med | AD2 needs the cycle and the dispatch (IR) | Daily poller of its own; dispatch from SE2a |
| 38 | Med | Verify rows: no result-file test, not host, verify-1 skips eval tests (IR, late IR) | `test -s graphN.txt`, (host), eval step added |
| 39 | Med | SE4/SE6a run genesis in non-host nodes; missing `__init__.py` (IR) | Marked (host); `__init__.py` named |
| 40 | Med | SE4c grep vacuous; SE6c misses the subcommand and its dependency (IR) | Exact grep; SE6c depends on SE9w and greps `check-labels` |
| 41 | Med | SI twins not named (IR) | Every SI row names its twin; checks require them |
| 42 | Med | `failure_record_has_no_free_text` vacuous in SE0 (IR) | Moved to SE2b |
| 43 | Low | Journal handler is new, not a rename (zoom-out, codebase) | Stated |
| 44 | Low | Leftover grants and "gate" text; duplicate Definitions; typo; Q3 keystrokes; digest "no action" vs Start (codebase, late IR, design) | Removed or fixed; Start is a card |
| 45 | Low | Undefined outside identifiers (comprehension, zoom-out) | "Terms from other docs" header line with links |
| 46 | Low | Clippy missing in several checks; Swift count greps (IR) | Clippy added; Swift names checked one by one |

## Contested or dismissed

| # | Finding | Reason |
|---|---|---|
| C1 | Defer Graph 5 entirely (design) | The owner asked for ADAM (item 7). Kept, gated on OQ1. |
| C2 | Per-card nonce held only by the Mac app (design) | A new auth design outside this doc; the residual is umbrella D2's open question. Concrete tool-side assertions added instead. |
| C3 | Move `args_shape` and K6 token lists out of the doc (zoom-out, altitude) | They are what reviewers and implementers need to keep the "no free text" and K6 rules exact. Kept. |
| C4 | Remove the `heron selfevo eval` subcommand (none raised; checked) | Needed by the genesis verifier. Kept. |
| C5 | The worktree has no `.git`, so commit claims are unverified (codebase) | Noted; the coordinator confirmed hashes separately. No change. |
| C6 | Show "would be allowed now" on old asks (none) | n/a; recorded here only to note no overlap with small-features F04. |

## Work units judged not ready

* **SE0** waits for the coordinator's `STEPS: v15 reserved for SE0` line.
* **SE3** waits for `U04: merged`; **SE5** for `FX-U08: merged`.
* **Graph 3** waits for C1.P5.
* **Graph 4** (H10 onward) waits for three owner or external facts: `A1`, `PRIVACY-FLOOR`, `E3-DECISIONS` (OQ4, OQ5).
* **Graph 5** (AD1 onward) waits for `ADAM-OQ1: yes` (OQ1).


## Second pass (2026-12-18)

The late finding re-checked: "The ADAM model-acceptance check compares bare tool names, but MCP tools register as `mcp__<server>__<tool>`." It was already fixed by ledger row #3. SI-9 checks the name after the last `__` (line 376). The twin uses `mcp__adam__adam_accept_mutation`, and AD3 checks it.

No other change in this pass. The program doc's unit count for this doc is 45 (it said 44).
