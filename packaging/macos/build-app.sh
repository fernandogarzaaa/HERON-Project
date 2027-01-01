#!/usr/bin/env bash
# Builds dist/Heron.app (universal: Apple silicon + Intel), dist/Heron-macos-universal.dmg and
# dist/Heron-macos-universal.zip (the Sparkle update archive, docs/designs/sparkle-updater.md).
# Run on macOS from the repository root:
#
#   ./packaging/macos/build-app.sh [--sign | --self-signed | --unsigned] [--skip-build]
#   ./packaging/macos/build-app.sh --build-only
#
#   --unsigned  ad-hoc signature only (Apple silicon needs one to run). No identity, no notarization.
#   --sign      Developer ID signature with the hardened runtime, then notarize and staple the app
#               and the DMG. Needs CODESIGN_IDENTITY, ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID.
#               NOTARY_TIMEOUT (default 90m) limits each wait for Apple. See docs/apple-signing.md.
#   --self-signed  signs the app, heron-cli and Sparkle's code with the one stable self-signed
#               certificate (CODESIGN_IDENTITY, made by make-signing-cert.sh), hardened runtime and
#               entitlements as in --sign, but no timestamp and no notarization. The designated
#               requirement is the certificate, so Keychain and privacy grants survive updates.
#               See docs/self-signed-signing.md.
#   (neither)   today's behaviour: sign with ${CODESIGN_IDENTITY:--}, no notarization.
#   --build-only  compiles and puts dist/Heron.app together, and stops before signing it.
#   --skip-build  signs the dist/Heron.app that --build-only left, and compiles nothing. developer-id.sh runs
#               the two apart, so the signing keychain is still locked while other people's code builds.
#
# Sparkle: the public EdDSA update key is $SPARKLE_PUBLIC_ED_KEY, else the key line of
# packaging/macos/sparkle-public-ed-key.txt. With no key the app is built without SUFeedURL and
# SUPublicEDKey, and starts no updater.
#
# Contents/MacOS/Heron is the SwiftUI app (macos/HeronMac); Contents/MacOS/heron-cli is the Rust core.
set -euo pipefail
cd "$(dirname "$0")/../.."

usage() {
  echo "usage: build-app.sh [--sign | --self-signed | --unsigned] [--skip-build], or build-app.sh --build-only" >&2
  exit 2
}
MODE=default
SKIP_BUILD=
case "${1:-}" in
  "") ;;
  --sign) MODE=sign ;;
  --self-signed) MODE=selfsigned ;;
  --unsigned) MODE=unsigned ;;
  --build-only) MODE=buildonly ;;
  *) usage ;;
esac
if [ "$#" -eq 2 ] && [ "$2" = --skip-build ] && [ "$MODE" != buildonly ]; then SKIP_BUILD=1
elif [ "$#" -gt 1 ]; then usage
fi

if [ "$MODE" = selfsigned ]; then
  [ -n "${CODESIGN_IDENTITY:-}" ] || { echo "--self-signed needs CODESIGN_IDENTITY (the certificate name or SHA-1)" >&2; exit 2; }
  [ "$CODESIGN_IDENTITY" != "-" ] || { echo "--self-signed needs a real identity, not ad-hoc (-)" >&2; exit 2; }
  # Fail before the long build if the identity is not in a searched keychain.
  security find-certificate -c "$CODESIGN_IDENTITY" >/dev/null 2>&1 \
    || security find-certificate -Z -a 2>/dev/null | grep -qi "SHA-1 hash: $CODESIGN_IDENTITY" \
    || { echo "No certificate '$CODESIGN_IDENTITY' in the keychains on the search list" >&2; exit 2; }
fi

