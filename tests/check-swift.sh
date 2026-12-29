#!/usr/bin/env bash
# AI use runs on your own provider account. No credits are included.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ORIGINAL_HOME="${HERON_HOME:-}"
export PATH="$tmp:$PATH" LOG="$tmp/log"
export PHONE=11111111-2222-3333-4444-555555555555

cat > "$tmp/swift" <<'SH'
#!/bin/bash
[[ $HERON_TEST_ISOLATION == 1 && -d $HERON_HOME && $HERON_HOME != "$ORIGINAL_HOME" ]] || exit 2
echo "$*" >> "$LOG"
if [[ $* == "package dump-package" ]]; then
  echo '{"platforms":[{"platformName":"ios","version":"17.0"}]}'
  exit
fi
if [[ $1 == build ]]; then
  [[ $CASE != mac-build ]]
  exit
fi
targets="$(basename "$3")Tests"
if [[ $3 == macos/HeronMac ]]; then
  [[ $CASE != mac-failure ]] || exit 1
  targets="HeronCoreTests HeronUITests"
  [[ $CASE != missing-ui ]] || targets=HeronCoreTests
fi
for target in $targets; do
  echo "Test Case '-[$target.Suite testExample]' passed (0.001 seconds)."
done
[[ $CASE != host-failure ]]
SH

cat > "$tmp/xcodebuild" <<'SH'
#!/bin/bash
echo "$*" >> "$LOG"
case " $* " in
  *" -showdestinations "*)
    echo '{ platform:iOS Simulator, id:placeholder, name:Any iOS Simulator Device }' ;;
  *" test "*) [[ $CASE != simulator-failure ]] ;;
  *" build "*)
    [[ $CASE != app-failure ]] || exit 1
    while [[ $# -gt 1 && $1 != -derivedDataPath ]]; do shift; done
    [[ $1 == -derivedDataPath && -n $2 ]] || exit 2
    app="$2/Build/Products/Debug-iphonesimulator/Heron.app"
    share="$app/PlugIns/HeronShare.appex"
    visit=HeronVisit_HeronVisit.bundle
    mkdir -p "$app"
    if [[ $CASE != missing-share ]]; then
      mkdir -p "$share"
      printf 'extension' > "$share/HeronShare"
    fi
    if [[ $CASE != missing-visit ]]; then
      mkdir -p "$app/$visit/Assets3D"
      [[ $CASE == empty-visit ]] || printf 'scene' > "$app/$visit/Assets3D/room.usdz"
    fi
    if [[ $CASE == duplicate-visit ]]; then mkdir -p "$share/$visit/Assets3D"; fi
    ;;
  *) exit 2 ;;
esac
SH

cat > "$tmp/xcrun" <<'SH'
#!/bin/bash
if [[ $* == "--sdk iphonesimulator --show-sdk-version" ]]; then
  echo 26.2
  exit
fi
if [[ $* == "simctl list -j" ]]; then
  available=true
  [[ $CASE != no-phone ]] || available=false
  runtime=com.apple.CoreSimulator.SimRuntime.iOS
  iphone=com.apple.CoreSimulator.SimDeviceType.iPhone-17
  cat <<JSON
{"runtimes":[
  {"identifier":"$runtime-16-4","version":"16.4","isAvailable":true,"platform":"iOS"},
  {"identifier":"$runtime-18-5","version":"18.5","isAvailable":true,"platform":"iOS"},
  {"identifier":"$runtime-26-2","version":"26.2","isAvailable":true,"platform":"iOS"},
  {"identifier":"$runtime-26-3","version":"26.3","isAvailable":false,"platform":"iOS"},
  {"identifier":"$runtime-27-0","version":"27.0","isAvailable":true,"platform":"iOS"}
],"devices":{
  "$runtime-16-4":[{"deviceTypeIdentifier":"$iphone","udid":"too-old","isAvailable":true}],
  "$runtime-18-5":[{"deviceTypeIdentifier":"$iphone","udid":"older","isAvailable":$available}],
  "$runtime-26-2":[{"deviceTypeIdentifier":"$iphone","udid":"$PHONE","isAvailable":$available},
                   {"deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPad-Air","udid":"tablet","isAvailable":true}],
  "$runtime-26-3":[{"deviceTypeIdentifier":"$iphone","udid":"unavailable","isAvailable":true}],
  "$runtime-27-0":[{"deviceTypeIdentifier":"$iphone","udid":"too-new","isAvailable":true}]
}}
JSON
  exit
fi
[[ $* == "xcresulttool get test-results tests "* ]] || exit 1
echo '{"testNodes":[{"children":['
for method in testAPhraseIsHeardAndAnsweredOutLoud testAYesOnTheWatchAllowsNothing \
    testGoodbyeEndsItAndNothingWithoutLeave testAPhraseEndsAfterAPauseAndAClickIsNone \
    testOnlyAsMuchSoundAsOneMessageTakes testALongSentenceIsCutWhereItIsQuietAndCanBePlayed; do
  [[ $CASE != missing-watch || $method != testAYesOnTheWatchAllowsNothing ]] || continue
  printf '{"nodeType":"Test Case","nodeIdentifier":"WatchTalkTests/%s()","result":"Passed"},' "$method"
done
for method in testOnlyTheOwnersWordsAreTheMessage \
    testTheComputerGetsWhatItReads \
    testNothingLeavesBeforeTheOwnerAllowedTheAI \
    testShareConsentTracksTheSelectedComputerAndAppRevocation \
    testASecondTryIsTheSameMessageUntilTheWordsChange \
    testWhatWaitsGoesOutOnceWhenTheAppReachesTheComputer; do
  [[ $CASE != missing-consent || $method != testShareConsentTracksTheSelectedComputerAndAppRevocation ]] || continue
  printf '{"nodeType":"Test Case","nodeIdentifier":"ShareTests/%s()","result":"Passed"},' "$method"
done
result=Passed
[[ $CASE != skipped-car ]] || result=Skipped
echo '{"nodeType":"Test Case","nodeIdentifier":"PhoneModelTests/testTheCarStartsNoCallThatIsNotSetUp()","result":"'"$result"'"},
       {"nodeType":"Test Case","nodeIdentifier":"PhoneModelTests/testTheAppStaysAwakeWhileAnyScreenShowsIt()","result":"Passed"}]}]}'
