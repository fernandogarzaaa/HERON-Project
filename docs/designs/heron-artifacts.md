# Heron artifacts: pages and small apps a run made, in a side panel and a gallery (C4)

*   **Author:** fernandogarzaaa (drafted with Claude)
*   **Date:** 2026-12-10
*   **Status:** Draft, revised after Goldfish review. Nothing in this doc is built. Review ledger: [`reviews/heron-model-hub/artifacts/goldfish_review_report.md`](reviews/heron-model-hub/artifacts/goldfish_review_report.md).
*   **Umbrella:** [`heron-model-hub.md`](heron-model-hub.md) (feature F8, owner collision X3, build phase 8, invariant prefix ART, hub invariant HUB-3, route classes U.R, accepted-risk unit U.RISK-X3).
*   **Delta on:** [`heron-parity.md`](heron-parity.md) §4.3. That section puts deliverables in `~/Heron/Made/<slug>/`, shows them in a `WKWebView` with JavaScript off and network blocked, and offers Edit, Ask for changes, Export and Show in Finder. This doc changes four things: JavaScript is **on** for pages (owner round 2, Q6), so the isolation is stronger; the layout is `<working folder>/Made/<run folder>/<slug>/` (the same `~/Heron/Made` with the default working folder); a run declares its output with a tool; and Edit, Ask for changes and Export are deferred (Non-Goals).
*   **Read at:** `main` = `28fa551b`. Line numbers below are from that commit.

--------------------------------------------------------------------------------

## Overview

A run can already write files, but the owner has no place to see what a run made. This doc adds:

1.  **A declaration step.** A new built-in tool, `save_artifact`, writes or copies a run's output into `<working folder>/Made/<run folder>/<slug>/` and records it in an index. A file a run wrote but did not save this way is not an artifact.
2.  **A side panel in the Mac app.** Pages (HTML with inline or bundled scripts) open in a `WKWebView` that loads them from a custom `heron-artifact:` scheme, a separate origin that is never the core's. Images and text open in native views, PDFs in PDFKit. A page's scripts can draw; they cannot reach the network, the core, the token, other artifacts or the disk, cannot open windows and cannot navigate away. Whether scripts run as soon as a page opens depends on its label (§5.6). The panel chrome always shows the run, the bot, the model and the label.
3.  **A Gallery screen in the Mac app.** It lists every artifact (pages, images, PDFs, text, other files), filters by run, bot and kind, opens one in the panel, reveals it in Finder and moves it to the Trash.
4.  **Read-only routes in the core** that the Mac app uses to list artifacts and fetch their bytes. The bytes route never sends anything a browser would render.
5.  **The web UI** lists artifacts and offers HTML source as text and a download. It never renders an artifact (umbrella X3).

Size: nine work units (C4.A1-A9). The core units (A1-A3) are independent of the Mac units except through the API shape in §4.

## Definitions

Terms beyond the umbrella glossary. Owner answers are cited as "round 2, Q6" (the owner's second round of answers, question 6, listed in the umbrella's inputs). Unit ids are doc-qualified: `U.*` are umbrella units, `C4.A*` are this doc's.

*   **Made root:** `<working folder>/Made`, where the working folder is the run's `ToolCtx.workspace` (`src/tools/mod.rs:22`). For the desktop app, Telegram and background jobs this is the app's working folder, by default `~/Heron` (`src/config.rs:1112-1117`).
*   **Run folder:** the folder for one run under the Made root, `artifacts::run_folder(run_id)`: the run id lowercased, each character outside `[a-z0-9-]` replaced by `-`, cut to 64 characters, then `-` and the first 8 hex digits of the SHA-256 of the full run id. Run ids are `turn:<uuid>`, `job:<id>`, `job:<schedule>:<run>` or `parked:<id>` (`src/agent.rs:40-41`); the hash suffix keeps two ids that differ only in punctuation apart.
*   **Bundle:** one artifact's folder, `<Made root>/<run folder>/<slug>/`. The core serves only files inside it, opened without following any link (§3).
*   **Entry:** the file the panel opens first. It must be one of the files the same `save_artifact` call wrote or copied.
*   **Kind:** derived from the entry's extension (§3): `page`, `image`, `pdf`, `text` or `file`.
*   **Artifact id:** a random lowercase UUID v4, used as the host in `heron-artifact://<id>/<path>`. Not a secret; it only names a record.
*   **Manifest:** the SHA-256 over the sorted list of every bundle file's name and SHA-256, computed at saving and again when an artifact is opened.
*   **Label:** two flags the core computes and every surface shows as text. `tainted`: the run had read outside content when it saved the artifact (recorded once, never changed). `changed`: the bundle's manifest no longer matches the one recorded at saving (computed). An artifact with neither flag is **clean**.
*   **Panel chrome:** the native SwiftUI bar around the content (title, run, bot, model, label, Run its scripts, Stop scripts, Reveal in Finder, Close). Drawn by Heron, never by the page.
*   **WebRTC contained:** the outcome of prototype check P4 (§Prototype checks), compiled into the app as `ArtifactPolicy.webRtcContained`. When it is false, no page runs scripts without a click (§5.6).

## The Problem

*   Parity §4.3 designs a viewer with JavaScript off. The owner wants small apps (a calculator, a chart you can hover, a sortable table), which need scripts (round 2, Q6). The umbrella records this as collision X3: model-written HTML from a tainted run is an exfiltration and clickjacking surface.
*   **The web UI keeps the owner's token where any same-origin page can read it.** It takes the token from the launch link and keeps it in `sessionStorage` (`assets/index.html:494`), then sends it as `x-heron-token` (`:497`). Script running under the core's origin (`http://127.0.0.1:<port>`) could read it and call `/api/approve` or `/api/mode`. `auth` takes the token from `x-heron-token` or a `Bearer` header (`src/server.rs:169-173`), and with `loopback_only` the Origin check accepts the app's own origin (`:159-162`, applied at `:166`), so same-origin script with the token passes both.
*   **Nothing records what a run produced.** There is no `Made` folder or artifact concept in `src/` today. The Runs record lists file changes by tool (`src/runs.rs:67-75`) but not "this is the page you asked for".
*   **The Mac app has no web view yet** (no `WebKit` import in `macos/HeronMac/Sources`), so every WebKit setting here is new.

## Goals

*   G1. A run saves its output with one tool call, which in a tainted run asks the owner once, and in read-only mode is refused.
*   G2. Pages run their own inline and bundled scripts in the Mac app panel: at once for a clean page when WebRTC is contained, after one click otherwise (§5.6).
*   G3. No artifact page can send data off the Mac by fetch, XHR, WebSocket, EventSource, beacon, image or other sub-resource load, form, navigation, popup or connection hint; nor reach the core's API, read another artifact or local files, open a window, navigate the panel, or answer an approval. Two channels are not proven closed: WebRTC (P4) and DNS prefetch (P5). If either check fails, scripts never run without a click and the channel becomes an accepted risk through U.RISK-X3.
*   G4. Every surface that shows an artifact shows its origin run, bot, model and label. The `tainted` flag is recorded at creation and never cleared; `changed` is computed from the manifest.
*   G5. A Gallery lists every artifact of every run (paged), with filter by run, bot and kind, open, reveal and Trash.
*   G6. Path resolution never leaves the bundle, through `..`, absolute paths, symbolic links, hard links or a swap between check and open. It is checked every time a file is served or hashed.
*   G7. Invariants ART-1..ART-10 hold: Rust rows in `tests/security_invariants.rs`, each with a weakened twin; Swift rows as named tests plus the A5 results note and the A6 hand-run.

Goal to test map:

| Goal | Tests |
|---|---|
| G1 | `save_artifact_in_tainted_run_asks_once`, `save_artifact_is_refused_in_read_only`, ART-5 |
| G2 | `test_artifactCleanPageRunsScripts` (positive: a bundled script sets a sentinel), `test_artifactTaintedPageWaitsForClick` |
| G3 | ART-1, ART-6, ART-7, ART-8, ART-9, ART-10, A5 results note |
| G4 | ART-3, `test_artifactPanelChromeShowsRunBotAndLabel`, `test_galleryTileShowsLabel`, `test_chatShowsArtifactCard`, web UI `artifact_view_shows_label` (A8, grep of the label text) |
| G5 | `galleryListsNewestFirst`, `galleryFiltersByRunBotAndKind`, `galleryPagesPastFiveHundred` (A7) |
| G6 | ART-2, `test_artifactTrashRefusesSymlinkedParent` |

## Non-Goals

