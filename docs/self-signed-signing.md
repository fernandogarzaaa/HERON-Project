# Self-signed signing

This is for local builds without an Apple Developer account. Releases are signed with a Developer ID instead:
see [apple-signing.md](apple-signing.md).

Releases used to be ad-hoc signed, so the code hash was the app's identity and every update looked like a
new app to macOS (Keychain prompts, "Failed to match existing code requirement" for Calendar, Screen
Recording and Full Disk Access). A self-signed build uses one stable certificate instead. The
designated requirement becomes "identifier ... and certificate leaf = H(...)", which does not change
between builds, so Keychain items and privacy grants survive updates.

## One-time owner steps

1. Make the certificate (refuses to overwrite an existing one):
   `packaging/macos/make-signing-cert.sh` (default folder `~/Documents/heron-signing/`).
2. Import and trust it in the login keychain (commands are printed), then
   `CODESIGN_IDENTITY='Heron Self-Signed Code Signing' packaging/macos/build-app.sh --self-signed`.
3. Back up the folder privately. It is the signing key.

Check the setup any time with `packaging/macos/signing-selftest.sh` (temp keychain, throwaway cert).

## Limits

- The first update from an ad-hoc 0.4.1 still asks once: the old requirement was a cdhash, which no
  new build matches. After that, grants carry over.
- Gatekeeper still says "unidentified developer" on first open (right-click, Open). Nothing is notarized.
- Sparkle needs the app and its nested code signed with the same identity; `build-app.sh` does that.

## Rotating

A new certificate is a new identity: every user is asked once more. Rotate only if the key leaks or the
certificate expires (10 years). Move the old folder aside, then run `make-signing-cert.sh` again.
