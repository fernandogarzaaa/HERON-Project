# Goldfish Review Report: heron-artifacts

**Target:** `docs/designs/heron-artifacts.md` (FeatureRange L1-405, DetailedRange L406-end, boundary `## Detailed Implementation Plan`)
**Context:** `docs/designs/heron-model-hub.md` (row X3: scripts run from the start, so the choice was not re-opened), `docs/designs/heron-parity.md` §4.3, and the cited code.
**Reviewers (Goldfish, fresh context):** zoom-out (whole file), comprehension (both ranges), design critic and structural (FeatureRange), implementation-readiness and codebase-details (DetailedRange).
**Severity totals after deduplication:** 🔴 5 Blocker, 🟡 33 Major, 🟢 22 Nit.

## Verdict

**Not ready to approve.** Every reviewer agrees on the core isolation choices: a custom scheme, one handler bound to each panel, the token kept only in the app's `URLSession` (`CoreClient.swift:45`), no script message handler, a non-persistent store, and approvals in a native sheet. Together they are close to the narrowest safe mechanism X3 allows. A tainted page's script **cannot reach the core API, the token or the approval routes**. Four gaps remain:

1. **File system outside the folder:** hard links, TOCTOU races and a symlinked parent under Trash defeat ART-2 and G6.
2. **Network:** the WebRTC fallback does not cover untainted pages, and connection hints are untested.
3. **Approval path:** a page cannot call it. It can time or clickjack the approval sheet and the "Open in browser?" sheet.
4. **Script gating:** it misses Changed artifacts and non-page kinds.

The design critic checked the WebKit API claims against the MacOSX SDK headers, and all of them are available on the macOS 14 target. Behaviour on macOS 14 is never tested, though.

### Answers to the four focus questions

| Question | Answer | Findings |
|---|---|---|
| Can tainted script reach the network? | Fetch, XHR, WebSocket, images and forms are blocked as designed, pending P2 and P3. WebRTC, preconnect, prefetch and preload are still open. | B4, M4 |
| Core API, token, approval path? | The token and the API are unreachable (verified). The approval sheet can be timed and clickjacked, and it does not cover the panel outside Chat. | M5, M6 |
| File system outside its folder? | Through hard links, swaps between check and open, and Trash through a symlinked parent. | B2, B3 |
| WebKit API claims real on macOS 14? | All the APIs exist (checked against SDK headers; `Package.swift:9` sets `.macOS(.v14)`). Runtime behaviour is proven only on the build host. | M30 |
| Web UI safe? | It mostly is, because it never renders pages. Its page CSP lacks `frame-src 'none'`, and A7's grep is weak. | M26 |
| Swift invariants checkable? | Partly. ART-6 and ART-9 have no workable assertions, and the live tests can pass without testing anything. | M20-M22 |
| Work units runnable? | No. A5 cannot pass on one of P4's own outcomes, CHANGELOG is outside every scope, and the Swift checks need a GUI session without a sandbox. | B5, M23-M30 |

---

## 🔴 Blockers

### B1. Folding in the copy source makes `save_artifact` non-mutating, so read-only mode asks instead of refusing
* **Lens:** comprehension, codebase-details (found independently by both)
* **Scope:** L171, L117, L345 (ART-5), L483 (A2)
* **Discrepancy:** L171 folds each copy source's read class into the write risk using `stricter`. `strictness()` ranks OutsideRead (2) and SensitiveRead (4) above WorkspaceWrite (1) (`src/permissions.rs:122-137`), and neither of them `mutates()` (`:89-100`). The effects:
  * **Read-only mode:** it denies only mutating effects (`:484`, `:551`), so these effects reach Ask instead (`:499-501`, `:547`). The owner is asked to approve a write in read-only mode.
  * **Tainted runs:** the tainted rule at `:505` is gated on `mutates()`. It does not fire here, so ART-5 holds only by accident.
  * **Standing grants:** if the tool implements `read_target`, a standing `read:` grant returns Allow at `:529-536`, even when the run is tainted.
* **Recommendation:**
  * Classify each copy source with `write=false`, then map OutsideRead to Privileged and SensitiveRead to SensitiveWrite. Fold the result into the bundle's write class so the final effect always mutates.
  * State whether the tool implements `read_target`.
  * Fix L171's "makes it SensitiveRead".
  * Add the tests `save_artifact_copy_outside_workspace_is_denied_in_read_only` and `save_artifact_copy_of_a_secret_is_sensitive_write`, and add both cases to ART-5.