*   Rendering artifacts in the web UI (source and download only).
*   Edit, Ask for changes and Export (docx, pdf, pptx) from parity §4.3. They stay in a later deliverables delta. "Ask for changes" here is the owner typing in the chat.
*   Live data refresh for dashboards (parity §4.3's scheduled refresh).
*   Any bridge from page to Heron: no `WKScriptMessageHandler`, no `evaluateJavaScript` result reaching the model or the core.
*   Link artifacts (a saved URL with no files). Dropped this round: no goal needs them.
*   Re-saving into an existing bundle. A second save takes a new slug.
*   Artifacts in the legacy Slint desktop.
*   A schema step. The index lives in kv; the shared `STEPS` list stays untouched.
*   New `Effect` variants.
*   Sharing an artifact off the Mac. The owner can reveal it in Finder and send the file.
*   Cross-artifact links. Navigation to any other artifact is cancelled.
*   Windows builds. The fd-based opener refuses there, as `src/skills.rs:175-188` does for skills, so artifacts cannot be saved or served on Windows.

## Open Questions

1.  **Should a page with the `tainted` or `changed` flag run its scripts as soon as it opens?** The owner chose scripts from the start (round 2, Q6); X3 asks for the narrowest mechanism. The recommendation **narrows the owner's Q6 answer for tainted and changed pages**: they still run scripts, after one click. The owner confirms or overrules this at approval. *Recommended:* clean pages run scripts at once (when WebRTC is contained). Tainted or changed pages open with scripts off and a **Run its scripts** button, pressed per open and never remembered. Isolation is the same either way; this removes the case where a page the owner never looked at runs code the moment a chat card is clicked.
2.  **Should pages get the CSP `sandbox allow-scripts` directive?** It is defence in depth on top of the per-view handler binding. Whether WebKit still loads `heron-artifact:` sub-resources into a sandboxed document is unknown. *Recommended:* keep it if P1 shows bundled scripts and images still load; drop it otherwise. A4 pins the CSP without `sandbox`; A6 adds it if P1 passes. The design does not rely on it.
3.  **Should every artifact web view use WebKit's lockdown mode (`WKWebpagePreferences.lockdownModeEnabled`, macOS 13+, `WKWebpagePreferences.h:108`)?** It turns off JIT and other complex web features, which may also remove WebRTC. Pages run slower and some fonts are off. *Recommended:* yes, if P1 shows ordinary chart pages still work under it. P4 measures whether it closes WebRTC.

## Prototype checks

Unit C4.A5 runs these on a real Mac (logged-in GUI session, no sandbox, loopback TCP and UDP listeners) and commits the results to `macos/HeronMac/Tests/HeronUITests/Fixtures/artifact-redteam/RESULTS.md`, one line per check (`P1: pass|fail <macOS version> <note>`). It also sets `ArtifactPolicy.webRtcContained` from P4. Every check has a fallback, so no result blocks the build. Every live test has a positive control: the fixture's own bundled script sets a sentinel the test reads, and the test makes one request to its listener itself, so "zero requests" cannot come from a page that never loaded.

| # | Question | How | If the answer is bad |
|---|---|---|---|
| P1 | What is `location.origin` of a page from `heron-artifact://<id>/index.html`? Do sub-resources still load with CSP `sandbox allow-scripts`, and under lockdown mode? | Load a fixture bundle; read `location.origin`, an image's `naturalWidth` and the sentinel with `evaluateJavaScript` from the test. | Either origin is fine: it is never the core's, and each view serves one id. Drop `sandbox` (OQ2) or lockdown mode (OQ3) if loads break. |
| P2 | Is a `Content-Security-Policy` header on a `WKURLSchemeTask` response enforced? | Fixture page runs `fetch('heron-artifact://<id>/x')`; the handler must never receive `/x`. | Also inject the same policy as the first `<meta http-equiv>` in every HTML response. `test_artifactCspEnforced` then asserts whichever is in use. |
| P3 | Does the rule list (§5.2) compile, do the page's own `heron-artifact:` and `data:` resources still load under it, and does it block fetch, XHR, WebSocket, EventSource, `sendBeacon`, `<img src=https://…>` and the hints of P6? | `compileContentRuleList` returns no error; positive control loads; the listener sees no request from the page. | If the ignore rule does not apply to custom-scheme loads, use five block rules (`^https?:`, `^wss?:`, `^ftp:`, `^file:`, `^blob:`; WebKit's `url-filter` has no alternation). CSP covers the same set; the test then asserts CSP alone blocks them. |
| P4 | Can a page reach an outside host by WebRTC (ICE candidates to a STUN server)? Also through a constructor taken from a script-made `about:blank` iframe, a `srcdoc` iframe, or a nested frame? | Fixture page tries each path with a STUN URL pointing at a local UDP listener. | Layers: lockdown mode (OQ3); a `WKUserScript` at document start in all frames that deletes `RTCPeerConnection`, `webkitRTCPeerConnection` and `RTCDataChannel`; CSP `frame-src 'none'`. If any path still reaches the listener: `webRtcContained = false`, so **no page** (clean or not) runs scripts without a click, the Run its scripts button names the risk, and U.RISK-X3 records it. |
| P5 | Does WebKit resolve DNS for `<link rel=dns-prefetch>` or hovered links? | Hand-run only: `sudo tcpdump -i any -n port 53` while the fixture loads and the pointer hovers its links; no query for the fixture's unique names may appear. | `X-DNS-Prefetch-Control: off` header and meta. If a query still leaks, U.RISK-X3 records it. |
| P6 | Do connection hints and odd fetch paths stay blocked: `<link rel=preconnect\|prefetch\|preload\|modulepreload\|icon>`, `a[ping]`, CSS `@import` and `image-set()`, SVG `<use href>`, `<video poster>`, `<track>`, `<meta http-equiv=refresh>` to `data:` and `blob:`, tags injected after load? | Fixture page uses each against the listener (and the DNS watch of P5). | Each is covered by CSP or the rule list; a leak is a bug to fix in A6, not an accepted risk. |
| P7 | Does a script's `a.click()` reach the navigation delegate as `.linkActivated`? | Fixture calls `a.click()` on an https link with no user input. | Expected yes. That is why the Open in browser sheet keys on a real mouse event (§5.3), not on the navigation type. |

### WebKit claims checked only in headers

API names and availability were checked in the SDK's `WebKit.framework/Headers` against the macOS 14 target (`macos/HeronMac/Package.swift:9`). These behaviours were not, and A5 records each:

*   Not implementing `runJavaScriptAlertPanel`, confirm and prompt makes `alert()` return at once with no UI.
*   `inactiveSchedulingPolicy = .suspend` stops timers and script when the view is not in a visible window (the header documents the enum, not the exact trigger).
*   WebKit ends a content process that uses too much memory, and `webViewWebContentProcessDidTerminate` then fires.
*   SwiftUI `.inspector` presents under a window-level `.sheet`.
*   The live tests ran on the build host's macOS. If that is not macOS 14, the results note says so (Risk R7).

## Critical User Journeys (CUJs)

### CUJ A-1: A dashboard the owner asked for

*   **Owner does:** "Make me a dashboard of this month's spending from expenses.csv."
*   **Owner sees:** the run writes `index.html`, `app.js` and `data.js` (the numbers as a script that sets a variable) with one `save_artifact` call. A page cannot fetch even its own files (`connect-src 'none'`), so data ships as a script or inline. In Ask mode with an untainted run the call follows the mode like `write_file`. A chat card appears: "Spending dashboard · page · 3 files". Clicking it opens the side panel; the chart draws and the owner hovers bars. The chrome reads "Spending dashboard · this conversation · Heron · sonnet · 14:02 · made from your own files".
*   **What goes wrong:** the script throws, or the chart library needs `eval` (not allowed: no `unsafe-eval`). The page shows whatever WebKit shows; the chrome still offers Reveal in Finder. The owner asks for a fix; the next run saves a new artifact.

### CUJ A-2: A page from a tainted run

*   **Owner does:** "Read this article and make me an interactive summary page."
*   **Owner sees:** the run fetched the article, so it is tainted. `save_artifact` asks once: "Save artifact 'summary': 2 files". After approval the card shows the label "Made by a run that read outside content". The page opens with scripts off and **Run its scripts**. A link in the page, clicked, shows "Open in browser? https://full.url/with?query=shown" with Cancel as the default button and a one-second delay before Open works, plus: "This link was made by a page from a run that read outside content and may carry data from the page."
*   **What goes wrong:** the page draws a fake "Approve" button. Clicking it does nothing outside the page. When a real approval arrives, the panel's content is paused behind a plain "Paused while Heron waits for your answer" view, and the native approval sheet's buttons work only after a one-second delay (§5.4), so a click the page trained cannot land on Allow.

