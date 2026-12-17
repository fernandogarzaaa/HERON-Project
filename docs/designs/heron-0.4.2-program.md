# Heron 0.4.2 program: designs in this batch, build order, open questions

* **Date:** 2026-12-18
* **Read at:** `main` = `d6ce86d0` (v0.4.1)
* **Status:** Index. Each linked doc is approved on its own; this page only orders them and collects the owner's open questions in one list.

## Owner decisions of 2026-12-18 and where they are written

| id | Decision | Written into |
|---|---|---|
| D1 | Public OAuth client IDs may be set in release CI as repository variables; client secrets never | [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) F06 |
| D2 | A tainted scheduled run may add to Heron's own task list (`LocalStateWrite`) without asking; it still asks before any send | Built by bug unit U04. Copy in small-features F04; invariant SI-1 in [heron-self-evolution.md](heron-self-evolution.md); HUB-2 note in [heron-model-hub.md](heron-model-hub.md); Ghost's Act promise in [heron-ghost.md](heron-ghost.md) |
| D4 | Heron's own approval card is the single gate for any self-change; ADAM only proposes; self-evolution is PR-first; self-install, the second signing certificate and learned grants leave the build | [heron-self-evolution.md](heron-self-evolution.md) (revision 2) |
| Plugins | Build the catalog and data-only bundles (C5 7a, 7b) now; the plugin script engine (7c) is an owner question | [heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md) (revision 2) |
| Capture | Native capture (E3) waits for stable code signing (audit A1) and the privacy floor | [heron-self-evolution.md](heron-self-evolution.md) §10, [heron-ghost.md](heron-ghost.md) §6 |

## Docs in this batch

| Doc | Status | Work units | What it covers |
|---|---|---|---|
| [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) | New, draft | 18 | Bulk delete, expiry, scheduled runs out of the sidebar, Don't-ask UI, install buttons, client IDs in CI and MCP presets, Google secret at runtime, capabilities block |
| [heron-providers.md](heron-providers.md) (C1) | Draft, refreshed | 17 | Provider keys, CLI detection, model refs and routing: the base of per-agent model |
| [heron-model-hub.md](heron-model-hub.md) (umbrella) | Draft, refreshed | 9 | Shared glossary, gates, owner-only routes, build order for C1-C6 |
| [heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md) (C5) | Draft, revision 2 | 13 | Plugins tab: MCP registry, private servers, data-only bundles |
| [heron-self-evolution.md](heron-self-evolution.md) | Draft, revision 2 | 36 | Failure log, lessons, draft-PR fixes behind cards, self-knowledge, E3 capture behind the privacy floor, ADAM bridge |
| [heron-ghost.md](heron-ghost.md) (C6) | Draft, refreshed | 18 | Ghost ladder and quiet filter (policy only); GHOST-Chimera status |
| [heron-agent-board-and-federation.md](heron-agent-board-and-federation.md) | New, draft (revision 4, two Goldfish rounds); design-first, no unit starts before owner approval | 29 | Agent board (Phase B), guests on the board (Phase G), federation with peers over an A2A subset (Phase F) |

Not refreshed in this batch (line numbers still at `28fa551b`): [heron-bots.md](heron-bots.md) (C3, needed for per-agent model F5/F6), [heron-borrowed-cli-login.md](heron-borrowed-cli-login.md) (C2), [heron-artifacts.md](heron-artifacts.md) (C4). C3 needs a refresh before its units start.

## Build order

Schema step numbers are assigned by the coordinator in this order: 12 Agent Link Phase 2 (`to_v8` renumbered), 13 small-features F00, 14 C1.P1, 15 self-evolution SE0. A branch that reaches `main` out of order is renumbered at merge.

