# Goldfish Review Report (consolidated)

**Target:** `docs/designs/heron-model-hub.md` (lines 1-179, whole file; umbrella over C1-C6)
**Date:** 2026-12-10
**Reviewers (Goldfish, fresh context):** zoom-out (ZO), comprehension (CO), design critic (DC), structural incl. style (ST), implementation readiness (IR), codebase details (CB)
**Focus:** consistency across the seven docs; whether "Owner choices vs. invariants" states each collision honestly; whether the build order and Work units can be run.

Paths: `hub` = `docs/designs/heron-model-hub.md`. Child docs are in `docs/designs/`: C1 `heron-providers.md`, C2 `heron-borrowed-cli-login.md`, C3 `heron-bots.md`, C4 `heron-artifacts.md`, C5 `heron-marketplaces-and-plugins.md`, C6 `heron-ghost.md`.

**Totals:** 🔴 5 Blocker, 🟡 17 Major, 🟢 16 Nit.

**Verdict:** not ready to approve. The four-concept shape, the single metered choke point, the C2 B0 go/no-go gate and kv `agent_profiles` all hold up, and the feature numbers, invariant prefixes and E1-E6 meanings are consistent across the seven docs (ST). There are two kinds of problem:
- The table the owner signs understates what each row gives up, and it leaves out at least three collisions.
- The umbrella's own Work units cannot run as skein nodes: two checks pass without doing anything, HUB has the wrong scope and a dependency that may never be met, and the phase order contradicts C1's dependency edges.

The synthesizer spot-checked these claims in the repo:
- `util::tests::redacts_secrets` is the only redaction test (`src/util.rs:158`).
- `STEPS` is in `src/store.rs:273`.
- C5:361 lists PLG-1, 2, 3, 4, 11 and HUB-3.
- C3:443 still says C1 "is not written yet".
- C1:325 allows tainted background work to go to the owner's named provider.

---

## Prioritized Findings

### 🔴 B1. X1 hides the accepted risk that C5 itself records - Severity: Blocker
* **Reviewer Lens:** ZO, DC, CO, ST
* **Affected Scope:** hub:23 (X1, columns "Narrowest mechanism" and "What remains given up")
* **Discrepancy Description:**
  * **The risk.** The row presents in-process QuickJS as "full access to the plugin API, not to the process". It says an ACCEPTED_RISKS entry is needed only for native plugins (Alternative B). But C5 R1 and its draft entry for Alternative A (C5:319, :391, :452) say a QuickJS-NG memory-safety bug gives native code execution in Heron's process, which is Alternative B's position. That reaches the loopback token, every Keychain secret, borrowed X2 tokens held in memory (C2:30) and the taint cell.
  * **Wrong invariant list.** The row says B breaks "PLG-1 to PLG-3". C5:361 says PLG-1, 2, 3, 4, 11 and HUB-3, and that every harness row becomes vacuous for plugin actions.
  * **Missing option.** The row omits Alternative C, the out-of-process seatbelted child (C5 OQ1, :76).
  * **Wrong guard.** It calls install and enable "desktop-only Privileged actions". C5:278 and R7 (:397) build them as loopback, token-gated owner-click routes that any token holder can reach.
* **Rationale & Recommendation:** The owner signs this row, so an understatement here makes the approval uninformed. Rewrite the given-up cell:
  * "In-process QuickJS still needs an accepted risk: an engine bug equals Alternative B, including X2 tokens."
  * Copy C5:361's invariant list.
  * Offer the choice of A, B or C.
  * Replace "desktop-only Privileged" with what is actually built.

### 🔴 B2. G1 and G3 checks pass without the unit being built - Severity: Blocker
* **Reviewer Lens:** IR, CB
* **Affected Scope:** hub:162 (G1), hub:163 (G3)
* **Discrepancy Description:**
  * **G3.** `cargo test --locked --lib util::redact` is a substring filter. The only redaction test is `util::tests::redacts_secrets` (`src/util.rs:158`), whose path does not contain `util::redact`. Zero tests run and the check exits 0. The prefix list ends in "…" and depends on C1's registry, which C1 P2 builds after G3.
  * **G1.** `cargo test --lib config::` matches the existing `config::tests::*` (`src/config.rs:1615`) and is green today. `vault_only_secret_checked` already exists (`src/config.rs:960`). The new accessor for `provider_key:{id}` is not named. G1 also overlaps C1 P3 (C1:404), which owns `provider_key_never_read_from_secrets_json`.