### CUJ A-3: The Gallery

*   **Owner does:** opens Gallery from the sidebar.
*   **Owner sees:** a grid, newest first, 100 per page: page tiles (title and kind icon, not a live render), image thumbnails, PDF, text and file rows. Filters: run, bot, kind, "only clean". Each tile shows the label as text. Actions: Open, Reveal in Finder, Move to Trash.
*   **What goes wrong:** the owner deleted a run folder by hand. The tile shows "Files missing" and is hidden unless the owner turns on "Show missing". Nothing is deleted from the index by looking. The owner moves an artifact to the Trash: the files go to the Trash and the tile shows "In the Trash"; putting them back by hand makes it whole again.

### CUJ A-4: An image and a CSV

*   **Owner does:** "Plot these numbers as a PNG and give me the CSV too." The run writes `plot.png` and `numbers.csv` through `shell` (Python) into its working folder, then calls `save_artifact` twice: slug `plot`, `copy: ["plot.png"]`, entry `plot.png`; slug `numbers`, `copy: ["numbers.csv"]`, entry `numbers.csv`. The model never needs its run folder; the tool returns the bundle path.
*   **Owner sees:** two cards. The PNG opens as a native image; the CSV as native text. Reveal opens Finder.
*   **What goes wrong:** the shell step made `plot.png` a symlink or a hard link to `~/.ssh/id_ed25519`. A symlink: the copy source is classified on both its name and its target, so it is a secret read and the call asks as a `SensitiveWrite`; the copy itself also refuses links. A hard link: the copy opens the source without following links and refuses any file with more than one link. If a link appears inside the bundle later, the bytes route refuses it (ART-2), every time.

### CUJ A-5: The web UI

*   **Owner does:** opens the web UI's Artifacts view.
*   **Owner sees:** the list with run, bot and label. Each artifact has **Show source** (text files and pages, as plain text) and **Download**, and the line "Open the Mac app to view this."
*   **What goes wrong:** nothing renders. By design.

### CUJ A-6: No run, or read-only mode

*   A tool call with no run (for example through `heron mcp-serve`) fails: "Artifacts are saved only inside a run." In read-only mode the call is refused before anything is written, like `write_file`.

## Technical Plan (Architecture)

### 1. Shape

```
model ──save_artifact──▶ Policy::decide (write-class effect) ──▶ write and copy files (checkpointed)
                                                              └▶ artifacts::record → kv artifact:<id>, artifacts:order,
                                                                                     artifact-slug:<run folder>/<slug>
                                                              └▶ RunFrame::emit(Event::Artifact) → chat card

Mac app                                       core (token-authed, read-only, ORDINARY_ROUTES)
 Gallery / chat card ──GET /api/artifacts────────▶ artifacts::list (hides missing, never deletes)
 Panel (page kind): WKWebView
   heron-artifact://<id>/<path>
     └▶ ArtifactSchemeHandler (bound to <id>) ──GET /api/artifacts/<id>/files/<path>──▶ artifacts::open_in_bundle
          re-serves bytes with CSP + mime                                                (fd walk, O_NOFOLLOW, nlink == 1)
   rule list: block .*, then allow ^heron-artifact:
   navigation delegate: only heron-artifact://<id>/…; links ask only after a real click
   UI delegate: no windows, dialogs, file picker, media capture
 Panel (image, text, pdf): native views from the same bytes route
```

The page never talks to the core. The Mac app's own `URLSession` fetches bytes with the token (`macos/HeronMac/Sources/HeronCore/CoreClient.swift:45`) and hands them to WebKit; the token never enters the web content process.

### 2. Saving an artifact: `save_artifact`

A new built-in tool in `src/tools/artifact.rs`, registered beside `fs::tools()` (`src/tools/mod.rs:188`).

```
save_artifact {
  title: string           // 1-120 chars, no control characters
  slug: string            // [a-z0-9-]{1,48}; new for this run
  entry: string           // one of the names below
  files?: [{ name, content }]   // UTF-8 text written into the bundle; ≤ 64 entries, ≤ 2 MB each
  copy?: [string]         // existing files (paths as read_file takes them) copied into the bundle
                          // root under their file names; ≤ 64 entries, ≤ 20 MB each
}
→ "saved '<title>' as artifact <id> in <bundle path>"
```

*   **One call, one ask.** In a tainted run every mutating call asks (`src/permissions.rs:505-507`). Writing and declaring in one call means one ask per artifact. Files made another way (a PNG from `shell`) enter only through `copy`. `files` and `copy` names must not collide; `entry` must be one of them.
*   **One slug, one artifact.** The key `artifact-slug:<run folder>/<slug>` maps to the id. A slug that already has a key is refused ("choose another slug"). A bundle folder already on disk with no key is refused too. Records are written once and never rewritten, so nothing can clear the `tainted` flag.
*   **Approval summary.** `save artifact '<slug>': N files` and, when there are copies, `; copies <path>, <path>` with every copy source in full. The allow-rule key is `save_artifact:<summary>` (`src/permissions.rs:472`).
*   **Risk.** Paths are `<ctx.workspace>/Made/<run_folder(current run id, or "no-run")>/<slug>/<name>`, each judged in both forms (`resolve_path` and `written_path`, `src/tools/fs.rs:24`, made `pub(crate)`) with `classify_path(…, write = true)` (`src/permissions.rs:1292-1321`), folded with `stricter`, as `write_risk` does (`src/tools/fs.rs:57-62`). Each copy source is judged in both forms with `write = false`, then mapped to a write class: `LocalRead` → `WorkspaceWrite`, `OutsideRead` → `Privileged`, `SensitiveRead` → `SensitiveWrite`, `Refused` and `Forbidden` unchanged. That mapped class is folded in with `stricter`. The result is always an effect that `mutates()` (`src/permissions.rs:89-99`) or is `Refused`/`Forbidden`, so read-only mode refuses it (`:484`) and a tainted run asks (`:505`). Missing or invalid arguments (for example `{}`) give the class of the Made root itself, `WorkspaceWrite`. The tool sets `target: None`, so standing `read:` grants never apply to it. The risk function does not check for a run; the run step does.
*   **Refusal text.** `refused_text` (`src/permissions.rs:229-234`) gets a branch for `save_artifact` that names the refused path, as the protected-file message does for `write_file`.
*   **Writing.** `files` go through `write_with_checkpoint` (`src/tools/fs.rs:483-496`), made `pub(crate)`. Copies read the source through `artifacts::open_source` (§3: canonical path, every component opened with `O_NOFOLLOW`, regular file, one link) and write the bytes through the same function. Each file is checkpointed and undone with the run from the Runs screen while the run's record exists (runs keep 500, `src/runs.rs:14`; artifacts outlive them, after which the owner uses Finder).
*   **Checks at save time,** in `artifacts::`: title, slug and names valid; sizes and counts within limits; bundle total ≤ 50 MB and ≤ 200 files; then the manifest is computed through `open_in_bundle`, which fails on any link.
*   **No run, no artifact.** The tool reads `crate::agent::current_run()` (`src/agent.rs:83-85`). With none it fails and writes nothing. Every `RunFrame::new` caller passes a run id (`src/agent.rs:708`, `src/server.rs:990`, `:1035`, `src/app.rs:1661`, `:1941`, `:2360`, `src/telegram.rs:1090`, `:2672`).
*   **Record** (kv `artifact:<id>`, JSON; shape in §4). `tainted` = `ctx.tainted` at saving OR the persisted `tainted:{session_id}` flag. The order index `artifacts:order` (newest first, at most 2000 ids) is updated with `Store::kv_update` (`src/store.rs:2330`), one transaction, so two runs saving at once cannot lose an id. When an id falls off the end, its `artifact:<id>` and slug keys are deleted; its files stay on disk.
*   **Run record.** `runs::kind_of` (`src/runs.rs:67-75`) maps `save_artifact` to `file`.
*   **Event.** A new `Event::Artifact { id, title, kind, tainted }` (`src/agent.rs:19`), JSON in `events::event_json` (`src/events.rs:185-194`), printed by the CLI's event match (`src/main.rs:283`). The tool cannot reach a sink (`ToolCtx` has none, `src/tools/mod.rs:21-31`; `RunFrame.sink` is private, `src/agent.rs:45`), so A2 adds `RunFrame::emit(&self, Event)` and the tool calls `current_run().emit(…)`. The sub-agent sink (`src/agent.rs:1089-1094`) forwards `Artifact` events to the parent. Jobs and parked runs use `null_sink`, so they show no card; the Gallery still lists them. A Mac app older than A4 ignores the event: an unknown type decodes to no event (`macos/HeronMac/Sources/HeronCore/Wire.swift:585`).
*   **Tool description** (the only prompt text): "To give the owner a page, small app, image or file to look at, call save_artifact. Pages may use inline or bundled scripts and styles. They cannot load anything from the internet, cannot fetch their own files (put data in a script file or inline), and cannot use eval."

