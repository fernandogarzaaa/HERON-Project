# EVE Computer-Use Integration & CI Experience Gate

## How Heron Uses EVE Safely

Heron integrates EVE (experience-validation-engine) as an optional, off-by-default computer-use backend ([computer] eve_enabled = false):

- AX-only (screen capture stays gated): EVE_CU_ALLOW_SCREENSHOT=0 is forced on the child process and screen_eve_observe rejects include_screenshot = true. Enabling vision fallback requires Fernando's explicit approval of screen capture.
- Every action goes through execute_typed: screen_and_classify_eve_action runs Heron's computer::screen gate and maps to Heron's Effect (DESKTOP_TOOLS + Rule 13 Face ID approvals apply).
- Perceived screen text taints the run: ingest_eve_perception unconditionally sets ctx.tainted = true and masks card numbers. Tainted runs can only ask or tighten.
- Terminal difference (EVE standalone vs Heron): EVE standalone supports terminal: unrestricted for host agents. Inside Heron, EVE_CU_TERMINAL_MODE=disabled is forced and terminal commands route via route_terminal_to_heron_shell to Heron's existing shell tool and execute_typed approval layer.
- No E3-M whole-machine observation: observations require an active driving permit scoped to the named app bundle ID.

## Baseline EVE Audit of Heron SwiftUI (main @ 7531f8d6)

- macOS (macos/, 312 Swift files): score 35/100 (95% CI [30, 40]), 58 findings (0 critical)
- iOS (ios/, 135 Swift files): score 51/100 (95% CI [43, 59]), 63 findings (0 critical)
- Priority fixes (28 major, 0 critical):
  - 3 icon-only buttons missing .accessibilityLabel: macos/HeronMac/Sources/HeronUI/Views/RootView.swift:534, ios/HeronPhone/Sources/HeronPhone/Views/LakeHome.swift:1174, ios/HeronPhone/Sources/HeronPhone/Views/ModelChoices.swift:138
  - 4 undersized interactive controls (<44pt): FeatureTourView.swift:159 (20pt), OfficeDecorator.swift:281 (22pt), FirstRunViews.swift:290 (24pt), FirstRunViews.swift:269 (28pt)
  - 21 hardcoded .font(.system(size: ...)) calls bypassing Dynamic Type & theme tokens (YearView.swift, ArtifactCards.swift, AvatarView.swift, Components.swift, RootView.swift, ShowViews.swift, WatchApp.swift, NeedCard.swift, PanelView.swift, ShareView.swift, VoiceDownloads.swift)
