# Resolution ledger: heron-artifacts (C4)

Source: `consolidated_review_report.md` in this folder (5 Blocker, 33 Major, 22 Nit). Doc revised in place: `docs/designs/heron-artifacts.md`, Status "Draft, revised after Goldfish review". Also applied: revised umbrella X3 (Mac only, "a separate origin", web UI source and download only, U.RISK-X3 only if P4 or P5 fail), U.R route classes, doc-qualified unit ids, CHANGELOG in the shipping unit's scope.

Totals: 58 fixed, 1 contested (N13), 1 fixed in part and contested in part (N14).

| id | decision | what changed / why contested |
|---|---|---|
| B1 | PROPOSE FIX | §2 Risk: copy sources classified with `write=false`, then mapped LocalRead→WorkspaceWrite, OutsideRead→Privileged, SensitiveRead→SensitiveWrite; result always `mutates()` or Refused. `target: None` (no standing read grants). ART-5 rewritten (`art_save_artifact_is_a_write_in_every_mode` + twin); A2 tests `…copy_of_a_secret_is_sensitive_write`, `…copy_outside_workspace_is_privileged`, `…is_refused_in_read_only`. |
| B2 | PROPOSE FIX | §3: `open_beneath` descriptor walk (`O_NOFOLLOW` every component, pinned Made-root dev/ino, `S_ISREG && nlink==1`), modelled on `skills::secure_open`/`has_multiple_links`; serving and hashing read from the fd; `open_source` for copies; Windows refuses. ART-2 widened (hard link, swap, swapped root); A1 tests named. |
| B3 | PROPOSE FIX | §5.4 Trash: descriptor checks of Made root/run folder/slug, `realpath==bundle`, post-move dev/ino check with move-back; disabled while the conversation runs. Tests `test_artifactTrashRefusesSymlinkedParent`, `test_artifactTrashMovesBackASwappedFolder`. |
| B4 | PROPOSE FIX | Containment now covers every page: lockdown mode (OQ3), all-frame user script, CSP `frame-src`; P4 fixture includes script-made `about:blank`, `srcdoc` and nested frames. If P4 fails, `webRtcContained=false` and no page runs scripts without a click; U.RISK-X3. G3 and ART-7 narrowed to say so; Alternative H added. |
| B5 | PROPOSE FIX | Prototypes split into their own unit A5 (results note + `webRtcContained`); A6's `test_artifactWebRtcContained` passes in both outcomes (contained, or scripts never auto-run); CSP test renamed `test_artifactCspEnforced`, asserts header or meta fallback. |
| M1 | PROPOSE FIX | §5.6: scripts on open only for `page` with neither `tainted` nor `changed` (fresh manifest at open); other kinds never; PDFs via PDFKit, images/text native, SVG scripts off. Tests `…ChangedPageHasNoScripts`, `…NonPageKindsNeverRunScripts`. |
| M2 | PROPOSE FIX | §4 gives the exact `Artifact` JSON, `label:{tainted,changed}`, `files:[{name,size}]`; Swift only shows the core's label. |
| M3 | PROPOSE FIX | `copy` is the only way in for existing files; `entry` must be saved in the same call; slug key `artifact-slug:<run folder>/<slug>`; unrecorded folders refused. |
| M4 | PROPOSE FIX | New P6 lists every hint and fetch path named; P3/P5 tie in. |
| M5 | PROPOSE FIX | Panel paused while any approval (live or feed) is pending; sheet arming delay and no Return default while a panel is open; T7 and ART-10 with tests. |
| M6 | PROPOSE FIX | Real click from an `NSEvent` monitor, one sheet per click, Cancel default, 1 s arming, none while an approval is pending, `_blank` via `createWebViewWith`; one signature; P7 documents `a.click()`. |
| M7 | PROPOSE FIX | Factory throws without the compiled list; `test_artifactWebViewHasRuleListAttached` on the spec. |
| M8 | PROPOSE FIX | Toggling scripts rebuilds the view through `make(artifact:scriptsAllowed:)`. |
| M9 | PROPOSE FIX | §5.1 step 4 task lifecycle; status mapping; `test_artifactSchemeIgnoresStoppedTask`. |
| M10 | PROPOSE FIX | Paging `before=`/`limit=` (default 100, max 500); `galleryPagesPastFiveHundred`. |
| M11 | PROPOSE FIX | `list` never deletes; marks `missing`; trimming past 2000 (on save) deletes record and slug keys. |
| M12 | PROPOSE FIX | Goal-to-test map under Goals; positive script test `test_artifactCleanPageRunsScripts`; label on web UI grepped in A8. |
| M13 | PROPOSE FIX | Contract: per-file and count limits for `files` and `copy`, name collisions refused, UTF-8, title rules; re-save dropped (new slug each time, per zoom-out). |
| M14 | PROPOSE FIX | `kind_of` table; query parameter formats; `clean=` defined on both flags. |
| M15 | PROPOSE FIX | Summary text defined with every copy source; allow-rule key stated. |
| M16 | PROPOSE FIX | Exact classified path, both path forms (`written_path` made `pub(crate)`); `refused_text` branch instead of `WRITE_TOOLS` (`write_refusal` reads `args.path`, which this tool lacks). |
| M17 | PROPOSE FIX | Per-component encoding with `segment`, decode once, `valid_name` on the decoded string; `artifactFile` built on `urlRequest`/`transport` to read `X-Heron-Mime`; 403/413 fail the task. |
| M18 | PROPOSE FIX | Cards rebuilt from `GET /api/artifacts?session=`; test `chatRebuildsArtifactCardsFromHistory`. |
| M19 | PROPOSE FIX | "Delta on" line lists all four departures from §4.3. |
| M20 | PROPOSE FIX | ART-6 asserts on a factory-owned spec covering every setting; live `typeof window.webkit` check; media capture test; microphone consent noted. |
| M21 | PROPOSE FIX | Positive controls (sentinel + test's own request) required for every live test. |
| M22 | PROPOSE FIX | `approveCalls`/`answerParkedCalls` recorders added to `PreviewCoreClient` in A4. |
| M23 | PROPOSE FIX | `RunFrame::emit`; sub-agent sink forwards `Artifact`; jobs and parked runs show no card. |
| M24 | PROPOSE FIX | Files table corrected: `events.rs`, `main.rs`, `tools/mod.rs` module line, `written_path`, `Wire.swift`, `ManagedCoreClient.swift`, the three exhaustive Swift switches, `PreviewCoreClient`. |
| M25 | PROPOSE FIX | CHANGELOG in the scope of the shipping units A7 and A8; A8 depends on A7 to serialize the edit. |
| M26 | PROPOSE FIX | Web UI is source + download only (umbrella X3); check `! grep -qiE 'iframe\|srcdoc\|window\.open'` plus `interface_script_parses`; page CSP gains `frame-src`/`object-src` in A2; `apiBytes` specified. |
| M27 | PROPOSE FIX | A2 check runs `cargo test --locked` over all targets. |
| M28 | PROPOSE FIX | Decode tests live in `ArtifactTests.swift` with inline JSON, matching the filter. |
| M29 | PROPOSE FIX | A4 pins the CSP without `sandbox`; A6 adds it if P1 passes. |
| M30 | PROPOSE FIX | Runner needs stated (GUI session, unsandboxed, loopback TCP/UDP); A5 check greps a committed results note with the macOS version; macOS 14 gap handled in R7 (re-run before release). Not made an accepted risk: it does not weaken the security model, only its proof. |
| M31 | PROPOSE FIX | A9 gate scoped: `testteeth run --base main --fail-under 70 -q src/artifacts`; "block merge" wording replaced by house rule. |
| M32 | PROPOSE FIX | Link artifact kind dropped (Non-Goals). |
| M33 | PROPOSE FIX | `open_in_bundle(made_root, made_root_id, run_folder, slug, rel)`; Made root id recorded per artifact. |
| N1 | PROPOSE FIX | One signature `responseHeaders(mime:scriptsAllowed:)`. |
| N2 | PROPOSE FIX | ART-3 speaks of any edited bundle file. |
| N3 | PROPOSE FIX | ART-5 retitled "always a mutating effect"; link kind gone. |
| N4 | PROPOSE FIX | Overview and G2 state when scripts run. |
| N5 | PROPOSE FIX | G4 separates recorded `tainted` from computed `changed`. |
| N6 | PROPOSE FIX | Fingerprint dropped; list uses `lstat` for `missing`, full manifest on open only. |
| N7 | PROPOSE FIX | §3 says the Made root is pinned by dev/ino; folders above it are not checked. |
| N8 | PROPOSE FIX | One chrome format in CUJ A-1 and §5.4. |
| N9 | PROPOSE FIX | `run_folder` adds a hash suffix; test `run_folder_adds_hash_suffix`. |
| N10 | PROPOSE FIX | Definitions say how round/Q, `U.*` and `C4.A*` are cited; skein and other house tools appear only in Work units and Verification, as in sibling docs. |
| N11 | PROPOSE FIX | §2 and R8 say undo works while the run record exists (500), then Finder. |
| N12 | PROPOSE FIX | Alternative G says Swift still touches paths for Reveal and Trash. |
| N13 | CONTEST | The owner asked for a Gallery screen (round 1); kept as a destination. Recorded as Alternative I. |
| N14 | PROPOSE FIX (partly CONTEST) | Pseudocode cut to `open_beneath` only; kept because the race is the subtle part reviewers asked about. |
| N15 | PROPOSE FIX | "When the view is not in a visible window"; the paused panel detaches the view. |
| N16 | PROPOSE FIX | Moot: link kind dropped. |
| N17 | PROPOSE FIX | `resolve` refuses query and fragment, decodes once; test added. |
| N18 | PROPOSE FIX | No `unsafe-eval`; tool description tells the model. |
| N19 | PROPOSE FIX | Cites fixed: `:166` applies the Origin check, Bearer noted, token at `index.html:494`, ART-4 uses `router` as `tests/integration.rs:43`; ROUTES "as written in `server.rs`". |
| N20 | PROPOSE FIX | Counts use `sort -u \| wc -l`; `swift test --package-path … list` order. |
| N21 | PROPOSE FIX | `ScreenStoreTests.swift:1382` edited in place and `shortcutDigitsStopAtNine` is a new test in `GalleryTests`; `hiddenArtifacts` and the image cap are gone. |
| N22 | PROPOSE FIX | Order index updated with `kv_update` (one transaction); trash, undo and missing interactions stated. |

## Umbrella changes needed (not edited here)

- U.RISK-X3 depends on `C4.A6`; the P4/P5 results now come from `C4.A5` (RESULTS.md). It should depend on `C4.A5`.
- Build order phase 8 should read `C4.A1-A9`; the size line should count C4 as 9 units.
- X3's mechanism cell should mention lockdown mode and the all-pages fallback when P4 fails (scripts on click only for every page, not only tainted ones).