### 3. The artifact module (`src/artifacts/`)

| Function | What it does |
|---|---|
| `run_folder(run_id)` | §Definitions. Never empty. |
| `valid_title`, `valid_slug`, `valid_name` | Slug `[a-z0-9-]{1,48}`. Names: components `[A-Za-z0-9._-]`, none `.`, `..` or starting with `.`, ≤ 8 components, no `%`, `?`, `#` or `\`. |
| `kind_of(name)` | `html`, `htm` → page; `png`, `jpg`, `jpeg`, `gif`, `webp`, `svg` → image; `pdf` → pdf; `txt`, `md`, `csv`, `json` → text; else file. |
| `mime_for(name)` | html, css, js (`text/javascript`), json, svg, png, jpg/jpeg, gif, webp, txt, md, csv, pdf; else `application/octet-stream`. |
| `open_beneath(root, root_id, parts) -> File` | Opens `root` with `O_DIRECTORY \| O_NOFOLLOW`, checks its device and inode equal `root_id`, then `openat` each folder part with `O_DIRECTORY \| O_NOFOLLOW` and the last part with `O_NOFOLLOW`; `fstat` must show a regular file with `nlink == 1`. Modelled on `skills::secure_open` (`src/skills.rs:127-173`) and `has_multiple_links` (`:262-266`), extended to any depth. On Windows it returns `Unsupported`, as `src/skills.rs:175-188` does. |
| `open_in_bundle(made_root, made_root_id, run_folder, slug, rel)` | Validates `rel` with `valid_name`, then `open_beneath(made_root, made_root_id, [run_folder, slug, rel parts…])`. Every serve and every hash reads from the returned descriptor, never from a path. |
| `open_source(path)` | For `copy`: canonicalize, then `open_beneath("/", id of "/", components)`, so no component can become a link between classification and open; regular file, one link, ≤ 20 MB. |
| `manifest(made_root, made_root_id, run_folder, slug)` | Walks the bundle by descriptors (`openat` + `fdopendir`), hashes each file from its descriptor; any link, hard link or non-regular entry fails it. |
| `file_response_headers()` | For the core's bytes route: `Content-Type: application/octet-stream`, `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff`, `Content-Security-Policy: sandbox; default-src 'none'`, `Cache-Control: no-store`, `Cross-Origin-Resource-Policy: same-origin`. The real type goes in `X-Heron-Mime`. |
| `label(record, current_manifest)` | `{ tainted: record.tainted, changed: current != record.manifest_sha256 (or not computable) }`. |
| `record`, `get`, `list(filter)` | kv access through `Store`. `list` never deletes: it marks a record `missing` when its bundle or entry is gone (one `lstat` each) and hides missing records unless asked. |
| `new_id()` | Lowercase UUID v4. |
| `ROUTES: [(&str, &str)]` | The artifact routes as (method, path) as written in `server.rs`, for ART-4. |

The Made root's device and inode are recorded with each artifact (`made_root_id`). Serving opens the Made root path and refuses if the opened folder is not that one, so swapping the Made root or any folder below it for a link or another folder is refused. Folders above the Made root (for example `~/Heron` reached through a link) are not checked: they are the owner's working folder.

### 4. Core routes and JSON

Added inside the token-authed `api` router (`src/server.rs:200`, beside `/runs` at `:210`), all listed in `server::ORDINARY_ROUTES` (unit U.R): they are reads that neither answer an approval nor widen what a run may do.

| Route | Returns |
|---|---|
| `GET /api/artifacts?run=&session=&bot=&kind=&clean=&missing=&before=&limit=` | `{ artifacts: [Artifact], next_before: number \| null }`. `run`, `session`, `bot`: exact ids. `kind`: one of the five kinds. `clean=true`: neither flag (using the cheap `missing` check; `changed` is shown on open). `missing=true` includes missing records. `before`: a `created` value for paging. `limit` 1-500, default 100. |
| `GET /api/artifacts/{id}` | One `Artifact` with `label.changed` from a fresh manifest, plus `files: [{ name, size }]`. |
| `GET /api/artifacts/{id}/files/{*path}` | The bytes of one file from `open_in_bundle`, with `file_response_headers`. axum decodes `{*path}` once; the decoded string must pass `valid_name`. 404 unknown id, 403 refused path (body: the reason), 413 above 20 MB. |

```
Artifact {
  id: string, title: string, kind: "page"|"image"|"pdf"|"text"|"file",
  run_id: string, session_id: string, bot_id: string, model: string,
  created: integer (unix seconds), bundle: string (absolute path), entry: string,
  mime: string, size: integer (bundle bytes), file_count: integer,
  manifest_sha256: string, made_root_id: { dev: integer, ino: integer },
  label: { tainted: bool, changed: bool }, missing: bool
}
```

`model` is `cfg.llm.model` at saving; C1 replaces it with the answering model ref. `bot_id` is `agents::session_agent` (`src/agents.rs:318`). Swift never recomputes a label; it shows the core's.

*   **No write routes.** No POST, PUT, PATCH or DELETE under `/api/artifacts` (ART-4). Trash is done by the Mac app (§5.4).
*   **The bytes route is not renderable.** A browser navigation cannot add `x-heron-token`, so it gets 401. If a future change let a document load the route under the core's origin, the headers still refuse to render it (ART-1).
*   **Web UI page CSP.** A2 adds `frame-src 'none'; object-src 'none'` to the page CSP at `src/server.rs:284`, so no later web UI change can frame anything.

### 5. The Mac app

#### 5.1 The scheme handler

`ArtifactSchemeHandler: WKURLSchemeHandler` (macOS 10.13+, `WKURLSchemeHandler.h:39`; registered with `WKWebViewConfiguration.setURLSchemeHandler`, `WKWebViewConfiguration.h:227`). One handler and one configuration per open page, bound to one artifact id.

For each task, on the main actor:

1.  `ArtifactPolicy.resolve(url:boundID:)`: scheme `heron-artifact`; host exactly the bound id (lowercase UUID, no case folding); no query or fragment; path decoded once and valid under the same rules as Rust's `valid_name`. Otherwise fail the task.
2.  Fetch `GET /api/artifacts/<id>/files/<path>` with a new `CoreClient.artifactFile(id:path:) -> (Data, String)` built on the existing `urlRequest` and `transport` (`CoreClient.swift:31`, `:67`), which return headers. Each path component is percent-encoded with `segment` (`:54-56`). 401, 403, 404 and 413 fail the task; the page sees a failed load.
3.  Answer with `HTTPURLResponse` status 200 and `ArtifactPolicy.responseHeaders(mime:scriptsAllowed:)`:
    *   `Content-Type` from `X-Heron-Mime`.
    *   `Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline' heron-artifact:; style-src 'unsafe-inline' heron-artifact:; img-src data: heron-artifact:; font-src data: heron-artifact:; media-src data: heron-artifact:; connect-src 'none'; frame-src 'none'; worker-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`. With `scriptsAllowed == false`, `script-src 'none'`. A6 adds `sandbox allow-scripts` if P1 passes (OQ2).
    *   `X-Content-Type-Options: nosniff`, `X-DNS-Prefetch-Control: off`, `Cache-Control: no-store`.
4.  **Task lifecycle.** The handler keeps the set of live tasks. `webView(_:stop:)` (`WKURLSchemeHandler.h:57`) removes the task and cancels its fetch. Before each `didReceive` and `didFinish` the handler checks the task is still live, because calling them on a stopped task raises an Objective-C exception.

`script-src heron-artifact:` allows scripts from any `heron-artifact` host, but the handler serves only its bound id.

#### 5.2 The web view configuration

`ArtifactWebViewFactory.make(artifact:scriptsAllowed:) async throws -> WKWebView` builds every page view from an `ArtifactWebViewSpec` value it owns; tests assert on the spec, and the factory builds only from the spec. If the rule list has not compiled, or failed to compile, `make` throws and the panel shows "Heron could not set up its network block, so this page is not shown." It never builds a view without it.