if [ "$MODE" = sign ]; then
  # Fail before the long build, not after it.
  missing=
  for var in CODESIGN_IDENTITY ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID; do
    [ -n "${!var:-}" ] || missing="$missing $var"
  done
  if [ -n "$missing" ]; then
    echo "--sign needs these environment variables:$missing" >&2
    exit 2
  fi
  [ -f "$ASC_KEY_PATH" ] || { echo "ASC_KEY_PATH ($ASC_KEY_PATH) is not a file" >&2; exit 2; }
  # Apple notarizes only Developer ID signatures, so any other certificate would fail an hour from now.
  identities=$(security find-identity -v -p codesigning)
  matching=$(grep -F -- "$CODESIGN_IDENTITY" <<<"$identities" || true)
  grep -q '"Developer ID Application: ' <<<"$matching" \
    || { echo "--sign needs a valid 'Developer ID Application' certificate and its private key in the keychain; CODESIGN_IDENTITY names none" >&2; exit 2; }
fi

VERSION=$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)
APP=dist/Heron.app
DMG=dist/Heron-macos-universal.dmg
STAGE=dist/dmg
ZIP=dist/Heron-notarize.zip
UPDATE_ZIP=dist/Heron-macos-universal.zip
rm -rf "$DMG" "$STAGE" "$ZIP" "$UPDATE_ZIP"

if [ -n "$SKIP_BUILD" ]; then
  built=$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)
  [ "$built" = "$VERSION" ] || { echo "$APP is not a finished build of $VERSION. Run build-app.sh --build-only first." >&2; exit 1; }
else # Steps 0 to 3, not indented.

# Sparkle's public key, checked before the long build. 32 bytes of base64 is 43 characters and one '='.
SPARKLE_KEY_FILE=packaging/macos/sparkle-public-ed-key.txt
SPARKLE_KEY=${SPARKLE_PUBLIC_ED_KEY:-}
if [ -z "$SPARKLE_KEY" ] && [ -f "$SPARKLE_KEY_FILE" ]; then
  SPARKLE_KEY=$(sed -e 's/#.*//' "$SPARKLE_KEY_FILE" | tr -d '[:space:]')
