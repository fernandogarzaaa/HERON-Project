# Phase 2: co-pilot desktop

*   **Author:** fernandogarzaaa (drafted with Hark)
*   **Status:** Draft; design and implementation approved by the owner; implementation PRs #213, #214, #217, #218, #220 open as drafts
*   **Date:** 2026-12-15
*   **Read at:** `main` = `5b323a7c`.
*   **Builds on:** [heron-computer-use.md](heron-computer-use.md) (the Accessibility driver, "the base doc" below). Everything there still holds unless this doc says otherwise. Where `main` already differs from the base doc, `main` wins and this doc says so (§1).
*   **Does not touch:** [agent-link.md](agent-link.md) (read only). Avatar animation belongs to Agent Link U8; this doc only records the Phase 2 polish wish for it (§9).

--------------------------------------------------------------------------------

## Overview

The owner's words: Heron should be a co-pilot on the Mac. It works beside the owner, not instead of them, and it must never fight the owner for the mouse.

Phase 2 is five pieces that build on the base doc's Accessibility (AX) driver:

1.  **The AX driver itself** (the base doc's Phase 1 driver, built here as the first Phase 2 unit): reads, actions, the permit, hard-denied apps, the secure-field refusal, step cards and limits.
2.  **Its own cursor.** macOS has one system pointer. Heron acts through `AXPress` and `AXValue`, so it never moves the owner's pointer and never takes keyboard focus. A **ghost cursor** (a click-through overlay) glides to each element Heron acts on, so the owner can see what it is doing.
3.  **A dedicated display.** The owner can give Heron one display (a real second screen, or a virtual one where macOS allows it). Heron moves only the windows it drives onto that display, refuses to act on windows outside it, and draws a thin border and a **Stop** control there.
4.  **The clean sandbox VM.** An opt-in, clean macOS guest built with Apple's Virtualization.framework, for risky or throwaway jobs. It is not a copy of the owner's Mac.
5.  **Checkout to the pay step.** The co-pilot fills carts and checkout forms, then always stops before the final pay button. It never presses it, never submits payment and never sees a card number (§8). This is designed, not built: until the checkout unit lands, the driver has no `pay` class, and a pay button is an ordinary irreversible step card that **Allow once** presses (§8, "Status").

Everything is **off by default**.

## What changed from the base doc

| Topic | Base doc | Phase 2 |
|---|---|---|
| Rule 6a (CQ1): a permit waives the taint ask | proposed | **Not adopted.** `main` (PR #171, `src/permissions.rs` rule 6b) asks before every computer action once a session is tainted, and before every irreversible one at any time. Phase 2 keeps that. The permit names apps and the goal; it is not an allow rule |
| Clicks | `AXPress`, CGEvent fallback after a hit test | `AXPress` / `AXValue` only. A posted CGEvent always shows a step card first, because it moves the owner's pointer (§3) |
| `type` | posted key events to the target pid | Set `AXValue` (or `AXSelectedText` to insert at the caret) on the element. Key events are a step-card fallback |
| Where Heron acts | the owner's whole desktop | optionally only one display (§4), or the sandbox VM (§5) |
| VM | Alternative D: rejected | **A full clone stays rejected. A clean, opt-in sandbox VM is added** (§5) |
| Payments | `buy`, `pay`, `checkout`… are irreversible: a step card | The final pay control is never pressed by Heron, not even after **Allow once**: Heron hands over (§8; not built yet, see §8 "Status") |
| Which turns get the computer tools | `offers_computer` on `ToolCtx`, set by `/api/chat` for the turn; `run_parked` and `act_on_suggestion` leave it false | No `ToolCtx` field. The bridge keeps a per-session offer (`src/computer/bridge.rs:386-416`): `run_chat` registers the session and run when the app's driver is ready, and the tools refuse when the session holds no offer. The offer is made for every non-spoken `run_chat` turn: typed `/api/chat` turns and runs started by approving a card (`src/server/cards.rs:37`, always a tainted session, so rule 6b asks before every action). `run_parked` and `act_on_suggestion` don't go through `run_chat`, so they make no offer of their own. The guard is keyed by session, not by turn, so a parked computer call approved while a typed turn is live in the same session would see that turn's offer; the core unit pins that case with a test. Siri's `/api/ask` doesn't go through `run_chat` either, so Siri turns get no offer. **Spoken turns never get one** (§1) |

## Goals

*   **P1.** With the switch on and a permit approved, Heron acts in a permitted app without moving the system pointer and without taking keyboard focus from the app the owner is using.
*   **P2.** The owner always sees where Heron acts: a ghost cursor glides to each target before the action and the step counter advances.
*   **P3.** With a dedicated display chosen, Heron refuses every action on a window whose frame is not on that display, and moves a window there (with `AXPosition`) only when the window belongs to a permitted app.
*   **P4.** Heron never brings an app to the front without a step card.
*   **P5.** The sandbox VM is clean, opt-in, Apple Silicon only, and shares at most one folder, read-only by default, and no clipboard by default.
*   **P6.** Heron never presses a final pay control and never reads or types a card number, CVV or card expiry. This holds only once the checkout unit (§8) lands; it does not hold on `main` today.
*   **P7.** Every security invariant in this doc and the base doc has a unit test against a fake desktop. CI never posts real input, never reads the real screen and never boots a VM.

## Non-Goals

*   **Cloning the owner's Mac into a VM.** Rejected (§5.1).
*   **Avatar "alive" animation.** Agent Link U8 owns `Avatar/`. This doc lists the wish (§9); the code stays there.
*   **Screenshots.** Still none. The ghost cursor and the border are drawn from AX frames.
*   **Settings UI in this phase's PRs.** `SettingsView.swift` is out of these PRs' reach (it is edited by Agent Link). Each switch is a `UserDefaults` key plus the core's `[computer]` keys, and a Settings tab is a follow-up.
*   **Paying.** Heron never completes a payment (§8, with its status and residual risk).

## Decisions (2026-12-15)

The owner delegated these design calls. Each is final for Phase 2; the safety stances of the base doc (CQ4 browsers hard-denied, PT-C7 as a ship condition, Heron never pays) are unchanged.

*   **D1, the ghost cursor's look.** A 22-point arrow in the accent colour with a soft halo, fading 1.5 s after the last action. *Why:* it must never be mistaken for the system pointer, and a fade keeps it from cluttering the screen between steps.
*   **D2, the virtual display.** Optional and run-time checked. `CGVirtualDisplay` is private API, so the app looks the class up with `NSClassFromString` and lists "A virtual display" only when it resolves; otherwise the picker lists real screens. *Why:* no release depends on a private API, and a missing class degrades to the real-screen choice instead of failing.
*   **D3, a driven window that leaves the display.** The next action on it answers `window_outside_display` and the run pauses with "Heron's window left its display" and **Move back** on the pill. *Why:* the owner moved it on purpose or by accident; either way Heron stops rather than following it onto the owner's screen.
*   **D4, the hard-denied list inside the sandbox VM.** Identical to the host list, browsers included. *Why:* CQ4's reason (a bundle ID can't tell a bank's site from a news site) holds inside a VM too, and the owner may sign into real accounts there.
*   **D5, VM networking.** Off when created; the owner turns NAT on per VM. No bridged mode. *Why:* a clean sandbox starts closed; NAT is enough for installs and sign-ins and keeps the guest off the owner's LAN.
*   **D6, where checkout works.** In native shopping apps the owner allows, on the host or in the VM. Browsers stay hard-denied everywhere (D4, CQ4). *Why:* the handover (§8) needs AX element classes, which native apps expose; lifting the browser deny is a separate safety decision this doc does not make.
*   **D7, the VM guest helper.** Installed by hand from the shared folder in Phase 2. *Why:* an in-guest installer needs signing and its own update path; the manual step is a one-time setup for an opt-in feature.
*   **D8, `type` without focus.** `AXSelectedText` (insert at caret) first, `AXValue` (append) second, posted keys only as a step-card fallback, and the value is read back to confirm. *Why:* it's the only way to type without taking keyboard focus from the owner.
*   **D9, the core keeps rule 6b, not rule 6a.** `main`'s per-action ask after taint stands; the app's step card is a second check. *Why:* PR #171 is the owner's later decision; two independent checks on irreversible actions cost one tap.

### Still open (needs real hardware or measurement)

*   **PT-C1** AX coverage per app, and whether `AXSelectedText` / `AXValue` writes take in Notes, Reminders, Pages and an Electron app.
*   **PT-C7** whether the core or its children inherit the app's Accessibility grant (ship condition).
*   Whether `CGVirtualDisplay` resolves on the owner's macOS version, and whether a window moved there with `AXPosition` stays there across Spaces.
*   The guest helper's round-trip latency over vsock, and the APFS clone time for a 64 GB sparse disk.

## Draft parameters

| Parameter | Value |
|---|---|
| Ghost cursor glide | 180 to 450 ms, eased, length-scaled (about 1,800 points a second) |
| Ghost cursor fade after last action | 1.5 s |
| Display border | 3 points, accent colour, 70% opacity |
| VM default size | 4 CPUs (at most host − 2), 8 GB memory (at most half the host), 64 GB sparse disk |
| VMs Heron allows at once | 2 (Apple's licence, §5.2) |
| Shared folder | one, read-only by default |
| Clipboard sharing | off by default |
| Network | off by default |
| Guest helper reply (§5.3) | one JSON line of at most 1 MiB; at most 2,000 elements and depth 40 per observation; at most 2,000 characters per string; 10 s per call. Draft values, to be checked against PT-C1 trees |

--------------------------------------------------------------------------------

## Technical Plan

```text
 Heron app target (Sources/Heron/SystemDesktop/)            HeronCore (testable, no AppKit side effects)
 ┌────────────────────────────────────────────┐            ┌───────────────────────────────────────────────┐
 │ SystemDesktop: AXUIElement reads, AXPress,  │            │ Desktop/  Desktop protocol, ElementTree,      │
 │   AXValue, AXPosition, NSWorkspace          │──────────▶│           FakeDesktop                          │
 │ GhostCursorPanel (NSPanel, click-through)   │  protocol  │ ComputerUse/ Classifier, KeyChords, AppPolicy,│
 │ DisplayFramePanel (border + Stop)           │            │   PermitBook, DriverBridge (the checks),      │
 │ StepCardPanel, PermitSheetPanel             │            │   GhostCursorPath, DisplayPolicy, Checkout    │
 │ SandboxVM: VZ config, installer, window     │            │ SandboxVM/ VMLibrary, VMSpec, clone/reset,    │
 └────────────────────────────────────────────┘            │   host checks                                 │
                                                            └───────────────────────────────────────────────┘
                     HTTP + SSE (driver id)  ▲
                                             │
 Rust core: src/computer.rs (gate, on main) + src/computer/bridge.rs, tools.rs (new); routes in server.rs
```

### 1. The AX driver (base doc, built as the first unit)

The driver follows the base doc §1, §2, §4 and §7-§8 with the changes in the table above. Concretely:

*   **The core** gains `src/computer/bridge.rs` (pending requests, the bound driver id, the core's permit copy, the drop guard) and `src/computer/tools.rs` (the five tools), registered only on macOS when `[computer] enabled = true`. The tools are refused unless a Mac app driver is bound and the session holds the bridge's per-session offer. This replaces the base doc's `offers_computer` field on `ToolCtx`, so `ToolCtx` and `agent.rs` stay unchanged; the "What changed" table lists which turns get the offer.
*   **Spoken turns never get the computer tools.** A turn from Agent Link's utterance route (Talk or desk, any verdict, `Owner` included; agent-link.md §2 and §3) is not offered them: `run_chat` makes no offer when the turn is spoken (`src/server.rs:1270`). Agent Link's spoken-turn rule already asks for every change, but a voice that can start a drive at all could steer a permit sheet the owner approves by habit, so spoken turns stay out of computer use entirely. No test pins this yet; the core unit adds `spoken_turn_is_not_offered_computer_tools`.
*   **The approvals** are `main`'s: `Policy::decide` rule 6b asks for a tainted computer action and for every irreversible one. The app's own step card is a second, independent check for irreversible targets, which a core that misclassified (or a compromised core) can't skip.
*   **The app** has its own SSE subscription (`/api/events?driver=<id>`), its own small decoder for `computer_request` and `permit_ended`, and posts to `/api/computer/{ready,result,end}`. It does not change `CoreEvent`, `Wire` or `CoreClient` (Agent Link edits those).

### 2. Never moving the owner's pointer

*   `click` → `AXUIElementPerformAction(kAXPressAction)`; `right_click` → `kAXShowMenuAction`.
*   `type` → `AXFocused` is **not** set (that would take focus). The driver sets `kAXSelectedTextAttribute` when the element supports it (insert at the caret), else `kAXValueAttribute` with the current value plus the text, then reads the value back to check it took.
*   `scroll` → `AXScrollToVisible` on the target row or the scroll area's `AXIncrement`/`AXDecrement` on its scroll bar.
*   `key` → only where an AX action exists (`return` → `AXConfirm`, `escape` → `AXCancel`); other chords need a posted event, which is a fallback.
*   **The fallback.** When no AX path exists, the action becomes a **posted** CGEvent (pointer move, click, key). It is always preceded by a step card that says "Heron needs to use your pointer for this step" because it moves the system pointer and steals focus. The posted click is still subject to the base doc's hit test (`target_moved`).
*   **Focus.** `openApp` uses `NSWorkspace.OpenConfiguration.activates = false`. Bringing an app to the front (`activate`) is a step card ("Bring Notes to the front?") every time (P4).

### 3. The ghost cursor

*   A borderless `NSPanel` (`styleMask: [.borderless, .nonactivatingPanel]`), `ignoresMouseEvents = true`, `level = .screenSaver`, `collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`, `hasShadow = false`, `isOpaque = false`, `sharingType = .none`, never key or main. It can't receive a click and can't take focus.
*   **The path.** `GhostCursorPath` (HeronCore, pure) turns an element's AX frame (top-left origin, global) into a Cocoa point (bottom-left origin) on the screen that holds it, picks the element's centre, and produces eased frames from the last point to the new one (smoothstep, duration scaled to distance and clamped by Draft parameters). The driver waits for the glide (or 450 ms at most) before the action so the owner sees the target first.
*   It is drawn only while a permit is live, and it never shows over a hard-denied app (the run is paused there anyway).

### 4. The dedicated display

*   **Choosing.** The owner picks a display by its `CGDirectDisplayID` (stored as `heron.copilot.displayID`). The list is `NSScreen.screens` (real screens) plus, when `CGVirtualDisplay` resolves at run time (D2), "A virtual display". No choice means the whole desktop, as in the base doc.
*   **Containment (P3).** `DisplayPolicy` (HeronCore, pure) answers for a window frame: `inside` when at least 90% of the window's area is on the display, else `outside`. Every `act` on a window that is `outside` answers `window_outside_display`. Observing it is allowed (it's read-only) but is marked so the model knows.
*   **Moving windows.** Only `computer_open_app` moves a window: it places the opened app's driven window on the display with `AXPosition` (and `AXSize` clamped to the display's visible frame). An observation never moves anything, because it is read-only. A permitted app's window that is already open off the display is reported as outside; the next action on it answers `window_outside_display`, and the run pauses with **Move back** on the pill (D3's button, here labelled for a window that was never on the display), so the owner's click moves it. Only windows of permitted, not hard-denied apps are moved; nothing else on the desktop moves. The code at this commit does the opposite: the only window move is in the driver's shared read path, on the first observation of each app (`DriverBridge.read`, `macos/HeronMac/Sources/HeronCore/ComputerUse/DriverBridge.swift:192`, calling `DedicatedDisplayOverlay.didFirstObserve`, `DedicatedDisplay.swift:68-72`), and `computer_open_app` reaches it only through that read. A follow-up moves the placement into `openApp` and takes it out of `read`.
*   **Front.** Moving a window doesn't raise it. Raising (`AXRaise`) is a step card (P4).
*   **The frame.** A second click-through panel draws a 3-point border around the display, and a small **Stop** button panel (the only part that takes clicks; `ignoresMouseEvents = false` only for that button's own small panel). **Stop** does what the stop shortcut does (base doc §4.5).

### 5. The clean sandbox VM

#### 5.1 Why not a clone

A clone of the owner's Mac stays **rejected**:

*   Logins and keys are device-bound: the keychain's data-protection keys live in the Secure Enclave, iCloud and many app sessions are tied to the device, so a copied disk would not carry them and would sign the owner out or trip security checks.
*   There is no live clone: a copy is stale the moment it is made, and keeping two Macs in sync is the owner's whole data, twice.
*   A clone copies everything Heron must never touch (mail stores, password databases) into a place with weaker controls.

#### 5.2 What the sandbox is

An opt-in, **clean** macOS guest. The owner creates it, installs macOS into it, signs into only what they choose, and Heron's driver can then target it instead of the real desktop for risky or throwaway jobs.

*   **Framework.** `VZMacOSRestoreImage` (the latest supported IPSW, or a file the owner picks) → `VZMacOSInstaller` → `VZVirtualMachine`, shown in a Heron window through `VZVirtualMachineView`.
*   **Apple Silicon only.** `VZMacOSRestoreImage` needs Apple silicon. On Intel the VM section says "The sandbox Mac needs a Mac with Apple silicon." and offers nothing else.
*   **Licence.** Apple's macOS licence allows up to **two additional** copies of macOS in virtual machines on each Mac the owner has. Heron refuses to create a third VM.
*   **Storage.** Each VM is a folder under Heron's home: `~/.heron/vm/<name>/` with `disk.img` (sparse), `aux.img` (`VZMacAuxiliaryStorage`), `hardware.bin` (`VZMacHardwareModel.dataRepresentation`), `machine.bin` (`VZMacMachineIdentifier`) and `spec.json`.
*   **Lifecycle.** create (allocate, download/pick IPSW, install), start, stop (request stop, then force after 20 s), delete (stop, then remove the folder), each a state transition `VMLibrary` checks (you can't delete a running VM or start a deleted one).
*   **Snapshot / reset to clean.** After setup the owner presses **Save clean state**, which makes an APFS clone (`clonefile(2)`) of `disk.img` and `aux.img` into `clean/`. **Reset to clean** stops the VM and clones them back. Clones cost no space until blocks change. On a volume without clone support the button is disabled with "This disk can't make instant copies".
*   **Shared folder.** At most one directory, through `VZVirtioFileSystemDeviceConfiguration` with a `VZSingleDirectoryShare(directory: VZSharedDirectory(url:, readOnly: true))`. Read-only unless the owner turns it to read-write. A folder is refused as a share when, after resolving symlinks, it **is or contains** the owner's home folder, or it **is, contains, or is inside** any of: `~/Library`, Heron's own folder `~/.heron` (and the core's configured home, if different), and the credential folders the core already refuses or treats as secrets (`src/permissions.rs:1056`): `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.kube`, `~/.docker`, `~/.config/gcloud`. So `~/.heron/vm/x` is refused (inside), `/Users` is refused (contains the home folder), and `~/Documents/Projects` is allowed. A share that holds a secret-looking file from that list (`.env`, `.netrc`, `.git-credentials`, `id_rsa`, `*.pem`) shows a warning but is not refused.
*   **Clipboard.** Off by default: no `VZSpiceAgentPortAttachment` clipboard port is attached. Turning it on is per VM.
*   **Network.** Off by default (no network device). On means `VZNATNetworkDeviceAttachment`; there is no bridged mode.
*   **Entitlement.** The app needs `com.apple.security.virtualization`. It lives in `packaging/macos`, outside these PRs: a follow-up.

#### 5.3 Driving the VM

The host's AX API can't see inside a guest; a `VZVirtualMachineView` is one opaque view. So the driver reaches the guest through a **guest helper**: the same driver code (`DriverBridge` + `SystemDesktop`) running inside the guest as a small agent, connected to the host over `VZVirtioSocketDevice` (vsock, port 7843). The host side is a `RemoteDesktop` that implements the `Desktop` protocol by sending one JSON line per call and reading one back. So every check in `DriverBridge` runs in the host, against what the guest reports, and the guest helper only executes.

*   A permit names its target: `host` or `vm:<name>`. A permit for the VM can't act on the host and the reverse.
*   The VM window is the "dedicated display" for a VM permit: the ghost cursor and the border are drawn on that window.
*   Installing the guest helper inside the guest is a manual step in Phase 2 (copy from the shared folder); an installer is a follow-up.

**The guest is untrusted.** The owner signs into things and installs apps inside the VM, so the guest helper's replies are treated like input from a stranger, not like the host's own AX reads:

*   **Limits.** The guest helper truncates each string to 2,000 characters before sending. `RemoteDesktop` reads one newline-terminated JSON line per call and enforces the Draft parameters before parsing further: a line over 1 MiB, an observation with more than 2,000 elements or deeper than 40, a string over 2,000 characters, an unknown field, or a reply not received within 10 s closes the vsock connection and ends the VM permit with `guest_protocol_error`. The host truncates nothing; a reply over a limit is never partly trusted.
*   **The host classifies.** The guest reports raw attributes (role, title, description, identifier, value, frame, the secure-field flag). The host's `Classifier` assigns `plain`, `irreversible`, `secure_field` (and `pay`, §8) itself, so a guest can't label a pay button `plain`. A guest-reported secure-field flag can only tighten (it can mark a field secure, never unmark one).
*   **Card masking runs on the host too.** The §8 masking is applied to every guest observation in the host before it reaches the core, even though the guest helper also masks.
*   **The channel only answers.** The host accepts vsock connections only on port 7843 from that VM, sends requests and reads replies. Nothing the guest sends is executed or written to the host, and the vsock channel carries only driver calls, never core API requests.
*   **Observations are outside content**, as every observation already is (base doc §2: `untrusted_output`, wrapped and tainting).
*   **Residual risk.** A compromised guest can still report a pay button with a harmless title and role, or hide a card field's secure flag and present its text as a plain label. The host's checks can only judge what the guest reports. Card-shaped values are still masked by shape (§8), and D6 allows checkout in the VM, so a purchase in the VM rests on the owner's own review at the handover and on the step card for every irreversible action.

### 6. Off by default

| Switch | Where | Default |
|---|---|---|
| Computer use | core `[computer] enabled`, app `heron.computerUse.enabled` | off, both must be on |
| Ghost cursor | `heron.copilot.ghostCursor` | on when computer use is on |
| Dedicated display | `heron.copilot.displayID` | none (whole desktop) |
| Sandbox VM | `heron.sandboxVM.enabled` | off |
| Checkout handover | part of the driver; no switch can make Heron press pay (§8, not built yet) | always on |

### 7. Security invariants and their tests

| # | Invariant | Test |
|---|---|---|
| S1 | No action without a live permit in the app's `PermitBook` | `test_requestWithoutPermitRefused` |
| S2 | Hard-denied apps are refused even if allowed | `test_hardDeniedAppRefusedEvenIfAllowed`, `test_developerToolsCategoryDenied`, `test_messagingAppsDenied` |
| S3 | No typing into secure fields, with Secure Input on, or card-shaped text | `test_typeRefusedInSecureField`, `test_typeRefusedWhenSecureInputOn`, `test_typeRefusedForCardNumber` |
| S4 | Irreversible targets and unresolved targets wait for a step card | `test_irreversibleActionWaitsForStepCard`, `test_unresolvedTargetWaitsForStepCard` |
| S5 | The secure field's value never leaves the driver | `test_secureFieldValueNeverObserved` |
| S6 | Default actions don't move the pointer; a posted event needs a step card | `test_clickUsesAXPressNotPointer`, `test_postedFallbackNeedsStepCard` |
| S7 | Bringing an app to the front needs a step card | `test_activateNeedsStepCard`, `test_openAppDoesNotActivate` |
| S8 | The ghost cursor panel can't take clicks or focus | `test_ghostPanelSpecIsClickThrough` |
| S9 | Actions outside the dedicated display are refused | `test_actionOutsideDisplayRefused` |
| S10 | Only permitted apps' windows are moved, and an observation never moves a window | `test_onlyPermittedWindowsMove`, `test_observationNeverMovesWindow` (new; today's first-observation move fails it) |
| S11 | At most two VMs | `test_thirdVMRefused` |
| S12 | VM sharing defaults: read-only folder, no clipboard, no network | `test_newVMDefaultsAreClosed` |
| S13 | The home folder (or a folder containing it) can't be shared; Library, Heron's own folder and the credential folders can't be shared, nor any folder inside or containing them | `test_sharingHomeOrHeronRefused`, `test_sharingInsideHeronOrCredentialFolderRefused` (new) |
| S14 | Intel refuses with a clear message | `test_intelHostRefusedWithMessage` |
| S15 | A final pay control is never pressed (not built, §8) | `test_payButtonIsHandedOverNeverPressed` |
| S16 | Card fields are never read or typed | `test_cardFieldsNeverReadOrTyped` |
| S17 | Stop clears the permit without the core | `test_stopClearsPermitWithoutCore` |
| S18 | A guest reply over a limit or outside the schema ends the VM permit; the host classifies guest elements | `test_guestReplyOverLimitEndsPermit`, `test_hostClassifiesGuestElements` (new) |
| S19 | Spoken turns are never offered the computer tools | `spoken_turn_is_not_offered_computer_tools` (Rust, new; the rule is in code at `src/server.rs:1270` but untested) |

### 8. Checkout to the pay step

The owner's words (2026-12-15): the co-pilot fills carts and checkout forms, then always stops before the final pay button for the owner's explicit approval. It never submits payment and never sees card numbers.

**Status: designed, not built.** The driver on `main` has no `pay` class. `ElementClass` is `plain`, `text_input`, `secure_field` and `irreversible` (`macos/HeronMac/Sources/HeronCore/ComputerUse/Classifier.swift:4-9`), and `pay`, `buy`, `order`, `checkout` and `purchase` are only entries in `irreversiblePhrases` (`Classifier.swift:16-21`). So today a pay button gets an irreversible step card, and **Allow once** presses it. The expiry words are not in `securePhrases` (`Classifier.swift:13-14`) either. Everything below, and every "never presses pay" in this doc, holds only once the checkout unit (Work units, "(later)") lands with S15 and S16 passing.

**What Heron does.** Inside a permit whose goal is a purchase, Heron adds items to the cart, sets quantities, picks shipping options and fills name, address, phone and email fields, all through AX (§2), each through the normal checks (the base doc §4.2). Typing is allowed only if the permit allows it.

**The handover.** A **pay control** is any pressable element (base doc §4.3 roles) whose title, description or identifier matches, as a whole word or phrase: `pay`, `pay now`, `place order`, `place your order`, `complete purchase`, `complete order`, `buy now`, `submit order`, `confirm and pay`, `confirm purchase`, `subscribe and pay`, `authorize payment`, or a `pay with …` / `pay $…` label; plus an Apple Pay button (`AXButton` with identifier or description containing `apple pay`).

*   A pay control is a new class, **`pay`**, above `irreversible`. `DriverBridge` never acts on it: not after **Allow once**, not in any mode, not with any setting. An action on a `pay` element answers `pay_handover`.
*   **Fail closed.** The phrase list is English and can't name every shop's button, so it is not the only trigger. In a **checkout context** (the permit's goal is a purchase, or the window shows a card field, a saved-card picker, an Apple Pay button or a pay control from the list), every pressable element is `pay` when it is `irreversible`, has no title, description or identifier (an icon-only button), or the app is running in a language other than English (how the driver detects the running localisation is settled in the checkout unit, with PT-C1). Outside a checkout context the list alone applies. Handing over a button that wasn't the pay button costs the owner one click; pressing one that was costs money.
*   **Residual risk.** A control that charges money, labelled with words outside the list (`Continue`, `Get`, `Done`), in an English app, with no card field, saved card or Apple Pay button on screen (one-click buying with a stored payment method), in a permit whose goal isn't a purchase, is `irreversible` or `plain`, not `pay`. If `irreversible`, it gets a step card that **Allow once** presses; if `plain`, it gets no step card from the app. Either way the core's rule 6b still asks before the action, because the run's first observation tainted the session (the observation tools are `untrusted: true`, `src/computer/tools.rs:244-269`). So the owner's own approval of a card naming that button is the last check, and an owner who approves by habit can pay. Hard-denied browsers (CQ4, D6) keep the largest class of such pages out of reach.
*   On `pay_handover` the driver ends its own action, glides the ghost cursor to the button, draws a ring around it, and shows the **handover card**: "Ready to pay in <app>. Check the order, then press <button title> yourself." with **I'll pay** (dismisses the card; Heron does nothing more) and **Stop driving**. The model is told: "Heron stops before payment. The owner will review and pay."
*   The run then **pauses** (base doc §4.5) until the owner resumes it from the pill, so Heron can't keep acting on the page while the owner reviews it.
*   Pressing pay is the owner's own physical click. Heron does not watch for it and does not press anything for them.

**Card data.**

*   Card number, CVV/CVC, security code, expiry (`exp`, `expiry`, `expiration`, `mm/yy`), cardholder-on-card and IBAN fields are `secure_field` (the base doc's list, extended with the expiry words). The driver never reads their value (it reports `(secure field)`) and never types into them.
*   Typed text that is card-number-shaped is refused anywhere (`card_number`, base doc).
*   Saved-card pickers (a row or pop-up whose label contains a card brand followed by digits, such as `Visa •••• 4242`) are reported with the digits masked (`Visa ••••`), and choosing a saved card is a step card. The owner can also choose it themselves after the handover.
*   An observation that contains a card-number-shaped value in any element has that value replaced by `[card number hidden]` before it leaves the driver.

**Where it works.** See D6: native shopping apps the owner allows, on the host or in the VM; never a browser. The class, the handover and the masking are pure HeronCore code tested on fixture trees.

**Tests:** `test_payButtonIsHandedOverNeverPressed`, `test_payClassBeatsAllowOnce`, `test_applePayButtonIsPay`, `test_unlabelledButtonInCheckoutIsPay`, `test_irreversibleInCheckoutIsPay`, `test_nonEnglishCheckoutButtonIsPay`, `test_cardFieldsNeverReadOrTyped`, `test_expiryFieldIsSecure`, `test_cardDigitsMaskedInObservation`, `test_savedCardChoiceNeedsStepCard`, `test_handoverPausesRun`.

### 9. Avatar "alive" polish (Phase 2, Agent Link territory)

The owner wants the avatar to feel alive in Phase 2 (idle breathing, a glance toward the display Heron is driving, a "busy" pose while a permit is live). `macos/HeronMac/Sources/HeronUI/Avatar/` belongs to Agent Link (U8), so none of that is built in these PRs. What this doc offers Agent Link: the driver publishes, in-app, `permitLive: Bool`, `ghostCursorPoint: CGPoint?` and `drivingDisplayID: CGDirectDisplayID?` on the driver's observable state, which an avatar state machine can read without a core round trip.

--------------------------------------------------------------------------------

## Alternatives Considered

*   **Move the real pointer and give it back.** Simple, but fights the owner for the mouse and breaks CUJ 5's "your input pauses Heron" test, because Heron's own moves would look like the owner's. Rejected; it's the fallback, behind a step card.
*   **A second macOS user session (fast user switching).** Only one GUI session is visible at a time, so Heron couldn't work beside the owner. Rejected.
*   **A full clone of the owner's Mac in a VM.** Rejected (§5.1).
*   **A VM with screen-pixel driving** (send events to `VZVirtualMachineView`). Works without a guest helper, but loses every AX class: Heron couldn't tell **Pay** from **Back**. Rejected in favour of the guest helper (§5.3).

## Work units (as PRs)

| PR | Branch | What | Base |
|---|---|---|---|
| #211 | `review/copilot-design` | this doc | `main` |
| #213 | `review/copilot-core-bridge` | Rust: bridge, tools, routes, `[computer]` config, tool lock | `main` |
| #214 | `review/copilot-ax-driver` | Swift: Desktop seam, classifier, policy, permit book, driver bridge, SystemDesktop, pill, stop shortcut | `main` |
| #217 | `review/copilot-ghost-cursor` | Swift: ghost cursor path and panel | #214 (stacked) |
| #218 | `review/copilot-display` | Swift: display policy, window moves, border and Stop | #217 (stacked) |
| #220 | `review/copilot-sandbox-vm` | Swift: VM library, spec, clone/reset, Virtualization config and window, guest `RemoteDesktop` | #218 (stacked; needs `Desktop.moveWindow`) |
| (later) | | checkout handover code (§8: the `pay` class, the fail-closed rule, the expiry words, masking), S15/S16. Until it merges, P6 does not hold | #214 |
| (later) | | follow-ups from the 2026-12-18 review: S10's observation rule (move the placement from `DriverBridge.read` into `openApp`), S13's inside/contains share check, S18's guest limits, S19's spoken-turn test | #218, #220, #213 |

## Follow-ups outside these PRs (fenced paths)

*   `packaging/macos/`: `com.apple.security.virtualization` entitlement (sandbox VM); an Accessibility explanation in the onboarding copy (no usage-description key exists for AX).
*   `Views/SettingsView.swift`: a "Co-pilot" tab for the switches in §6, the display picker, the allowed-apps list and the VM list.
*   Agent Link `Avatar/`: §9.