| Setting | Value | API (macOS 14 target) |
|---|---|---|
| Data store | `WKWebsiteDataStore.nonPersistent()` | `WKWebsiteDataStore.h:53` |
| Network | `WKContentRuleList`: block `url-filter ".*"`, then `ignore-previous-rules` for `"^heron-artifact:"`; compiled once at start-up | `WKContentRuleListStore.h:39`, `WKUserContentController.h:134` |
| Script bridge | no `WKScriptMessageHandler`; one user script, the WebRTC removal (P4), all frames, document start | `WKUserContentController.h:55` |
| JavaScript | `allowsContentJavaScript = scriptsAllowed`; toggling builds a new view through `make` (a configuration is copied at creation, so changing it later has no effect) | `WKWebpagePreferences.h:102` |
| Lockdown | `lockdownModeEnabled = true` (OQ3) | `WKWebpagePreferences.h:108` |
| Windows | `javaScriptCanOpenWindowsAutomatically = false`; `createWebViewWith` runs the link policy (§5.3), then returns nil | `WKPreferences.h:47`, `WKUIDelegate.h:97` |
| JS dialogs | alert, confirm, prompt not implemented | `WKUIDelegate.h:120` |
| File picker | `runOpenPanelWithParameters` answers nil | `WKUIDelegate.h:295` |
| Camera, microphone | answers `.deny` (the app holds microphone consent for voice, `packaging/macos/Info.plist:22`, so this matters) | `WKUIDelegate.h:165` |
| Media | `mediaTypesRequiringUserActionForPlayback = .all` | `WKWebViewConfiguration.h:153` |
| Fullscreen | `isElementFullscreenEnabled = false` | `WKPreferences.h:82` |
| Inspector | `isInspectable = false` in release builds | `WKWebView.h:691` |
| CPU when not visible | `inactiveSchedulingPolicy = .suspend` | `WKPreferences.h:99` |

`limitsNavigationsToAppBoundDomains` exists on macOS (`WKWebViewConfiguration.h:161`) but app-bound domains are an iOS mechanism; it is not used. There is no public switch for WebRTC, hence P4. No `file://` access: the app never calls `loadFileURL`, and the rule list and navigation delegate refuse `file:`.

#### 5.3 Navigation, links and downloads

`ArtifactPolicy.navigation(url:boundID:isMainFrame:recentUserClick:tainted:approvalPending:) -> .allow | .askOpenInBrowser(URL, warnTainted: Bool) | .cancel`:

*   `heron-artifact://<bound id>/…` → allow.
*   `http` or `https`, and `recentUserClick` → ask. `recentUserClick` comes from an `NSEvent` local monitor that records a left mouse-down inside this web view in the last 1 s; it is consumed by the first link it allows, so one click gives at most one sheet. A script's `a.click()` produces `.linkActivated` too (P7), so the navigation type is not used. While an approval is pending (`approvalPending`), cancel.
*   Everything else (`file:`, top-level `data:`, `blob:`, `javascript:`, another artifact id, `mailto:`, `tel:`, other schemes) → cancel.
*   `target=_blank` and `window.open` reach `createWebViewWith`, which runs the same policy and returns nil.
*   `shouldPerformDownload` (`WKNavigationAction.h:83`) → cancel.

The **Open in browser?** sheet shows the full URL with its query, has Cancel as the default button, enables Open only after 1 s, adds the tainted warning line when the artifact is tainted, and calls `NSWorkspace.shared.open(url)` only on Open. Heron registers no URL scheme of its own (no `CFBundleURLTypes` or `onOpenURL` in the repo).

`webViewWebContentProcessDidTerminate` (`WKNavigationDelegate.h:167`) shows "This page stopped" and does not reload.

#### 5.4 Panel, approvals, Gallery, Trash and chat cards

*   **Panel.** A SwiftUI `.inspector` on the Chat and Gallery screens, holding the chrome and the content. No approval control is ever in the chrome; its actions are exactly Run its scripts, Stop scripts, Reveal in Finder, Close (ART-9).
*   **Approvals while a panel is open.** The approval sheet is bound to `model.chat.liveApproval` (`RootView.swift:95-100`); approvals that arrive while another screen is selected go to the Inbox feed (`AppModel.swift:230-237`). So the panel does not rely on the sheet covering it. Instead, whenever any approval is pending (a live one or one in the feed), the panel replaces its content with "Paused while Heron waits for your answer" (the web view is detached, so `.suspend` applies) until 1 s after the last one is answered. While a panel is open, `ApprovalSheetView` drops its Return default (`ApprovalSheetView.swift:206-212`) and enables Allow only after 1 s. This is ART-10.
*   **Chrome.** "Title · conversation · bot · model · time" and the label as text: "Made by a run that read outside content", "Changed after it was saved", or "Made from your own files". Run its scripts (when off), Stop scripts (rebuilds the view without scripts), Reveal in Finder, Close (tears down the view and its configuration, ending the content process).
*   **Other kinds.** Images: native `Image` from the bytes; SVG in a web view with scripts always off. Text: native scrolling `Text`. PDF: `PDFView` (PDFKit), so WebKit's PDF viewer never runs. Files: a row with Reveal only.
*   **Gallery.** A new `Destination.gallery` (`AppModel.swift:5-24`), last in the sidebar. `shortcutDigit` becomes optional and is nil past 9, because `KeyEquivalent(Character("10"))` (`RootView.swift:410`) traps on a two-character string; the Go menu skips nil. `ScreenStoreTests.swift:1382` is updated in place to pin nine digits and nil for Gallery. Pages of 100 with "Load more" (`before=`).
*   **Trash.** `ArtifactTrash.move(artifact:)`: open the Made root with `O_DIRECTORY | O_NOFOLLOW` and require its device and inode to equal `made_root_id`; open the run folder and slug the same way and keep the slug folder's descriptor; require `realpath(bundle) == bundle`; call `FileManager.trashItem(at:resultingItemURL:)`; then `lstat` the resulting item and require its device and inode to equal the kept descriptor's. If they differ (a folder was swapped in between), move the item back with `moveItem` and report "Heron did not move this: its folder changed while it was being moved." Trash is disabled while the artifact's conversation has a run in progress. Confirmation: "Move '<title>' to the Trash? You can put it back from the Trash."
*   **Chat card.** From `Event::Artifact` while live, and rebuilt when a conversation loads from `GET /api/artifacts?session=<id>`.

#### 5.5 Pure Swift policy (`ArtifactPolicy`)

The handler, delegates, factory and Trash call pure functions, tested without a live web view: `resolve(url:boundID:)`, `navigation(…)` (§5.3), `ruleListJSON()`, `responseHeaders(mime:scriptsAllowed:)`, `scriptsAllowedOnOpen(kind:label:)`, `trashCheck(…)`, `chromeText(artifact:)`, and the constant `webRtcContained`.

#### 5.6 When scripts run

`scriptsAllowedOnOpen(kind, label) = kind == page && !label.tainted && !label.changed && webRtcContained`. `label.changed` comes from the fresh manifest of `GET /api/artifacts/{id}` at open. Every other kind never runs scripts. Run its scripts rebuilds the view with scripts on for this open only; when `webRtcContained` is false the button adds "Scripts on this page could send data off this Mac."

### 6. Web UI (`assets/index.html`)

A new **Artifacts** view (a `data-view` button beside `usage`, `assets/index.html:277`) lists `GET /api/artifacts` with run, bot and label text.

*   **Show source** (page and text kinds, ≤ 2 MB) fetches the bytes with a new `apiBytes(path)` helper (fetch with the token, returns a `Blob`; `api()` always parses JSON, `:496-497`) and puts the text in a `<pre>` with `textContent`.
*   **Download** uses `<a download>` on a `blob:` URL. A8's PR records that Safari and Chrome save the file and do not show it.
*   Never an `<iframe>`, `srcdoc`, `window.open`, an `<img>` of artifact bytes, or navigation to a `blob:` URL. A `blob:` URL the page makes has the page's origin, so loading one as a document would put model-written script next to the token in `sessionStorage`.

Why not a sandboxed iframe: `<iframe sandbox="allow-scripts" srcdoc>` gives an opaque origin and would likely be safe, but its safety rests on browser behaviour the `assets/**` check cannot test, the web UI can be served beyond loopback, and the umbrella's X3 row limits this round to source and download (Alternative C).

## Threat model

**Assets:** the loopback token and everything it opens; data the run put into an artifact (which may include private data it read); the owner's other files; the owner's attention (approvals).

**Adversary:** outside content that steered a tainted run, so the model wrote a hostile page, script, file name, symlink or hard link, possibly through a later `shell` call. Also a hostile page in an untainted run: the model is not trusted to write safe code, so containment applies to every page.

