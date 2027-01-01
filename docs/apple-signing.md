# Apple signing, notarization and the App Store

How Heron gets signed with the owner's Apple Developer account.

| App | App ID | How people get it |
| --- | --- | --- |
| Mac | `app.heron.desktop` | Direct download, signed with a Developer ID and notarized by Apple. Updates through Sparkle. |
| iPhone | `app.heron.phone` | TestFlight, then the App Store. |

Neither ID may change after its first signed release. On the Mac, saved permissions follow the ID and the
team that signed the app. On the App Store, an ID can't be changed at all.

The Mac app is signed on the owner's Mac, not on GitHub. Apple's certificate, its private key and the App Store
Connect key never leave that Mac. Never paste them into a chat or an issue, and never commit them.

## Set up once

Only the account holder can make a Developer ID certificate.

1. Make the request file: `packaging/macos/developer-id.sh request`.
2. At [Apple's new certificate page](https://developer.apple.com/account/resources/certificates/add), choose
   **Developer ID Application**, then **G2 Sub-CA** if it asks. Upload the request file from step 1 and
   download the certificate.
3. Run `packaging/macos/developer-id.sh finish ~/Downloads/developerID_application.cer`. It checks the
   certificate and puts it in a keychain of its own in `~/.heron-signing`.
4. In [App Store Connect, Users and Access, Integrations](https://appstoreconnect.apple.com/access/integrations/api),
   make a **Team Key** with the **Developer** role. Apple lets you download it once. Note the issuer ID above
   the list of keys.

Back up `~/.heron-signing` and the key file somewhere private.

## Release the Mac app

Do this after the version bump is merged, before pushing the tag. The bump changes `Cargo.toml`, `Cargo.lock`,
`CHANGELOG.md` and the version in `scripts/install.sh` and `scripts/install.ps1`; a test fails if one is left behind.

1. In a clean checkout of the commit you will tag, run
   `packaging/macos/developer-id.sh build ~/Downloads/AuthKey_XXXXXXXXXX.p8 ISSUER_ID`. It builds, signs, has Apple
   notarize the app and the DMG, and records the commit in `dist/macos-build.txt`. The signing keychain
   opens only when everything is compiled, and only if the checkout is unchanged. The build still runs as you, so
   release only commits whose packages are reviewed and locked.
2. Try `dist/Heron-macos-universal.dmg`. Check the microphone, camera, screen reading, Calendar, Mail, a saved
   login and the virtual machine, because the hardened runtime can block any of them. To keep your own data out
   of it, copy the app to the Desktop and run
   `env -u OPENROUTER_API_KEY -u HERON_API_KEY open -n --env HERON_HOME="$HOME/HeronTest" ~/Desktop/Heron.app`.
   Without `HERON_HOME` it uses `~/.heron` and runs your scheduled jobs. `open` also passes on the Terminal's own
   variables, so `env -u` keeps a model key from your shell out of the test. A copy with its own `HERON_HOME` has its own Keychain entries and preferences, leaves the
   installed Heron's core running and can't change the login item. It still shares macOS's privacy permissions, and
   the work folders `~/Heron` and `~/HeronCopies` unless `config.toml` in the new folder names others.
3. Run `packaging/macos/developer-id.sh upload`. It puts the files in a draft release, which only people who can
   edit the repository see.
4. Push the `v*` tag at the same commit. `.github/workflows/release.yml` takes the Mac files from the draft, checks
   the commit, the signature, the team and Apple's notarization, adds the Windows and Linux files, and publishes.

With no draft, or a Mac app from another commit, the release stops and publishes nothing. Fix the draft and
re-run the workflow.

Apple can hold a submission for a day or two, mostly for a new account. The build stops waiting after 90 minutes
(`NOTARY_TIMEOUT`) and says so. Run it again later.

## What changes for people who have Heron

- A new download opens with a normal double-click. There is no "Open Anyway" step.
- Copies up to 0.4.1 were signed in other ways. The first signed copy is a new identity to macOS, so it asks for
  its permissions once more, and asks once for each key Heron saved in the Keychain: the database key, a model
  API key, and two or more for a Google sign-in. **Always Allow** settles each one for good. Later updates with the
  same certificate don't ask, and neither does a first install, because the app reads only what it saved itself.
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