* **Rationale & Recommendation:** A skein node would flip to done with no work. Do the following:
  * Name the new tests and append `bash eval/require-tests.sh --lib -- <names>`, the pattern every child doc uses.
  * Write out the full prefix list and the JWT pattern.
  * Name G1's accessor and its signature.
  * State how G1 and P3 split the work, or merge G1 into P3.

### 🔴 B3. HUB unit: wrong scope, test claimed by two units, checks pass with zero tests, missing and unreachable dependencies - Severity: Blocker
* **Reviewer Lens:** IR, CB, ZO, ST, CO
* **Affected Scope:** hub:66, :135, :164
* **Discrepancy Description:**
  * **Scope.** The scope is `tests/security_invariants.rs`, but the unit must add `server::OWNER_ONLY_ROUTES` to `src/server.rs` (hub:66).
  * **HUB-1 test has two owners.** The HUB-1 test `llm::tests::every_provider_call_is_metered` lives in `src/llm.rs` and is already built and checked by C1 P4 as PRV-4 (C1:336, :405).
  * **Checks pass with zero tests.** Both cargo filters exit 0 when no test matches. No `require-tests` guard is used, and the weakened twins that hub:90 requires are not named.
  * **Unreachable dependency.** HUB depends on C2 B3. B3 depends on B1, whose check requires `Owner: GO` (C2:352, :355). If the owner answers NO-GO for both CLIs, which hub:24 and :146 allow, HUB, the HUB invariants and VERIFY can never start.
  * **Missing dependencies.** HUB depends on C1 P4, but C1's routes come in P7. It also lacks:
    * C3 B9 (`/api/agents` grants);
    * C3 B13 (`Surface::BotCall`, C3:561);
    * C5 M11 (`Surface::PluginHost`, C5:483);
    * C6 H4 (`POST /api/awareness`, C6:596) and C6 H5.
  * **No child appends to the list.** No child doc mentions `OWNER_ONLY_ROUTES`, so units that add routes later never add to it.
* **Rationale & Recommendation:**
  * Split the unit: one `src/server.rs` unit (or HUB-a) that adds the list, and HUB in the tests file only.
  * State that HUB-1 is "owned by C1 P4 (PRV-4); HUB re-runs it".
  * Add `require-tests` guards and name the twins.
  * Make the C2 edge conditional ("C2 B3 unless B0b is NO-GO for both"), following C2:360's "B7 if any adapter landed".
  * Add the missing dependencies.
  * Add one sentence telling every route-adding unit to append to `OWNER_ONLY_ROUTES`.

### 🔴 B4. HUB-3 cannot be tested as written, and its route list is incomplete - Severity: Blocker
* **Reviewer Lens:** IR, DC, ZO, CB, ST
* **Affected Scope:** hub:66 (glossary "Approval path"), hub:137 (HUB-3)
* **Discrepancy Description:**
  * **No caller to refuse.** Routes check only loopback plus the token (`src/server.rs:165-177`). No production code can identify "a plugin host", "an artifact page" or "a tainted run" as an HTTP caller. Those actors are kept out structurally.
  * **No classifier.** "Every route that grants tools, trust, mode or keys is in that list" has nothing behind it, and axum routes are not introspectable. The glossary list also includes "every holder of `x-heron-token`", which is not a route.
  * **Routes missing from the list:**
    * C1's `/api/provider-keys/*` and `POST /api/models` (C1:289-301 says they "join the umbrella's approval-path list");
    * `/agents/{id}` (`server.rs:217`) and `/mcp/{name}/enabled` (`:233`);
    * `/tools/{name}`, `/telegram`, `/connectors/custom/{id}/api-key`, `/oauth/{provider}/start`, `/providers/{id}/accept-version`, `/risk-notice`, `/hermes/accept`, `/suggestions/{id}`, `/persona`, `/schedules`, `/hooks`.