fi
if [ -n "$SPARKLE_KEY" ]; then
  [[ "$SPARKLE_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] \
    || { echo "The Sparkle public key is not a base64 ed25519 key (expected 44 characters ending in '='): $SPARKLE_KEY" >&2; exit 1; }
  echo "Sparkle updates on, public key $SPARKLE_KEY"
else
  echo "No Sparkle public key ($SPARKLE_KEY_FILE is empty and SPARKLE_PUBLIC_ED_KEY is unset): this build starts no updater"
fi
TARGETS="aarch64-apple-darwin x86_64-apple-darwin"

# 0. Kokoro's model and voices, fetched once and checked against packaging/macos/kokoro.sha256, the
# list the core checks them against too. Two of its pins must also equal KOKORO_SHA256 and
# KOKORO_HEART_SHA256 in src/speech.rs, which the core uses by name. Failing here, before the long build, beats shipping files the core would refuse.
KOKORO_REPO=onnx-community/Kokoro-82M-v1.0-ONNX
# The commit of that repo whose files match the pins. Override it
# only to try another revision; the SHA-256 check below holds either way.
KOKORO_REVISION=${KOKORO_REVISION:-1939ad2a8e416c0acfeecc08a694d14ef25f2231}
KOKORO_CACHE=target/kokoro-cache
KOKORO_PINS=packaging/macos/kokoro.sha256

# const_sha NAME: the 64-hex value of `pub const NAME` in src/speech.rs (the value may sit on the next line).
const_sha() {
  sed -n "/pub const $1:/,/;/p" src/speech.rs | grep -o '[0-9a-f]\{64\}' | head -n1
}
pin_sha() {
  awk -v f="$1" '$2 == f { print $1 }' "$KOKORO_PINS"
}
file_sha() {
  shasum -a 256 "$1" | cut -d' ' -f1
}
[ -s "$KOKORO_PINS" ] || { echo "$KOKORO_PINS is missing or empty" >&2; exit 1; }
[ "$(pin_sha model_q8f16.onnx)" = "$(const_sha KOKORO_SHA256)" ] \
  || { echo "$KOKORO_PINS and KOKORO_SHA256 in src/speech.rs differ" >&2; exit 1; }
[ "$(pin_sha af_heart.bin)" = "$(const_sha KOKORO_HEART_SHA256)" ] \
  || { echo "$KOKORO_PINS and KOKORO_HEART_SHA256 in src/speech.rs differ" >&2; exit 1; }

# The app comes with the model and a starter set of voices; people download the rest in Settings
# (src/voice_packs.rs, which reads the same list). Download, in one go, every one of these files the
# cache has no good copy of. A .bin is a voice, the .onnx the model.
KOKORO_FILES=$(cat packaging/macos/kokoro-starter.txt)
[ -n "$KOKORO_FILES" ] || { echo "packaging/macos/kokoro-starter.txt is empty" >&2; exit 1; }
mkdir -p "$KOKORO_CACHE"
KOKORO_WANTED=""
for file in $KOKORO_FILES; do
  if [ ! -f "$KOKORO_CACHE/$file" ] || [ "$(file_sha "$KOKORO_CACHE/$file")" != "$(pin_sha "$file")" ]; then
    KOKORO_WANTED="$KOKORO_WANTED $file"
  fi
done
if [ -n "$KOKORO_WANTED" ]; then
  for file in $KOKORO_WANTED; do
    case "$file" in
      *.bin) folder=voices ;;
      *) folder=onnx ;;
    esac
    printf 'url = "https://huggingface.co/%s/resolve/%s/%s/%s"\noutput = "%s/%s.part"\n' \
      "$KOKORO_REPO" "$KOKORO_REVISION" "$folder" "$file" "$KOKORO_CACHE" "$file"
  done > "$KOKORO_CACHE/downloads"
  curl --parallel --parallel-max 6 --fail --fail-early --location --silent --show-error --retry 3 \
    --config "$KOKORO_CACHE/downloads"
  rm -f "$KOKORO_CACHE/downloads"
  for file in $KOKORO_WANTED; do
    if [ "$(file_sha "$KOKORO_CACHE/$file.part")" != "$(pin_sha "$file")" ]; then
      rm -f "$KOKORO_CACHE/$file.part"
      echo "$file from $KOKORO_REPO@$KOKORO_REVISION does not match its pin in $KOKORO_PINS" >&2
      exit 1
    fi
    mv "$KOKORO_CACHE/$file.part" "$KOKORO_CACHE/$file"
  done
fi

# 1. The core: the heron CLI and daemon. The Mac window is the SwiftUI app below.
installed=$(rustup target list --installed)
for target in $TARGETS; do
  case "$installed" in
    *"$target"*) ;;
    *) rustup target add "$target" ;;
  esac
done
# sherpa-onnx speaks with cloned voices (--features pocket). Its build script would download this archive
# without checking it, so it is fetched and checked here. The version is the one in Cargo.lock.
SHERPA_VERSION=2.0.3
SHERPA_SHA256=c86468ad8f79b679550f0865cc1a67747f58b8cc8780623ed7d8367fd4b541a3
SHERPA_CACHE=$PWD/target/sherpa-cache
SHERPA_ARCHIVE=sherpa-onnx-v$SHERPA_VERSION-osx-arm64-static-lib.tar.bz2
grep -A1 '^name = "sherpa-onnx-sys"' Cargo.lock | grep -q "\"$SHERPA_VERSION\"" \
  || { echo "SHERPA_VERSION and Cargo.lock differ" >&2; exit 1; }
mkdir -p "$SHERPA_CACHE"
if [ ! -f "$SHERPA_CACHE/$SHERPA_ARCHIVE" ] || [ "$(file_sha "$SHERPA_CACHE/$SHERPA_ARCHIVE")" != "$SHERPA_SHA256" ]; then
  curl --fail --location --silent --show-error --retry 3 --output "$SHERPA_CACHE/$SHERPA_ARCHIVE" \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/v$SHERPA_VERSION/$SHERPA_ARCHIVE"
  [ "$(file_sha "$SHERPA_CACHE/$SHERPA_ARCHIVE")" = "$SHERPA_SHA256" ] \
    || { rm -f "$SHERPA_CACHE/$SHERPA_ARCHIVE"; echo "$SHERPA_ARCHIVE does not match its checksum" >&2; exit 1; }
