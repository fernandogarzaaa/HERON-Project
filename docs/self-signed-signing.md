# Self-signed signing

This is for builds without an Apple Developer account. Releases move to a Developer ID once its secrets are
set: see [apple-signing.md](apple-signing.md).

Releases used to be ad-hoc signed, so the code hash was the app's identity and every update looked like a
new app to macOS (Keychain prompts, "Failed to match existing code requirement" for Calendar, Screen
Recording and Full Disk Access). Every build is now signed with one stable self-signed certificate. The
designated requirement becomes "identifier ... and certificate leaf = H(...)", which does not change
between builds, so Keychain items and privacy grants survive updates.

No Developer ID and no notarization yet. `release.yml` picks the mode from the secrets: certificate and
App Store Connect secrets give `--sign`, a certificate alone gives `--self-signed`, nothing gives
`--unsigned`.

## One-time owner steps

1. Make the certificate (refuses to overwrite an existing one):
   `packaging/macos/make-signing-cert.sh` (default folder `~/Documents/heron-signing/`).
2. Add the three repo secrets it prints: `MACOS_CERT_P12`, `MACOS_CERT_PASSWORD`, `MACOS_CODESIGN_IDENTITY`.
3. For local builds, import and trust it in the login keychain (commands are printed), then
   `CODESIGN_IDENTITY='Heron Self-Signed Code Signing' packaging/macos/build-app.sh --self-signed`.
4. Back up the folder privately. It is the signing key.

Check the setup any time with `packaging/macos/signing-selftest.sh` (temp keychain, throwaway cert).

## Limits

- The first update from an ad-hoc 0.4.1 still asks once: the old requirement was a cdhash, which no
  new build matches. After that, grants carry over.
- Gatekeeper still says "unidentified developer" on first open (right-click, Open). Nothing is notarized.
- Sparkle needs the app and its nested code signed with the same identity; `build-app.sh` does that.

## Rotating

A new certificate is a new identity: every user is asked once more. Rotate only if the key leaks or the
certificate expires (10 years). Move the old folder aside, run `make-signing-cert.sh` again, replace the
three secrets, and say so in the release notes.
