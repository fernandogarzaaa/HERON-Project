# Sparkle auto-updates for the Mac app (no Developer ID)

Status: draft PR "Mac: Sparkle auto-updates (no Developer ID)", 2026-12-16.
Packaging and the release workflow were edited for this under the owner's 2026-12-16 exception, for this PR only.

## Goal

After each release, an installed Heron.app offers the new version and installs it itself, so the owner
doesn't have to download and drag in a DMG every time. It has to work with today's build: ad-hoc signed
(`build-app.sh --unsigned`), not notarized, and with no Apple Developer ID ($99/yr).

## What was built

| Piece | Where | What it does |
|---|---|---|
| Sparkle 2.10.1 | `macos/HeronMac/Package.swift` | SwiftPM binary framework, pinned with `exact:`. Only the `Heron` app target links it; HeronCore, HeronUI and the tests don't. |
| Updater | `macos/HeronMac/Sources/Heron/AppUpdates.swift`, `HeronApp.swift` | `SPUStandardUpdaterController(startingUpdater: true)`, started only when Info.plist has `SUFeedURL` and a real `SUPublicEDKey`. "Check for Updates…" sits in the Heron menu under "About Heron", added through SwiftUI `Commands` (`CommandGroup(after: .appInfo)`). It is greyed out while a check is running. Settings › General › Updates has the same button, the version and the switch for the daily check (`UpdatesStore` in HeronUI, which reaches Sparkle only through the `UpdateSystem` protocol). |
| Info.plist | `packaging/macos/Info.plist` | `SUFeedURL`, `SUPublicEDKey` (placeholder `__SPARKLE_PUBLIC_ED_KEY__`), `SUEnableAutomaticChecks` = true, `SUScheduledCheckInterval` = 86400 (daily). |
| Public key | `packaging/macos/sparkle-public-ed-key.txt` | Holds the one line `build-app.sh` reads. `SPARKLE_PUBLIC_ED_KEY` in the environment (the release workflow passes the repo variable of that name) wins over the file. Empty for now. |
| Bundle | `packaging/macos/build-app.sh` | Copies `Sparkle.framework` into `Contents/Frameworks` with `ditto` (keeps the symlinks), checks that the app links `@rpath/Sparkle.framework` and adds the `@executable_path/../Frameworks` rpath if SwiftPM didn't, fills in or removes the Sparkle keys, signs Sparkle's nested code, runs `codesign --verify --deep --strict`, and writes `dist/Heron-macos-universal.zip` (the update archive) next to the DMG. |
| Signing the update | `packaging/macos/sparkle-sign.sh` | On the macOS release runner it downloads the same Sparkle release's tools (SHA-256 pinned), signs the zip with `sign_update --ed-key-file -` (the key goes in on stdin), and checks the signature with the same key. |
| Checking the signature | `packaging/macos/sparkle-verify.sh` | In the publish job, checks the signature against the public key inside the built app with OpenSSL, the same Ed25519 check an installed copy makes. This catches a secret that is not the private half of the committed public key before anything is published. |
| Feed | `packaging/macos/sparkle-appcast.py` | Adds the release at the top of the existing appcast (or starts one), replaces an item with the same version, and keeps the newest 10. The release notes are that version's CHANGELOG section, embedded as markdown. Standard library only. |
| Release workflow | `.github/workflows/release.yml` | Adds the zip to the release (five required files now), signs it, writes `appcast.xml` and attaches it to the release, then, once the release exists, a job of its own commits the feed to the `appcast` branch (`packaging/macos/sparkle-feed.sh`). If only that job fails, *Re-run failed jobs* finishes the release. |

### When a key or the secret is missing

A build without a public key works. A release without either key stops before anything is published:

* **No public key** (today, CI, a local build): the app is built without `SUFeedURL`/`SUPublicEDKey`. No updater starts, no menu item appears, and Settings › General says that updates aren't set up. An ad-hoc app without a key could never accept an update anyway (see "Trust" below), so a menu item would only ever show an error.
* **Public key but no `SPARKLE_ED_PRIVATE_KEY` secret**: the macOS job fails, because installed copies would never be offered that release.
* **Secret, but no public key in the app**: the macOS job fails.
* **Secret and public key that don't match**: `sparkle-verify.sh` fails the publish job *before* the release is created. Better a failed release than a feed of updates every installed copy rejects.

CI (`ci.yml`, unchanged) runs `Build the unsigned app` with no key, so every PR checks that the framework is embedded, Sparkle's nested code is signed and the bundle verifies. The upgrade test runs too.

## Decisions

### Feed URL: `https://raw.githubusercontent.com/fernandogarzaaa/HERON-Project/appcast/appcast.xml`