fi
export SHERPA_ONNX_ARCHIVE_DIR=$SHERPA_CACHE

# qwen-tts speaks closer copies of a voice, once the owner has downloaded its model (src/qwen.rs). It is a program
# of its own, for Apple silicon only. git checks the source against the commit. It is built for the M1 on purpose:
# with the newer instructions it rearranges the whole model at every start. On an M5 that took 3.5 s instead of
# 1.1 s for a short sentence, and twice the memory.
QWEN_COMMIT=ef339be58a778b062e1c14382347964552eae007
QWEN_SRC=$PWD/target/qwen-tts-$QWEN_COMMIT
if [ ! -f "$QWEN_SRC/qwen_tts" ]; then
  rm -rf "$QWEN_SRC"
  git init --quiet "$QWEN_SRC"
  git -C "$QWEN_SRC" fetch --quiet --depth 1 https://github.com/gabriele-mastrapasqua/qwen3-tts.git "$QWEN_COMMIT"
  git -C "$QWEN_SRC" -c advice.detachedHead=false checkout --quiet "$QWEN_COMMIT"
  # Apple's make 3.81 takes the # in this line for a comment and stops.
  sed -i '' "s/'^#define __ARM_FEATURE_BF16 '/'^.define __ARM_FEATURE_BF16 '/" "$QWEN_SRC/Makefile"
  MACOSX_DEPLOYMENT_TARGET=14.0 make -C "$QWEN_SRC" -j4 blas ARCH_FLAGS="-mcpu=apple-m1" > "$QWEN_SRC/build.log" 2>&1 \
    || { tail -40 "$QWEN_SRC/build.log" >&2; exit 1; }
fi

# Kokoro speaks in the app, so the arm64 slice links ONNX Runtime (--features kokoro). ort-sys has no
# prebuilt x86_64-apple-darwin binaries, so the Intel slice builds without it and falls back to the
# system voice. The two slices are lipo'd together below.
for target in $TARGETS; do
  features=""
  [ "$target" = aarch64-apple-darwin ] && features="--features kokoro,pocket"
  # $features is empty or two words on purpose.
  # shellcheck disable=SC2086
  MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --locked --release --bins --target "$target" $features
done

# 2. The app. One universal binary from SwiftPM; the path comes from --show-bin-path.
SWIFT_ARGS=(-c release --package-path macos/HeronMac --arch arm64 --arch x86_64)
swift build "${SWIFT_ARGS[@]}"
SWIFT_BIN_DIR=$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)
SWIFT_BIN="$SWIFT_BIN_DIR/Heron"
[ -x "$SWIFT_BIN" ] || { echo "SwiftPM built no executable at $SWIFT_BIN" >&2; exit 1; }
# Sparkle.framework, the binary framework the app links. Where SwiftPM leaves it depends on the build
# system, so try the product folder first, then the unpacked xcframework.
SPARKLE_FW=
for candidate in "$SWIFT_BIN_DIR/Sparkle.framework" "$SWIFT_BIN_DIR/PackageFrameworks/Sparkle.framework"; do
  if [ -d "$candidate" ]; then SPARKLE_FW=$candidate; break; fi
done
if [ -z "$SPARKLE_FW" ]; then
  SPARKLE_FW=$(find macos/HeronMac/.build/artifacts -type d -path '*/Sparkle.xcframework/macos-*/Sparkle.framework' -print -quit 2>/dev/null || true)
fi
[ -n "$SPARKLE_FW" ] && [ -d "$SPARKLE_FW" ] || { echo "Sparkle.framework not found under $SWIFT_BIN_DIR or macos/HeronMac/.build/artifacts" >&2; exit 1; }
sparkle_archs=$(lipo -archs "$SPARKLE_FW/Versions/B/Sparkle")
case "$sparkle_archs" in
  *arm64*x86_64*|*x86_64*arm64*) ;;
  *) echo "$SPARKLE_FW is not universal (has: $sparkle_archs)" >&2; exit 1 ;;
