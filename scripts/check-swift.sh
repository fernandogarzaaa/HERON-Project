#!/usr/bin/env bash
# AI use runs on your own provider account. No credits are included.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HERON_TEST_ISOLATION=1 HERON_HOME="$tmp/home"
mkdir "$HERON_HOME"
export TEST_RUNNER_HERON_TEST_ISOLATION=1 TEST_RUNNER_HERON_HOME="$HERON_HOME"

failed_packages=""
test_package() {
  local package=$1 target
  shift
  if ! swift test --package-path "$package" 2>&1 | tee "$tmp/swift.log"; then
    failed_packages+=" $package"
    return
  fi
  for target; do
    if ! grep -Eq "^Test Case '-\[$target\..*\]' passed" "$tmp/swift.log"; then
      echo "No passing XCTest cases in $target ($package)." >&2
      failed_packages+=" $package"
      return
    fi
  done
}

test_package shared/HeronAvatar HeronAvatarTests
test_package shared/HeronLake HeronLakeTests
test_package shared/HeronPlaces HeronPlacesTests
test_package shared/HeronVisit HeronVisitTests
test_package shared/HeronPractice HeronPracticeTests
swift build --package-path macos/HeronMac --product Heron
test_package macos/HeronMac HeronCoreTests HeronUITests
test_package ios/HeronPhone HeronPhoneTests

(
  cd ios/HeronPhone
  minimum=$(swift package dump-package | jq -er '.platforms[] | select(.platformName == "ios") | .version')
  sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
  phone=$(xcrun simctl list -j | jq -er --arg minimum "$minimum" --argjson sdkMajor "${sdk%%.*}" '
    def version: split(".") | map(tonumber);
    .devices as $devices
    | [ .runtimes[]
        | select(.isAvailable and (.identifier | contains(".iOS-")))
        | (.version | version) as $os
        | select($os >= ($minimum | version) and $os[0] <= $sdkMajor)
        | $devices[.identifier][]?
        | select(.isAvailable and (.deviceTypeIdentifier | contains(".iPhone-")))
        | {udid, os: $os} ]
    | max_by(.os).udid // error("No compatible iPhone simulator. Install an iOS runtime and create an iPhone in Xcode.")
  ')
  if ! xcodebuild -scheme HeronPhone-Package -destination "platform=iOS Simulator,id=$phone" \
    -parallel-testing-enabled NO -resultBundlePath "$tmp/phone.xcresult" CODE_SIGNING_ALLOWED=NO test; then
    echo "iPhone Simulator tests failed" >&2
    if [[ -e $tmp/phone.xcresult ]]; then
      xcrun xcresulttool get test-results tests --path "$tmp/phone.xcresult" |
        jq -r '.testNodes[] | .. | objects | select(.nodeType == "Test Case" and .result != "Passed") | "\(.result) \(.nodeIdentifier)"' >&2 || true
    fi
    exit 1
  fi
)

xcrun xcresulttool get test-results tests --path "$tmp/phone.xcresult" |
  jq -r '.testNodes[] | .. | objects | select(.nodeType == "Test Case" and .result == "Passed") | .nodeIdentifier' > "$tmp/passed"
while read -r test; do
  if ! grep -Fxq "$test" "$tmp/passed"; then
    echo "Missing passing iOS test: $test" >&2
    exit 1
  fi
done <<'TESTS'
PhoneModelTests/testTheCarStartsNoCallThatIsNotSetUp()
PhoneModelTests/testTheAppStaysAwakeWhileAnyScreenShowsIt()
ShareTests/testOnlyTheOwnersWordsAreTheMessage()
ShareTests/testTheComputerGetsWhatItReads()
ShareTests/testNothingLeavesBeforeTheOwnerAllowedTheAI()
ShareTests/testShareConsentTracksTheSelectedComputerAndAppRevocation()
ShareTests/testASecondTryIsTheSameMessageUntilTheWordsChange()
ShareTests/testWhatWaitsGoesOutOnceWhenTheAppReachesTheComputer()
WatchTalkTests/testAPhraseIsHeardAndAnsweredOutLoud()
WatchTalkTests/testAYesOnTheWatchAllowsNothing()
WatchTalkTests/testGoodbyeEndsItAndNothingWithoutLeave()
WatchTalkTests/testAPhraseEndsAfterAPauseAndAClickIsNone()
WatchTalkTests/testOnlyAsMuchSoundAsOneMessageTakes()
WatchTalkTests/testALongSentenceIsCutWhereItIsQuietAndCanBePlayed()
TESTS
echo "HeronPhone-Package passed $(grep -c . "$tmp/passed") tests on iOS Simulator."

phone_build="$tmp/phone-build"
xcodebuild -project ios/Heron/Heron.xcodeproj -scheme Heron \
  -configuration Debug -derivedDataPath "$phone_build" \
  -destination 'generic/platform=iOS Simulator' -quiet CODE_SIGNING_ALLOWED=NO build

app="$phone_build/Build/Products/Debug-iphonesimulator/Heron.app"
share="$app/PlugIns/HeronShare.appex"
visit=HeronVisit_HeronVisit.bundle
if [[ ! -s "$share/HeronShare" ]]; then
  echo "The iPhone build is missing its share extension." >&2
  exit 1
fi
if [[ ! -d "$app/$visit/Assets3D" || -z $(find "$app/$visit/Assets3D" -type f -name '*.usdz' -size +0c -print) ]]; then
  echo "The iPhone app is missing its 3D assets." >&2
  exit 1
fi
copies=$(find "$app" -name "$visit" -print)
if [[ $copies != "$app/$visit" ]]; then
  echo "Only the iPhone app should contain the 3D bundle." >&2
  exit 1
fi
if [[ -n $failed_packages ]]; then
  echo "Swift tests failed for$failed_packages" >&2
  exit 1
fi
