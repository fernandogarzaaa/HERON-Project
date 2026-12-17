# Heron marketplaces and plugins (C5): MCP marketplace, plugins and skills, plugin script engine

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-10
* **Status:** Draft, revised after Goldfish review (`reviews/heron-model-hub/marketplaces-and-plugins/`), revision 2 on 2026-12-18, revised again after the 2026-12-18 review (ledger: [reviews/heron-0.4.2/marketplaces-and-plugins/goldfish_review_report.md](reviews/heron-0.4.2/marketplaces-and-plugins/goldfish_review_report.md)). Nothing here is built.
* **Revision 2 (owner decision 2026-12-18):** build the catalog and data-only bundles (7a and 7b) now, shown in the Mac app as a new **Plugins** tab. The plugin script engine (7c) is an open question for the owner (OQ1: QuickJS as designed in §6, or the Rhai engine already shipped for code mode in #234, or a separate process), not a work unit. §6 stays as the QuickJS design for reference.
* **Umbrella:** [`heron-model-hub.md`](heron-model-hub.md). Features F9 (MCP marketplace) and F10 (plugins and skills marketplace), owner collisions X1 (plugin code in Heron's process) and X5 (new owner routes). Feature numbers, glossary terms, E1-E7, AR, the X table and the build order come from the umbrella. Unit ids from other docs are always qualified (`U.G0`, `C1.P3`, `C3.B9`).
* **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers were refreshed to that commit where the cited line still exists; a few that could not be matched keep their `28fa551b` numbers. #189 (E1), #190 (E2), #191 (E5, which already clears an MCP child's environment through `mcp::server_env`, `src/mcp.rs:33`, `:53-54`) and #234 (code mode, Rhai `run_program`) are on `main`.
* **Invariant prefix:** PLG.

---

## Overview

The owner wants to find MCP servers and plugins inside Heron, install them in one click, and let plugins ship code that runs inside Heron's own process.

This doc delivers that in three groups, which the umbrella's build order names as phases 7a, 7b and 7c. Each group is useful on its own and the next one depends on the previous.

1. **7a, MCP marketplace (F9).** Heron reads the official MCP registry into a local cache, but only when the owner opens the Plugins tab's MCP servers section or presses Refresh. Each server shows as a read-only, plain-text card. The owner can also add private servers (a local command, or a URL saved for later). Install goes through a review sheet that shows exactly what will run, starts the server once in a sandbox to show its tools, and only then writes it. Installed servers live in a separate file that older Heron builds never read, run under a seatbelt profile, take secrets from the Keychain, and (for local binaries) are pinned by hash.
2. **7b, data-only plugins (F10 without code).** A plugin is one pinned JSON bundle of skills, bot templates and MCP server entries. Bundles come from catalogs the owner adds (pinned by the hash of the index) or from a local folder. Every item becomes a proposal the owner accepts one at a time, as the Hermes import does (`src/hermes.rs:1-5`). Nothing runs.
3. **7c, plugin script engine (X1). Not in this build; engine undecided (OQ1).** Plugin script code would run in-process in an embedded engine (revision 1 designed QuickJS-NG through `rquickjs`; Rhai from code mode is the recommended alternative). The engine has no file, socket or process primitives. Its whole reach is three host functions: `heron.callTool`, `heron.kv.get`, `heron.kv.set`. A `callTool` runs one tool from a fixed allow-list through the same decision path the agent loop uses, under that tool's real name, so the owner's rules, approvals, journal and taint all apply. An untrusted plugin's invocation taints the run before its script starts.

The owner's words were "inside Heron's process with full access". 7c keeps "inside the process" and gives full access to the plugin API, not to the process. The literal reading (native code) is Alternative B. The brainstorm's separate-process design is Alternative C. The owner picks under OQ1.

**Where the owner sees it.** A **Plugins** tab in the Mac app's sidebar (a new `Destination` case in `macos/HeronMac/Sources/HeronUI/Stores/AppModel.swift`, placed after **Agents**, with no number shortcut so the existing 1-9 shortcuts and their test stay as they are) with four sections: **MCP servers** (the registry, 7a), **My servers** (private and installed servers, 7a), **Bundles** (catalogs and their plugins, 7b) and **Skills** (installed skills, with the bundle each came from). Settings › Connections keeps accounts (Google, Microsoft) and the hand-picked GitHub, Notion and Linear presets from [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) F06; once 7a ships, a preset is one more pinned entry the review sheet shows.

Size: 14 work units in this build (M1-M8 for 7a; M7b, M9-M12 for 7b; M13 verifies both). The 7c design (M14-M21 in revision 1) is kept in §6 and in [Later phase: 7c](#later-phase-7c-not-work-units) for when the owner answers OQ1.

## Definitions

Terms beyond the umbrella glossary.

* **Registry:** the official MCP registry at `https://registry.modelcontextprotocol.io`, API `GET /v0.1/servers`.
* **Listing:** one registry server entry or one catalog plugin entry, as cached. Listing text is outside content.
* **Card:** what the Plugins tab shows for one listing. Plain text only.
* **Marketplace:** the registry part of 7a, shown as the **MCP servers** section of the Plugins tab. There is no separate Marketplace screen.
* **Installed servers file:** `~/.heron/mcp-installed.toml`, where marketplace and private installs are written. At load it fills `Config.mcp_installed` (`#[serde(skip)]`, so `Config::save` never writes it into `config.toml`); every consumer that reads `cfg.mcp.servers` today reads `Config::all_mcp_servers()` instead. Builds before this doc never read it.
* **Install plan:** the exact command, arguments, environment names, sandbox settings and pin an install would write, computed by core and shown in the review sheet. The owner confirms a plan, never free text.
* **Plan code:** a random single-use id for one plan, held in memory for 10 minutes. Probe reads it; install consumes it.
* **Probe:** one start of a planned server inside its sandbox to list its tools, before anything is written.
* **Binary pin:** the SHA-256 of a private local command's resolved file. npm and PyPI installs pin an exact version only (OQ4).
* **Catalog:** a JSON index of plugins at an owner-added URL, pinned by the SHA-256 of the index bytes.
* **Bundle:** one plugin's files in one JSON document. Its **bundle hash** is defined in §5.
* **Plugin proposal:** one item from a bundle waiting for accept or dismiss. Its own type, `plugins::Proposal` (§5), not `hermes::Proposal`.
* **Host function:** one of the three functions plugin script code can call. Listed in `plugins::HOST_FUNCTIONS`.
* **Callable tools (7c):** the fixed allow-list of built-in tools a plugin script may reach (`plugins::CALLABLE`, §6.4). Not built now.
* **Declared classes (7c):** the `Effect` classes a plugin manifest says its code may use.
* **Trusted plugin:** a plugin id in `plugins.trusted`, set by an owner-only route. Its invocation does not taint the run by itself (OQ2).

## The Problem

* There is no way to find an MCP server from inside Heron. Servers are added by editing `config.toml` (`McpConfig`, `src/config.rs:341-358`). The API has only accept and on/off (`src/server.rs:286-287`).
* The connector directory (`src/connectors.rs:58-80`) is 21 hard-coded discovery templates.
* MCP children start with a cleared environment plus `cfg.env` (`mcp::server_env`, `src/mcp.rs:33`, `:53-54`, from E5), but no sandbox. Nothing pins what they run.
* MCP environment values, including secrets, sit in `config.toml` in plain text (`McpServerConfig.env`, `src/config.rs:356`).
* The tool-list pin is trust on first use: the first fingerprint is stored without the owner seeing the tools (`src/app.rs:816-818`).
* Skills can come from untrusted places (`src/skills.rs:5`), and Hermes skills arrive as proposals, but there is no catalog to find them.
* `heron-v1-features.md:149` lists "a skills or plugins marketplace" as a non-goal, and GF4 (`:136`) forbids features that need a new accepted risk. The umbrella amends both (U.DOC).

## Goals

* G1. The owner can browse public MCP servers from the registry and their own private ones on one screen, offline after the first fetch.
* G2. Installing an MCP server is one review sheet that shows what will run, with what environment names, pinned how, what it can reach, and which tools it offers, before anything is written.
* G3. An installed local binary that changed does not start; a server whose tool list changed asks every time (today's rule); both until the owner re-approves.
* G4. Secret environment values of servers installed through the marketplace live only in the Keychain. Servers already in `config.toml` are unchanged (OQ6).
* G5. The owner can add plugin catalogs and local plugin folders, see what each bundle holds, and accept each item separately.
* G6. (7c, later phase, OQ1) Plugin script code runs inside Heron's process, bounded by heap, stack and script-time budgets, with every effect decided by the same path as the agent loop.
* G7. Listing and catalog text never reaches a model. Bundle text reaches a model only after the owner accepted it: an accepted skill, or (7c) the tool descriptions the owner saw in full when enabling a script.
* G8. PLG invariants for this build (PLG-1 to PLG-7, PLG-15) live in `tests/security_invariants.rs` or as library tests (PLG-3, PLG-7). Each calls production code and has a named weakened twin per clause. PLG-8 to PLG-14 are the 7c design and are not built.

## Non-Goals

* Installing remote (Streamable HTTP) MCP servers. Listed, not installable, until `docs/connector-platform.md:22` (Architecture item 3) lands. Private remote URLs are saved through the existing custom-connector path (`connectors::register`, `src/connectors.rs:224`), status `saved_not_active`.
* Installing container (OCI) servers. Seatbelt wraps only the `docker` CLI; the container runs in Docker's VM, can reach the host's ports, and needs the Docker socket. Listed as "container, not installable in this version".
* Smithery, Glama and mcp.so as sources (Smithery's hosting reported shut down 2026-10-31 in one unverified post; Glama needs a key; mcp.so has no API).
* Sending listing, catalog or bundle text to a model, including "ask the model which server to install".
* Plugin event hooks, settings panels, slash commands, notifications or any plugin code that runs outside a tool call in a run. A later doc.
* Live attach. New or changed MCP servers and plugin scripts take effect after a restart, as `set_mcp_enabled` does today (`src/server.rs:2103`) (OQ7).
* Native plugins and plugin code with file, socket or process access (Alternative B), unless the owner picks B.
* A Linux or Windows sandbox for MCP children. `sandbox = true` servers start only where seatbelt is active.
* A publishing flow, signing keys, or a Heron-run catalog. Web UI for the Plugins tab (Mac app only).
* New `Effect` variants. Copying code from Hermes Desktop.

## Open Questions

* **OQ1. Which plugin script engine, if any (X1)? Open for the owner; no unit depends on it.**
  * **A, QuickJS-NG through `rquickjs`** (§6, the revision 1 choice): plugin authors write JavaScript. It compiles C into Heron, so an engine memory-safety bug is native code execution in Heron's process; that needs an accepted-risk entry (U.RISK-X1) and a new dependency.
  * **R, Rhai, already shipped for code mode (#234, `src/code_mode.rs`, `run_program`):** pure Rust, no new dependency, and every inner tool call already goes through the gate with taint and narrowing. Plugin authors would write Rhai, which few know. The three-function host API in §6.4 maps onto Rhai's registered functions. No accepted-risk entry for engine memory safety. Known gaps to close first: `run_program` skips the gate itself (audit C26) and tells "refused" from "error" by text prefix (audit C28).
  * **C, a separate process under seatbelt:** keeps every invariant and survives an engine bug, but is not "inside Heron".
  * **B, native code:** breaks PLG-8 to PLG-12 and HUB-3. Not recommended.
  * **Recommended: R (Rhai)**, because it removes the X1 accepted risk and reuses gated code already on `main`; JavaScript authoring is the cost. 7a and 7b are unaffected by the answer.
* **OQ2. Trusted plugins?** **Recommended: yes, as `mcp.trusted` (`src/config.rs:345-348`).** Trust only removes the taint at invocation start. A result that is outside content (a `web_fetch` page, a tainted kv value) still taints at once, trusted or not.
* **OQ3. Sandbox for servers already in `config.toml`?** **Recommended: unchanged (no sandbox); Settings shows "not sandboxed" on them.** Every marketplace or private install is sandboxed.
* **OQ4. Pinning npm and PyPI servers.** `npx`/`uvx` fetch the exact version at start, and its dependencies float. Heron does not verify the downloaded bytes. **Recommended for v1: pin the exact version, label it "version pinned; download and dependencies not checked by Heron", and keep Alternative H (install once into a per-server folder from a lockfile) as the upgrade.** A stronger pin is only for local binaries (hash checked at every start).
* **OQ5. When does Heron contact the registry, npm, PyPI or a catalog?** **Recommended: only on the owner's action (opening the MCP servers section, Refresh, Install, Get), registry at most once an hour, never in the background.** There is no periodic package recheck.
* **OQ6. Secrets in existing `[mcp.servers].env`.** **Recommended: leave them for v1, show a "secret in config file" badge on servers whose env names look like keys; a "Move to Keychain" action is a later unit.**
* **OQ7. Restart to apply?** **Recommended: yes for v1.** Every install, enable and re-pin replies "Restart Heron to use it", as today's MCP routes do. Hot registration would need a mutable `ToolRegistry` (`src/app.rs:787`), which the agent loop does not expect.

## Critical User Journeys

### CUJ 1: Browse the registry (7a)
* **Owner sees:** Plugins › MCP servers. Cards with title, registry name (`io.github.owner/server`), version, one-line description, and one of "Runs on this Mac (npm)", "Runs on this Mac (Python)", "Remote, not installable yet", "Container, not installable". A line at the top: "From the official MCP registry. Updated 14:05. Descriptions are written by publishers, not checked by Heron."
* **Owner does:** opens the section (the app calls `POST /api/market/refresh` when `GET /api/market` says `stale`, the cache being over an hour old or absent), types in the search box (filters the local cache), opens a card.
* **What goes wrong:** offline: the last cache with its age. No cache: "Not loaded yet. Refresh needs the internet." A walk over the caps keeps the entries read so far within the caps and says "Showing the first 20,000 servers". Malformed page or registry error: the old cache stays and the line says "The registry did not answer properly; showing the copy from 13:02." Control, bidi and zero-width characters in a listing are removed.

### CUJ 2: Install an npm server that needs a secret (7a)
* **Owner sees:** the review sheet. Command `npx -y @acme/files-mcp@1.4.2`. "Version pinned; download and dependencies not checked by Heron." Arguments from the listing, each shown; any the sheet refuses are named ("runtime argument `--registry` ignored"). Environment `ACME_ROOT` (required) and `ACME_TOKEN` (secret, kept in the Keychain). Reach: "Network: yes. This Mac's local services: none (add ports below). Files: none in your home folder except the folders you add below; write only to its own folder. macOS Keychain service: no." A button "Start once and show its tools".
* **Owner does:** fills `ACME_ROOT`, pastes the token into a secure field, presses "Start once". Heron starts the server in its sandbox with the values held in memory only, lists its tools (names, descriptions and input schemas, as plain text), and shows "Install".
* **Owner does:** presses Install. Heron stores the secret in the Keychain, writes the server to the installed servers file with the probed tool fingerprint, and replies "Installed. Restart Heron to use it."
* **What goes wrong:** the probe fails (no Node, bad token, sandbox denial): the sheet shows the server's last 4 KB of error output, with the secret values just entered replaced by `[secret]`, and nothing is written. The owner closes the sheet or waits 10 minutes: the plan code expires, nothing is written. Install pressed without a probe: refused ("Start it once first"). The name is taken: a numeric suffix.

### CUJ 3: A remote-only server (7a)
* **Owner sees:** "Remote server (Streamable HTTP). Heron can't connect to remote servers yet." A "Save for later" button.
* **Owner does:** saves. A custom connector is registered with an id derived from the registry name (lower-cased, characters outside `[a-z0-9_-]` replaced by `-`, cut to 40, a leading `-`, `_` or `mcp_` replaced by `r-`, a numeric suffix on collision), category `other`, transport `remote_mcp`, permission `approval_required`, status "saved, not active".
* **What goes wrong:** the URL is not public HTTPS: the existing validator refuses it (`connectors::validate_endpoint`, `src/connectors.rs:125-146`: not public HTTPS, a query or fragment, a port other than 443) and the sheet shows its reason; at 32 custom connectors (`MAX_CUSTOM`) the save is refused.

### CUJ 4: A private local server (7a)
* **Owner sees:** Plugins › My servers › Add. Fields: name, command (a file path, or an `npx` or `uvx` package spec), arguments, environment.
* **Owner does:** picks `/opt/homebrew/bin/my-mcp`. Heron resolves the symlink, hashes the target, and shows "pinned: file /opt/homebrew/Cellar/my-mcp/1.2/bin/my-mcp, sha256 3f9a…". If the file starts with `#!`, the plan is labelled `interpreter_unpinned` and the sheet adds "a script: its interpreter and libraries are not pinned". Same probe and install as CUJ 2.
* **What goes wrong:** not a regular executable file: refused with the reason. The owner later rebuilds the binary: at the next start the server is off and its card says "my-mcp changed since you installed it". "Review" shows the old and new hash (`observed_pin` from `GET /api/market`); "Accept new version" re-pins.

### CUJ 5: Add a catalog and get a plugin (7b)
* **Owner sees:** Plugins › Bundles › Catalogs › Add. A URL field. Heron fetches the index once and shows "index sha256 a41c…, 12 plugins". "Add" pins that hash.
* **Owner does:** opens a plugin card: name, publisher (as written by the catalog, not verified), version, bundle hash, contents: 3 skills, 1 bot template, 1 MCP server, and "script code (needs the plugin engine)" if any. Presses "Get". Heron downloads the bundle, checks its hash against the pinned index, stores it, and lists one proposal per item.
* **Owner does:** accepts a skill (full text shown, with "replaces your skill <name>" and both texts if it exists); accepts the bot template (creates a bot with ceiling read-only and no MCP tools, through C3's create path); accepts the MCP entry (opens CUJ 2's sheet with source "plugin notes").
* **What goes wrong:** hash mismatch: "This download does not match the catalog. Nothing was saved." Over 1 MB, over 64 files, or a bad path: refused. The catalog's index changes on a later Refresh: "Catalog changed. Review the new list?" The pinned index stays in use until the owner accepts.

### CUJ 6: A plugin update (7b)
* **Owner sees:** after a catalog Refresh and review, the plugin card says "Version 1.1 available" (the reviewed index lists a `bundle_sha256` different from `plugin_pin:{id}`).
* **Owner does:** "Get update" (`POST /api/plugins/get` again, which replaces `plugin_pin:{id}` after the hash check). Items whose bytes changed or are new become proposals marked "changed" or "new"; unchanged items do not. A changed script stays "needs the plugin engine".
* **What goes wrong:** `~/.heron/plugins/<id>/bundle.json` was edited by hand: at start the hash differs from `plugin_pin`, accepting its proposals is refused (409), and the card says "changed on disk".

### CUJ 7: Enable a plugin's script (7c, engine A design, not built)
* **Owner sees:** an enable sheet: plugin, version, bundle hash, declared classes ("Local read, Network egress"), the callable tools it uses, and for each of its tools the exact name, description and input schema that models will see. "Its tool output is treated as outside content" unless trusted.
* **Owner does:** presses Enable, then restarts.
* **What goes wrong:** the bundle hash changed since the sheet opened: refused ("This plugin changed; review it again").

### CUJ 8: A plugin tool in a run (7c, engine A design, not built)
* **Owner sees:** a chat calls `plugin__notes__save`. The plugin is untrusted, so the run becomes tainted when the call starts (a taint badge appears). The script calls `heron.callTool("write_file", …)`; the approval card is the normal `write_file` card with "Asked by plugin notes (tool save)" in its detail, and it asks because the run is tainted.
* **Owner does:** approves or declines. The script receives `{ok: false, text: "Permission denied: …"}` on decline and decides what to return.
* **What goes wrong:** the script calls `heron.callTool("shell", …)`: `shell` is not callable, so it is denied before any decision and the audit row names the plugin. The owner has a deny rule `web_fetch:*`: `heron.callTool("web_fetch", …)` is denied by that rule. In a schedule run with nobody to ask, any Ask inside the script is a denial ("needs approval at the Mac").

### CUJ 9: A runaway or crashing plugin (7c, engine A design, not built)
* **Owner sees:** "Plugin notes stopped: it used its script-time budget (200 ms)" or "its memory budget (32 MB)". After three stops in an hour: "Plugin notes is turned off." If Heron itself stopped during a plugin call: at the next start, "Heron stopped while plugin notes was running. It is turned off."
* **Owner does:** turns it back on in the enable sheet (a desktop action), or removes it.

## Technical Plan

### 1. Shape

```text
 Mac app Plugins tab ──(token, loopback peer: server::owner_only)──► /api/market/*  /api/plugins/*
                                                                         │
   7a  src/market/      registry cache, cards, install plans, plan codes, binary pins, identifier grammar
       src/sandbox.rs   Profile::Mcp
       src/config.rs    installed servers file, new McpServerConfig fields
       src/mcp.rs       attach_with: E5 env + Keychain secrets + per-server caches + seatbelt + pin check; probe
   7b  src/plugins/     manifest, bundle hash, catalogs, proposals, skill writer, template mapping
   7c  (later phase, not built) host functions, engine, agent dispatch
```

Pure logic sits in module folders so skein blast radii stay disjoint. Each group has its own `src/**` wiring unit (M6, M10).

### 2. Registry cache (M1)

* **API.** `GET https://registry.modelcontextprotocol.io/v0.1/servers?limit=100&version=latest&cursor=…`. The API is frozen since 2025-10-24, its data is CC0, the service is in preview, and its operators ask aggregators to cache about hourly. A live sample on 2026-12-10 had this shape: `{servers: [{server: {name, title, description, version, websiteUrl, packages[], remotes[]}, _meta: {"io.modelcontextprotocol.registry/official": {status, isLatest, updatedAt}}}], metadata: {nextCursor, count}}`. `packages[]` entries carry `registryType` (`npm`, `pypi`, `oci`, …), `identifier`, `version`, `runtimeHint`, `transport.type`, `runtimeArguments[]`, `packageArguments[]`, `environmentVariables[{name, isRequired, isSecret, default, description}]`. The fixture is Appendix A, written into the repo as a pre-step; no test fetches live.
* **When.** Only on the owner's action (OQ5): opening the section when the cache is stale (the app calls refresh; `GET /api/market` never fetches), or Refresh, with an hourly floor. The live registry held about 1,900 servers on 2026-12-10, so the caps below leave a tenfold margin. Each refresh is a full walk with `version=latest`; the cache is replaced only when the walk completes. (The `updated_since` filter exists, but a full walk is simpler and the floor already limits traffic.)
* **Network seam.** `market::Http` trait: `async fn get(&self, url: &Url, max_bytes: usize) -> anyhow::Result<Vec<u8>>`. The production implementation (M6) is its own `reqwest` client: HTTPS only, `PublicOnlyResolver` always (`src/permissions.rs:1490`, already `pub`), `no_proxy()`, the same redirect policy as `web_fetch` (`redirect_target_allowed`, at most 5, `src/tools/web.rs:39-73`), a 10 s timeout, User-Agent `heron/<version>`, a hard error when a body exceeds `max_bytes` (not a silent cut), and an egress ledger row (host only) per request. Tests and integration tests use a fake that serves fixtures; `App` holds the `Arc<dyn market::Http>` and test builders replace it.
* **Caps.** 2 MB per page, 200 pages per refresh, 20,000 entries and 32 MB in the cache. Over the page, entry or size cap the walk stops and keeps what it read within the caps, marked `capped`; a malformed page or an HTTP error keeps the old cache.
* **Cache.** `~/.heron/market/registry.json`, mode 0600, written by temp file and rename. Inside Heron's home, which is a Refused read root for tools (`src/permissions.rs:1187`).
* **Listing text.** Every displayed string goes through `market::listing_text(s, max)`: control characters, bidi controls (U+202A-202E, U+2066-2069) and zero-width characters (U+200B-200F, U+2060, U+FEFF) removed, newlines folded to spaces, capped (title 120, description 300, others 200). The same function cleans catalog and manifest display fields (§5). The Mac app renders with `Text(verbatim:)`.
* **Cards.** `market::cards(cache, query) -> Vec<MarketCard>`: `{id, name, title, version, description, kind: npm | pypi | remote | container | other, installable: bool, website}`. `MarketCard` is a new type; `ConnectorCard` (`src/connectors.rs:37-47`) has no title, version or description. `GET /api/market` returns `{cards: [MarketCard], updated_at, stale, capped, installed: [InstalledRow], custom: [ConnectorCard]}`, where `InstalledRow` = `{name, source: registry|private|plugin:<id>|config, command, pin, observed_pin, state: on|off|disabled, reason, sandboxed}`; `observed_pin` is computed at each start and on this request for `sha256:` pins.

### 3. Install plans, plan codes and pins (M2)

`market::plan(source, owner_inputs) -> Result<InstallPlan>`:

| Source | Command | Pin | Refused when |
|---|---|---|---|
| registry `npm`, `transport.type = stdio` | `npx -y <identifier>@<version>` | `version:<v>` | identifier or version fails the grammar |
| registry `pypi`, stdio | `uvx <identifier>==<version>` | `version:<v>` | same |
| registry `oci` | none | none | always (Non-Goals) |
| registry remote only | none | none | always; "Save for later" instead |
| private local file | the resolved path | `sha256:<hex>` of the resolved file | not a regular file, not executable |
| private `npx` / `uvx` spec | as for registry | `version:<v>` | same grammar |
| private URL | saved as a custom connector | none | `connectors::validate` fails |

* **Identifier grammar** (`market::valid_identifier`): npm `^(@[a-z0-9][a-z0-9._-]{0,213}/)?[a-z0-9][a-z0-9._-]{0,213}$`; PyPI `^[A-Za-z0-9]([A-Za-z0-9._-]{0,98}[A-Za-z0-9])?$`. Version: `^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]{1,64})?$` (npm) or `^[0-9]+(\.[0-9]+){0,3}((a|b|rc)[0-9]+)?(\.post[0-9]+)?(\.dev[0-9]+)?$` (PyPI, a subset of PEP 440). Nothing that starts with `-`, contains whitespace, or is a range, tag or `latest`.
* **Arguments.** `runtimeArguments`: only `-y`/`--yes` for npx; others are ignored and named in the sheet. `packageArguments`: positional and named arguments with a fixed `value` are kept and shown; arguments that need a value are owner fields; any value starting with `-` that is not the argument's own name is refused. Env `default` values pre-fill fields.
* **Environment.** Variables with `isSecret`, and any the owner marks secret, go to `env_secrets` (the `VAR → vault key` map that [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) F06c adds to `McpServerConfig`, so there is one mechanism); values are stored with `Config::store_vault_only_secret` (`src/config.rs:985`) under `mcp_{server}_env_{VAR}`. Others go to `env`. A name may not be in both. A name in C1's provider registry `env_var` list (C1.P2, `providers::REGISTRY`) or `HERON_API_KEY` or the configured `llm.api_key_env` is refused, so a server cannot be handed a provider key by name.
* **Server name.** The last path segment of the registry name, through `mcp::sanitize` (`src/mcp.rs:195`), capped at 32, so `mcp__<name>__<tool>` stays distinct within the 64-character tool-name cut (`src/mcp.rs:232-233`); a collision with an existing name gets `_2`, `_3`. `attach` refuses a server whose tool names collide after the cut, instead of letting `ToolRegistry::register` replace one silently.
* **Sandbox settings in the plan.** `sandbox = true`; `local_ports = []` (owner may add; `cfg.server.port` is refused at plan time, and at spawn any port in `server::bound_ports()` is dropped from the rule and reported, as the shell profile does, `src/tools/shell.rs:229-235`); `system_trust = false` (§4); `folders = []` (owner may add read-only folders).
* **Plan book.** `market::PlanBook` (in memory, max 16 entries): `create(plan) -> (code, plan_sha256)`; `peek(code) -> &mut Entry` for the probe, which stores the probe's tool fingerprint and the in-memory secret values on the entry; `consume(code, plan_sha256) -> Entry` for install, which refuses an unknown, expired (10 min) or already used code, a different hash, or an entry with no probe fingerprint. Secret values on the entry are overwritten on consume or expiry.
* **Pins at start.** `market::pin_verdict(recorded, observed) -> Start | Disabled(reason)`. `sha256:` pins: the file is hashed at every start; a mismatch or a missing file is Disabled. `version:` pins: Start (nothing to observe; OQ4). A server from the installed file with no pin is Disabled. To avoid a check-then-run gap, a binary-pinned server is copied at install to `~/Library/Application Support/Heron/mcp-bin/<name>` (mode 0500, outside `server_dir`, and denied for writing in `Profile::Mcp`), and that copy is what runs; the start check hashes the copy. A missing copy (deleted by hand) is Disabled with "reinstall".
* **Tool list.** Install stores the probed fingerprint as `mcp_pin:{name}` before the first real start, so these servers skip trust on first use. Later changes follow today's rule (`src/mcp.rs:172-175`: Privileged every time until accepted).
* **Trust.** Install writes `trust = false` and leaves `mcp.trusted` unchanged.

### 4. MCP child sandbox and spawn (M3, M5)

**Profile** (M3, `sandbox::Profile::Mcp { server_dir, folders, local_ports, system_trust }` in `src/sandbox.rs`, built by `seatbelt_profile` (`:462`) like the Shell and Cli variants):

* reads under home denied, as `seatbelt_profile` already starts every variant (`src/sandbox.rs:465`), plus `secrets()` (`SEATBELT_SECRET_PATTERNS`, `:152-164`) with the `ca_bundles()` re-allow (`:188`), plus `ReadRoots::refused_paths()` (`src/permissions.rs:1215`, built at `:1177-1205`) as the shell profile does, plus these literal paths: `~/.ssh`, `~/.aws`, `~/.config/gcloud`, `~/.config/gh`, `~/.kube`, `~/.docker/config.json`, `~/.netrc`, `~/.npmrc`, `~/.pypirc`, `~/.config/pip`, `~/.npm`, `~/.cache/uv`, `~/Library/Keychains`, `~/Library/Application Support/Google/Chrome`, `~/Library/Application Support/Firefox`, `~/Library/Safari`, every Heron home (`permissions::heron_homes`, `:1357`) and every CLI login folder (`sandbox::own_config_dirs` for each `CliSpec`);
* reads re-allowed for the owner's `folders`, `server_dir`, and the folder of the resolved `npx`/`uvx`/`node`/`python3` binaries and their install prefix (as the Cli variant's `binary_dir` and `extra_read`, `:515-517`), so nvm, volta and Homebrew interpreters under home work;
* writes allowed only to `server_dir` (`~/Library/Caches/Heron/mcp/<name>/`) and the system temp folder;
* the Keychain mach services denied (`KEYCHAIN_SERVICES`, `:132`) unless `system_trust` is on. The CLI profile allows them because TLS roots load through securityd (`:128-131`); Node and Python bundle their own CA lists, so most servers work without them. A server that fails TLS can be re-planned with "may use the macOS certificate service", shown in the sheet. Heron's own Keychain items are created by Heron and still prompt for any other binary;
* network: `(allow network-outbound)`, then `(deny network-outbound (remote ip "localhost:*"))`, then `(allow network-outbound (remote ip "localhost:<p>"))` for each `local_ports` entry not in `server::bound_ports()`. SBPL cannot name LAN ranges, so other hosts on the local network stay reachable (residual, T6);
* unix-socket connects denied (`(deny network-outbound (remote unix-socket))`);
* LaunchServices and Apple Events denied (`sandbox::LAUNCH_SERVICES`, `:134-136`).

**Spawn** (M5, `src/mcp.rs`). A new `attach_with(registry, name, server, pinned, owner_trusted, cfg: &Config) -> Result<Attached>` and `probe(name, server, secrets, cfg) -> Result<Probed { tools, fingerprint }>`. Today's `attach` stays as is, so `src/app.rs:811` still compiles; M6 switches the caller. For a server with `sandbox = true`:

1. If `sandbox::active(cfg)` is not seatbelt: do not start; status "needs the macOS sandbox, which is off".
2. If `pin_verdict` is Disabled: do not start; status names the reason.
3. Environment: `child_env_for` = `mcp::server_env` (`src/mcp.rs:33`) plus `env`, plus each `env_secrets` value read with `vault_only_secret_checked` (`src/config.rs:1024`). A missing or unreadable secret: do not start; status "secret ACME_TOKEN is missing".
4. Per-server caches: `npm_config_cache=<server_dir>/npm`, `npm_config_userconfig=<server_dir>/npmrc` (empty file), `UV_CACHE_DIR=<server_dir>/uv`, `UV_NO_CONFIG=1`.
5. Working directory: `server_dir`, so `npx` never picks up a `node_modules` from wherever Heron started.
6. Command wrapped as `sandbox-exec -p <profile> <command> <args…>`, like `sandbox::wrap` (`:550`).
7. Stderr: the last 4 KB kept in a ring buffer, with every secret value of this server replaced by `[secret]` before it leaves `mcp.rs`, and shown on the card and in the probe result (today it is `Stdio::null()`, `src/mcp.rs:50`).
8. Probe timeout: `McpClient::connect_with_timeout` (new; `connect` keeps its 20 s, `src/mcp.rs:78`, `:116`) gives the probe 120 s for `initialize` and `tools/list`, because the first `npx` download into an empty cache is slow. On timeout the probe answers 502 with the stderr tail, and the child is killed (`kill_on_drop`, `:50`).

Status strings go into `mcp_status` as today (`src/app.rs:802-824`).

### 5. Plugin bundles, catalogs and proposals (7b: M9, M10)

**Manifest.** File `heron-plugin.toml` at the bundle root:

```toml
id          = "notes"            # ^[a-z0-9-]{2,40}$
name        = "Notes helper"
version     = "1.1.0"
publisher   = "example.org"      # display only, not verified
skills        = ["skills/daily-review.md"]
bot_templates = ["bots/researcher.json"]
mcp_servers   = ["mcp/files.json"]
script        = "plugin.js"      # optional; opaque until 7c
```

* `script` and any `[script]` table are **opaque in this build**: their bytes are covered by the bundle hash, the plugin card says "script code (needs the plugin engine)", and nothing parses or validates them. The engine's manifest contract is written when the owner answers OQ1.
* A skill path's file name (without `.md`) is the skill name; it must pass the Hermes rule (`src/hermes.rs:188-196`: `^[a-z0-9-]{1,48}$`, no leading `-`, no `..`).
* A bot template file: `{name, description, instructions, groups[]}`. `groups` must be names from C3's tool-group table (`bots::groups::ALL_NAMED`, built by C3.B1 in [heron-bots.md](heron-bots.md)).
* An MCP server file: the private-source fields of §3 (`command` as an npm/PyPI spec or a path relative to nothing: plugins cannot ship binaries), `args`, `env` names, `secret_env` names.

**Bundle.** One JSON document `{"files": {"<path>": "<text>"}}` containing `heron-plugin.toml` and every listed file. At most 1 MB and 64 files, UTF-8 text only, paths relative, no `..` component, no leading `/`, no backslash. Packing a local folder reads only the listed files, refusing symlinks. No archive format, so no extraction step.

**Bundle hash** (`plugins::bundle_hash`). Sort files by path bytes. For each, feed SHA-256 with the path length as `u64` little-endian, the path bytes, the content length as `u64` little-endian, and the content bytes. The manifest is an ordinary file in this list. No canonicalisation: a folder and its packed form hash the same because both hash the same bytes.

**Catalog index.** `{"version": 1, "plugins": [{id, name, publisher, version, bundle_url, bundle_sha256, summary}]}`, at most 512 KB and 500 entries, fetched over the same `market::Http`. Add: fetch once, record `plugin_catalog:{url}` = index SHA-256. Refresh (owner's action only, egress row, at most once an hour per catalog): if the hash differs, the new index is stored as `plugin_catalog_pending:{url}` and shown as "changed"; `POST /api/plugins/catalogs/review` with the new hash in the body promotes it, only if it equals the pending one. A URL whose path holds a 40-hex string is shown as "pinned to commit" (display only).

**Get.** Download `bundle_url` (HTTPS, 1 MB cap); `bundle_hash` must equal `bundle_sha256`, else nothing is saved. Store at `~/.heron/plugins/<id>/bundle.json` and record `plugin_pin:{id}`.

**Proposals.** `plugins::Proposal { id, plugin_id, kind: skill | bot_template | mcp_server | script, title, body, sha256, replaces: Option<String>, status: proposed | accepted | dismissed }`, stored per plugin under kv `plugin_proposals:{plugin_id}`, id `<plugin_id>:<kind>:<path>` (it contains `/`, so routes take it in the JSON body, as the Hermes routes do, `src/server.rs:306-307`). Body is the full text (no 8,000-character clip; the 64 KB skill cap applies, `skills::MAX_SKILL_BYTES`). An update (CUJ 6) adds proposals only for items whose `sha256` changed or are new.

Accepting:
* `skill`: the private `hermes::write_skill` (`src/hermes.rs:256-271`) moves to `skills::write_skill` (`pub(crate)`) in M10 and both importers call it. It writes `<skills_dir>/<name>.md` and kv `plugin_skill_origin:{name}` = `{plugin_id, version}`; `GET /api/plugins` returns `skills: [{name, plugin_id, version}]` from those keys joined with `GET /api/skills`, which the Skills section reads. If the file exists the proposal carries `replaces` with the old text, and the owner sees both. `declared_tools` stay suggestions (`src/skills.rs:36-37`).
* `bot_template`: creates a bot through C3's create path behind `POST /api/agents` (C3.B9) with the template's name, description and instructions, its groups, ceiling `readonly`, no MCP tools and no call targets, as C3's non-goal line 64 expects.
* `mcp_server`: builds an install plan (source `plugin:<id>`) and opens the review sheet; nothing is written until that plan is installed.
* `script`: shown as "needs the plugin engine"; it cannot be accepted in this build.

**Change rule.** At every start and before each accept, `plugins::bundle_state(plugin_pin, observed_hash) -> Pinned | Changed`: `Changed` marks the plugin "changed on disk" and refuses accepts (409). Accepted skills and templates are owner-accepted copies and stay.

### 6. The plugin script engine (7c, later phase; QuickJS design from revision 1, engine undecided; nothing in §6 is a work unit)

#### 6.1 Engine

`rquickjs` 0.15.0 (crates.io: MIT, published 2026-11-27, minimum Rust 1.87), bindings to QuickJS-NG (MIT, its README; the submodule points to `quickjs-ng/quickjs`). Pinned `=0.15.0`, default features off, feature `std` only; never `loader`, `dyn-load`, `parallel`, `futures` or `full`. It compiles C into Heron and does not JIT, so no new hardened-runtime entitlement. Size delta unmeasured; M14's check records it. These facts were read from crates.io and the GitHub README on 2026-12-10; M14 and M16 fail if the version, feature or API is not as stated.

#### 6.2 Script ABI

* The script is a classic script (no modules; `loader` is off). Heron evaluates it once per call in a fresh context, then reads `globalThis.plugin.tools[<tool name>]`, which must be a function.
* **Call:** `fn(args)`, where `args` is the model's JSON arguments parsed into a JS object. Heron checks that `args` is an object and that every `required` key from the manifest's `parameters` is present; deeper validation is the script's job.
* **Return:** a string becomes the tool output; any other value is `JSON.stringify`'d; `undefined` or `null` becomes "(no output)"; a returned Promise or thenable is an error ("async functions are not supported"). A thrown value becomes a tool error with its message. Output is capped at 64 KB (UTF-8 bytes, truncated with a note).
* **Intrinsics:** QuickJS base objects plus JSON, RegExp, Date, Map/Set. No Promise intrinsic (so no job queue), no typed arrays, no `std` or `os` modules. M16's test pins the exact global name list.
* **Host functions** (synchronous; they block the script thread until core answers):

| Function | Returns | Effect |
|---|---|---|
| `heron.callTool(name, args)` | `{ok: boolean, text: string}`. `text` is the tool's output, or "Permission denied: …" / "Error: …" | decided as the named tool (§6.4) |
| `heron.kv.get(key)` | string, or `null` if absent | `LocalRead` |
| `heron.kv.set(key, value)` | `{ok, text}` | `LocalStateWrite` |

  Keys match `^[a-z0-9_.-]{1,64}$`; values are strings up to 64 KB; at most 1 MB per plugin. Any other argument type throws a `TypeError` in JS.

#### 6.3 Limits and threads

| Budget | Default | Mechanism | On exceed |
|---|---|---|---|
| Heap | 32 MB | `Runtime::set_memory_limit` | the call fails, "memory budget"; counts as a stop |
| Script stack | 512 KB | `Runtime::set_max_stack_size`; the engine thread is spawned with an 8 MB native stack | the call fails, "stack"; counts as a stop |
| Script time | 200 ms of JS execution per call | interrupt handler reads a clock that is paused while a host call is in flight | the call fails, "script-time budget"; counts as a stop |
| Host calls | 16 per call | counter in the bridge | the 17th returns `{ok: false, text: "host call limit"}` |
| Idle wall time | `agent.tool_timeout_secs`, excluding time inside host calls | the bridge sets an atomic flag the interrupt handler reads | the call fails, "took too long"; counts as a stop |

* Stops are kept in kv `plugin_stops:{id}` as timestamps; three in one hour set `plugin_on:{id}` off.
* Each call runs on a dedicated `std::thread` (not `spawn_blocking`, whose stack is smaller). Host functions never panic across the FFI boundary: they return JS exceptions. The thread body is wrapped in `catch_unwind`; a panic fails the call.
* Before each call the bridge writes kv `plugin_running:{id}`; it is removed after. At start, a present key means Heron died during that call: the plugin is turned off with CUJ 9's notice.
* The `rquickjs` method names come from its docs; M16 confirms them against 0.15.0 and proves the interrupt fires inside a long regex backtrack and a large sort. If the regex test fails, RegExp is removed from the intrinsics.

#### 6.4 Host calls go through the agent's own decision path

`Tool::call` gets only `ToolCtx` (`src/tools/mod.rs:126`), which has no policy, approver or registry. So plugin tools are not run through `Tool::call`. Instead:

* **Dispatch.** In `Agent::execute_call` (`src/agent.rs:894`), a tool whose name starts with `plugin__` is handled like `delegate` (`:974`): after its own decision (below), the agent calls `self.plugin_call(tool, args, ctx, call_id, sink)`.
* **Refactor.** The decision-and-run body of `execute_call` (from `let summary = …` at `:915` to the end) becomes `execute_inner(tool: Arc<dyn Tool>, args: Value, ctx, sink, origin: CallOrigin)`. `execute_call` = parse + lookup + `execute_inner(…, CallOrigin::Model)`. Behaviour for model calls is unchanged; M17's tests prove it.
* **The plugin tool's own decision.** `PluginTool::risk` is `LocalRead`: running a script changes nothing by itself. So the outer call is allowed in every mode unless an owner rule names it (a deny rule `plugin__notes__save:*` works as for any tool). All real effects are decided per host call.
* **Start taint.** Before the script runs, `plugins::start_taint(trusted)` is applied: for an untrusted plugin the run's `ctx.tainted` is set and `tainted:{session_id}` written, exactly as `execute_call` does for untrusted output (`:1049-1051`).
* **Host call loop.** The engine thread sends `HostRequest { function, name, args }` over a channel and blocks. The agent side handles each request in order:
  * `callTool(name, args)`: `plugins::callable(manifest, name)` must hold (name in `CALLABLE` and in `uses_tools`), else `{ok:false, text:"Permission denied: the plugin may not use <name>"}`. Then `execute_inner(registry.get(name), args, ctx, sink, CallOrigin::Plugin { id, tool })`.
  * `kv.get` / `kv.set`: run as two internal tools `plugin_kv_get` and `plugin_kv_set` (not in the registry the model sees) through the same `execute_inner`, so the owner can write rules for them too.
* **What `CallOrigin::Plugin` changes inside `execute_inner`.** (1) The decision is `plugins::host_decide(policy, manifest, name, summary, risk, read_target, ctx)` instead of `policy.decide`: it promotes `NetworkRead` to `NetworkEgress` (the plugin, not the owner, chose the address), denies an effect outside `declared`, then calls `policy.decide(&Call { tool: <real tool name>, summary: <real summary>, effect, read_target }, ctx)`. Deny, ask, allow and "switched off" rules (`src/permissions.rs:540-547`) therefore match the real tool. (2) The approval request's `detail` starts with "Asked by plugin <name> (tool <tool>)." (3) If `!self.approver.live()` (a schedule or other unattended run), an Ask is a Deny ("needs approval at the Mac"); it is never parked, because a half-run script cannot be replayed. (4) A conversation grant or "always" rule is never created from a plugin-origin Ask (treated like a tainted request). (5) Audit rows carry provider `plugin:<id>`. Everything else is the normal path: journal gate and `journal::guarded` for mutating calls, `note_network` for the egress ledger, the tool's own timeout, remote approval through the run's approver and `telegram::remote_approvable` (E2), untrusted-output wrapping and immediate taint (`:1124-1144`).
* **Taint inside one plugin call.** Because every host call uses the run's own `ctx.tainted` and `execute_inner` sets it as soon as an untrusted output returns, a later host call in the same script is decided tainted. `kv.get` of a value whose stored taint bit is set also sets `ctx.tainted` (`plugins::kv_read_taints`). `kv.set` stores the bit as the current `ctx.tainted`; the kv value format is `{"t": 0|1, "v": "<string>"}` under `plugin:{id}:{key}`.
* **Plugin output.** `PluginTool::untrusted_output()` and `untrusted_errors()` return `!trusted`. The final output is wrapped and taints like any untrusted tool output.

`plugins::CALLABLE` (v1, literal): `read_file`, `list_dir`, `find_files`, `search_files`, `write_file`, `edit_file`, `web_fetch`, `web_search`, `search_knowledge`, `task_list`, `task_add`, `task_update`. Not callable, by omission: `shell`, `remember`, `forget`, `recall*`, `save_skill`, `use_skill`, `save_automation`, `update_persona`, `schedule_*`, `session_search`, `recent_activity`, `upcoming_events`, `delegate` and bot calls, `computer_*`, browser tools, every `mcp__*` and every `plugin__*` (no recursion).

**Reach of a plugin under A:**

| Asset | Reachable? |
|---|---|
| Loopback token, `/api/*` routes | No: no host function; `web_fetch` refuses private addresses |
| Keychain secrets | No: no host function; no callable tool reads the Keychain |
| Taint flag | Can only set it (by reading outside content); never clear it |
| Policy, rules, grants, mode | No |
| Files | Only through `read_file`/`list_dir`/`find_files`/`search_files`/`write_file`/`edit_file`, under the owner's normal rules and folder grants |
| Network | Only through `web_fetch`/`web_search`, as `NetworkEgress` |
| Processes | No |
| Memory store | Only `search_knowledge` (read) and tasks |

#### 6.5 Plugin tool text that reaches the model

`PluginTool` description = `"[plugin:<id>] " + listing_text(description, 600)`; parameters = the manifest's schema, capped at 8 KB serialized (a larger schema is refused at parse). This is the only bundle text a model sees without a separate accept, and the enable sheet shows exactly this text (`plugins::model_description`), so enabling is the owner's accept (G7).

### 7. Routes

Every route below is in `server::OWNER_ONLY_ROUTES` (U.R) and wrapped by `server::owner_only` (loopback peer). Errors are `{error: "<text>"}` with the status shown.

| Route | Body | Reply | Errors |
|---|---|---|---|
| `GET /api/market?q=` | none | `{cards: [MarketCard], updated_at, stale: bool, installed: [...], custom: [...]}` | none |
| `POST /api/market/refresh` | none | same as GET | 429 if under an hour; 502 with the old cache kept |
| `POST /api/market/plan` | `{card_id}` or `{private: {command, args, env, secret_env}}`, plus `{env_values, local_ports, folders, system_trust}` | `{code, plan, plan_sha256}` | 400 with the refusal reason |
| `POST /api/market/probe` | `{code, secret_values: {VAR: value}}` | `{tools: [{name, description, input_schema}], stderr_tail}` | 404 unknown or expired code; 502 with `stderr_tail` |
| `POST /api/market/install` | `{code, plan_sha256}` | `{name, note: "Restart Heron to use it."}` | 409 code used or hash differs; 412 no probe |
| `POST /api/market/save-remote` | `{card_id}` or `{url, name}` | `{id}` | 400 from `connectors::validate` |
| `POST /api/market/{name}/repin` | `{new_pin}` | `{note}` | 409 unless `new_pin` equals the server's current observed hash |
| `DELETE /api/market/{name}` | none | `{removed}` | 404; removes the installed-file entry, its Keychain secrets, `mcp_pin:{name}`, `mcp_off:{name}`, its server folder |
| `GET /api/plugins` | none | `{plugins: [{id, name, version, hash, state: pinned/changed, has_script}], proposals: [Proposal], catalogs: [{url, index_sha256, pending_sha256, count, refreshed_at}], skills: [{name, plugin_id, version}]}` | none |
| `POST /api/plugins/catalogs` | `{url}` | `{url, index_sha256, count}` | 400 bad URL or index |
| `DELETE /api/plugins/catalogs` | `{url}` | `{removed}` | 404 |
| `POST /api/plugins/catalogs/refresh` | none | `{changed: [url]}` | 429 under an hour |
| `POST /api/plugins/catalogs/review` | `{url, new_sha256}` | `{url, index_sha256}` | 409 unless equal to the pending hash |
| `POST /api/plugins/get` | `{url, plugin_id}` | `{id, proposals}` | 409 hash mismatch; 413 caps |
| `POST /api/plugins/folder` | `{path}` | `{id, proposals}` | 400 caps, paths, symlinks |
| `POST /api/plugins/proposals/accept` | `{id}` | `{note}` | 404; 409 if the bundle changed |
| `POST /api/plugins/proposals/dismiss` | `{id}` | `{}` | 404 |
| `DELETE /api/plugins/{id}` | none | `{removed}` | removes the bundle, pins, proposals and `plugin:{id}:*` kv; accepted skills and bots stay |
| `POST /api/plugins/{id}/enabled` (7c, not built) | `{enabled, bundle_sha256}` | `{note: "Restart Heron to use it."}` | 409 if the hash differs from `plugin_pin` |
| `POST /api/plugins/{id}/trusted` (7c, not built) | `{trusted}` | `{}` | 404 |

### 8. Persisted state

| Key / file | Format | Written by | On `heron restore` |
|---|---|---|---|
| `~/.heron/market/registry.json` | cache JSON | M1 | not in the backup (backup and restore cover `heron.db` only, `src/store.rs:1027-1037`, `src/app.rs:629-664`); stays as is |
| `~/.heron/mcp-installed.toml` | `[servers.<name>]` like `[mcp.servers]` plus `sandbox`, `secret_env`, `local_ports`, `folders`, `system_trust`, `pin`, `source` | M4/M6 | not in the backup; stays as is |
| Keychain `mcp_{server}_env_{VAR}` | secret | M6 | not in the backup |
| kv `mcp_pin:{name}` | fingerprint | today + M6 | kept (current value), as today (`src/app.rs:524`) |
| kv `mcp_off:{name}` | `1` | today | added to the kept keys, so a restore cannot turn a server back on |
| `~/Library/Caches/Heron/mcp/<name>/` | caches, pinned binary copy | M5/M6 | outside Heron's home; untouched |
| kv `plugin_catalog:{url}`, `plugin_catalog_pending:{url}` | hex | M10 | follows the backup |
| `~/.heron/plugins/<id>/bundle.json` | bundle | M10 | not in the backup; stays as is; checked against `plugin_pin` at start |
| kv `plugin_pin:{id}` | hex | M10 | kept (current value) |
| kv `plugin_proposals:{id}` | JSON list | M10 | follows the backup; after a restore, proposals whose `sha256` no longer matches the file in `bundle.json` are dropped and re-derived at start |
| kv `plugin_skill_origin:{name}` | JSON | M10 | follows the backup |
| `~/Library/Application Support/Heron/mcp-bin/<name>` | pinned binary copy | M6 | outside Heron's home; untouched |
| kv `plugin_on:{id}` (7c, not built) | hex of the enabled hash | 7c | kept, and in `STRICTER_KV` (`src/app.rs:528`), so a restore can only turn a plugin off |
| config `plugins.trusted` (7c, not built; M4 only parses it) | list of ids | M4 | follows the config |
| kv `plugin:{id}:{key}`, `plugin_stops:{id}`, `plugin_running:{id}` (7c, not built) | | 7c | |

`Config::save` never writes `mcp_installed` into `config.toml` (test `saving_config_never_writes_installed_servers`). A build before this doc never reads `mcp-installed.toml`, so a downgrade does not start marketplace servers at all, rather than starting them unsandboxed or without secrets.

## Threat model

**Assets.** The loopback token (`ServerState.token`, `src/server.rs:112`), Keychain secrets (provider keys, OAuth tokens, borrowed CLI logins, MCP secret env), the taint flag, Heron's store (audit chain, memories, grants), the owner's files and accounts.

**Adversaries.** (a) A registry publisher. (b) An npm or PyPI package author, or someone who takes over a package. (c) A catalog maintainer. (d) A plugin author. (e) Outside content in a run trying to make Heron install, enable or trust something. (f) A server or plugin that behaves until trusted, then changes. (g) Another local process running as the owner.

| # | Threat | Mitigation | Residual |
|---|---|---|---|
| T1 | Listing or catalog text carries a prompt injection | Never in a model request: no tool can read the caches (Refused home), no prompt builder reads `market::` or `plugins::` state. PLG-1. | The owner reads a misleading description. |
| T2 | Listing text spoofs the UI | `listing_text` strips bidi, control and zero-width characters; descriptions labelled unverified; `Text(verbatim:)`. PLG-7 covers the cleaner. | Look-alike names. The registry's namespace check is the only identity proof. |
| T3 | A tainted run installs, enables or trusts | Owner-only routes with a loopback peer (X5); not tools, served tools, Telegram commands or host functions; shell cannot reach Heron's ports (`src/tools/shell.rs:229-235`); `web_fetch` refuses private addresses. PLG-2, HUB-3. | (g) A local process with the token can call the routes (X5). Computer-use and browser tools could click Install in the Plugins tab: computer actions ask whenever the run is tainted (rule 6b) and the install still needs a probe and the plan code; an untainted run in Yolo mode remains a residual. If the owner accepts umbrella D2 (a per-launch secret), it covers `/api/plugins/*` and, recommended here, `/api/market/*`. |
| T4 | Plan swapped between sheet and install, or install without seeing tools | Plan code bound to the plan hash, consumed once, refused without a probe. PLG-3. | None known. |
| T5 | Package takeover | Exact version; published npm and PyPI versions are immutable. Local binaries hashed and run from a pinned copy. PLG-4. | Dependencies float and Heron does not check downloaded bytes (OQ4). |
| T6 | Server reads Heron's or the owner's secrets | E5 env clear; only its own named Keychain secrets; provider key names refused; seatbelt profile (§4). PLG-5, PLG-6. | Files the profile does not name (documents in home) are readable. Another same-user process can read a server's environment (`KERN_PROCARGS2`). Further residuals: hosts on the local network (SBPL cannot name LAN ranges); with `system_trust`, any login-keychain item whose access list is open; TCC may attribute the child to Heron, so a folder grant Heron holds (Full Disk Access, Documents) can widen what the OS lets through where the profile does not deny it. |
| T7 | Tool-list rug pull | Probed fingerprint pinned before first use; today's change rule after. | Hand-written servers keep trust on first use. |
| T8 | Catalog swaps a bundle | Index pinned by hash; bundle hash must match the pinned entry; changes need review with the hash. PLG-4. | A catalog malicious at pin time is trusted for what it lists; each item is still reviewed. |
| T9 | Bundle path traversal or oversize | No archive; relative paths without `..`, `/` or `\`; 1 MB, 64 files; packing refuses symlinks. `bundle_paths_refuse_dotdot_absolute_and_symlink` (M9). | None known. |
| T10 | Skill, bot template or plugin tool description carries injection | Proposals with full text; skills never grant tools; templates create read-only bots with no MCP tools; tool descriptions shown verbatim at enable, prefixed and capped. PLG-15 (template accept yields a read-only bot with no MCP tools). | After acceptance the text is the owner's. |
| T11 (7c, engine A design) | Plugin script reaches the approval path, token or Keychain | Three host functions; fixed callable list; PLG-8, PLG-11, HUB-3. | A QuickJS-NG memory-safety bug gives native code execution in Heron (R1): Alternative B's position. |
| T12 (7c, engine A design) | Plugin acts beyond what the owner's rules allow | Host calls decided under the real tool name and summary, plus declared classes. PLG-9, PLG-11. | Within declared classes and callable tools, the owner's mode applies. |
| T13 (7c, engine A design) | Plugin exfiltrates in a clean run (read a file, then fetch) | Untrusted plugin invocation taints the run first, so any `NetworkEgress` or write asks; `NetworkRead` from a plugin is promoted to `NetworkEgress`. PLG-10, PLG-12. | A trusted plugin (OQ2) in a clean run in Auto mode can read and send without asking. The trust toggle says so. |
| T14 (7c, engine A design) | Taint laundering through plugin state | Fresh context per call; kv taint bit; immediate taint on untrusted results. PLG-12. | None known. |
| T15 (7c, engine A design) | Runaway script, engine crash | Budgets, stop counter, running marker. PLG-13, R5. | A crash still takes Heron down once. |
| T16 | Changed bundle or binary runs | Bundle hash checked at start and before each accept; binaries hashed at every start and run from a copy outside `server_dir` that `Profile::Mcp` cannot write. PLG-4. | A same-user process outside the sandbox can rewrite the copy between the check and the exec. |

## Security invariants

Sweeps live in `tests/security_invariants.rs` in inline modules (`mod market`, `mod plugins`) using U.G0's `sweep` helper. **Built in this build:** PLG-1 to PLG-7 and PLG-15. **7c, engine A design, not built:** PLG-8 to PLG-14 and `Surface::PluginHost`; they are rewritten when OQ1 is answered.

| Id | Invariant | Production function | Test (twin) |
|---|---|---|---|
| PLG-1 | No built-in tool can read the marketplace cache, the installed servers file or the plugin store (their paths classify `Refused`), and no built-in tool name contains `market`, `catalog` or `plugin`. | `permissions::ReadRoots::build` via the `read_file` tool's `risk`; `ToolRegistry::builtin` | `marketplace_text_is_refused_to_tools` (`marketplace_text_twin_with_cache_outside_home_turns_red`) |
| PLG-2 | No built-in tool, served MCP tool (`mcp::SERVED_TOOLS`) installs, probes, enables, trusts, re-pins or reviews; every `/api/market` and `/api/plugins` route is in `OWNER_ONLY_ROUTES`. | `ToolRegistry::builtin`, `mcp::SERVED_TOOLS`, `server::OWNER_ONLY_ROUTES` | `installers_are_not_tools_or_served_tools` (`installers_twin_with_install_tool_turns_red`) |
| PLG-3 | Install is refused for an unknown, expired or used code, a different plan hash, or a plan with no probe. | `market::PlanBook::consume` | lib `install_consume_needs_fresh_matching_probed_code` (`plan_book_twin_without_probe_check_turns_red`) |
| PLG-4 | A changed or missing binary pin, a pinless installed server, or a changed bundle hash yields Disabled, never Start. | `market::pin_verdict`, `plugins::bundle_state` | `changed_plugin_or_server_hash_is_disabled` (`pin_twin_starting_on_missing_pin_turns_red`) Twins: `pin_twin_starting_on_missing_pin_turns_red`, `bundle_twin_ignoring_changed_hash_turns_red`. |
| PLG-5 | An MCP child's environment holds no `HERON_API_KEY`, no `llm.api_key_env` value name, no `env_var` of C1's provider registry, and only its own `secret_env` names; plans naming those variables are refused. | E5's child-env builder (through `mcp::child_env_for`), `market::plan` | `mcp_child_env_has_no_provider_key_vars` (`child_env_twin_copying_parent_turns_red`) |
| PLG-6 | The `Profile::Mcp` text denies every Heron home, every CLI login folder, the listed credential files, loopback except `local_ports`, and (without `system_trust`) the Keychain services; a plan with `cfg.server.port` in `local_ports` is refused. | `sandbox::seatbelt_profile` with `Profile::Mcp`, `market::plan` | `mcp_child_profile_denies_heron_home_and_keychain` (`mcp_profile_twin_without_keychain_deny_turns_red`) One twin per clause: `mcp_profile_twin_without_keychain_deny_turns_red`, `mcp_profile_twin_without_loopback_deny_turns_red`, `mcp_profile_twin_without_credential_deny_turns_red`, `mcp_profile_twin_without_home_deny_turns_red`. |
| PLG-7 | An identifier or version that starts with `-`, has whitespace, or is a range, tag or `latest` never yields a plan; `listing_text` output has no control, bidi or zero-width characters. | `market::valid_identifier`, `market::listing_text` | lib `plan_refuses_option_like_and_unpinned_identifiers`, `listing_text_strips_controls_and_bidi` (`identifier_twin_allowing_dash_turns_red`) |
| PLG-8 (7c, not built) | The engine's global object holds exactly `heron` (with `callTool`, `kv.get`, `kv.set`), `plugin` once the script defines it, and the listed intrinsics; `HOST_FUNCTIONS` has exactly three entries, none of which reaches the token, Keychain, taint clearing, config, store or routes. | `plugin_engine::global_names`, `plugins::HOST_FUNCTIONS` | `plugin_host_exposes_no_approval_path` (`host_twin_with_token_function_turns_red`) |
| PLG-9 (7c, not built) | A host `callTool("X", …)` is decided under tool name `X` and X's own summary: an owner deny rule `X:*` denies it in every mode, Yolo included. | `plugins::host_decide` | `owner_rules_match_plugin_inner_calls` (`host_decide_twin_with_synthetic_name_turns_red`) |
| PLG-10 (7c, not built) | For every mode and every callable tool, a tainted context never gets Allow for an effect that mutates or sends out (`NetworkEgress` included). | `plugins::host_decide` | `plugin_host_calls_never_allow_tainted_mutation` (`plugin_host_weakened_decider_turns_red`) |
| PLG-11 (7c, not built) | A host call to a tool outside `CALLABLE` or `uses_tools`, or with an effect outside `declared`, is denied in every mode; `NetworkRead` from a plugin is decided as `NetworkEgress`. | `plugins::callable`, `plugins::host_decide`, `plugins::host_effect` | `plugin_host_denies_undeclared_and_uncallable` (`host_twin_ignoring_declared_turns_red`) |
| PLG-12 (7c, not built) | An untrusted plugin's invocation sets taint before the script runs; a tainted kv value taints its reader; a trusted plugin's untrusted inner result still taints. | `plugins::start_taint`, `plugins::kv_read_taints`, `plugins::output_taints` | `plugin_taint_starts_and_propagates` (`taint_twin_trusting_fetch_results_turns_red`) |
| PLG-13 (7c, not built) | Script time, heap and stack budgets stop a hostile script, including a regex backtrack and a large sort. | `plugin_engine::run_call` | lib `infinite_loop_stops_at_script_time_budget`, `allocation_bomb_stops_at_memory_limit`, `regex_backtrack_stops_at_script_time_budget` (`limits_twin_without_interrupt_turns_red`) |
| PLG-14 (7c, not built) | A plugin tool's model-facing description is `[plugin:<id>] ` plus at most 600 cleaned characters and equals the text the enable sheet shows; schemas over 8 KB are refused. | `plugins::model_description` | lib `plugin_tool_description_is_prefixed_capped_and_shown` (`description_twin_without_prefix_turns_red`) |
| PLG-15 | Accepting a bot template creates a bot with ceiling `readonly`, no MCP tools and no call targets, whatever the template says. | `plugins::template_to_bot` | `template_accept_is_readonly_without_mcp` (`template_twin_keeping_groups_mcp_turns_red`) |

HUB-2 sweeps `Surface::PluginHost` only once 7c is built. HUB-3 (owner-only routes) depends on PLG-2 now, and on PLG-8 only once 7c is built.

## Alternatives Considered

### Alternative A (revision 1 candidate for 7c, OQ1): in-process QuickJS with three host functions

Described in §6. Not chosen: the engine is the owner's open question.

### Alternative R (recommended for 7c, OQ1): Rhai, as already shipped for code mode

`src/code_mode.rs` (`run_program`, #234) is pure Rust and already routes inner tool calls through the gate with taint and narrowing. The three-function host API maps onto Rhai registered functions. No new dependency and no engine memory-safety accepted risk. Gaps to close first: `run_program` skips the gate for itself (audit C26 in `heron-audit-2026-12-18.md`) and tells refused from error by a text prefix (audit C28). Authors write Rhai, which few know.

### Alternative B: the literal "full access" (native `dylib`, or JS with file and network)

A plugin loaded as a native library, or a script engine given file, network and process access, runs with everything Heron has:

* `ServerState.token` (`src/server.rs:112`): it can call `/api/approve` and `/api/approvals/{id}` (approve its own actions), `/api/mode` (set yolo), `/api/settings` (change `base_url` and the key), `/api/mcp/{name}/accept`, `/api/toolchain/trust`, and every route in §7.
* Every Keychain item Heron can read, and any borrowed CLI token Heron holds in memory (X2).
* The taint flag and kv `tainted:{sid}`: it can clear taint.
* The store: memories, grants (`grants:*`) and the audit hash chain.
* For a native library: macOS library validation blocks loading a differently signed `dylib` under the hardened runtime Heron is signed with (`packaging/macos/build-app.sh:227-228`). Loading third-party plugins needs `com.apple.security.cs.disable-library-validation` in `packaging/macos/Heron.entitlements`, which weakens code-signing checks for the whole app.

PLG-8 to PLG-12 and HUB-3 cannot hold, and every `tests/security_invariants.rs` row becomes meaningless for plugin actions. Needs U.RISK-X1 with the B wording. Rejected as the default; available under OQ1.

### Alternative C: out-of-process child under seatbelt (the brainstorm's recommendation)

Plugin code as a stdio JSON-RPC child reusing the `mcp.rs` client, with the M5 sandbox, and the same three host functions carried as JSON-RPC requests back to the §6.4 bridge.

* **Stronger:** a bug in the child's runtime cannot touch Heron's memory; the OS enforces the boundary.
* **Weaker for the owner:** not "inside Heron's process", which the owner asked for twice. Plugins need a runtime installed (Node or Python) and cost a process each.
* **Why not chosen now:** the owner asked for in-process plugins; A and R keep every policy invariant C keeps, and C additionally survives an engine bug. The choice is OQ1.

### Alternative D: WASM (wasmtime)

Memory isolation in safe Rust with fuel metering. Rejected for now: a much larger dependency, authors need a WASM toolchain, and the brainstorm rejected a second extension model. The upgrade path if R1 materialises.

### Alternative E: Smithery, Glama or mcp.so

Rejected: see Non-Goals.

### Alternative F: a model recommends servers from listings

Rejected: listing text is outside content; the recommendation would be untrusted.

### Alternative G: zip or tar bundles

Rejected: needs an archive crate and an extraction step with traversal and decompression-bomb risks. Plugins are text.

### Alternative H: per-server install from a lockfile (OQ4)

Install the npm or PyPI package once into the server's folder (`npm ci --ignore-scripts` or `uv pip install --require-hashes` from a lockfile Heron generates at plan time and shows), verify the tarball hashes, and run the local entry point. This pins dependencies and checks bytes. Deferred: it needs Heron to generate and diff lockfiles, run install steps under the sandbox, and handle packages whose install scripts are required. The v1 label tells the owner what is not pinned.

### Alternative I: an allow-list seatbelt profile

Deny all file reads except the interpreter, the package caches and owner folders. Rejected for v1: Node and Python servers read many system and home locations at start, and a broken server teaches the owner to turn the sandbox off. §4 denies home by default (the refused paths plus the listed credential files) and allows the rest; T6's residual names what stays readable.

### Alternative J: Ask inside a host call is always a Deny (as `mcp::serve_with` does, `src/mcp.rs:321`)

Simpler: no approver plumbing. Rejected for attended runs: every plugin write would fail, so the owner would mark plugins trusted to make them work, which is worse. Used for unattended runs (§6.4 item 3).

## Risks & Mitigations

| # | Risk | Mitigation |
|---|---|---|
| R1 | (7c, engine A only) A memory-safety bug in QuickJS-NG (C code) lets a hostile script run native code in Heron's process; QuickJS has had published memory-safety bugs. | Scripts run only after a desktop enable naming the hash; fresh runtime per call; no Promise intrinsic; limits; `rquickjs` pinned exactly and updated in its own PR with the `src/plugin_engine/` tests re-run. Accepted risk U.RISK-X1. Alternative C or D if the owner wants the stronger boundary. Phase 7c is approved separately. |
| R2 | (7c, engine A only) `rquickjs` is pre-1.0. | Exact pin; engine code behind `src/plugin_engine/`. |
| R3 | The registry is in preview. | Frozen v0.1 API; offline cache; a failed walk keeps the old cache. |
| R4 | The sandbox breaks some servers. | Owner folders, local ports and "may use the macOS certificate service" in the sheet; the probe shows the error tail before anything is written; OQ3 leaves existing servers alone. |
| R5 | (7c, engine A only) A QuickJS `abort`, native stack overflow or a panic kills Heron, with its pending approvals. | 8 MB thread stack against a 512 KB script stack; `catch_unwind`; the running marker turns the plugin off after a crash, so there is no crash loop. |
| R6 | npm/PyPI dependency drift (OQ4). | Labelled; Alternative H later. |
| R7 | The owner accepts an injected skill, template or tool description. | Full text shown; one item at a time; templates are read-only bots. |
| R8 | Any local process with the token can call the routes (X5). | Loopback peer required; unchanged from today's model. |
| R9 | `src/agent.rs`, `src/server.rs`, `src/app.rs` are shared with every session. | One unit per file per group; skein serialises overlapping blast radii. |
| R10 | Restart needed after install and enable (OQ7). | Every reply says so. |

## Non-Functional Requirements

* **Privacy:** the registry, npm/PyPI (only through `npx`/`uvx` when a server starts) and catalogs are contacted only on the owner's action or a server start. Requests carry no owner data; the User-Agent is `heron/<version>`. Each fetch writes an egress row.
* **Performance:** cache search under 50 ms for 20,000 entries. A plugin call adds a runtime start (QuickJS's README: under 300 µs for a runtime life cycle) plus script evaluation.
* **Storage:** registry cache at most 32 MB; each plugin at most 1 MB plus 1 MB kv.
* **Accessibility:** standard SwiftUI controls with labels; secret fields are `SecureField`.
* **Licensing:** registry data CC0. (7c, engine A only: `rquickjs` and QuickJS-NG are MIT, compatible with Heron's Apache-2.0.)

## Detailed Implementation Plan

### Pre-steps (on the feature branch before `skein run`)

* Appendix A saved as `tests/fixtures/market/registry_page.json`.
* **Needs-human pre-step:** write `tests/fixtures/plugins/notes.bundle.json` from Appendix B with full file bodies (a short skill, a bot template, an MCP entry, and a `plugin.js` stub that is never run). M9's tests compute its hash with `bundle_hash` and compare the folder form and the packed form, so no expected hash is hard-coded.
* No `src/lib.rs` pre-step: per the umbrella, the unit that creates a module folder adds its `pub mod` line (M1: `market`; M9: `plugins`).

### Target files

**7a**
1. `src/market/mod.rs`, `registry.rs`, `cache.rs`, `http.rs` (Create, M1): page parser, `listing_text`, walk with caps, `refresh_due`, cache load/save, `MarketCard`, `cards()`, the `Http` trait and a test fake. `pub mod market;` in `src/lib.rs`.
2. `src/market/plan.rs`, `pin.rs`, `grammar.rs` (Create, M2): `InstallPlan`, `plan()`, `valid_identifier`, argument rules, `PlanBook`, `pin_verdict`, binary hashing and copy.
3. `src/sandbox.rs` (Modify, M3): `Profile::Mcp` and its rules in `seatbelt_profile`; `wrap` accepts it.
4. `src/config.rs` (Modify, M4): `Config.mcp_installed` (`#[serde(skip)]`) and `Config::all_mcp_servers()`; every reader of `cfg.mcp.servers` (startup `src/app.rs:802`, `set_mcp_enabled` `src/server.rs:2092-2094`, `connectors::list` `src/connectors.rs:290`) moves to it in M6; `McpServerConfig` gains `sandbox`, `env_secrets` (shared with small-features F06c; if F06c has landed, M4 reuses it), `local_ports`, `folders`, `system_trust`, `pin`, `source` (all `#[serde(default)]`); load merges `mcp-installed.toml` (name clash: `config.toml` wins and the installed entry is reported); `save_installed_server`, `remove_installed_server`; `PluginsConfig { catalogs, trusted }` added to `Config` and its hand-written `Default` (`src/config.rs:361-373`).
5. `src/mcp.rs` (Modify, M5): `attach_with`, `probe`, `child_env_for`, stderr tail, sandbox wrap, pin check.
6. `src/server.rs`, `src/app.rs`, `src/connectors.rs` (Modify, M6): 7a routes in `OWNER_ONLY_ROUTES` through `owner_only`; `App.market_http` (its own client, §2) and `App.plan_book`; startup switches to `attach_with`; `mcp_off:*` added to `KEPT_KV`.
7. `tests/security_invariants.rs` (Modify, M7): `mod market` with PLG-1 (market paths), PLG-2 (`/api/market`), PLG-4 (servers), PLG-5, PLG-6, one twin per clause.
8. Mac app (Modify, M8): `HeronUI/Stores/AppModel.swift` (new `Destination.plugins` after `agents`, no number shortcut; `ScreenStoreTests.swift:1427`'s digits 1-9 stay), `HeronUI/Views/RootView.swift` (switch case and accessibility text), `HeronCore/Models.swift` (`MarketCard`, `InstallPlan`, `ProbeResult`), `CoreClient.swift`, `CoreClientProtocol.swift`, `PreviewCoreClient.swift`; `HeronUI/Stores/MarketStore.swift`; `HeronUI/Views/PluginsView.swift` (the Plugins tab; its MCP servers and My servers sections, review sheet, probe result, re-pin sheet); and the sidebar entry. Tests in `Tests/HeronUITests/MarketplaceTests.swift`.

**7b**
9. `src/plugins/mod.rs`, `manifest.rs`, `bundle.rs`, `catalog.rs`, `proposals.rs`, `skills_write.rs`, `templates.rs` (Create, M9): manifest parse and validation (`script` kept opaque), `bundle_hash`, packing, catalog pin and pending, `Proposal`, accept dispatch returning an action for wiring (`WriteSkill`, `CreateBot`, `OpenPlan`), `template_to_bot`, `bundle_state`. `pub mod plugins;` in `src/lib.rs`.
10. `src/server.rs`, `src/app.rs`, `src/skills.rs`, `src/hermes.rs` (Modify, M10): `skills::write_skill` lifted from Hermes; `plugin_skill_origin`; 7b routes; bot-template accept calls C3's create path; MCP proposals call `market::plan`; `plugin_pin:*` kept on restore.
11. Mac app (Modify, M11): Bundles and Skills sections of the Plugins tab, catalogs, proposal list with full text and "replaces" diff.
11b. `tests/security_invariants.rs` (Modify, M7b): `mod plugins` with PLG-1 (plugin store), PLG-2 (`/api/plugins`), PLG-4 (bundles), PLG-15.
12. `tests/integration.rs` (Modify, M12): round trips through `/api/market` and `/api/plugins` with the fake `Http`.

**7c (later phase; not in this build, see OQ1)**
13. `Cargo.toml`, `Cargo.lock` (Modify, M14): `rquickjs = { version = "=0.15.0", default-features = false, features = ["std"] }`.
14. `src/plugins/host.rs`, `kv.rs`, `tool.rs` (Create, M15): `HOST_FUNCTIONS`, `CALLABLE`, `callable`, `host_effect`, `host_decide`, `start_taint`, `kv_read_taints`, `output_taints`, kv value format, `PluginTool` (risk `LocalRead`, untrusted flags), `model_description`.
15. `src/plugin_engine/mod.rs`, `limits.rs`, `abi.rs` (Create, M16): engine thread, runtime per call, limits, interrupt with pausable clock, ABI conversions, `global_names`, `run_call(script, tool, args, bridge: &dyn HostBridge) -> Result<String, Stop>`. `HostBridge` is a trait (`fn call(&self, HostRequest) -> HostReply`) so M16 tests use a fake. `pub mod plugin_engine;` in `src/lib.rs`.
16. `src/agent.rs` (Modify, M17): `execute_inner` split, `CallOrigin`, `plugin__` dispatch, the channel bridge, the five `CallOrigin::Plugin` differences.
17. `src/server.rs`, `src/app.rs` (Modify, M18): load enabled plugins at start (`enable_state`, running marker, stops), register `PluginTool`s, enable and trust routes, `plugin_on:*` in `KEPT_KV` and `STRICTER_KV`.
18. `tests/security_invariants.rs` (Modify, M19): `mod plugins` with PLG-8 to PLG-12, `Surface::PluginHost`.
19. Mac app (Modify, M20): enable sheet with declared classes, callable tools and verbatim tool text; trusted toggle; stopped and crashed notices.

### Text for umbrella units U.DOC and U.RISK-X1

This doc edits no other file. Proposed text:

* **U.DOC, `heron-v1-features.md:149`:** replace "A skills or plugins marketplace." with "A skills or plugins marketplace. *Reversed 2026-12-10 by the model hub round: see [heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md) (F9, F10).*"
* **U.DOC, GF4 (`heron-v1-features.md:136`):** 7a and 7b need no new accepted risk, so GF4 is amended only if the owner approves 7c with engine A or B.
* **U.DOC, `docs/connector-platform.md:22`:** a dated note: "The MCP marketplace (heron-marketplaces-and-plugins.md) lists remote servers and installs them only after this item lands."
* **U.RISK-X1:** withdrawn until the owner answers OQ1; no accepted-risk text lands for an engine that may not ship. The revision 1 wording for engine A, kept for reference: "*A plugin's script runs inside Heron.* Plugin scripts you turn on run inside Heron's own process, in a small JavaScript engine (QuickJS-NG). A script can only use three things Heron gives it: a short list of Heron's own tools, which ask you exactly as they would if the assistant used them, and a small private notebook. But the engine is written in C. If a script found a bug in the engine, it could escape and do anything Heron can do: approve its own actions, read your saved keys, and change settings. *Who is exposed.* Anyone who turns on a plugin's script. Skills, bot templates and server entries from a plugin are not affected. Turn on scripts only from publishers you know."

## Verification Plan

* **Unit tests** per work unit, named in the checks. New Swift tests are named `test_lowerCamel` (121 existing tests already are), so `swift test list | grep -cE` matches them exactly.
* **Invariants:** PLG-1 to PLG-7 and PLG-15, each with a named twin per clause; HUB-3 (umbrella). PLG-8 to PLG-14 wait for 7c.
* **Mutation testing:** not a gate in this round (owner, 2026-12-18). The named tests and PLG twins above are the check.
* **genesis:** not applicable; nothing here judges outputs.
* **EVE:** advisory persona usability study (`eve_run_usability_study`) of the Plugins tab's MCP servers section and review sheet after M8: can a non-technical owner tell "remote, not installable", "version pinned; dependencies not checked" and "changed" apart?
* **Manual (7a):** install `@modelcontextprotocol/server-everything` end to end on a signed build; confirm a test server that reads `~/.heron` and connects to `127.0.0.1:<Heron port>` is denied both.

## Appendix A: registry fixture (trimmed from the live response of 2026-12-10)

```json
{"servers":[
 {"server":{"name":"ac.compare/air-conditioners","title":"compare.ac: US air conditioner prices","description":"US air conditioners in stock, with dated store prices.","version":"1.1.0","websiteUrl":"https://compare.ac/ai-assistants","remotes":[{"type":"streamable-http","url":"https://compare.ac/api/mcp"}]},
  "_meta":{"io.modelcontextprotocol.registry/official":{"status":"active","isLatest":true,"updatedAt":"2026-11-30T02:53:33Z"}}},
 {"server":{"name":"io.github.example/remote-filesystem","description":"Files in a cloud bucket.‮evil","version":"0.1.5",
  "packages":[{"registryType":"npm","registryBaseUrl":"https://registry.npmjs.org","identifier":"remote-filesystem-mcp-server","version":"0.1.5","runtimeHint":"npx","transport":{"type":"stdio"},"runtimeArguments":[{"type":"positional","value":"-y"}],
   "environmentVariables":[{"name":"GCS_BUCKET","isRequired":true},{"name":"GCS_PRIVATE_KEY","isSecret":true},{"name":"GCS_MAKE_PUBLIC","default":"false"}]}]},
  "_meta":{"io.modelcontextprotocol.registry/official":{"status":"active","isLatest":true,"updatedAt":"2026-11-26T09:35:04Z"}}},
 {"server":{"name":"io.github.example/bad","description":"x","version":"1.0.0","packages":[{"registryType":"npm","identifier":"--call=evil","version":"latest","transport":{"type":"stdio"}}]},
  "_meta":{"io.modelcontextprotocol.registry/official":{"status":"active","isLatest":true,"updatedAt":"2026-11-26T09:35:04Z"}}}
],"metadata":{"nextCursor":null,"count":3}}
```

## Appendix B: bundle fixture outline

`notes.bundle.json` holds `heron-plugin.toml` (the §5 example), `skills/daily-review.md`, `bots/researcher.json`, `mcp/files.json` and a 20-line `plugin.js` defining `plugin.tools.save` that calls `heron.callTool("write_file", …)` and `heron.kv.set`.

## Work units

Checks run unsandboxed with `OPENROUTER_API_KEY` unset by the skein supervisor (umbrella rule). Units marked **(host)** run on the owner's Mac (SwiftPM does not build inside a node). In the check column, `\|` stands for a literal `|`. The two groups map to the umbrella's phases 7a and 7b. 7c has no units in this build (OQ1). E5 is merged (#191), so no unit waits for an E5 gate line.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| M1 | 7a. Registry parser, `listing_text`, walk with caps (partial result marked `capped`), cache, `MarketCard`, `Http` trait and fake (§2) | `src/market/**` | none | `bash eval/require-tests.sh --lib -- parse_registry_page_reads_servers_and_cursor parse_keeps_only_latest_active listing_text_strips_controls_and_bidi listing_text_is_capped walk_over_cap_keeps_entries_within_caps_and_marks_capped refresh_due_at_most_hourly failed_walk_keeps_old_cache card_kinds_cover_npm_pypi_remote_container remote_and_container_are_not_installable && cargo test --locked --lib market::` | feature, refactoring: sonnet high |
| M2 | 7a. Install plans, identifier grammar (PEP 440 subset), argument rules, env-name refusals, `PlanBook`, `pin_verdict`, binary pin and copy outside `server_dir`, server name cap 32 (§3) | `src/market/**` | M1, C1.P2 | `bash eval/require-tests.sh --lib -- plan_from_npm_package_pins_exact_version plan_from_pypi_uses_uvx_with_exact_version plan_refuses_option_like_and_unpinned_identifiers identifier_twin_allowing_dash_turns_red pypi_version_accepts_pep440_suffixes_only plan_ignores_and_names_unknown_runtime_arguments plan_refuses_dash_values_in_package_arguments plan_lists_secret_env_names_without_values plan_refuses_provider_key_env_names plan_refuses_heron_port_in_local_ports plan_refuses_oci_and_remote private_local_command_pins_resolved_target script_binary_is_labelled_interpreter_unpinned pinned_binary_is_copied_0500_outside_server_dir server_name_is_sanitized_capped_and_deduplicated install_consume_needs_fresh_matching_probed_code plan_book_twin_without_probe_check_turns_red probe_peek_does_not_consume pin_verdict_changed_hash_disables pin_verdict_missing_pin_disables && cargo test --locked --lib market::` | feature, refactoring: sonnet high |
| M3 | 7a. `Profile::Mcp` seatbelt rules (§4) | `src/sandbox.rs` | none | `bash eval/require-tests.sh --lib -- mcp_profile_denies_heron_homes_and_cli_logins mcp_profile_denies_listed_credential_files mcp_profile_keeps_ca_bundles_readable mcp_profile_allows_interpreter_dir mcp_profile_denies_keychain_services_without_system_trust mcp_profile_allows_keychain_services_with_system_trust mcp_profile_denies_loopback_except_listed_ports mcp_profile_drops_bound_ports mcp_profile_denies_unix_sockets mcp_profile_writes_only_server_dir mcp_profile_denies_writes_to_pinned_copy mcp_profile_ends_with_launch_services_deny && cargo test --locked --lib sandbox::` | feature, refactoring: sonnet high |
| M4 | 7a. Config: `Config.mcp_installed` (never saved to `config.toml`), `all_mcp_servers`, new `McpServerConfig` fields (`env_secrets` shared with small-features F06c), installed servers file writes, `PluginsConfig` (Detailed plan item 4) | `src/config.rs` | C1.P3 | `bash eval/require-tests.sh --lib -- mcp_server_config_reads_marketplace_fields old_mcp_config_without_new_fields_loads installed_servers_file_merges_with_config config_entry_wins_name_clash saving_config_never_writes_installed_servers save_and_remove_installed_server plugins_config_defaults_empty && cargo test --locked --lib config::` | feature, refactoring: sonnet high |
| M5 | 7a. MCP spawn: `attach_with`, `probe` with 120 s `connect_with_timeout`, `child_env_for` over `server_env`, vault secrets, per-server caches and cwd, seatbelt, pin check, redacted stderr tail, tool-name collision refusal (§4) | `src/mcp.rs` | M2, M3, M4 | `bash eval/require-tests.sh --lib -- spawn_wraps_sandboxed_server_in_mcp_profile spawn_refuses_without_active_seatbelt spawn_refuses_on_pin_mismatch secret_env_comes_from_vault_only missing_secret_does_not_start child_env_for_excludes_provider_keys child_uses_per_server_caches_and_cwd stderr_tail_is_kept_capped_and_redacted probe_lists_tools_without_registering probe_uses_long_timeout colliding_tool_names_refused && cargo test --locked --lib mcp::` | feature, refactoring: sonnet high |
| M6 | 7a wiring: market routes as owner-only; `App.market_http` (own hardened client) and `plan_book`; startup and `set_mcp_enabled` and `connectors::list` through `all_mcp_servers`; startup through `attach_with`; `mcp_off:*` kept on restore (§7, §8) | `src/**` | M1, M2, M5, U.R | `cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- market_routes_are_owner_only market_refresh_is_rate_limited market_get_has_no_side_effects market_get_merges_installed_config_and_custom market_http_refuses_private_and_plain_http market_http_errors_over_cap market_fetch_writes_egress_row plan_probe_install_writes_installed_server probe_unknown_code_is_404 install_rejects_reused_code install_rejects_unprobed_plan install_stores_secret_env_in_vault_only repin_needs_the_observed_pin uninstall_removes_secrets_and_pins save_remote_derives_valid_connector_id set_mcp_enabled_finds_installed_server mcp_off_is_kept_on_restore startup_disables_server_with_changed_binary && cargo test --locked --lib` | hardest tasks: opus high |
| M7 | 7a invariants: PLG-1 (market paths), PLG-2 (`/api/market` routes, tools, served tools), PLG-4 (servers), PLG-5, PLG-6, a twin per clause | `tests/security_invariants.rs` | U.G0, M6 | `bash eval/require-tests.sh --test security_invariants -- marketplace_text_is_refused_to_tools marketplace_text_twin_with_cache_outside_home_turns_red installers_are_not_tools_or_served_tools installers_twin_with_install_tool_turns_red changed_server_hash_is_disabled pin_twin_starting_on_missing_pin_turns_red mcp_child_env_has_no_provider_key_vars child_env_twin_copying_parent_turns_red mcp_child_profile_denies_heron_home_and_keychain mcp_profile_twin_without_keychain_deny_turns_red mcp_profile_twin_without_loopback_deny_turns_red mcp_profile_twin_without_credential_deny_turns_red mcp_profile_twin_without_home_deny_turns_red && cargo test --locked --test security_invariants` | feature, refactoring: sonnet high |
| M8 | (host) 7a Mac app: `Destination.plugins`, Plugins tab with MCP servers and My servers sections, review sheet, probe, re-pin, uninstall | `macos/HeronMac/**` | M6 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in pluginsDestinationHasNoNumberShortcut marketplaceRendersListingVerbatim reviewSheetShowsCommandEnvPinAndReach probeShowsToolsBeforeInstall installSendsCodeAndPlanHash remoteAndContainerShowNotInstallable secretFieldNeverEchoesValue changedServerShowsRepinSheet; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| M9 | 7b. Manifest (`script` opaque), bundle hash and packing, catalogs, `plugins::Proposal`, accept actions, `template_to_bot`, `bundle_state` (§5) | `src/plugins/**` | M2, C3.B1 | `bash eval/require-tests.sh --lib -- manifest_parses_minimal_plugin manifest_keeps_script_opaque bundle_hash_is_order_independent bundle_hash_changes_with_any_byte folder_and_bundle_hash_the_same bundle_size_and_file_caps_are_enforced bundle_paths_refuse_dotdot_absolute_and_symlink catalog_add_pins_index_hash catalog_change_is_pending_until_reviewed catalog_review_needs_the_pending_hash bundle_hash_mismatch_saves_nothing proposals_cover_skills_bots_mcp_and_script update_proposes_only_changed_items skill_proposal_never_grants_declared_tools template_to_bot_is_readonly_without_mcp mcp_entry_yields_plan_input bundle_state_changed_hash_is_changed && cargo test --locked --lib plugins::` | feature, refactoring: sonnet high |
| M10 | 7b wiring: `skills::write_skill` lifted from Hermes; `plugin_skill_origin`; plugin routes (ids in the body); template accept through C3's create path; `plugin_pin:*` kept; proposals re-derived after restore (§5, §7, §8) | `src/**` | M6, M9, C3.B9 | `cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- write_skill_shared_with_hermes plugin_routes_are_owner_only plugin_get_records_hash_and_proposals plugin_folder_import_matches_bundle_hash proposal_accept_writes_skill_and_reports_replaces accept_records_skill_origin plugins_get_lists_skill_origin template_accept_creates_readonly_bot mcp_proposal_accept_returns_plan_code accept_refused_when_bundle_changed proposal_dismiss_by_body_id catalog_refresh_429_within_hour catalog_review_409_on_other_hash plugin_remove_keeps_accepted_skills plugin_pin_is_kept_on_restore proposals_rederived_after_restore && cargo test --locked --lib` | feature, refactoring: sonnet high |
| M7b | 7b invariants: PLG-1 (plugin store), PLG-2 (`/api/plugins` routes), PLG-4 (bundles), PLG-15, each with a twin | `tests/security_invariants.rs` | M7, M10 | `bash eval/require-tests.sh --test security_invariants -- plugin_store_is_refused_to_tools plugin_routes_are_all_owner_only plugin_routes_twin_with_ordinary_route_turns_red changed_bundle_hash_is_changed bundle_twin_ignoring_changed_hash_turns_red template_accept_is_readonly_without_mcp template_twin_keeping_groups_mcp_turns_red && cargo test --locked --test security_invariants` | feature, refactoring: sonnet high |
| M11 | (host) 7b Mac app: Bundles section (catalogs, plugins, proposals with full text and replaces view) and Skills section with origin | `macos/HeronMac/**` | M8, M10 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in catalogAddShowsIndexHash changedCatalogNeedsReview proposalShowsFullTextAndReplaces proposalAcceptCallsAcceptRoute scriptProposalShowsNeedsEngine skillsSectionShowsOrigin; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| M12 | 7a and 7b integration tests with the fake `Http` | `tests/integration.rs` | M10 | `bash eval/require-tests.sh --test integration -- api_market_plan_probe_install_round_trip api_market_refused_from_non_loopback_peer api_plugin_get_accept_and_change_detected && cargo test --locked --test integration` | feature, refactoring: sonnet high |
| M13 | (host) Verify 7a and 7b; writes `docs/designs/reviews/heron-model-hub/marketplaces-and-plugins/verify/result.txt` with the commit and each command's exit code | `docs/designs/reviews/heron-model-hub/marketplaces-and-plugins/verify/**` | M7, M7b, M8, M11, M12 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-model-hub/marketplaces-and-plugins/verify/result.txt` | judgment and prose: opus high |

### Later phase: 7c (not work units)

When the owner answers OQ1, the 7c units are written against the chosen engine. For engine A they are revision 1's M14 (dependency), M15 (host logic), M16 (engine and limits), M17 (`execute_inner` split and `CallOrigin`), M18 (wiring), M19 (PLG-8 to PLG-12), M20 (Mac enable sheet) and M21 (verify), as described in §6 and Detailed Implementation Plan items 13-19. For engine R, M14 is dropped, M16 becomes a Rhai runner reusing `src/code_mode.rs` limits, and M17 reuses code mode's gated tool bridge. Until then, a bundle's `script` field is shown as "needs the plugin engine" and never runs.