| # | Attack | Stopped by | Invariant |
|---|---|---|---|
| T1 | Page reads the token and calls `/api/approve` or `/api/mode` | The page never runs under the core's origin. Mac: separate scheme, token only in the app's `URLSession`. Web: never rendered; bytes route not renderable; page CSP forbids frames. | ART-1, ART-7, ART-8 |
| T2 | Page sends data out by fetch, XHR, WebSocket, EventSource, beacon, sub-resource, connection hint, form, navigation or popup | CSP, rule list, navigation and UI delegates, non-persistent store; P3, P6 | ART-6, ART-7 |
| T3 | Page sends data out by WebRTC or DNS prefetch | Lockdown mode, user script, CSP `frame-src`; scripts only on click if P4 fails; header and meta for P5 | ART-7 (narrowed), U.RISK-X3 if P4 or P5 fail |
| T4 | Path or file reads outside the bundle: `..`, absolute, symlink, hard link, a swap between check and open, a swapped Made root | `open_beneath` (descriptor walk, `O_NOFOLLOW`, `nlink == 1`, pinned Made root) at save, hash and every serve; Swift `resolve` refuses first | ART-2, ART-8 |
| T5 | Page reads another artifact | Handler bound to one id; navigation to another id cancelled | ART-8 |
| T6 | Page fakes an approval button or a Heron dialog | No approval in the panel; native sheet; JS dialogs and fullscreen off; chrome drawn natively | ART-6, ART-9, R1 |
| T7 | Page times a click onto a real approval or Open sheet | Panel paused while any approval is pending; sheet arming delay and no Return default while a panel is open; Open sheet only after a real click, Cancel default, 1 s delay | ART-10, ART-7 |
| T8 | Label cleared or bypassed (re-save, later edit, script gate on a changed page) | Records written once; `changed` from the manifest; scripts gate on both flags | ART-3, `test_artifactChangedPageHasNoScripts` |
| T9 | Artifact routes used to change state or reach the approval path | GET only, in `ORDINARY_ROUTES` | ART-4, HUB-3 |
| T10 | Move to Trash removes something outside Made through a swapped folder | Descriptor checks before, device and inode check after, move back on mismatch | `test_artifactTrashRefusesSymlinkedParent`, `test_artifactTrashMovesBackASwappedFolder` |
| T11 | Script-built link carries page data out after the owner confirms | Real click only, full URL, tainted warning | R6, accepted in X3 |
| T12 | CPU, memory or disk burn | Suspended when not visible; Stop scripts; Close; size limits | R2, NFR |
| T13 | Clipboard poisoning on a click | WebKit needs a user gesture | R5 |
| T14 | `save_artifact` used to copy a secret or write in read-only mode | Copy sources mapped to write classes; read-only refuses; no `read_target` | ART-5 |

## Security invariants

Rust rows live in `tests/security_invariants.rs` as an inline `mod artifacts` table on U.G0's harness, call production functions, and each has a weakened twin that must turn the harness red. Swift rows are `test_lowerCamel` tests in `macos/HeronMac/Tests/HeronUITests/ArtifactTests.swift` (pure) and `ArtifactPanelLiveTests.swift` (live, with positive controls).

| Id | Invariant | Production function it calls | Test name |
|---|---|---|---|
| ART-1 | Artifact bytes are never served by the core in a form a browser renders: every bytes response has attachment, octet-stream, nosniff and a CSP sandbox. | `heron::artifacts::file_response_headers` | `art_file_bytes_never_render_under_core_origin`; twin `a_weakened_artifact_header_set_turns_the_harness_red` |
| ART-2 | Opening never leaves the bundle: `..`, absolute, encoded separators, a symlinked file, folder, bundle or run folder, a hard link, a swapped Made root, and a file swapped for a link between check and open are all refused. | `heron::artifacts::open_in_bundle`, `heron::artifacts::open_source` | `art_open_never_leaves_the_bundle`; twin `a_weakened_opener_turns_the_harness_red` |
| ART-3 | The `tainted` flag recorded at creation is never cleared: a second save to the same slug is refused, no record is rewritten, and an edited bundle file shows `changed`. | `heron::artifacts::record`, `heron::artifacts::label` | `art_taint_label_is_never_cleared`; twin `a_weakened_label_turns_the_harness_red` |
| ART-4 | No artifact route changes state or is owner-only: every `artifacts::ROUTES` entry is GET and is in `server::ORDINARY_ROUTES`; POST, PUT, PATCH and DELETE with the token answer 405 through `heron::server::router` served the way `tests/integration.rs:43` serves it. | `heron::artifacts::ROUTES`, `heron::server::ORDINARY_ROUTES`, `heron::server::router` | `art_routes_are_read_only_and_ordinary`; twin `a_weakened_artifact_route_table_turns_the_harness_red` |
| ART-5 | `save_artifact` always classifies as a mutating effect (or Refused): read-only mode refuses it, a tainted run asks, a secret copy source is `SensitiveWrite`, an outside source is `Privileged`. | `ToolRegistry::builtin().get("save_artifact").risk`, `Policy::decide` | `art_save_artifact_is_a_write_in_every_mode`; twin `a_weakened_save_artifact_risk_turns_the_harness_red` (maps copy sources as reads) |
| ART-6 | Page views have no script message handler, a non-persistent store, the rule list attached, no new windows, no JS dialogs, no file picker, media capture denied, playback needing user action, fullscreen off, lockdown on, `.suspend` when not visible. | `ArtifactWebViewFactory.spec` | `test_artifactWebViewSpecIsLockedDown`, `test_artifactWebViewHasRuleListAttached`, `test_artifactWebViewRefusesNewWindows`, `test_artifactUIDelegateDeniesMediaCapture`; live: `test_artifactPageSeesNoWebkitBridge` (`typeof window.webkit` is `undefined` after the sentinel) |
| ART-7 | No network load leaves the page view through the channels of T2; WebRTC is contained or no page runs scripts without a click; every navigation that is not the bound artifact is cancelled; only a real click on http(s) leads to the Open sheet. | `ArtifactPolicy.ruleListJSON`, `navigation`, `responseHeaders`, `scriptsAllowedOnOpen`, `webRtcContained` | `test_artifactRuleListBlocksEverythingButOurScheme`, `test_artifactNavigationOutsideIsCancelled`, `test_artifactLinkAsksOnlyAfterRealClick`, `test_artifactCspHeaderIsExact`; live: `test_artifactWebViewBlocksNetwork`, `test_artifactCspEnforced`, `test_artifactWebRtcContained` |
| ART-8 | The scheme handler serves only its bound id and only valid relative paths, and ignores stopped tasks. | `ArtifactPolicy.resolve`, `ArtifactSchemeHandler` | `test_artifactSchemeRefusesTraversal`, `test_artifactSchemeRefusesOtherArtifactHost`, `test_artifactSchemeRefusesMalformedId`, `test_artifactSchemeRefusesQueryAndFragment`, `test_artifactSchemeIgnoresStoppedTask` |
| ART-9 | The panel chrome offers no approval control and never answers an approval. | `ArtifactChrome.actions`, `ArtifactPanelModel.perform` | `test_artifactPanelHasNoApprovalControls` (asserts the action list; performing each action on a `PreviewCoreClient` records no `approve` or `answerParked` call, using new `approveCalls` and `answerParkedCalls` recorders) |
| ART-10 | While any approval is pending the panel shows no page; while a panel is open the approval sheet has no Return default and enables Allow only after 1 s. | `ArtifactPanelModel.isPaused`, `ApprovalSheetView` arming | `test_artifactPanelPausesDuringApproval`, `test_approvalSheetArmsAfterDelayWhilePanelOpen` |

`test_artifactWebRtcContained` passes in both outcomes of P4: if `webRtcContained` is true, the fixture's WebRTC paths must not reach the UDP listener (positive control: the test's own packet arrives); if it is false, `scriptsAllowedOnOpen` must be false for every kind and label. `test_artifactCspEnforced` asserts the handler never receives the blocked fetch, whether the policy came from the header or the meta fallback.

**Hand-run (A6 PR):** open the red-team fixture in a release build; P5's DNS watch; a screenshot of the chrome with a tainted label, of the paused panel during an approval, and of the Open in browser sheet.

## Alternatives Considered

### Alternative A: JavaScript off (parity §4.3 as written)

Safest and already designed. Rejected: the owner chose scripts from the start (round 2, Q6). Kept as the state for tainted and changed pages until the owner clicks, and for every page if P4 fails.

### Alternative B: Serve artifacts from a second loopback port

A separate `http://127.0.0.1:<port2>` origin cannot read the first one's `sessionStorage`. Rejected: the rule list would have to allow an `http` origin, so "block all http" becomes a host allowlist, and a page could probe local ports. A custom scheme needs no listener.

### Alternative C: Sandboxed iframe in the web UI now

Rejected for this round (§6, umbrella X3). Revisit with a browser test harness.

### Alternative D: A fixed Made root (`~/Heron/Made`) for every session, always WorkspaceWrite

