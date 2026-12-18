#!/usr/bin/env bash
# Writes Contents/Resources/Metadata.appintents for the app bundle. Xcode does this in a build phase; a SwiftPM
# build never does, and without it the system cannot register "Ask Heron" with Siri and Shortcuts (the log line
# is "Error registering app with AppIntents framework").
#
# Usage: extract-appintents.sh <Heron.app> <objects-dir> <deployment-target>
#   <objects-dir> holds the Heron target's *.swiftconstvalues for one architecture. SwiftPM names the
#   parent Heron-p.build, Heron.build, or Heron-*.build, under .build/out or .build/apple, for example
#   macos/HeronMac/.build/apple/Intermediates.noindex/HeronMac.build/Release/Heron.build/Objects-normal/arm64
set -euo pipefail
APP=${1:?app bundle}
OBJECTS=${2:?directory with the Heron .swiftconstvalues files}
TARGET=${3:-14.0}
ARCH=$(basename "$OBJECTS")
XCODE=$(xcode-select -p)
PROCESSOR=$XCODE/Toolchains/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor
[ -x "$PROCESSOR" ] || { echo "appintentsmetadataprocessor not found at $PROCESSOR" >&2; exit 1; }
XCODE_BUILD=$(xcodebuild -version | sed -n "s/^Build version //p")
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ls "$OBJECTS"/*.swiftconstvalues > "$WORK/const.txt"
ls macos/HeronMac/Sources/Heron/*.swift macos/HeronMac/Sources/Heron/*/*.swift > "$WORK/sources.txt" 2>/dev/null || true
: > "$WORK/none.txt"
OUT="$APP/Contents/Resources"
mkdir -p "$OUT"
"$PROCESSOR" --output "$OUT" \
  --toolchain-dir "$XCODE/Toolchains/XcodeDefault.xctoolchain" \
  --module-name Heron \
  --sdk-root "$(xcrun --show-sdk-path)" \
  --xcode-version "$XCODE_BUILD" \
  --platform-family macOS \
  --deployment-target "$TARGET" \
  --target-triple "$ARCH-apple-macos$TARGET" \
  --source-file-list "$WORK/sources.txt" \
  --swift-const-vals-list "$WORK/const.txt" \
  --metadata-file-list "$WORK/none.txt" \
  --static-metadata-file-list "$WORK/none.txt" \
  --deployment-aware-processing \
  --no-app-shortcuts-localization
# The processor exits 0 after an error and writes nothing, so check for what it should have written.
[ -s "$OUT/Metadata.appintents/extract.actionsdata" ] \
  || { echo "App Intents metadata was not produced (see the error above)" >&2; exit 1; }
grep -q AskHeronIntent "$OUT/Metadata.appintents/extract.actionsdata" \
  || { echo "Metadata.appintents does not describe AskHeronIntent" >&2; exit 1; }
