# Apple signing, notarization and the App Store

How Heron gets signed with the owner's Apple Developer account.

| App | App ID | How people get it |
| --- | --- | --- |
| Mac | `app.heron.desktop` | Direct download, signed with a Developer ID and notarized by Apple. Updates through Sparkle. |
| iPhone | `app.heron.phone` | TestFlight, then the App Store. |

Neither ID may change after its first signed release. On the Mac, saved permissions follow the ID and the
team that signed the app. On the App Store, an ID can't be changed at all.

## Set up once

Only the account holder can make a Developer ID certificate. Never paste a key, a password or a
certificate file into a chat or an issue.

1. Make the request file: `packaging/macos/developer-id.sh request`.
2. At [Apple's new certificate page](https://developer.apple.com/account/resources/certificates/add), choose
   **Developer ID Application**, then **G2 Sub-CA** if it asks. Upload the request file from step 1 and
   download the certificate.
3. Run `packaging/macos/developer-id.sh finish ~/Downloads/developerID_application.cer`.
4. In [App Store Connect, Users and Access, Integrations](https://appstoreconnect.apple.com/access/integrations/api),
   make a **Team Key** with the **Developer** role. Apple lets you download it once.
5. Run `packaging/macos/developer-id.sh notary ~/Downloads/AuthKey_XXXXXXXXXX.p8`. It asks for the issuer ID,
   which is shown above the list of keys.

The script checks each file before it saves anything. The private keys stay in `~/.heron-signing` and in the
repository's encrypted Actions secrets: `MACOS_CERT_P12`, `MACOS_CERT_PASSWORD`, `MACOS_CODESIGN_IDENTITY`,
`ASC_KEY_P8`, `ASC_KEY_ID` and `ASC_ISSUER_ID`. Back up `~/.heron-signing` somewhere private.

## Rehearse before a release

On GitHub, open Actions, Release, **Run workflow**. That builds the Mac app as a release would, has Apple
notarize it, and keeps it as the `macos` artifact of the run. It publishes nothing. The button appears once
the workflow is on `main`.

Try that app before pushing a `v*` tag. It is the first build with Apple's hardened runtime, so check the
microphone, camera, screen reading, Calendar, Mail, a saved login and the virtual machine.

Apple can hold the first submissions of a new account for a day or two. The build stops waiting after 90
minutes (`NOTARY_TIMEOUT`) and says so. Run it again later.

## What changes for people who have Heron

- A new download opens with a normal double-click. There is no "Open Anyway" step.
- Copies from 0.4.1 have no Apple signature. The first signed update is a new identity to macOS, so it asks
  for its permissions and Keychain access once more. Later updates keep them.
- The Sparkle key must stay the same in the first signed update. Sparkle allows the Apple certificate or the
  Sparkle key to change in one update, not both.

## Why the Mac app is not in the Mac App Store

[Apple's rules for the Mac App Store](https://developer.apple.com/app-store/review/guidelines/) (2.4.5 and 2.5.2)
require the App Sandbox, and forbid other update systems and downloading code that adds features. Heron would lose:

- commands in your shell, and Claude Code, Codex and other installed command line tools
- SSH to your other computers, which uses your own `ssh` setup
- free access to your project folders, and to the sessions of other AI tools
- clicking and typing in other apps, and watching what you do
- Heron's own sandbox for commands, because macOS does not start one sandbox inside another
- plugins and tool servers that run programs, self-improvement, and Sparkle updates

A store version would be a different, smaller app. Notarized downloads keep all of this, and Apple still
scans each release for malware.
