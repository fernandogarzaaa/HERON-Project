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
| Machine sources | "Heron can read the whole machine" (installed apps, browser history, AI session history) folds into E3, design only until the owner approves | [heron-self-evolution.md](heron-self-evolution.md) §10.1 and Graph 4b, [heron-ghost.md](heron-ghost.md) §6, BRD-13 in [heron-agent-board-and-federation.md](heron-agent-board-and-federation.md) (branch `docs/agent-board-federation`) |

## Docs in this batch

| Doc | Status | Work units | What it covers |
|---|---|---|---|
| [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) | Partly built (F00-F03; F05 except the preset research F05v-presets; F08 single-provider slice), merged into `integration/0.4.2`, not `main`; rest draft | 21 | Bulk delete, expiry, scheduled runs out of the sidebar, Don't-ask UI, install buttons, client IDs in CI and MCP presets, Google secret at runtime, capabilities block |
| [heron-providers.md](heron-providers.md) (C1) | Draft, refreshed | 17 | Provider keys, CLI detection, model refs and routing: the base of per-agent model |
| [heron-model-hub.md](heron-model-hub.md) (umbrella) | Draft, refreshed | 9 | Shared glossary, gates, owner-only routes, build order for C1-C6 |
| [heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md) (C5) | Draft, revision 2 | 14 | Plugins tab: MCP registry, private servers, data-only bundles |
| [heron-self-evolution.md](heron-self-evolution.md) | Draft, revision 2 | 45 | Failure log, lessons, draft-PR fixes behind cards, self-knowledge, E3 capture behind the privacy floor, machine sources (E3-M), ADAM bridge |
| [heron-ghost.md](heron-ghost.md) (C6) | Draft, refreshed | 18 | Ghost ladder and quiet filter (policy only); GHOST-Chimera status |

Not refreshed in this batch (line numbers still at `28fa551b`): [heron-bots.md](heron-bots.md) (C3, needed for per-agent model F5/F6), [heron-borrowed-cli-login.md](heron-borrowed-cli-login.md) (C2), [heron-artifacts.md](heron-artifacts.md) (C4). C3 needs a refresh before its units start.

## Build order

Schema step numbers are assigned by the coordinator in this order: 12 Agent Link Phase 2 (`to_v8` renumbered), 13 small-features F00, 14 C1.P1, 15 self-evolution SE0. A branch that reaches `main` out of order is renumbered at merge.

1. **Bug units first** (coordinator's list from `heron-0.4.1-audit.md` and `heron-audit-2026-12-18.md`): signing and Keychain (A1 stable identity, A2 key cache, B1 no key minting), the 401 config check, the open review items, then the rest. U03 (B2 foreign-key deletes) and U04 (permission side of Don't ask, including D2) are prerequisites below.
2. **Agent Link Phase 2** (schema 12).
3. **Small features, quick wins:** F06a and F06b (client IDs in release CI, owner sets the variables; the Microsoft variable is on hold), F07, F09 (both after F04a in the `src/**` chain). F00 is built on `feat/conversations-expiry`.
4. **Small features, the rest:** F04 (after U04), F05v-presets, F06c-d. Built on pushed branches merged into `integration/0.4.2` (owner cleared them 2026-12-17): F01, F02 and F03 on `feat/conversations-expiry`; F05v-cli and F05 on `feat/install-buttons`.
5. **Per-agent model:** a single-provider slice (small-features F08a, F08b) is built on `feat/per-agent-model`; the `NamedAgent.model` field it adds is an owner call recorded in the umbrella. Then C1 P0-P7, P12-P14 (schema 14), then C1 P8, P9, P11; then C3 B1-B7, B8-B10 (F5) and B11-B15 (F6) after C3 is refreshed.
6. **Plugins tab:** C5 M1-M13 (7a, 7b). Needs umbrella U.R and C1.P3.
7. **Self-evolution Graph 1** (schema 15): failure log, lessons, measures, pane.
8. **Ghost Phases A and B** (C6 H1-H14, verify-a).
9. **Self-evolution Graph 2:** draft-PR fixes behind cards.
10. **Self-evolution Graph 5:** ADAM bridge (needs only Graph 1; can run beside 8-9).
11. **Self-evolution Graph 3:** provider lines and switching (needs C1.P5, C1.P7).
12. **E3 capture** (self-evolution Graph 4, then Ghost H15-H16) only after the `A1`, `E3-DECISIONS` and `PRIVACY-FLOOR` gate lines below; **machine sources** (self-evolution Graph 4b: installed apps, browser history, AI session history) after Graph 4 and the `MACHINE-SOURCES` line.
13. **Later, each a new owner decision:** C5 7c (plugin engine), learned grants as grant cards, a read-only GHOST-Chimera bridge, linking the `adam-*` crates.