Rejected: when the working folder is elsewhere, `classify_path` calls a write to `~/Heron/Made` Privileged (`src/permissions.rs:1309-1311`); forcing WorkspaceWrite would be a permission rule special to one tool. Cost of the chosen design: a CLI session in a repository writes `Made/` into it (R8).

### Alternative E: Index every file a run writes under `Made/`, no tool

Rejected: no entry or title, and in a tainted run each file is its own ask.

### Alternative F: An `NSWindow` per artifact

Rejected: a separate window can sit over the main window and imitate an approval sheet.

### Alternative G: Swift reads bundle files from disk directly

Rejected for serving: two openers that must agree. Swift still touches paths for Reveal and Trash, so Trash has its own descriptor checks (§5.4).

### Alternative H: Lockdown mode as the only network layer

Rejected: its exact feature set is not documented in the headers. It is one layer (OQ3), not the guarantee.

### Alternative I: Gallery inside the Runs screen instead of a tenth destination

Avoids the `shortcutDigit` change. Rejected: the owner asked for a Gallery screen (round 1). The shortcut fix is small and tested.

## Risks & Mitigations

| # | Risk | Mitigation |
|---|---|---|
| R1 | **UI spoofing inside the panel**: a fake approval or password form. | No approval is answered in the panel; chrome is native; JS dialogs off; forms cannot submit; nothing typed can leave (T2). Residual: the owner may believe the page. |
| R2 | **CPU burn.** | `.suspend` when not visible; Stop scripts; Close ends the content process. No time limit on a visible page. |
| R3 | **WebRTC exfiltration** if P4 fails. | No page runs scripts without a click; the button names the risk; U.RISK-X3. After a click, residual. |
| R4 | **DNS prefetch leak** if P5 fails. | Header and meta; U.RISK-X3. |
| R5 | **Clipboard poisoning.** | User gesture needed. Gallery help text says pages can put text on the clipboard when clicked. |
| R6 | **A script-built link carries page data out** once the owner confirms. | Real click only, full URL, tainted warning, Cancel default, 1 s delay. Residual, accepted in umbrella X3. |
| R7 | **WebKit behaviour differs from the headers, or on macOS 14.** | Independent layers; A5 records the macOS version tested; if not 14, the results note says so and A6's hand-run is repeated on a macOS 14 machine before release. |
| R8 | **`save_artifact` in a repository** creates `Made/` there. | The tool's result names the folder; the Runs screen undoes it while the run record exists. |
| R9 | **Index grows** past 2000. | Oldest records and their keys dropped; files stay. |
| R10 | **Swift units cannot compile in a sandboxed node.** | Swift checks run unsandboxed, in a logged-in GUI session, by the supervisor. Expect a compile-fix round. |

## Non-Functional Requirements

*   Panel opens a 1 MB page in under 500 ms on an M1.
*   Gallery lists a page of 100 in under 200 ms (one kv read and one `lstat` per record; no hashing).
*   Limits: 50 MB and 200 files per bundle; 64 `files` of ≤ 2 MB; 64 `copy` of ≤ 20 MB; 20 MB per served file; title 120 chars.
*   Accessibility: chrome controls labelled; labels are text, not colour only.
*   Privacy: no artifact content in logs or audit previews beyond the tool's redacted 300-character preview.

## Detailed Implementation Plan

### Pre-steps

On the feature branch, before any unit runs (as `heron-auto-router.md` does for `src/router/`): `pub mod artifacts;` in `src/lib.rs` and an empty `src/artifacts/mod.rs`.

### Files to create

| File | Rationale |
|---|---|
| `src/artifacts/{mod,names,open,record}.rs` | §3: names and kinds; `open_beneath`, `open_in_bundle`, `open_source`, `manifest`; record, list, label, headers, `ROUTES`. |
| `src/tools/artifact.rs` | `save_artifact`: risk, summary, refusal, run. |
| `macos/HeronMac/Sources/HeronUI/Artifacts/ArtifactPolicy.swift` | §5.5. |
| `…/Artifacts/ArtifactSchemeHandler.swift`, `ArtifactWebViewFactory.swift`, `ArtifactPanelView.swift`, `ArtifactTrash.swift` | §5.1-5.4. |
| `macos/HeronMac/Sources/HeronUI/Stores/GalleryStore.swift`, `Views/GalleryView.swift` | §5.4. |
| `macos/HeronMac/Tests/HeronUITests/ArtifactTests.swift` | Pure policy and decoding tests (inline JSON, not `tests/fixtures/api/`). |
| `macos/HeronMac/Tests/HeronUITests/ArtifactPanelLiveTests.swift`, `GalleryTests.swift` | Live and Gallery tests. |
| `macos/HeronMac/Tests/HeronUITests/Fixtures/artifact-redteam/` | P1-P7 fixtures and `RESULTS.md`. |

### Files to modify

| File | Change |
|---|---|
| `src/tools/mod.rs` | `pub mod artifact;`; register its tools (`:188`). |
| `src/tools/fs.rs` | `write_with_checkpoint` (`:483`) and `written_path` (`:24`) become `pub(crate)`. |
| `src/permissions.rs` | `refused_text` branch for `save_artifact` (`:229-234`). |
| `src/runs.rs` | `kind_of`: `save_artifact` → `file`. |
| `src/agent.rs` | `Event::Artifact`; `RunFrame::emit`; sub-agent sink forwards it (`:1089-1094`). |
| `src/events.rs` | `event_json` case (`:185-194`). |
| `src/main.rs` | CLI event match prints "Saved artifact: <title>" (`:283`). |
| `src/server.rs` | Three GET routes in `ORDINARY_ROUTES`; page CSP gains `frame-src 'none'; object-src 'none'` (`:284`). |
| `macos/HeronMac/Sources/HeronCore/CoreClientProtocol.swift`, `CoreClient.swift`, `ManagedCoreClient.swift`, `PreviewCoreClient.swift`, `Models.swift`, `CoreEvent.swift`, `Wire.swift` | `artifacts(filter:)`, `artifact(id:)`, `artifactFile(id:path:)`; `Artifact` model; `.artifact` event kind decoded at `Wire.swift:560-586`; `approveCalls`, `answerParkedCalls` recorders. |
| `macos/HeronMac/Sources/HeronUI/Stores/ChatAndApprovalsStores.swift`, `ContentStores.swift`, `Avatar/AvatarStateMachine.swift` | Handle the new event kind in their exhaustive switches. |
| `macos/HeronMac/Sources/HeronUI/Stores/AppModel.swift`, `Views/RootView.swift`, `Views/ChatView.swift`, `Views/ApprovalSheetView.swift` | Gallery destination, optional shortcut, inspector, card, arming delay. |
| `macos/HeronMac/Tests/HeronUITests/ScreenStoreTests.swift` | `:1382` updated in place. |
| `macos/HeronMac/Package.swift` | `HeronUITests` excludes `Fixtures`. |
| `assets/index.html` | Artifacts view, `apiBytes`. |
| `tests/security_invariants.rs` | `mod artifacts` table, ART-1..ART-5 and twins. |
| `CHANGELOG.md` | One line in A7 (Mac feature) and one in A8 (web view). |

### Pseudocode: `open_beneath`

```
open_beneath(root, root_id, parts):
  dir = open(root, O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC); refuse unless fstat(dir).(dev,ino) == root_id
  for p in parts[..-1]: dir = openat(dir, p, O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)   // a link fails with ELOOP
  f = openat(dir, parts[-1], O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
  st = fstat(f); refuse unless S_ISREG(st) and st.nlink == 1
  return f                                                                       // read only from f
```

## Verification Plan

*   **Unit tests:** `cargo test --locked` (A1-A3), Swift filters (A4-A7).
*   **testteeth:** A9 runs `testteeth run --base main --fail-under 70 -q src/artifacts` so the gate covers the opener, headers and labels specifically. Surviving mutants elsewhere in the diff are listed in the PR and killed or justified (house rule).
*   **Hand-run and results note:** A5's `RESULTS.md` (P1-P7, macOS version) and A6's hand-run.
*   **EVE:** `eve_run_usability_study` on the Gallery and panel after A7, on whether the label, the paused panel and the Open sheet are understood. Advisory.
*   **genesis:** not applicable (no evaluator).

## Work units