1. **Bug units first** (coordinator's list from `heron-0.4.1-audit.md` and `heron-audit-2026-12-18.md`): signing and Keychain (A1 stable identity, A2 key cache, B1 no key minting), the 401 config check, the open review items, then the rest. U03 (B2 foreign-key deletes) and U04 (permission side of Don't ask, including D2) are prerequisites below.
2. **Agent Link Phase 2** (schema 12).
3. **Small features, quick wins:** F06a and F06b (client IDs in release CI, owner sets the variables), F07, F09, F00.
4. **Small features, the rest:** F01 and F02 (after U03), F03, F04 (after U04), F05v, F05, F06c-d.
5. **Per-agent model:** C1 P0-P7, P12-P14 (schema 14), then C1 P8, P9, P11; then C3 B1-B7, B8-B10 (F5) and B11-B15 (F6) after C3 is refreshed.
6. **Plugins tab:** C5 M1-M13 (7a, 7b). Needs umbrella U.R and C1.P3.
7. **Self-evolution Graph 1** (schema 15): failure log, lessons, measures, pane.
8. **Ghost Phases A and B** (C6 H1-H14, verify-a).
9. **Self-evolution Graph 2:** draft-PR fixes behind cards.
10. **Self-evolution Graph 5:** ADAM bridge (needs only Graph 1; can run beside 8-9).
11. **Self-evolution Graph 3:** provider lines and switching (needs C1.P5, C1.P7).
12. **E3 capture** (self-evolution Graph 4, then Ghost H15-H16) only after both gate lines below.
13. **Agent board and federation**, each phase only after the owner approves it: Phase B (BD0-BD7; its schema step is assigned after 15), then Phase G, then Phase F.
14. **Later, each a new owner decision:** C5 7c (plugin engine), learned grants as grant cards, a read-only GHOST-Chimera bridge, linking the `adam-*` crates.

## Gates

The orchestrating session adds a line here, at the start of a line, only after checking the fact. Self-evolution H10 greps for them.

* A1 line, format `A1: stable signing shipped <version>`: written when a release signed with a stable identity has shipped and an update kept its Screen Recording and Accessibility grants.
* Privacy floor line, format `PRIVACY-FLOOR: approved <date>`: written by the owner after reading [heron-self-evolution.md](heron-self-evolution.md) §10.
* Agent board and federation lines, formats `BOARD-B: approved <date>`, `BOARD-G: approved <date>`, `BOARD-F: approved <date>`: written only after the owner approves that phase of [heron-agent-board-and-federation.md](heron-agent-board-and-federation.md). BD0, GU1 and FD1 grep for them.

## Open questions for the owner

1. **Signing identity (audit A1).** Developer ID, or a self-signed certificate with a fixed designated requirement? It fixes the Keychain prompts and lost privacy grants on every update, and it gates E3.
2. **Privacy floor.** Approve [heron-self-evolution.md](heron-self-evolution.md) §10 as written (writes the gate line).
3. **Keystrokes in E3** (self-evolution OQ5). Recommended: no keystroke capture in E3's first version.
4. **E3 store** (self-evolution OQ4): Harness2 sealbox or a Rust-side encrypted store. Recommended: whichever is ready when A1 lands.
5. **Learned grants** (self-evolution OQ2): drop, or later as grant cards. Recommended: grant cards, after draft-PR fixes have run for a month.
6. **Provider switching for tainted sessions** (self-evolution OQ3, umbrella X4). Recommended: X4, a tainted session stays on its provider.
7. **ADAM proposals are tainted** (self-evolution OQ1): may the owner's click still accept them, given they change only ADAM's state? Recommended: yes.
8. **Plugin script engine** (C5 OQ1): QuickJS, Rhai (as in code mode), a separate process, or none. Recommended: Rhai.
9. **Per-launch secret for owner-only routes** (umbrella D2). Recommended: only for `/api/borrowed/*` and `/api/plugins/*`.
10. **Borrowed CLI login** (umbrella D3): approve only C2's prototype now. Recommended: yes.
11. **Ghost settings** (umbrella D8, C6 Q1-Q7). Recommended: accept as written.
12. **GHOST-Chimera.** Keep using it beside Heron? If yes, a read-only metadata bridge needs its own design; if no, nothing to do.
13. **Owner actions outside the code:** create the Entra app and set the repository variables `HERON_GOOGLE_OAUTH_CLIENT_ID` and `HERON_MICROSOFT_OAUTH_CLIENT_ID` (F06); decide whether to take the Google client through verification to Production (the only end to the 7-day sign-out); in the ADAM repository, bump rusqlite to 0.43 and gate the embedder-download tests before any crate linking is considered.
14. **Agent board and federation** ([heron-agent-board-and-federation.md](heron-agent-board-and-federation.md) Open Questions): approve Phases B, G and F separately; recommended defaults: caps of 6 turns and 200,000 tokens per owner post; MCP for the local guest door; an A2A subset with Heron signatures for peers; no Heron-run relay (the owner's own tunnel); every share read asks; new peers are inbox-only.