## Gates

The orchestrating session adds a line here, at the start of a line, only after checking the fact. Self-evolution H10 greps for them.

* A1 line, format `A1: stable signing shipped <version>`: written when a release signed with a stable identity has shipped and an update kept its Screen Recording and Accessibility grants.
* Privacy floor line, format `PRIVACY-FLOOR: approved <date>`: written by the owner after reading [heron-self-evolution.md](heron-self-evolution.md) §10.
* E3 decisions line, format `E3-DECISIONS: store=<sealbox|rust> keystrokes=<no|yes> approved <date>`: written by the owner when answering open questions 3 and 4 below.
* Machine sources line, format `MACHINE-SOURCES: approved <date> safari=<no|helper> search=<yes|no> text=<no|optin>`: written by the owner after reading [heron-self-evolution.md](heron-self-evolution.md) §10.1 and answering open questions 14-19 (or accepting the recommendations: `safari=no search=yes text=optin`). The `PRIVACY-FLOOR` line does not approve §10.1. Self-evolution Graph 4b greps for it; `search` decides whether `machine_search` is built, `text` whether message text may be kept, `safari` whether the helper is built.

## Open questions for the owner

1. **Signing identity (audit A1).** Developer ID, or a self-signed certificate with a fixed designated requirement? It fixes the Keychain prompts and lost privacy grants on every update, and it gates E3. **Answered 2026-12-17:** a self-signed certificate with one stable identity for every build; no Developer ID for now. The `A1` gate line is still written only after a release ships and keeps its grants.
2. **Privacy floor.** Approve [heron-self-evolution.md](heron-self-evolution.md) §10 as written (writes the gate line). This does not approve §10.1 (machine sources), which has its own line and questions 14-19.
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
13. **Owner actions outside the code:** create the Entra app (**on hold**, owner 2026-12-17: skip it and leave Microsoft sign-in as is for now) and set the repository variables `HERON_GOOGLE_OAUTH_CLIENT_ID` and `HERON_MICROSOFT_OAUTH_CLIENT_ID` (F06); decide whether to take the Google client through verification to Production (the only end to the 7-day sign-out); in the ADAM repository, bump rusqlite to 0.43 and gate the embedder-download tests before any crate linking is considered.
14. **Machine sources: which apps** (self-evolution MS-OQ1). On this Mac `ChatGPT.app` is `com.openai.codex`, `Grok Bot.app` is `com.anysphere.sand`, `Grok Build.app` is `com.todesktop.230313mzl4w4u92`, `Muse.app` is `com.meta.endo` with no visible session store. Recommended: switches keyed by bundle ID; local import only for Claude Code and `~/.codex` sessions; claude.ai, ChatGPT, Grok and Muse through their official export zips.
15. **Machine sources: AI message text** (MS-OQ2). Recommended: titles and metadata by default; message text per source, off by default, redacted.
16. **Machine sources: Safari** (MS-OQ3). Recommended: no Safari in the first build; later only through a separate helper that holds Full Disk Access, never Heron.app.
17. **Machine sources: retention** (MS-OQ4). Recommended: 14 days by default, 1 to 90 per source; the first import reads only that window.
18. **Machine sources: import interval** (MS-OQ5). Recommended: on enable, then every 6 hours while E3 is on and not paused.
19. **Machine sources: `machine_search`** (MS-OQ6), the only path from stored titles and text to a model. Recommended: yes, asks every time, desktop owner-typed untainted unshared sessions only, result tainted.