SH
chmod +x "$tmp"/{swift,xcodebuild,xcrun}

CASE=ok bash scripts/check-swift.sh > "$tmp/out" 2>&1 || { cat "$tmp/out"; exit 1; }
grep -F "platform=iOS Simulator,id=$PHONE" "$LOG" | grep -F HeronPhone-Package | grep -F CODE_SIGNING_ALLOWED=NO | grep -qw test ||
  { echo "HeronPhone-Package did not run on the eligible iPhone simulator"; exit 1; }
grep -Fq 'build --package-path macos/HeronMac --product Heron' "$LOG"
grep -F -- '-project ios/Heron/Heron.xcodeproj -scheme Heron' "$LOG" | grep -Fq 'CODE_SIGNING_ALLOWED=NO build'
for package in shared/HeronAvatar shared/HeronLake shared/HeronPlaces shared/HeronVisit shared/HeronPractice macos/HeronMac ios/HeronPhone; do
  [[ $(grep -Fxc "test --package-path $package" "$LOG") == 1 ]]
done

for problem in mac-failure no-phone missing-watch skipped-car missing-ui mac-build host-failure simulator-failure app-failure \
    missing-consent missing-share missing-visit empty-visit duplicate-visit; do
  : > "$LOG"
  if CASE=$problem bash scripts/check-swift.sh > "$tmp/out" 2>&1; then
    echo "Swift checks passed despite $problem"
    exit 1
  fi
  case $problem in
    mac-failure)
      grep -F "platform=iOS Simulator,id=$PHONE" "$LOG" | grep -qw test ||
        { echo "A Mac test failure prevented the iPhone tests from running"; exit 1; } ;;
    no-phone) grep -qi 'iPhone simulator' "$tmp/out" ;;
    missing-watch) grep -q 'testAYesOnTheWatchAllowsNothing' "$tmp/out" ;;
    skipped-car) grep -q 'testTheCarStartsNoCallThatIsNotSetUp' "$tmp/out" ;;
    missing-consent) grep -q 'testShareConsentTracksTheSelectedComputerAndAppRevocation' "$tmp/out" ;;
    missing-share) grep -q 'missing its share extension' "$tmp/out" ;;
    missing-visit|empty-visit) grep -q 'missing its 3D assets' "$tmp/out" ;;
    duplicate-visit) grep -q 'Only the iPhone app' "$tmp/out" ;;
    missing-ui) grep -q 'HeronUITests' "$tmp/out" ;;
  esac
done
echo "Swift check regression tests passed"