esac

# 3. The bundle.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$SWIFT_BIN" "$APP/Contents/MacOS/Heron"
# Sparkle goes in Contents/Frameworks. ditto keeps the framework's Versions symlinks, which its signature covers.
ditto "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
# The app loads @rpath/Sparkle.framework; make sure @executable_path/../Frameworks is on its rpath.
# (Outputs are captured first: with pipefail, `otool | grep -q` can fail on SIGPIPE.)
heron_libs=$(otool -L "$APP/Contents/MacOS/Heron")
grep -q '@rpath/Sparkle.framework' <<<"$heron_libs" \
  || { echo "Contents/MacOS/Heron does not link @rpath/Sparkle.framework:"$'\n'"$heron_libs" >&2; exit 1; }
heron_loads=$(otool -l "$APP/Contents/MacOS/Heron")
if ! grep -q 'path @executable_path/../Frameworks ' <<<"$heron_loads"; then
  # This invalidates the linker's signature; step 4 signs the binary again.
  install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Heron"
fi
# The CLI ships as heron-cli, not heron: macOS uses a case-insensitive
# filesystem by default, so Heron and heron are the same file and the second
# copy would silently overwrite the app with the CLI (v0.3.0 shipped a
# bundle whose only executable was the CLI, so double-clicking showed
# nothing). This matches the Windows name heron-cli.exe.
lipo -create -output "$APP/Contents/MacOS/heron-cli" target/aarch64-apple-darwin/release/heron target/x86_64-apple-darwin/release/heron
# Guard the collision above: the two executables must be different files with
# different content, or the bundle is broken the same way again.
if cmp -s "$APP/Contents/MacOS/Heron" "$APP/Contents/MacOS/heron-cli"; then
  echo "Heron and heron-cli are identical; the app binary was overwritten" >&2
  exit 1
fi
cp "$QWEN_SRC/qwen_tts" "$APP/Contents/MacOS/qwen-tts"
if [ -n "$SPARKLE_KEY" ]; then
  sed -e "s/__VERSION__/$VERSION/g" -e "s|__SPARKLE_PUBLIC_ED_KEY__|$SPARKLE_KEY|" \
    packaging/macos/Info.plist > "$APP/Contents/Info.plist"
else
  # No key: no feed either, so the app starts no updater (AppUpdates.swift).
  sed -e "s/__VERSION__/$VERSION/g" -e '/<key>SUFeedURL<\/key>/d' -e '/<key>SUPublicEDKey<\/key>/d' \
    packaging/macos/Info.plist > "$APP/Contents/Info.plist"
fi
if grep -q '__[A-Z_]*__' "$APP/Contents/Info.plist"; then
  echo "Info.plist still holds a placeholder:" >&2
  grep '__[A-Z_]*__' "$APP/Contents/Info.plist" >&2
  exit 1