* **Not `releases/latest/download/appcast.xml`.** GitHub's "latest release" skips prereleases, and every Heron release so far is published with `--prerelease` (v0.1.0 to v0.3.4). On 2026-12-16 `https://github.com/fernandogarzaaa/HERON-Project/releases/latest` redirected to `/releases`, so that URL would 404 for every user.
* **Not GitHub Pages.** Pages already serves `main:/docs`. Putting the feed there would mean the release workflow committing to `main`.
* **A dedicated `appcast` branch** holds only `appcast.xml`, one commit per release. The publish job writes it with git plumbing (`hash-object`, `mktree`, `commit-tree`, push) and the workflow's own token, so nothing else in the repo is checked out or touched. The URL stays the same, it works for prereleases, it needs no Pages setting, and the feed's history is in git. No workflow runs on that branch: `ci.yml` only runs on pushes to main, feat/heron-v1 and release/**, and the commits carry `[skip ci]` as well.
* raw.githubusercontent.com caches for about 5 minutes. That doesn't matter for a daily check.
* Each release also carries `appcast.xml` as an asset. If the branch push ever fails after the release is created, push that asset to the `appcast` branch by hand.
* Changing the feed URL later takes one release that ships the new `SUFeedURL` and is still listed in the old feed.

### Update archive: zip, not the DMG

Sparkle can install from either. A zip made with `ditto -c -k --sequesterRsrc --keepParent`, Sparkle's documented form, holds only the app. Sparkle unpacks it without mounting a disk image, so there is no `hdiutil attach` step to fail. The DMG stays as the download for first installs.

### Signing nested code, ad-hoc

Sparkle's documented order is the XPC services, then `Autoupdate`, then `Updater.app`, then the framework. After that, `heron-cli`, then the app. All of it is signed with `-s -` in `--unsigned` mode, and with the Developer ID plus `--options runtime --timestamp` in `--sign` mode. `--deep` isn't used, which keeps the script's "each piece is signed on purpose" rule. Every piece has to carry the app's identity: Sparkle refuses to talk to an installer signed by a different team, and the framework arrives signed by the Sparkle project. Heron isn't sandboxed, so Sparkle's XPC services are never used. They are kept and signed so the framework stays as Sparkle ships it; removing them is an optional, documented space saving.

### Version numbers

`CFBundleVersion` and `CFBundleShortVersionString` are both the Cargo version, for example `0.3.5`. Sparkle compares them component by component. The release workflow already requires the tag, Cargo.toml, Cargo.lock and the CHANGELOG to agree, so each release's version is higher than the last.

### Not done (possible follow-ups)

* `SUVerifyUpdateBeforeExtraction`, signed feeds (`SURequireSignedFeed`), delta updates. Each is a small change, but none of them can be tested here. A mistake in the first Sparkle build is costly, because a broken updater can only be fixed with another manual install.
* `SUAutomaticallyUpdate` is left at its default. Users get Sparkle's "A new version is available" window, which also offers "Automatically download and install updates in the future".
* The Windows and Linux builds don't auto-update.

## Trust, Gatekeeper and quarantine without a Developer ID

This section is deliberately plain about what ad-hoc signing does and doesn't give.

* **The EdDSA key is the whole chain of trust.** Sparkle accepts an update if its EdDSA signature verifies with the public key in the *installed* app, *or* if the new app's code signature matches the old one's. An ad-hoc signature's designated requirement is the build's own hash, so no two builds ever "match". With ad-hoc signing, EdDSA is therefore the only check, and Sparkle also requires the new app's ad-hoc signature to be internally valid (from `SUUpdateValidator.m` in Sparkle 2.10.1). Whoever holds the private key and can change the feed (the `appcast` branch) or the release assets can ship code to every installed Heron.
* **No key rotation.** Sparkle lets you change the EdDSA key only in an update whose Developer ID signature still validates it. Ad-hoc apps can't do that. If the private key is lost, or has to be replaced because it leaked, every installed copy must be reinstalled by hand with a build carrying the new key. Keep a backup (step 3 below).
* **Gatekeeper after an update.** Sparkle downloads the zip itself and removes the `com.apple.quarantine` attribute from the unpacked app before moving it into place (`SUPlainInstaller.m`, `releaseItemFromQuarantineAtRootURL`). Gatekeeper only assesses quarantined apps, so an updated Heron should open without the "unidentified developer" / "Apple could not verify" dialog. This comes from reading Sparkle's source. It hasn't been tried on a Mac yet.
* **Gatekeeper on the first install.** The DMG from a browser *is* quarantined, so the first install goes through Gatekeeper as today. On macOS 14, right-click › Open works. On macOS 15 and later, open it once, then use System Settings › Privacy & Security › Open Anyway. Alternatively run `xattr -dr com.apple.quarantine /Applications/Heron.app`. The release notes now say both.
* **App Translocation.** A quarantined app opened from Downloads or straight from the DMG runs from a read-only, randomised path, and Sparkle can't replace it. By default Sparkle stays silent about this. Heron must be in /Applications (moved there by Finder) for updates to work.
* **Permissions may be asked again after each update.** macOS (TCC and the Keychain) identifies an ad-hoc app by its code hash, which changes with every build. After an update, expect Microphone, Camera, Calendar, Automation (Mail) and Keychain prompts to come back, just as they do after a manual reinstall today. Sparkle doesn't make this better or worse. A Developer ID would fix it. This is expected but not yet observed.
* **Library validation.** `--unsigned` builds don't use the hardened runtime, so an ad-hoc app can load Sparkle. With `--sign` (Developer ID), Sparkle is re-signed with the same team, which library validation accepts. If a Developer ID is added later, Sparkle will also check the code signature from then on. The same EdDSA key keeps working.
* **Admin rights.** If /Applications/Heron.app isn't writable by the user, Sparkle asks for an administrator password to replace it.

## The owner's one-time steps

1. **Make the keys on your Mac.** Download `Sparkle-2.10.1.tar.xz` from https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1 and unpack it. (After a `swift build` of macos/HeronMac, the same tools are also under `macos/HeronMac/.build/artifacts/sparkle/Sparkle/bin/`.) Then run:
   ```bash
   ./bin/generate_keys
   ```
   It stores the private key in your login Keychain (item "Private key for signing Sparkle updates", account `ed25519`) and prints the public key, the 44-character string after `SUPublicEDKey`. Run it again any time to print the public key again.
2. **Put the public key where the build reads it.** Paste it on its own line at the end of `packaging/macos/sparkle-public-ed-key.txt` and merge that through a PR. The comment lines above it stay. (Alternatively, set a repository *variable* named `SPARKLE_PUBLIC_ED_KEY`, under Settings › Secrets and variables › Actions › Variables. Release builds then use it, but local builds won't. The file is preferred.)
3. **Add the private key as a secret of the `release` environment, and back it up.** Only `v*` tags may use that environment.
   ```bash
   ./bin/generate_keys -x sparkle-private-key.txt
   gh secret set SPARKLE_ED_PRIVATE_KEY --env release --repo fernandogarzaaa/HERON-Project < sparkle-private-key.txt
   ```
   You can also paste the file's contents into Settings › Environments › release › Add environment secret. Don't add it as a repository secret: every workflow could read it there. Keep a copy in a password manager, then delete `sparkle-private-key.txt`. Without a Developer ID a lost key can't be rotated (see above). To restore it on another Mac, use `./bin/generate_keys -f sparkle-private-key.txt`.

   To check the key without a release, push a tag such as `v0.0.0-signing-check.1`. `.github/workflows/signing-check.yml` then signs a throwaway file with the environment's key and checks it against the committed public key. It publishes nothing. It also warns while a repository secret of the same name still exists.
4. **Install the first Sparkle build by hand, once.** Builds made before this PR have no updater, and builds made before step 2 have none either. The first release tagged after steps 1 to 3 is the one to download. Get its `Heron-macos-universal.dmg`, drag Heron into /Applications (replacing the old one), and open it once past Gatekeeper as described above. From then on, the app checks daily and Heron › Check for Updates… checks now.
5. **Check the first release.** `appcast.xml` should be among the release assets, and https://raw.githubusercontent.com/fernandogarzaaa/HERON-Project/appcast/appcast.xml should list the version. The real end-to-end test is the release after that: an installed copy should offer it and install it.

## What is tested and what isn't

* Tested in this environment: `bash -n` on the scripts; actionlint on `release.yml`; the Info.plist substitution and removal, parsed with `plistlib`; `sparkle-verify.sh` with good, wrong-key and tampered inputs (OpenSSL 3); `sparkle-appcast.py` creating, prepending, de-duplicating and rejecting non-https URLs; the `appcast` branch plumbing against a local bare repo (`tests/release-feed-smoke.sh`); `sparkle-sign.sh` stopping when a key is missing.
* Tested by macOS CI on the PR: the Swift build with Sparkle (`swift test`, and the universal `swift build` in `build-app.sh`), embedding and signing, `codesign --verify --deep --strict`, and the upgrade test. All of this runs in the no-key configuration.
* Not tested: a build with a real public key, `sign_update` on a runner, the release and publish jobs (they only run on a `v*` tag), and the actual update on a Mac, including the Gatekeeper, quarantine and TCC behaviour described above.