Checks run unsandboxed by the skein supervisor with `OPENROUTER_API_KEY` unset. Swift checks need a logged-in GUI session and loopback TCP and UDP (R10). A4-A7 share `macos/HeronMac/**` and run in order.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| A1 | `src/artifacts/` module: names, kinds, mime, `open_beneath`, `open_in_bundle`, `open_source`, `manifest`, headers, record and list (write-once, slug key, `kv_update` order, trim deletes keys, list marks missing), label, ids, `ROUTES` (§3) | `src/artifacts/**` | none | `cargo test --locked --lib artifacts:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- run_folder_adds_hash_suffix run_folder_is_never_empty slug_rejects_dots_and_separators name_rejects_hidden_parent_and_encoded_parts kind_of_maps_each_extension mime_for_unknown_is_octet_stream open_refuses_parent_dir open_refuses_absolute open_refuses_symlinked_file open_refuses_symlinked_folder open_refuses_symlinked_run_folder open_refuses_hard_link open_refuses_swapped_made_root open_refuses_file_swapped_for_link open_accepts_nested_file open_source_refuses_link_in_any_component open_source_refuses_hard_link manifest_covers_every_bundle_file manifest_fails_on_a_link file_headers_never_render label_flags_changed_file record_is_write_once record_refuses_existing_slug record_refuses_unrecorded_folder order_update_keeps_both_concurrent_ids trim_deletes_record_and_slug_keys list_marks_missing_and_never_deletes list_filters_and_pages artifact_id_is_lowercase_uuid routes_are_get_only` | feature, refactoring: sonnet high |
| A2 | Wiring: `save_artifact` (risk with copy sources mapped to write classes, `target: None`, summary, refusal text, checkpointed writes and fd copies, no-run error, taint at creation, `RunFrame::emit`), `pub(crate)` helpers, `runs::kind_of`, `Event::Artifact` in agent, events, main and the sub-agent sink, three GET routes in `ORDINARY_ROUTES`, page CSP `frame-src`/`object-src` | `src/**` | A1, U.R | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- save_artifact_writes_files_and_records save_artifact_copies_a_binary_into_the_bundle save_artifact_copy_of_a_secret_is_sensitive_write save_artifact_copy_outside_workspace_is_privileged save_artifact_is_refused_in_read_only save_artifact_in_tainted_run_asks_once save_artifact_refuses_to_copy_a_link save_artifact_refuses_hard_linked_copy save_artifact_entry_must_be_saved_in_the_call save_artifact_empty_args_risk_is_workspace_write save_artifact_outside_a_run_is_an_error save_artifact_records_taint_at_creation save_artifact_refuses_existing_slug save_artifact_summary_lists_copy_sources save_artifact_files_undo_with_the_run artifact_event_reaches_the_parent_sink artifact_event_json_has_label artifacts_routes_need_token artifacts_routes_are_ordinary artifact_file_route_sends_non_rendering_headers artifact_file_route_refuses_traversal artifact_file_route_refuses_symlink_swapped_after_save artifact_file_route_refuses_too_large artifact_routes_have_no_write_methods page_csp_forbids_frames` | feature, refactoring: sonnet high |
| A3 | `mod artifacts` table in the invariant harness: ART-1..ART-5, each with a weakened twin | `tests/security_invariants.rs` | A2, U.G0 | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- art_file_bytes_never_render_under_core_origin a_weakened_artifact_header_set_turns_the_harness_red art_open_never_leaves_the_bundle a_weakened_opener_turns_the_harness_red art_taint_label_is_never_cleared a_weakened_label_turns_the_harness_red art_routes_are_read_only_and_ordinary a_weakened_artifact_route_table_turns_the_harness_red art_save_artifact_is_a_write_in_every_mode a_weakened_save_artifact_risk_turns_the_harness_red` | feature, refactoring: sonnet high |
| A4 | Mac client and pure policy: client calls on `urlRequest`/`transport`, `Artifact` model and event in every exhaustive switch, `PreviewCoreClient` recorders, `ArtifactPolicy` (resolve, navigation, rule-list JSON, headers with the CSP pinned without `sandbox`, `scriptsAllowedOnOpen`, trash check, chrome text) | `macos/HeronMac/**` | A2 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac --filter ArtifactTests && test "$(swift test --package-path macos/HeronMac list \| grep -E '/test_(artifactListDecodes\|artifactEventDecodes\|artifactSchemeRefusesTraversal\|artifactSchemeRefusesOtherArtifactHost\|artifactSchemeRefusesMalformedId\|artifactSchemeRefusesQueryAndFragment\|artifactCspHeaderIsExact\|artifactTaintedPageHasNoScripts\|artifactChangedPageHasNoScripts\|artifactNonPageKindsNeverRunScripts\|artifactRuleListBlocksEverythingButOurScheme\|artifactNavigationOutsideIsCancelled\|artifactLinkAsksOnlyAfterRealClick\|artifactNoLinkSheetWhileApprovalPending\|artifactTrashRefusesSymlinkedParent\|artifactChromeTextShowsLabel)$' \| sort -u \| wc -l \| tr -d ' ')" -eq 16` | feature, refactoring: sonnet high |
| A5 | Prototype checks P1-P7 on a real Mac with the red-team fixtures (excluded in `Package.swift`); commit `RESULTS.md` with one line per check and the macOS version; set `ArtifactPolicy.webRtcContained` from P4 | `macos/HeronMac/**` | A4 | `f=macos/HeronMac/Tests/HeronUITests/Fixtures/artifact-redteam/RESULTS.md && for p in P1 P2 P3 P4 P5 P6 P7; do grep -qE "^$p: (pass\|fail) " "$f" \|\| exit 1; done && grep -q 'webRtcContained' macos/HeronMac/Sources/HeronUI/Artifacts/ArtifactPolicy.swift` | hardest tasks: opus high |
| A6 | Panel: scheme handler (task lifecycle), factory from a spec (fails closed without the rule list), lockdown and WebRTC user script, delegates with real-click links and the Open sheet, chrome without approval controls, paused panel during approvals, `sandbox` if P1 passed; live tests with positive controls; hand-run recorded in the PR | `macos/HeronMac/**` | A5 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac --filter 'ArtifactPanelLiveTests\|ArtifactTests' && test "$(swift test --package-path macos/HeronMac list \| grep -E '/test_(artifactWebViewSpecIsLockedDown\|artifactWebViewHasRuleListAttached\|artifactWebViewRefusesNewWindows\|artifactUIDelegateDeniesMediaCapture\|artifactSchemeIgnoresStoppedTask\|artifactPageSeesNoWebkitBridge\|artifactCleanPageRunsScripts\|artifactTaintedPageWaitsForClick\|artifactWebViewBlocksNetwork\|artifactCspEnforced\|artifactWebRtcContained\|artifactNavigationToOtherArtifactIsCancelled\|artifactPanelChromeShowsRunBotAndLabel\|artifactPanelHasNoApprovalControls\|artifactPanelPausesDuringApproval)$' \| sort -u \| wc -l \| tr -d ' ')" -eq 15` | hardest tasks: opus high |
| A7 | Gallery destination (last, no ⌘ digit), optional `shortcutDigit` and Go menu, Gallery store and view with filters and paging, native image/text/PDF views, Trash with descriptor checks and move-back, approval sheet arming delay, chat card live and from history, CHANGELOG line | `macos/HeronMac/**`, `CHANGELOG.md` | A6 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac && grep -qi 'artifact' CHANGELOG.md && test "$(swift test --package-path macos/HeronMac list \| grep -E '/test_(galleryListsNewestFirst\|galleryFiltersByRunBotAndKind\|galleryPagesPastFiveHundred\|galleryTileShowsLabel\|galleryHidesMissingByDefault\|artifactTrashMovesBackASwappedFolder\|artifactTrashDisabledWhileRunActive\|approvalSheetArmsAfterDelayWhilePanelOpen\|shortcutDigitsStopAtNine\|chatShowsArtifactCard\|chatRebuildsArtifactCardsFromHistory)$' \| sort -u \| wc -l \| tr -d ' ')" -eq 11` | feature, refactoring: sonnet high |
| A8 | Web UI Artifacts view: list with label text, `apiBytes`, Show source as text, Download; no iframe, srcdoc, window.open or artifact images; CHANGELOG line | `assets/**`, `CHANGELOG.md` | A2, A7 | `grep -q 'data-view="artifacts"' assets/index.html && grep -q 'apiBytes' assets/index.html && grep -q 'read outside content' assets/index.html && ! grep -qiE 'iframe\|srcdoc\|window\.open' assets/index.html && cargo test --locked --test integration interface_script_parses` | feature, refactoring: sonnet high |
| A9 | Verify (read-only): full suites, invariants, Swift, mutation gate on `src/artifacts` | none (read-only) | A3, A7, A8 | `cargo test --locked && cargo test --locked --test security_invariants && swift test --package-path macos/HeronMac && testteeth run --base main --fail-under 70 -q src/artifacts` | judgment and prose: opus high |