* **Rationale & Recommendation:** An implementer would have to make design decisions here, which breaks the zero-decision rule. Restate HUB-3 as two checks:
  * (a) no built-in tool, served MCP tool, Telegram command or `plugins::host_functions` entry reaches a route in `OWNER_ONLY_ROUTES`;
  * (b) every route registered in `build_router` is classified as owner-only or ordinary, so an unclassified route fails the test.

  Register owner-only routes through one helper that reuses `local_connector_admin` (`server.rs:1768`), and fold C1's `provider_admin` into it. Seed the list with the routes above.

### 🔴 B5. The build order cannot be run: phases contradict the dependency edges, and several dependencies are not units - Severity: Blocker
* **Reviewer Lens:** IR, ST, CO
* **Affected Scope:** hub:141-153, :165-166
* **Discrepancy Description:**
  * **Phase 1 needs a Phase 2 unit.** Phase 1 lists C1 P4 and P7, and both depend on P6 (C1:405, :408). P6 is in Phase 2. The note "(P4 also needs P6)" covers only P4.
  * **"One at a time" is not encoded as edges.** Line 141 serialises five files, but skein runs on depends-on edges. C1 P7, C2 B3 and C3 B12 (`src/**`) have no edges between them, and neither do G1, P3, M8 and C2 B3 (`config.rs`).
  * **The serialised-file list is incomplete.** It leaves out `src/app.rs` (C3 B6, C5 M10, C6 H4, C1 P7; C5 R9 at :399 relies on the umbrella for this), `src/mcp.rs` (C3 B3, C5 M9), `src/lib.rs` and `tests/security_invariants.rs` (about 10 units).
  * **Dependencies that are not units:**
    * DOC's "owner approval";
    * VERIFY's "every leaf unit in all docs";
    * C1 P1's "OQ2 reservation recorded" (C1:402);
    * Phase 3's "after auto-router R1, or fallback";
    * external E4-E6.
  * **Units with no phase:** DOC; the per-doc verify units C1 P11, C2 V, C3 B20, C6 verify-a/verify; and C2 B2a/B2b. Phase 2b's "by result" is not spelled out.
* **Rationale & Recommendation:** The Work units must become skein nodes, and these gaps make that impossible.
  * Move P6 into Phase 1.
  * Add explicit serialising edges, or state that every `src/**` unit runs alone, and complete the file list.
  * Give each external or human gate a needs-human unit with a grep check.
  * Place DOC and every verify unit in a phase.
  * Spell out which C2 units run for GO, STATUS-ONLY and NO-GO.

### 🟡 M1. X3 overstates the origin and leaves out exfiltration residuals - Severity: Major
* **Reviewer Lens:** ZO, DC, CO, ST
* **Affected Scope:** hub:25
* **Discrepancy Description:**
  * **Origin.** The row calls the scheme "an opaque origin". C4 says "Either origin is fine", and opacity comes only from the optional CSP `sandbox` directive, which the design does not rely on (C4:68, :76).
  * **Residuals left out:**
    * R6: a script-built link carries page data out once the owner confirms "Open in browser" (C4:392);
    * R3: possible WebRTC exfiltration, pending check P4 (C4:389);
    * P5/R4: possible DNS-prefetch leak (C4:80).
  * **Scope narrowing not stated.** The web UI does not render artifacts this round (C4:20, :55), which narrows "scripts from the start".
* **Rationale & Recommendation:**
  * Drop "opaque" and say "a separate origin, never the core's".
  * List R6, and R3/P5 as pending, saying they become accepted risks if P4/P5 fail.
  * Add "Mac app only; the web UI shows source and download only".

### 🟡 M2. Collisions missing from the table: GF4, tainted task-kind routing, and token holders - Severity: Major
* **Reviewer Lens:** ZO, DC
* **Affected Scope:** hub:17-27, :84, :165
* **Discrepancy Description:**
  * **(a) GF4.** GF4 (`heron-v1-features.md:136`) forbids features that need a new accepted risk. This round adds at least two (X1-A, X2), and GF4 appears only as "GF4 exception" inside the DOC unit's prose.
  * **(b) Tainted routing.** C1 routes the `summarise` and `background` task kinds to an owner-named provider, and tainted work goes there without asking (C1:262, :269, :325). That contradicts hub:84 ("a tainted run asks every time").
  * **(c) Token holders.** The new routes (`/api/plugins/*`, `/api/borrowed/*`, `/api/agents` grants) widen what any local `x-heron-token` holder can do. C3 T12 points to "umbrella X1" for this, but X1 does not cover it.