fi
plutil -lint "$APP/Contents/Info.plist"
cp packaging/icons/icon.icns "$APP/Contents/Resources/icon.icns"
# The ringing of a call from Heron is the iPhone app's (packaging/sounds/ring.py makes it).
cp ios/Heron/App/heron-ring.wav "$APP/Contents/Resources/"
# The Mac office draws the same RealityKit companion as the iPhone. VisitAssets looks in Contents/Resources/Assets3D.
mkdir -p "$APP/Contents/Resources/Assets3D"
cp -R shared/HeronVisit/Sources/HeronVisit/Assets3D/. "$APP/Contents/Resources/Assets3D/"
# The characters everywhere else. CompanionBody looks in Contents/Resources/Companions.
cp -R shared/HeronAvatar/Sources/HeronAvatar/Companions "$APP/Contents/Resources/"
# A Swift package whose files are missing here stops the app when it first draws.
checked=0
for package in shared/*/Package.swift; do
  listed=$(grep 'resources:' "$package" | grep -v testTarget || true)
  [ -n "$listed" ] || continue
  if grep -qv 'resources: *\[[^]]*\]' <<<"$listed"; then echo "Write the resources in $package on one line, so they can be checked here." >&2; exit 1; fi
  name=$(basename "$(dirname "$package")")
  while IFS= read -r files; do
    from="shared/$name/Sources/$name"
    [ -e "$from/$files" ] || { echo "$package lists $files, which is not in $from." >&2; exit 1; }
    while IFS= read -r file; do
      cmp -s "$from/$file" "$APP/Contents/Resources/$file" || { echo "The Swift package $name has the file $file, which is not packed." >&2; exit 1; }
      checked=$((checked + 1))
    done < <(cd "$from" && find "$files" -type f ! -name .DS_Store)
  done < <(grep -oE '\.(copy|process|embedInCode)\("[^"]*"' <<<"$listed" | sed 's/.*"\([^"]*\)"$/\1/')
done
[ "$checked" -gt 0 ] || { echo "No Swift package files were found to check." >&2; exit 1; }
cp LICENSE LICENSE-APACHE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
# App Intents metadata ("Ask Heron" in Siri and Shortcuts). Xcode's own extract step does not see
# AskHeronIntent: swiftbuild runs it on HeronCore and HeronUI, which have no intents, and writes nothing.
# The compiler still leaves AskHeronIntent.swiftconstvalues under .build. The folder name is not stable:
# older SwiftPM uses Heron-p.build, Xcode 26's swiftbuild uses Heron.build or Heron-*.build, under
# .build/out or .build/apple. Find the file, then take its Objects-normal/<arch> directory.
intent_objects_dir() {
  local build=macos/HeronMac/.build arch file dir
  [ -d "$build" ] || return 1
  for arch in arm64 x86_64; do
    file=$(find "$build" -type f -path "*/Objects-normal/${arch}/AskHeronIntent.swiftconstvalues" -print -quit 2>/dev/null || true)
    if [ -n "$file" ]; then dirname "$file"; return 0; fi
  done
  for arch in arm64 x86_64; do
    file=$(find "$build" -type f -path "*/Objects-normal/${arch}/*.swiftconstvalues" 2>/dev/null | grep -E '/Heron(-[^/]*)?\.build/' | head -n 1 || true)
    if [ -n "$file" ]; then dirname "$file"; return 0; fi
  done
  # A layout that still names the intent file, even if Objects-normal moved.
  file=$(find "$build" -type f -name 'AskHeronIntent.swiftconstvalues' -print -quit 2>/dev/null || true)
  if [ -n "$file" ]; then
    dir=$(dirname "$file")
    case $(basename "$dir") in
      arm64|x86_64) printf '%s\n' "$dir"; return 0 ;;
    esac
  fi
  return 1
}
intent_search_dump() {
  echo "App Intents search under macos/HeronMac/.build found:" >&2
  find macos/HeronMac/.build \( -name '*.swiftconstvalues' -o -name '*.stringsdata' -o -name 'Heron.build' -o -name 'Heron-*.build' \) -print 2>/dev/null | head -n 80 >&2 || true
}
INTENT_OBJECTS=$(intent_objects_dir || true)
if [ -z "$INTENT_OBJECTS" ]; then
  echo "No compiled App Intents constants under macos/HeronMac/.build (looked for AskHeronIntent.swiftconstvalues and Heron*.build constvalues in Objects-normal/arm64 and Objects-normal/x86_64)." >&2
  intent_search_dump
  exit 1
fi
echo "App Intents constants: $INTENT_OBJECTS"
packaging/macos/extract-appintents.sh "$APP" "$INTENT_OBJECTS" 14.0
# Kokoro's files, already checked against the pins. CoreProcess.swift passes this folder to the core as HERON_KOKORO_DIR.
mkdir -p "$APP/Contents/Resources/kokoro"
for file in $KOKORO_FILES; do
  cp "$KOKORO_CACHE/$file" "$APP/Contents/Resources/kokoro/"