### B2. Hard links and TOCTOU races defeat `resolve_inside`, G6 and ART-2
* **Lens:** design, codebase-details, comprehension, implementation-readiness
* **Scope:** L117, L173, L204, L208, L342 (ART-2), L448-466
* **Discrepancy:**
  * **Hard links:** a hard link is a regular file whose canonical path lies inside the bundle. Suppose a run's `shell` runs `ln ~/.ssh/id_ed25519 Made/<run>/<slug>/k.txt`. The link passes every check in `resolve_inside` and the "regular files, not links" rule for `copy` (L173). `classify_path` judges by the name or canonical path (`src/permissions.rs:1318-1320`), so the copy is classed WorkspaceWrite, not SensitiveRead. This contradicts CUJ A-4 (L117).
  * **Races:** `resolve_inside` returns a `PathBuf` that is opened later, and `O_NOFOLLOW` covers only the last component (L466). The pseudocode also never saves the dev/ino values it compares.
  * The repo already solves this. `src/skills.rs:127-173` has `secure_open`, which walks each component with `openat` and `O_NOFOLLOW` and pins the root's dev/ino. It also has `has_multiple_links` (`:262-266`), and `src/channel.rs:177,181,203` checks `nlink()==1`.
* **Recommendation:**
  * Reuse or extract `secure_open`. Resolve through file descriptors (fd), apply `S_ISREG && st_nlink==1` on the opened fd, and serve and hash from that fd.
  * Apply the same rule to `copy` sources and to manifest hashing.
  * Add hard-link and race cases to ART-2, with tests such as `resolve_refuses_hard_link` and `save_artifact_refuses_hard_linked_copy`, plus a unit test of the open helper itself (IR #11).
  * Say what Windows builds do. Refusing, as `skills.rs:175-188` does, is enough.

### B3. "Move to Trash" can move files outside Made through a symlinked parent
* **Lens:** design
* **Scope:** L111, L289
* **Discrepancy:** `trashable()` checks the path's shape, that the bundle itself is not a symlink, and that it equals the reported bundle. It does not check the parents. A later `shell` run can replace `Made/` or `Made/<run>/` with a symlink, and `trashItem` then follows it. For example, with `Made/<run>` pointing at `~` and the slug `documents` (case-insensitive APFS), "Move to Trash" moves `~/Documents`. The record still "exists", so prune does not drop it.
* **Recommendation:** have the core validate the path with the same fd-based resolver from B2. Require `realpath(bundle)==bundle`, with no symlink from the Made root down and the Made root equal to the one recorded at save. Re-check the path after resolving it. Add an `ArtifactPolicy` test with a symlinked parent.

### B4. The WebRTC fallback does not meet G3 for the stated adversary, and it can be bypassed
* **Lens:** zoom-out, design, structural
* **Scope:** L47 (G3), L79 (P4), L256, L318, L324, L347 (ART-7), L389 (R3)
* **Discrepancy:**
  * L318 includes "a hostile page in an untainted run" in the adversary model. R3's fallback is "tainted pages stay scripts-off", so untainted pages keep a WebRTC channel and G3 ("no artifact page can send data off the Mac") fails for them.
  * The `WKUserScript` that deletes `RTCPeerConnection` can be bypassed. A script can create an `about:blank` iframe, which `frame-src 'none'` does not govern, and take the original constructor from that frame's `contentWindow`. (Not verified at runtime.)
  * STUN and ICE traffic bypasses both CSP and `WKContentRuleList`.
  * ART-7 ("No network load leaves the panel") claims more than T3, R3 and R4 allow.
  * The umbrella's X3 wording, "Scripts run, but can only draw", is untrue while this gap stays open.
* **Recommendation:**
  * Apply the R3 fallback to every page (scripts off by default, with the click-to-run button), or narrow G3 and ART-7 and record the residual risk in ACCEPTED_RISKS alongside X3.
  * Add the `about:blank` iframe bypass to P4's fixture.
  * Evaluate `WKWebpagePreferences.lockdownModeEnabled` (macOS 13+, `WKWebpagePreferences.h:104-108`) as a per-view layer, and list it under Alternatives.

### B5. A5's check cannot pass on one of the doc's own prototype outcomes
* **Lens:** implementation-readiness, comprehension
* **Scope:** L79, L389, L486 (A5)
* **Discrepancy:** A5 requires `test_artifactWebRtcIsUnavailable` to pass. But P4 removes WebRTC only "if needed", and R3 plans for the case where WebRTC leaks. In that case the test fails and A5 can never exit 0. `test_artifactCspHeaderEnforced` has the same problem if P2 fails and the meta tag fallback is used.
* **Recommendation:** define what each live test asserts for each prototype outcome. For example, "no ICE candidate reaches the listener, OR the page is locked with no Run button", and rename the CSP test to `test_artifactCspEnforced`. Or split P1-P5 into a prototype unit that runs first, and make A5's assertions depend on its recorded results.

---

## 🟡 Major

### Security design (FeatureRange)

**M1. Changed artifacts and non-page kinds run scripts with no click.** *(zoom-out, comprehension, design)* L33, L67, L209, L243, L257, L287, L291.
* The gate checks only `tainted_at_creation`. Suppose a later tainted run rewrites a clean artifact's `app.js` through `shell`. The artifact shows Changed but runs the new code at once.
* Top-level SVG ("image") and PDF documents are not gated either.
* **Fix:**
  * Gate on `label != Clean`, using the full manifest at open time.
  * Force `allowsContentJavaScript=false` for every kind other than page.
  * Consider PDFKit or QuickLook for PDFs, and add a P6 check if WebKit's PDF viewer under this CSP stays.
  * Add `test_artifactChangedPageHasNoScripts`.

**M2. The core API sends JSON, but the doc never gives the exact JSON fields, and the label is contradictory.** *(comprehension)* L209, L221-222, L302.
* `label()` returns one enum, yet the doc says "Both can show."
* The fields of `ArtifactMeta` (`created`, `fingerprint`, `bundle | url`) have no types, and the field in the file list has no name.
* The doc does not say whether Swift recomputes the label or renders the core's value.
* **Fix:** give the exact JSON, for example `label:{tainted,changed}` and `files:[{name,size}]`. State that Swift only maps the core's value.

**M3. Ways to declare files (`entry` with no `files`, versus `copy`) contradict each other, and bundle ownership is undefined.** *(structural, zoom-out, comprehension)* L115, L161-162, L170, L172.
* L170 says a file `shell` wrote is declared with `entry` alone. L173 requires `entry` to resolve inside the bundle, while CUJ A-4 uses `copy` for the same case.
* "Belongs to this run" has no lookup, since the index is keyed by id.
* A folder already on disk with no record has undefined behaviour.
* **Fix:** make `copy` the only way in. Make `entry` name a file supplied in the same call. Define the ownership key (for example `artifact-slug:<run folder>/<slug>`) and refuse folders that have no record.

**M4. The red-team fixture and P5 miss connection hints and several fetch paths.** *(zoom-out, design)* L78, L80, L242, L323-325.
* Untested: `<link rel=preconnect|prefetch|preload|modulepreload>`, `a[ping]`, `rel=icon`, CSS `@import` and `image-set`, SVG `<use href>`, video `poster` and `track`, meta refresh to `data:`/`blob:`, script-created `about:blank` iframes, and tags injected after load.
* **Fix:** add each one to the fixture, with the listener and a DNS observation.

**M5. The approval sheet can be timed or clickjacked, and it does not cover the panel outside Chat.** *(design, codebase-details)* L105, L286, L327 (T6), L387 (R1).
* The sheet binds only `model.chat.liveApproval` (`RootView.swift:95-100`). Approvals that arrive while another screen is selected go to the Inbox feed (`AppModel.swift:230-237`). So "a live approval always covers the panel" is false while the Gallery is open.
* Approve is the Return default, with no arming delay (`ApprovalSheetView.swift:206-212`). A page can train the owner to press Enter or click quickly just before a concurrent approval appears.
* **Fix:**
  * Add an arming delay, and remove the Return default while a panel is open.
  * Suspend or blur the panel during any live approval.
  * Add a threat row, an invariant and a test.

**M6. The "Open in browser?" sheet trusts a user-click signal that WebKit does not expose.** *(design, structural, comprehension, implementation-readiness)* L273 vs L298, L276, L332, L392.
* `WKNavigationAction` has no user-activation flag (`WKNavigationAction.h:48-116`). A script's `a.click()` produces LinkActivated, so a page can loop the sheet, time it, or compete with the approval sheet.
* The policy signatures disagree: `isMainFrame` vs `isUserClick`, and no taint input reaches T11.
* **Fix:**
  * Derive real clicks from an `NSEvent` monitor, and allow one sheet per click.
  * Make Cancel the default, add an arming delay, and never show the sheet while an approval is pending.
  * Route `target=_blank` through `createWebViewWith` the same way.
  * Settle on one signature.

**M7. The content rule list must fail closed.** *(design)* L255, L346, L393.
* `compileContentRuleList` runs asynchronously. The doc does not say what happens if compiling fails or has not finished when a panel opens.
* **Fix:** the factory refuses to build a view unless the list is attached. Add `test_artifactWebViewHasRuleListAttached`.

**M8. How scripts are turned on and off in WebKit is undefined.** *(comprehension, codebase-details)* L243, L257, L287, L300.
* `WKWebViewConfiguration` is copied when the view is created, so changing `allowsContentJavaScript` afterwards has no effect.
* **Fix:** choose between per-navigation `decidePolicyFor(_:preferences:)` plus `reload()`, or rebuilding the view through `make(artifact:scriptsAllowed:)`. Test the choice.

**M9. The scheme handler's task lifecycle is unspecified, which is a known crash.** *(comprehension, codebase-details)* L235-246.
* Calling `didReceive` or `didFinish` after `webView(_:stop:)` raises an Objective-C exception. The mapping from 401, 403, 404 and 413 to what the page sees is also missing.
* **Fix:** track stopped tasks, cancel their fetches, hop to the main actor, and add `test_artifactSchemeIgnoresStoppedTask`.

**M10. The list cap of 500 conflicts with G5, the index size of 2000 and the NFR.** *(structural, comprehension, codebase-details)* L49, L192, L221, L401.
* **Fix:** add paging (`before=`, `limit=`) or raise the cap to 2000.

**M11. `GET /api/artifacts` prunes kv records, which contradicts ART-4 and HUB-3 ("none changes state").** *(comprehension, codebase-details)* L210, L221, L225-226, L344.
* An unmounted volume would permanently drop its records.
* The doc also does not say whether `artifact:<id>` is deleted when `artifacts:order` trims past 2000 entries.
* **Fix:** hide missing bundles without deleting them, and define what happens to trimmed records.

**M12. Script and web UI goals are not traced to tests.** *(structural)*
* No test covers:
  * G1 "asks once" (L45);
  * a positive check that scripts run (G2, L46);
  * the provenance label on every surface (G4, L48);
  * T1's web half (L322);
  * T11's tainted warning (L332).
* **Fix:** add invariant rows or named tests, or a map from goals to tests.

**M13. The `copy`/`save_artifact` input contract has gaps.** *(comprehension, structural)* L156-173, L402.
* No per-file cap for `files[].content`, so a 30 MB file saves but is refused with 413 when served.
* No limit on how many `copy` entries a call may have, and no rule for name collisions.
* No content encoding, no validation of `title`, and no precedence between `url` and files.
* Re-saving ("replace") does not say whether unsent files are deleted or how undo works, whether the id stays stable, which fields update, or whether a new event is sent.
* **Fix:** specify each of these. Zoom-out offers a simpler alternative: refuse a slug that already exists.

**M14. `kind` derivation, query parameters and mime mapping are undefined.** *(comprehension, structural)* L110, L179, L183, L205, L210, L221, L291.
* No table maps entry or mime to kind (svg, pdf, md, csv).
* No value format for `clean=`, `run=`, `bot=` and `kind=`.
* The doc does not say whether `clean=` filters on Label or on the taint flag.

**M15. The approval summary and the allow-rule key are undefined.** *(comprehension, zoom-out)* L104, L420.
* Policy keys on `"{tool}:{summary}"` (`src/permissions.rs:472`), but `save_artifact`'s summary text is never given.
* **Fix:** define the summary text and list every `copy` source in it.

**M16. The exact path the risk function classifies, and the refusal text, are undefined.** *(codebase-details)* L171.
* Specify the path as `classify_path(<workspace>/Made/<run_folder(current_run or "run")>/<slug>/<name>)`, through both `resolve_path` and `written_path`.
* Add `save_artifact` to `WRITE_TOOLS` for `refused_text` (`src/permissions.rs:225-234`).

**M17. The path encoding between the Mac client and the route is undefined.** *(comprehension, codebase-details)* L204, L223, L238, L452; L438.
* axum's `{*path}` percent-decodes the path. `CoreClient.segment()` (`:54-56`) encodes `/` as `%2F`, and `send` returns only `Data`, so it cannot read `X-Heron-Mime`.
* `CoreClient.error` does not map 403 or 413.
* **Fix:** encode each component, check the decoded string, and build the call on `urlRequest`/`transport`.

**M18. Chat cards do not persist across history reloads.** *(codebase-details)* L290, L441.
* Cards come only from live events. Rebuild them from history or from an `?session=` filter, which does not exist today.

**M19. The "Delta on" line understates how far the doc departs from parity §4.3.** *(structural)* L7, L16, L28, L56, L367.
* Undeclared changes: the path layout, the working-folder root, and the deferral of Edit, Ask for changes and Export.

### Invariants and testability

**M20. ART-6 claims more than its tests check.** *(structural, comprehension, implementation-readiness, codebase-details)* L346, L486.
* No tests for JS dialogs, media capture, fullscreen, the file picker, `mediaTypesRequiringUserActionForPlayback` or `inactiveSchedulingPolicy`.
* Denying media capture matters because the app already holds microphone consent (`packaging/macos/Info.plist:22`).
* `test_artifactWebViewHasNoScriptMessageHandlers` has no assertion it can make: `WKUserContentController` has no public way to list handlers.
* **Fix:** add the missing tests or narrow ART-6. Assert through `typeof window.webkit` or through a spec value that the factory owns.

**M21. The live tests pass when nothing loads.** *(implementation-readiness)* L486.
* "Zero requests" is also what a broken handler or a page with no scripts produces.
* **Fix:** require a positive control: a sentinel from the bundled script, and one request the test itself makes to the listener.

**M22. ART-9's test needs recorders that `PreviewCoreClient` lacks.** *(codebase-details, implementation-readiness)* L349.
* `approve` (`:331-333`) and `answerParked` (`:343-348`) record no calls.
* **Fix:** add `approveCalls` and `answerParkedCalls`.

### Work units and file lists (DetailedRange)

**M23. `save_artifact` has no way to emit `Event::Artifact`.** *(codebase-details, implementation-readiness, comprehension)* L195, L436.
* `ToolCtx` has no sink (`src/tools/mod.rs:21-31`), and `RunFrame.sink` is private (`src/agent.rs:45`).
* A sub-agent's sink drops unlisted events (`:1089-1094`).
* **Fix:** add `RunFrame::emit`. State that jobs and parked runs show no card.

**M24. The "Files to modify" table is wrong or incomplete, so the build breaks.** *(codebase-details, comprehension, implementation-readiness)* L431-446.
* Rust:
  * `src/events.rs:185-194` holds `event_json`, not `agent.rs`.
  * `src/main.rs:283-304` matches `Event` exhaustively.
  * `src/tools/mod.rs` needs `pub mod artifact;`.
  * `written_path` (`src/tools/fs.rs:24`) must become `pub(crate)`.
* Swift:
  * `Wire.swift:560-586` decodes events.
  * `ManagedCoreClient.swift:13` must conform to the protocol.
  * `ChatAndApprovalsStores.swift:411-481`, `AvatarStateMachine.swift:54-83` and `ContentStores.swift:380-385` switch exhaustively over events.
  * `PreviewCoreClient` needs the recorders from M22.

**M25. CHANGELOG.md is outside the scope of every unit that edits it.** *(implementation-readiness)* L446, L483, L487, L488.
* A2, A6 and A7 all edit it, and A6 and A7 can run at the same time.
* **Fix:** add one CHANGELOG unit, or fold the edit into A8.

**M26. The web UI (A7) is weak and carries a scope question.** *(implementation-readiness, zoom-out, codebase-details, comprehension)* L20, L304-312, L488.
* The grep for `'<iframe|srcdoc'` misses `el('iframe'…)` (the house style, `assets/index.html:598`). It does not ban `window.open`, and it skips `interface_script_parses` (`tests/integration.rs:541-553`).
* The page CSP (`src/server.rs:284`) has no `frame-src` or `object-src`.
* `api()` always parses JSON, so fetching bytes needs its own helper, which is unspecified.
* Zoom-out recommends cutting A7 down to a list plus Download, or deferring it.
* **Fix:**
  * Use `! grep -qiE 'iframe|srcdoc|window\.open' && cargo test --locked --test integration interface_script_parses`.
  * Add `frame-src 'none'; object-src 'none'` to the page CSP.
  * Specify the bytes helper.

**M27. A2's check does not run the integration or security-invariant binaries.** *(implementation-readiness)* L483.
* `every_builtin_tool_has_an_effect_classification` (`tests/security_invariants.rs:221-232`) does not run until A3 or A8, and A3's scope cannot fix a regression in `src/`.
* **Fix:** use `cargo test --locked` over all targets.

**M28. A4's decode tests may not run under `--filter ArtifactTests`.** *(implementation-readiness)* L485.
* By repo convention these tests live in `ModelDecodingTests`, with fixtures under `tests/fixtures/api/`, which is outside A4's scope.
* **Fix:** name the test class and file, or widen the filter.

**M29. A4 pins an exact CSP before P1 decides whether it includes `sandbox`.** *(implementation-readiness)* L68, L241, L485.
* **Fix:** say that A4 pins the CSP without `sandbox` and that A5 amends it.

**M30. The Swift checks need a GUI session without the sandbox, and nothing proves behaviour on macOS 14.** *(implementation-readiness)* L396 (R10), L478, L485-489.
* A5 needs live WebKit plus TCP and UDP listeners.
* The P1-P5 results and the `sudo tcpdump` run are not enforced by any check.
* The host runs macOS 27 (the snapshots are `*.macos27.png`).
* **Fix:** document these runner requirements, check for a committed P1-P5 results note, and either run the live tests once on macOS 14 or record the gap as an accepted risk.

**M31. The mutation gate is not enforced.** *(implementation-readiness)* L471, L489.
* A8's whole-diff `--fail-under 70` can pass while mutants survive in `resolve_inside`, `file_response_headers` and `merge_taint`.
* **Fix:** gate on those functions specifically, or downgrade L471 to advisory.

### Scope (zoom-out; advisory)

**M32. Drop the link artifact kind for this round.** L163, L171, L202-213, L289.
* No goal or CUJ needs it. It brings `valid_link`, a `LocalStateWrite` branch, records that are never pruned, and `hiddenArtifacts`.

**M33. `resolve_inside` needs a Made root it does not take as a parameter.** *(comprehension, implementation-readiness, codebase-details)* L204, L451-455.
* The pseudocode walks from the Made root down, but the signature is `resolve_inside(bundle, rel)`.
* **Fix:** add the parameter, or define the Made root as `bundle.parent().parent()` and re-validate the shape of the stored bundle.

---

## 🟢 Nits

| # | Lines | Finding (lens) |
|---|---|---|
| N1 | L239 vs L300 | `responseHeaders(mime:)` vs `(mime:scriptsAllowed:)` (structural, comprehension, IR) |
| N2 | L343 | ART-3 should say "a changed bundle file", not "entry" (structural) |
| N3 | L345 | ART-5's title says "never looser than WorkspaceWrite", but links are `LocalStateWrite` (structural) |
| N4 | L17, L46 | G2 and Overview say scripts run unconditionally, which contradicts OQ1 and CUJ A-2 (structural) |
| N5 | L48 | G4 says "recorded at creation", but Changed is computed (structural) |
| N6 | L184-185, L210 | Two hashes: a fingerprint that misses edits keeping size and mtime, and a speed need that is unproven (zoom-out, structural) |
| N7 | L204, L342 | Say whether the Made root itself is checked for symlinks (structural) |
| N8 | L98 vs L287 | The chrome text format differs between sections (comprehension) |
| N9 | L202 | `run_folder` collisions (`turn:abc` vs `turn-abc`) (comprehension) |
| N10 | L7, L38, L67, L181, L337, L396, L410, L471-478 | Undefined terms: round 2 Q6, G0, C1, skein, VERIFY, EVE, genesis, auto-router (comprehension) |
| N11 | L192, L394-395 | Artifacts (2000) outlive run records (500, `src/runs.rs:14`), so R8's "Runs screen undoes it" fails (zoom-out) |
| N12 | L381 | Alternative G's "one path validator" is not strictly true: Swift touches paths to Trash and Reveal (zoom-out) |
| N13 | L288, L440 | A tenth sidebar screen forces the `shortcutDigit` refactor. Consider hosting the Gallery in Runs (zoom-out) |
| N14 | L448-466, L482-489 | Implementation detail at design altitude. Keep the TOCTOU sentence (zoom-out) |
| N15 | L265, L331 | "Suspended when hidden" holds only when the view is detached (`WKPreferences.h:95-99`) (design) |
| N16 | L31, L163, L213 | How a link artifact opens is unspecified (design) |
| N17 | L237 | `resolve()` should refuse query strings and fragments and decode exactly once (design) |
| N18 | L241, L196 | No `unsafe-eval` or `wasm-unsafe-eval`, which breaks chart libraries. Tell the model (design) |
| N19 | L312, L322, L344 | Citations: Origin refusal applies only when `loopback_only` (`src/server.rs:166`); `auth` also accepts Bearer; `/hooks` and `/oauth` sit outside `auth`; `tests/integration.rs:43` uses `router`, not `start_endpoint`; the token is at `index.html:494`; ROUTES path form is unclear (codebase-details, design, comprehension) |
| N20 | L485-487 | Count checks should use `sort -u`; use the proven order `swift test --package-path … list`; `\|` relies on house convention (IR, codebase-details) |
| N21 | L442 vs L487 | `test_shortcutDigitsStopAtNine` is described as both an edit and a new test; `hiddenArtifacts` and the 5 MB image cap have no tests (IR) |
| N22 | L105 (and the undo flow) | Undo, Trash and prune interactions, and concurrent RMW of `artifacts:order`, are unstated (comprehension) |

---

## Traceability matrix

| Finding | zoom-out | comprehension | design | structural | impl-readiness | codebase |
|---|:-:|:-:|:-:|:-:|:-:|:-:|
| B1 copy-source fold | | B1 | | | | B1 |
| B2 hard link / TOCTOU | | M12 | M5 | | #11 | M7 |
| B3 Trash escape | | | M6 | | | |
| B4 WebRTC scope/bypass | 2 | | M1 | M3, M4 | | |
| B5 A5 unpassable | | M18 | | | #1 | |
| M1 Changed/non-page scripts | 1 | M13 | M4 | | | M13 (PDF) |
| M2 wire schema | | B3 | | | | |
| M3 entry vs copy | 8 | B2 | | M1 | | |
| M4 connection hints | 3 | | M8 | | | |
| M5 approval-sheet timing / coverage | | | M2 | | | M4 |
| M6 Open-in-browser click signal | | M15 | M3, N2 | N1 | #15 | |
| M7 rule list fail-closed | | | M7 | | | |
| M8 script toggle | | M14 | | | | M6 |
| M9 scheme lifecycle | | M16 | | | | M5 |
| M10 list cap | | M2 | | M5 | | M8 |
| M11 GET prunes | | M1 | | | | M9 |
| M12 goals without tests | | | | M6 | | |
| M13 input contract | 7 | M4, M6 | | N7 | | |
| M14 kind/query/mime | | M3, M5 | | N8 | | |
| M15 approval summary | 13 | M7 | | | | |
| M16 classified path | | | | | | M12 |
| M17 path encoding | | M11 | N4 | | | M10 |
| M18 card persistence | | | | | | M11 |
| M19 §4.3 delta | | | | M7 | | |
| M20 ART-6 tests | | M17 | caveat | M2 | #5, #6 | M13 |
| M21 positive control | | | | | #4 | |
| M22 ART-9 recorder | | | | | #5 | M3 |
| M23 event emit | | M8 | | | #3 | B2 |
| M24 files to modify | | M9 | | | #12, #13 | M1, M2 |
| M25 CHANGELOG scope | | | | | #2 | |
| M26 web UI / A7 | 5 | N4 | | | #9 | N5 |
| M27 A2 check | | | | | #8 | |
| M28 A4 filter | | | | | #7 | |
| M29 A4 CSP pin | | | | | #14 | |
| M30 GUI and macOS 14 | | | | | #19, #20 | |
| M31 mutation gate | | | | | #10 | |
| M32 drop link kind | 4 | | | | | |
| M33 Made root parameter | | M10 | | | #16 | N6 |

## Dismissed or downgraded

* **Comprehension B2 (entry vs copy):** downgraded to Major (M3). It is a contract contradiction with a clear fix, not a hole in the safety design.
* **Codebase B2 (event emit):** downgraded to Major (M23). It breaks the build and the card, not isolation.
* **Zoom-out 9 and 12** (Gallery placement, altitude): kept as Nits. They are preference calls for the owner.
* **The design critic's "lockdown mode" suggestion:** folded into B4's recommendation as an alternative to evaluate, not a requirement.