* **Rationale & Recommendation:**
  * Add GF4 as row X0, or as a sentence above the table.
  * Add an X4 row for task-kind routing, or gate it through `calls::call_effect`, and narrow line 84 to "a bot Call".
  * Add a residual for token holders and fix C3's cross-reference.

### 🟡 M3. X1 does not treat plugin scripts as a taint source - Severity: Major
* **Reviewer Lens:** DC
* **Affected Scope:** hub:23; C5:259-276, :335
* **Discrepancy Description:**
  * **No starting taint.** Host calls inherit the calling run's taint (`src/permissions.rs:505`). In an untainted Auto or Yolo run, a script that declares ExternalWrite gets Allow. C5 starts event hooks tainted (C5:276) but not tool invocations.
  * **Taint laundering.** `heron.callTool("web_search")` output does not taint the run before the script's next host call. Taint is set only in the agent loop (`src/agent.rs:1044-1053`). PLG-4 covers only fetch and kv.
* **Rationale & Recommendation:**
  * Start every plugin invocation tainted unless the plugin is trusted.
  * Make an inner `untrusted_output()` set the taint cell immediately.
  * Add a PLG invariant with a weakened twin.
  * Say in X1 that within its declared classes a plugin acts with the owner's mode.

### 🟡 M4. X2's residuals are incomplete - Severity: Major
* **Reviewer Lens:** ZO, DC
* **Affected Scope:** hub:24, :43
* **Discrepancy Description:** The row leaves out three things:
  * the standing Keychain "Always Allow" grant, which outlives a revoke (C2 T9, :219; OQ2 :71);
  * token copies in TLS buffers and core dumps (C2 T3, :213);
  * exposure to an X1-A engine escape.

  F3 also says "per-CLI", but C2 covers only Codex and Claude Code on macOS (C2:20).
* **Rationale & Recommendation:** Add these three clauses to the given-up cell, and qualify F3.

### 🟡 M5. HUB-1 and the "metered wrapper" claim go beyond the code - Severity: Major
* **Reviewer Lens:** CB, DC
* **Affected Scope:** hub:83, :135
* **Discrepancy Description:**
  * **CLI calls.** An egress row is written only for provider ids starting with `http:` (`src/llm.rs:489`). CLI providers return bare ids (`src/cli_llm.rs:2339-2342`), so HUB-1 would fail today for CLI calls.
  * **Embeddings.** `embed` (`src/llm.rs:496-502`) writes no usage or egress row.
  * **Exemptions and error paths.** `demo` is exempt, and failed sends write nothing.
  * **Granularity.** Usage is a per-day upsert keyed by (day, model), so "a request without a usage row" cannot be tested per request.
  * **"Every" is unproven.** One wrapper test cannot show that new adapters (C2 `anthropic_oauth`) don't bypass the wrapper.
* **Rationale & Recommendation:**
  * State these limits in HUB-1, or close them in a unit.
  * Add a structural guard: only the pool constructs clients, plus a test or grep that fails on any other concrete `chat` call.

### 🟡 M6. The size estimate is about 50% low - Severity: Major
* **Reviewer Lens:** ZO, ST, CO
* **Affected Scope:** hub:15
* **Discrepancy Description:** The doc says "about 45-55 units" and "first slice about 15". The child tables add up to about 75 units, or 81-82 with the umbrella's 6:

  | Doc | Units |
  |---|---|
  | C1 | 12 |
  | C2 | 10-11 |
  | C3 | 20 |
  | C4 | 8 |
  | C5 | 14 |
  | C6 | 11 |

  The first slice (C1 + C3 B1-B15) is 27.
* **Rationale & Recommendation:** Recompute both numbers from the tables. The real size supports splitting delivery (see M17).