done
cp packaging/macos/kokoro-NOTICE.txt "$APP/Contents/Resources/kokoro/NOTICE.txt"
# Agent Link identity models (U10p), compiled and committed by convert-identity-models.sh. CoreMLIdentity.swift
# looks in Contents/Resources/identity and reports identity.sha256's folder hashes to the core with the templates,
# so a changed model makes the enrollment stale.
# Without them the app runs and Settings says identity is not installed.
IDENTITY_SRC=packaging/macos/identity
if [ -d "$IDENTITY_SRC/face.mlmodelc" ] && [ -d "$IDENTITY_SRC/voice.mlmodelc" ] && [ -s "$IDENTITY_SRC/identity.sha256" ]; then
  # They decide who Heron thinks it sees and hears, so they must be the files the list names.
  packaging/macos/check-identity-models.sh
  mkdir -p "$APP/Contents/Resources/identity"
  cp -R "$IDENTITY_SRC/face.mlmodelc" "$IDENTITY_SRC/voice.mlmodelc" "$APP/Contents/Resources/identity/"
  cp "$IDENTITY_SRC/identity.sha256" "$IDENTITY_SRC/voice_mean.json" "$APP/Contents/Resources/identity/"
else
  echo "warning: no compiled identity models in $IDENTITY_SRC; the app will ship without face and voice identity." >&2
fi
fi # SKIP_BUILD

if [ "$MODE" = buildonly ]; then
  echo "Built $APP. It is not signed yet."
  exit 0
fi

# 4. Signing. Sparkle's helpers and framework first, then qwen-tts and heron-cli, then the app that contains them.
# No --deep: each piece is signed on purpose.
# sign_sparkle CODESIGN_ARGS...: Sparkle's nested code, inside out, in the order Sparkle documents.
# Every piece must carry the same identity as the app (ad-hoc here), or the updater refuses to talk to
# its own installer.
sign_sparkle() {
  local fw="$APP/Contents/Frameworks/Sparkle.framework"
  local v="$fw/Versions/B"
  if [ -d "$v/XPCServices/Installer.xpc" ]; then codesign "$@" "$v/XPCServices/Installer.xpc"; fi
  if [ -d "$v/XPCServices/Downloader.xpc" ]; then codesign "$@" --preserve-metadata=entitlements "$v/XPCServices/Downloader.xpc"; fi
  codesign "$@" "$v/Autoupdate"
  codesign "$@" "$v/Updater.app"
  codesign "$@" "$fw"
}
# A Developer ID signature needs Apple's timestamp server, and on a very busy Mac codesign can fail once with
# errSecInternalComponent and work a moment later. Try again before giving up a long build.
codesign() {
  local try
  case " $* " in *" --timestamp "*) ;; *) command codesign "$@"; return ;; esac
  for try in 1 2 3 4; do
    if command codesign "$@"; then return 0; fi
    echo "codesign failed (try $try of 4)" >&2
    [ "$try" = 4 ] || sleep $((try * 10))
  done
  return 1
}
case "$MODE" in
  unsigned)
    # Ad-hoc, so the app runs on Apple silicon. The virtualization entitlement has to be on this
    # signature too: a personal-use build has no paid Developer Program and is not notarized.
    sign_sparkle --force --sign -
    codesign --force --sign - "$APP/Contents/MacOS/qwen-tts" "$APP/Contents/MacOS/heron-cli"
    codesign --force --sign - --entitlements packaging/macos/Heron.entitlements "$APP"
    ;;
  sign)
    # Outside the App Sandbox, spawning children, sandbox-exec and loopback networking need no entitlement.
    # The hardened runtime does need one for Calendar access (EventKit, "Use your Mac's Calendar"); without it
    # macOS never shows the permission prompt. It goes on the app only, not on the core binary.
    # Notarization is where the rest is confirmed.
    sign_sparkle --force --options runtime --timestamp --sign "$CODESIGN_IDENTITY"
    codesign --force --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$APP/Contents/MacOS/qwen-tts" "$APP/Contents/MacOS/heron-cli"
    codesign --force --options runtime --timestamp --entitlements packaging/macos/Heron.entitlements --sign "$CODESIGN_IDENTITY" "$APP"
    ;;
  selfsigned)
    # Same as --sign minus --timestamp (a self-signed cert has no use for Apple's timestamp server, and
    # CI must not depend on it). The identity is the certificate, so the designated requirement is stable.
    sign_sparkle --force --options runtime --sign "$CODESIGN_IDENTITY"
    codesign --force --options runtime --sign "$CODESIGN_IDENTITY" "$APP/Contents/MacOS/qwen-tts" "$APP/Contents/MacOS/heron-cli"
    codesign --force --options runtime --entitlements packaging/macos/Heron.entitlements --sign "$CODESIGN_IDENTITY" "$APP"
    ;;
  *)
    codesign --force --deep --sign "${CODESIGN_IDENTITY:--}" "$APP"
    ;;
