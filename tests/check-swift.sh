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
    echo 'Resolved source packages:
      HeronPhone: /tmp/test-ineligible-simulators/ios/HeronPhone
    Available destinations for the "HeronPhone-Package" scheme:
      { platform:iOS Simulator, id:placeholder, name:Any iOS Simulator Device }
      { platform:iOS Simulator, id:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE, OS:26.1, name:iPad Air }'
    if [[ $CASE != no-phone ]]; then
      echo '  { platform:iOS Simulator, id:BBBBBBBB-BBBB-CCCC-DDDD-FFFFFFFFFFFF, OS:18.5, name:iPhone 16 }'
      echo "  { platform:iOS Simulator, arch:arm64, id:$PHONE, OS:26.1, name:iPhone 17 }"
    fi
    echo 'Ineligible destinations for the "HeronPhone-Package" scheme:
      { platform:iOS Simulator, id:AAAAAAAA-BBBB-CCCC-DDDD-FFFFFFFFFFFF, OS:27.0, name:iPhone 18, error:Unavailable }' ;;
  *" test "*) [[ $CASE != simulator-failure ]] ;;
  *" build "*) [[ $CASE != app-failure ]] ;;
  *) exit 2 ;;
esac
SH

cat > "$tmp/xcrun" <<'SH'
#!/bin/bash
[[ $* == "xcresulttool get test-results tests "* ]] || exit 1
echo '{"testNodes":[{"children":['
for method in testAPhraseIsHeardAndAnsweredOutLoud testAYesOnTheWatchAllowsNothing \
    testGoodbyeEndsItAndNothingWithoutLeave testAPhraseEndsAfterAPauseAndAClickIsNone \
    testOnlyAsMuchSoundAsOneMessageTakes testALongSentenceIsCutWhereItIsQuietAndCanBePlayed; do
  [[ $CASE != missing-watch || $method != testAYesOnTheWatchAllowsNothing ]] || continue
  printf '{"nodeType":"Test Case","nodeIdentifier":"WatchTalkTests/%s()","result":"Passed"},' "$method"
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
for package in shared/HeronAvatar shared/HeronLake shared/HeronPlaces macos/HeronMac ios/HeronPhone; do
  [[ $(grep -Fxc "test --package-path $package" "$LOG") == 1 ]]
done

for problem in mac-failure no-phone missing-watch skipped-car missing-ui mac-build host-failure simulator-failure app-failure; do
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
    missing-ui) grep -q 'HeronUITests' "$tmp/out" ;;
  esac
done
echo "Swift check regression tests passed"