### 🟡 M7. Unit ids collide across docs, and "B0" is not a unit - Severity: Major
* **Reviewer Lens:** CO, ST, ZO
* **Affected Scope:** hub:24, :43, :96, :143, :146, :125
* **Discrepancy Description:**
  * **B ids.** C2 and C3 both use B1-B7. hub:143 "C3 B1-B7" and hub:146 "C2 B1-B7" name different work.
  * **P1.** P1 is a C1 unit and also a C4 prototype check.
  * **G ids.** The umbrella's G0/G1/G3 clash with C2's G1-G5 and C6's G1-G7 goals. C2 B0a/B1 depend on "G3" while C2 has its own goal G3.
  * **"B0".** "B0" (hub:24, :43, :96) is not a unit. C2 has B0a and B0b, and B0b is the GO gate.
* **Rationale & Recommendation:**
  * Require doc-qualified ids (`C2.B3`) and state the rule next to hub:129, or rename the colliding ids. C1 already uses PG* for its goals.
  * Write "C2 B0b" wherever the gate is meant.

### 🟡 M8. The "Model ref" glossary entry contradicts C1 - Severity: Major
* **Reviewer Lens:** ST
* **Affected Scope:** hub:59
* **Discrepancy Description:** The entry says a model ref "replaces the bare model string in `ChatRequest.model` and `Agent.model_pin`". C1 keeps job pins bare (Non-Goal C1:63; PRV-5 C1:337; P12 C1:411) and rejects a `ModelRef` type in `ChatRequest` (C1:345).
* **Rationale & Recommendation:** Say that refs are text parsed by `ModelRef::parse` and used in routing and `BotProfile.model`, and that job pins stay bare.