esac
# The nested code and the seal must verify, or Sparkle will reject the update this app becomes.
codesign --verify --deep --strict "$APP"
if [ "$MODE" = selfsigned ]; then
  req=$(codesign -d -r- "$APP" 2>&1)
  echo "$req"
  # A cdhash-based requirement would mean every build is a new identity again.
  grep -q 'certificate leaf' <<<"$req" \
    || { echo "The designated requirement is not certificate-based; grants would not survive an update" >&2; exit 1; }
fi

# notarize FILE: FILE is a zip, dmg or pkg. notarytool's exit status is not documented, so read the verdict
# itself, and print Apple's log when it is anything but Accepted.
notarize() {
  local auth=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
  local result id status
  echo "Notarizing $1"
  result=$(mktemp)
  xcrun notarytool submit "$1" "${auth[@]}" --wait --timeout "${NOTARY_TIMEOUT:-90m}" \
    --output-format plist > "$result" || true
  id=$(plutil -extract id raw -o - "$result" 2>/dev/null || true)
  status=$(plutil -extract status raw -o - "$result" 2>/dev/null || true)
  if [ "$status" = Accepted ]; then
    rm -f "$result"
    echo "Apple accepted $1 (submission $id)"
    return 0
  fi
  echo "Apple did not accept $1 (status: ${status:-none}, submission: ${id:-none})" >&2
  cat "$result" >&2
  rm -f "$result"
  case "$status" in
    Invalid|Rejected) xcrun notarytool log "$id" "${auth[@]}" >&2 || true ;;
    *) [ -z "$id" ] || echo "Apple may still be checking it. The first submissions of a new account can take a day or two; try again later." >&2 ;;
  esac
  return 1
}

# 5. Notarize the app (--sign only), then staple the ticket to it.
if [ "$MODE" = sign ]; then
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP"
  rm -f "$ZIP"
  xcrun stapler staple "$APP"
  # What Gatekeeper will say on someone else's Mac.
  spctl --assess --type execute --verbose=2 "$APP"
fi

# 6. Disk image with the usual "drag the app onto Applications" layout.
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
# hdiutil's own -srcfolder estimate can run short of the bundled Kokoro model ("No space left on
# device" inside the new volume), so size the image from the staged folder plus a fifth and 64 MB.
STAGE_MB=$(du -sm "$STAGE" | cut -f1)
hdiutil create -volname "Heron $VERSION" -srcfolder "$STAGE" -size "$((STAGE_MB + STAGE_MB / 5 + 64))m" \
  -ov -format UDZO "$DMG"
rm -rf "$STAGE"
if [ "$MODE" = sign ]; then
  codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

# 7. The Sparkle update archive: the app alone, symlinks kept (Sparkle's recommended ditto form).
# The release workflow signs it with the private EdDSA key (packaging/macos/sparkle-sign.sh).
ditto -c -k --sequesterRsrc --keepParent "$APP" "$UPDATE_ZIP"
echo "Built $APP, $DMG and $UPDATE_ZIP"
# The size of the bundled model and the arm64 ONNX Runtime goes in the CHANGELOG.
echo "App size: $(du -sh "$APP" | cut -f1)  (Kokoro files: $(du -sh "$APP/Contents/Resources/kokoro" | cut -f1))"
echo "DMG size: $(du -h "$DMG" | cut -f1)"
