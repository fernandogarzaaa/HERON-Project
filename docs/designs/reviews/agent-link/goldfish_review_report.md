# Goldfish Annotated Review Report

**Target:** `docs/designs/agent-link.md` (Detailed Implementation Plan and Work units, plus the spec lines they depend on)

Every item below is PROPOSE FIX unless marked CONTEST. All were applied in one batch; the owner reviews the result at the approval stop.

## Implementation readiness (egm-implementation-readiness)
| Sev | Finding | Fix applied |
|---|---|---|
| High | U11 requires `every_builtin_tool_has_an_effect_classification` under `--lib`, but it lives in `tests/security_invariants.rs:222` | Moved to U12; `camera_look` joins `ToolRegistry::builtin()` so the test covers it |
| High | `cargo test` given two filters (U4, U8w) | Filters dropped; full `cargo test --locked --lib` plus clippy in U4, U8w, U9, U11 |
| High | No transport for spoken alerts | SSE `speak` event defined (§11), Wire/CoreEvent decoding, tests `speak_event_published_for_speak_delivery`, `test_speakEventIsSpoken` |
| High | No route for Not now / Pause; phone pause unassigned | `POST /link/mute`, `POST /link/pause` (Pause lives in Swift); phone pause dropped from this design |
| Medium | U2 and U12 on `tests/**` not chained | U12 depends on U2, U11 |
| Medium | A U0 no-go strands docs and the final gate | U8d (Phase 1–2 docs) and `verify-p2` added; U13 only adds camera rows |
| Medium | Clock and `STALE_MS` split from U1 | Back in U1 (reverses Stage 8 #5: U1's handler needs `now` for `stale_face_window_is_unverified`) |
| Medium | U10 writing to docs; thresholds unsourced | U13 appends measured rates; U0 sets starting thresholds and `STALE_MS` |
| Medium | Sidebar group needs session origin | `origin` in `SessionInfo`/`list_sessions` (U1), test `session_list_includes_origin` |
| Medium | Weakened-verdict test has no injection point | `route_utterance(..., verdict_fn)` in `src/link/mod.rs` |
| Medium | Stop command response undefined | `200 {"stop": true, "muted_until_ms"}` |
| Medium | Unassigned: `HERON_KOKORO_DIR`, Core ML conversion, model URL/hashes | `CoreProcess.swift` in U5; conversion script and committed models in U10; URLs in item 39, hashes from `src/speech.rs` constants |
| Medium | U8 row said Swift does addressing | Removed |
| Low | U7 file list, duplicate names, 90% target, arm64-only check, mail sources | Fixed: items listed per unit; duplicates stated as intended; 90% advisory; U6 greps the arm64 condition; IMAP named |

## Codebase details (egm-codebase-details)
| Sev | Finding | Fix applied |
|---|---|---|
| High | Same U11 test-target issue | As above |
| High | Urgent mail path reads `KnowledgeItem` (no sender, no DMARC) | `sender` and `dmarc_pass` columns on mail rows (`src/store.rs`, `src/sources.rs`) |
| High | Sidebar origin and archive files missing | `store.rs`, `server.rs`, `Wire.swift`, `RootView.swift` added; archive via `SessionFlag::Archived` in `scheduler_tick` |
| Medium | Notification change contradicted "`App::notify` unchanged" | `notify` gains `kind`, `priority`; `Notice.kind`; spec wording fixed |
| Medium | Config struct unnamed; existing trigger switches | `AgentConfig`; triggers also need `morning_brief`, `watch_next_meeting`, `watch_urgent_mail` |
| Medium | `wake_word` off by default; punctuation | Desk addressing ignores `wake_word`; punctuation stripped |
| Medium | Tools can't see origin or the bus | `store.session_origin`; `LookBroker` on `ToolCtx`; personal-read tool list given |
| Medium | Encoding location; `Bundled` home; Settings files | `llm.rs:149`; `SpeechPlan::Local { source }`; `SettingsView.swift` added |
| Low | Reuse notes (fingerprint already public, `create_with_origin`, ask path, per-target loop) | Applied |

## Style (egm-style)
| Sev | Finding | Fix applied |
|---|---|---|
| High | `/api` prefix inconsistent | One line at top of the plan |
| High | 90% target unchecked, branch named two ways | Reworded; advisory |
| Medium | genesis, "High exception", "gate modules", U8w, ordering, "turned on", "at once" | Reworded; `OWNER_VERDICT_ENABLED` names the switch |
| Low | Numbering, item placement, symbols, "orchestrator" | Renumbered 1–44; `app.rs` items under `app.rs`; words not symbols; orchestrator defined |

## Re-audit (one allowed), egm-implementation-readiness
| Sev | Finding | Fix applied |
|---|---|---|
| High | Identity models could not reach the app (no resource bundles, `Package.swift:4-6`); model format undecided | Compiled `.mlmodelc` in `packaging/macos/identity/`, new unit U10p copies them; loaded from `Bundle.main.resourceURL/identity` or `HERON_IDENTITY_DIR` |
| Medium | `verify-p2` not chained to Phase 3 | U9 depends on `verify-p2` |
| Medium | U8d and U13 greps already pass today | Grep the new table rows |
| Medium | Spec lacked `owner_enabled` and `link_owner_verdict` | Added to §2 and §12 |
| Medium | Spec said kokoro for both targets | arm64 only |
| Medium | Decoding tests for U8 and U10 unassigned | Named and required |

Advisor pass before the stop also changed: OQ4 recommendation from (c) to (b) because untainted `remember` saves as trusted source `agent` (`src/memory.rs:48`); `OWNER_VERDICT_ENABLED` const replaced by config `link_owner_verdict`; U9 checks the U0 go decision; Kokoro URLs verified against the pinned hashes at revision 1939ad2a; OQ5 added for the Talk regression. The re-audit cap is reached; residual issues, if any, are accepted for the owner's review.