### 🟡 M9. `effective_scope` does not exist in C3 - Severity: Major
* **Reviewer Lens:** ST, ZO, CO
* **Affected Scope:** hub:61, :79-80 (and hub:126 uses C3's real names)
* **Discrepancy Description:** C3 computes scope with:
  * `bots::allowed_tools`
  * `Narrowing::meet`
  * `agents::narrowing_for_stack`
  * `calls::call_narrowing`

  (C3:33, :186, :281, :495). It mentions `effective_scope` only as a heron-parity concept (C3:8).
* **Rationale & Recommendation:** Name C3's functions, or have C3 define `effective_scope`.

### 🟡 M10. No child doc adds `Surface::Ghost` - Severity: Major
* **Reviewer Lens:** ST, IR, ZO
* **Affected Scope:** hub:126
* **Discrepancy Description:** C3 adds `BotCall` (B13) and C5 adds `PluginHost` (M11). C6 adds only a "Ghost per-feature table" (C6:415, :545, H5 :597). C6:415 also says G0 creates that table, which G0 cannot do because `heron::ghost` does not exist in Phase 0.
* **Rationale & Recommendation:** Assign `Surface::Ghost` to C6 H5, or drop it from the row. Change C6:415 to "C6 adds".

### 🟡 M11. C3 is stale about C1 and depends on the wrong C1 unit - Severity: Major
* **Reviewer Lens:** CO, ST
* **Affected Scope:** C3:443, :545, :558 (breaks the umbrella's dependency graph)
* **Discrepancy Description:** C3 says `heron-providers.md` "is not written yet" and that C1 ids are "assumed". C3 B10 depends on "C1.P5 (provider/model routes)". In C1, P5 is `usage::provider_summary`; the routes are P7 (C1:406-408).
* **Rationale & Recommendation:** Change B10's dependency to C1 P7 and delete the "assumed" paragraph. The umbrella should state that child docs use C1's real ids.

### 🟡 M12. The usage table and `STEPS` are in a different file, and the schema change is bigger than stated - Severity: Major
* **Reviewer Lens:** CB, CO
* **Affected Scope:** hub:124
* **Discrepancy Description:**
  * `STEPS` is at `src/store.rs:273`, and the `usage` table is created at `src/store.rs:625`, not in `src/usage.rs`.
  * The table is `PRIMARY KEY(day, model)`. Adding `provider` and `run_id` means changing the key and rebuilding the table, and the schema test at `store.rs:3006` must change too.
  * C1 P1 is also not "schema-only": it adds `record_usage_for` and `usage_per_provider` (C1:402).
* **Rationale & Recommendation:** Point the row at `src/store.rs` plus `src/usage.rs`, state that the primary key changes, and drop "schema-only".

### 🟡 M13. G2 has no Work units row - Severity: Major
* **Reviewer Lens:** IR, CO, ZO
* **Affected Scope:** hub:45, :143, :159-166
* **Discrepancy Description:** F5 and Phase 0 depend on "G2", but no row defines it, so a skein edge to G2 cannot resolve.
* **Rationale & Recommendation:** Add a milestone row (depends on C3 B7, same check), or replace every "G2" with "C3 B7".

### 🟡 M14. DOC is not a runnable unit, and part of it changes shipped behaviour - Severity: Major
* **Reviewer Lens:** IR, ST, ZO
* **Affected Scope:** hub:165
* **Discrepancy Description:**
  * **Dependency.** "Owner approval" is not a unit id.
  * **Check.** `grep -q 'X1'` passes on any "X1" text and checks 2 of the 5 target files.
  * **`docs/ACCEPTED_RISKS.md` is not just a doc:**
    * it is compiled into the binary (`src/risk_notice.rs:9`);
    * its `Version:` line controls whether users see the notice again (`risk_notice.rs:14-48`);
    * entries use `## R-n:` headings, asserted at `risk_notice.rs:112`, not X1-X3;
    * entries need an owner-signed "Status: Accepted" line, which an agent cannot sign;
    * writing them before C2/C4/C5 ship shows users risks for features that don't exist.
  * **Missing amendments.** The list omits `heron-v1-features.md:136` (GF4) and `docs/connector-platform.md:22` (C5:444-456).
  * **CHANGELOG.** C6:589 assigns the CHANGELOG line to DOC, but `CHANGELOG.md` is outside `docs/**`.
* **Rationale & Recommendation:**
  * Split the ACCEPTED_RISKS edit into its own unit, gated on the ship units and an owner sign-off, with R-ids and a Version bump. Check it with `cargo test --lib risk_notice::` plus a heading grep.
  * List every amendment the child docs request, with a specific grep for each.
  * Make the X3 entry conditional on P4/P5.

### 🟡 M15. VERIFY's dependencies cannot resolve, and its check is weaker than the child docs' verify units - Severity: Major
* **Reviewer Lens:** IR
* **Affected Scope:** hub:166
* **Discrepancy Description:**
  * "Every leaf unit in all docs" includes conditional and needs-human units, so the node may never become ready.
  * The check omits clippy and the Swift build and tests that P11, C2 V, C3 B20 and A8 run.
  * The separate `--test security_invariants` run is redundant after `cargo test`.
* **Rationale & Recommendation:**
  * Depend on the per-doc verify units plus HUB and DOC.
  * Add `cargo clippy --locked --all-targets -- -D warnings && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac`.

### 🟡 M16. G0's check proves almost nothing, and child docs depend on a layout G0 never defines - Severity: Major
* **Reviewer Lens:** IR, CB, CO, ZO, ST
* **Affected Scope:** hub:125, :161
* **Discrepancy Description:**
  * **Weak check.** `! grep -q '624'` passes if the assertion at `tests/security_invariants.rs:152` is simply deleted, and fails on any unrelated "624" (for example 1624).
  * **Unchecked deliverables.** Nothing checks the sweep helper, the per-feature tables or the weakened twins.
  * **Undefined layout.** C1:329, C2:313, C3:407 and C6:415 all build on "G0's per-feature table module", which is undefined. "Module" also clashes with the single-file scope.
* **Rationale & Recommendation:**
  * Specify the helper's signature, the table type, and whether tables are inline `mod` blocks.
  * Name G0's tests and guard them with `require-tests`.
  * Grep for the assertion pattern, not the bare number.

### 🟡 M17. The umbrella has no Risks & Mitigations section, and the plugin script runtime is bundled with the rest of Phase 7 - Severity: Major
* **Reviewer Lens:** ST, DC, CB (standard); ZO (YAGNI)
* **Affected Scope:** whole doc; hub:50, :151
* **Discrepancy Description:**
  * **Missing section.** The feature-spec standard requires a Risks section. Risks that span docs are stated nowhere:
    * the `STEPS` number clash;
    * E3 has no owner;
    * the auto-router may be rejected;
    * conflicts on shared files;
    * id collisions;
    * the X1×X2 blast radius.
  * **Bundled runtime.** Phase 7 runs C5 M1-M14 as one block. C5:22 says the MCP half can ship first, and plugins that only carry data need no runtime. The script runtime alone creates X1.
* **Rationale & Recommendation:**
  * Add a short hub Risks section.
  * Consider splitting Phase 7 into 7a (MCP), 7b (data-only plugins) and 7c (script runtime, separate approval). This would take X1 out of the first delivery. It is an owner product call.

### 🟢 Nits
| # | Nit | Lens | Where |
|---|---|---|---|
| N1 | F6 says the owner can @mention a bot and the call shows as a card; the glossary says an @mention "is not a call". C3 §4.7 (C3:321-330) separates a leading @Name (switches the thread) from a mention inside the text (a call). Align F6 and the "Call" entry. | CO, CB | hub:46, :62 |
| N2 | `route_chat` opens a new linked thread (`session_from:`), not "switches the conversation's bot" (`src/agents.rs:353-358`). | CB | hub:62 |
| N3 | The "Ghost rung" glossary entry omits Off (C6:29). F11 says "quiet-unless-it-matters"; C6 says "silence-first". | CO, ST | hub:51, :70 |
| N4 | C5:299, C6:349 and C3:383 cite an "Umbrella fixes" section that doesn't exist. | CO, ST | child refs |
| N5 | The AR row has "In Review" in the Owner column. The Features table writes "auto-router R1" where the E table id is "AR". | CO, ST | hub:44, :115 |
| N6 | The cross-provider NetworkEgress rule is in C3 B11 (C3:559), not B12. | ST | hub:117 |
| N7 | "Upgrade default" is C3's rejected alternative; the actual section is §3.4 "Upgrade snapshot" (C3:207). | ST | hub:27 |
| N8 | "Four core concepts", but the diagram shows five (it includes Scope). The code block has no `text` language tag. | ST | hub:74-81 |
| N9 | "No new trust primitive" is inaccurate: the round adds `plugins.trusted`, declared classes, the "Run its scripts" button, the borrowed-login switch and `needs_confirm`. Say "no new `Effect` variant". | DC | hub:85 |
| N10 | "Every call goes through `Policy::decide`" holds only after E4 / C3 B12 (C3:186). Also write "every bot call" to avoid the model-call sense. | DC, CO | hub:84 |
| N11 | The amendments line omits two bounds: unattended bot calls from schedules and hooks, the "pending" grant to a server that was down at upgrade (C3:111), and silent cross-provider data flow (C3 T3, :393). | DC, ZO | hub:27 |
| N12 | E2 is listed but nothing uses it. "Local `main` is behind" will go stale, and E1 is also missing from local main. | CO, ZO, CB | hub:109-110 |
| N13 | The "Do it" gap has two owners (C6 H4/H6/H7 and "standalone fix"), and its UI line numbers don't belong in a build order. | ZO, ST | hub:153 |
| N14 | `secret("api_key")` is not the only key source (`Config::api_key`, `src/config.rs:721-729`). `setup.rs:45-67` is the Slint copy; cite `server.rs:1697` / `app.rs:2214`. | CB | hub:32, :35 |
| N15 | The "production functions, not test copies" rule applies to new `Surface` rows only; existing rows use `Surface::ceiling` copies (`tests/security_invariants.rs:53-85`). | CB | hub:126 |
| N16 | Undefined terms: session, parent and sibling session; skein; model role; house rule; yolo; Privileged; Hermes Desktop; the Refused set; GF4; Harness2; risk-notice gate; PT-1; R1/R2; M3/M9. Glossary drift: Bot fields, "Google" vs "Google Gemini". | CO, ST | hub:6-13, :23-24, :96, :102, :111, :157 |

---

## Owner-table honesty summary (focus item)
| Row | States the collision | What it gives up, as stated | Main gaps (finding) |
|---|---|---|---|
| X1 | Yes | Understated | Engine-escape accepted risk, wrong invariant list, Alternative C missing, "Privileged" wrong (B1); taint source (M3) |
| X2 | Yes | Mostly | Always Allow grant, memory copies, X1 escape, CLI scope (M4) |
| X3 | Yes, but "opaque" overstated | Understated | R6, R3/WebRTC, P5/DNS, Mac only (M1) |
| Missing | GF4; tainted task-kind routing; token-holder widening | n/a | M2 |

## Cross-doc consistency summary (focus item)
| Item | Status | Finding |
|---|---|---|
| Feature numbers F1-F11 to docs | Consistent | ST verified against every child header |
| Invariant prefixes PRV/CRD/BOT/ART/PLG/GHO/HUB | Consistent | ST |
| E1-E6 meanings | Consistent | ST; E2 unused (N12) |
| Unit ids in the build order | Collisions and a non-existent id | M7, M11, M13 |
| Glossary terms | Three contradict child docs | M8, M9, N1-N3 |
| Phase order vs dependency edges | Contradicts | B5 |

## Traceability matrix
| Finding | ZO | CO | DC | ST | IR | CB | Doc lines | Child / code evidence |
|---|---|---|---|---|---|---|---|---|
| B1 X1 residual | x | x | x | x | | | 23 | C5:76, :278, :319, :361, :391, :397, :452 |
| B2 G1/G3 checks | | | | | x | x | 162-163 | src/util.rs:158; src/config.rs:960, :1615; C1:404 |
| B3 HUB unit | x | x | | x | x | x | 66, 135, 164 | C1:336, :405, :408; C2:352, :355, :360; C3:561; C5:483; C6:596 |
| B4 HUB-3 | x | | x | x | x | x | 66, 137 | src/server.rs:165-177, :201-288, :217, :233, :1768; C1:289-301 |
| B5 build order | | x | | x | x | | 141-153 | C1:402, :405, :408; C5:399 |
| M1 X3 | x | x | x | x | | | 25 | C4:20, :55, :68, :76, :80, :389, :392 |
| M2 missing collisions | x | | x | | | | 17-27, 84, 165 | heron-v1-features.md:136; C1:262, :269, :325; C3 T12 |
| M3 plugin taint | | | x | | | | 23 | src/permissions.rs:505; src/agent.rs:1044-1053; C5:259-276, :335 |
| M4 X2 | x | | x | | | | 24, 43 | C2:20, :30, :71, :213, :219 |
| M5 HUB-1 | | | x | | | x | 83, 135 | src/llm.rs:466-502, :489; src/cli_llm.rs:2339 |
| M6 size | x | x | | x | | | 15 | all Work units tables |
| M7 id collisions | x | x | | x | | | 24, 43, 96, 143, 146 | C2:350-359; C3:549-568; C4:76; C6:50-56 |
| M8 model ref | | | | x | | | 59 | C1:63, :337, :345, :411 |
| M9 effective_scope | x | x | | x | | | 61, 79 | C3:8, :33, :186, :281, :495 |
| M10 Surface::Ghost | x | | | x | x | | 126 | C6:415, :545, :597 |
| M11 C3 stale C1 ids | | x | | x | | | (graph) | C3:443, :545, :558; C1:406-408 |
| M12 usage/STEPS | | x | | | | x | 124 | src/store.rs:273, :625, :3006; C1:402 |
| M13 G2 row | x | x | | | x | | 45, 143 | - |
| M14 DOC unit | x | | | x | x | x | 165 | src/risk_notice.rs:9, :14-48, :112; C5:444-456; C6:589 |
| M15 VERIFY | | | | | x | | 166 | child verify units |
| M16 G0 | x | x | | x | x | x | 125, 161 | tests/security_invariants.rs:152; C1:329; C2:313; C3:407; C6:415 |
| M17 risks / split | x | | x | x | | x | whole, 50, 151 | C5:22 |
| N1-N16 | x | x | x | x | x | x | see the Nits table | see the Nits table |

## Dismissed or merged
- CB's Major on the F6 @mention wording was downgraded to a Nit and merged into N1. C3 §4.7 already separates the two cases, so this is wording, not design.
- CO's Major on undefined workflow jargon was downgraded to a Nit (N16). It hurts readability but blocks no decision.
- CB's note that the DOC grep "fails today as it should" is confirmation, not a defect. It is absorbed into M14's weak-grep point.
- ZO rated B1 a Blocker; DC rated it Major. Kept as a Blocker because the owner signs this row.
