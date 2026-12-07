#!/bin/zsh
# Captures raw App Store screenshots into Raw/<device>/<language>/, then run compose.swift.
# Usage: IPHONE_UDID=… IPAD_UDID=… ./capture.sh [languages...]   (defaults to en ja)
#        DEVICES=iPad ./capture.sh            (defaults to iPhone iPad)
#        ONLY=02-shared,03-export ./capture.sh (retakes some shots)
set -e

SCRIPT_DIR=${0:A:h}
PROJECT_DIR=${SCRIPT_DIR:h:h}
PROJECT=$PROJECT_DIR/Oak.xcodeproj
SCHEME=Oak
BUNDLE_ID=com.tsubuzaki.Oak
UI_TESTS=OakUITests
DERIVED_DATA=${DERIVED_DATA:-/tmp/OakScreenshotsDD}
# Matches the 9:41 status bar, so file dates in the app read the same morning.
FILE_TIME=${FILE_TIME:-$(date +%Y%m%d)0915}
LANGUAGES=($@)
(( $# )) || LANGUAGES=(en ja)

# MARK: - Simulators

# Existing simulator slots only; this never creates or deletes simulators.
simulator() {
  local override=${(U)1}_UDID
  [[ -n ${(P)override} ]] || { echo "set $override to an existing $1 simulator (xcrun simctl list devices)" >&2; exit 1 }
  echo ${(P)override}
}

# The language is set in the global preferences while shut down: `defaults write` through simctl spawn doesn't survive a reboot,
# and out-of-process UI (document browser, share sheet) follows the system language, not the app's.
boot() {
  local locale=$([[ $2 == ja ]] && echo ja_JP || echo en_US)
  local preferences=~/Library/Developer/CoreSimulator/Devices/$1/data/Library/Preferences/.GlobalPreferences.plist
  xcrun simctl boot $1 2>/dev/null || true
  xcrun simctl bootstatus $1 -b >/dev/null
  xcrun simctl ui $1 appearance light
  xcrun simctl shutdown $1
  while xcrun simctl list devices | grep -q "$1) (Booted)"; do sleep 1; done
  plutil -replace AppleLanguages -json "[\"$2\"]" "$preferences"
  plutil -replace AppleLocale -string $locale "$preferences"
  xcrun simctl boot $1
  xcrun simctl bootstatus $1 -b >/dev/null
  xcrun simctl status_bar $1 override --time 9:41 \
    --batteryState discharging --batteryLevel 100 \
    --cellularMode active --cellularBars 4 --dataNetwork 4g --operatorName ""
}

# MARK: - Build

xcodebuild build-for-testing -project "$PROJECT" -scheme "$SCHEME" \
  -destination "generic/platform=iOS Simulator" -derivedDataPath $DERIVED_DATA -quiet
APP=$(ls -d $DERIVED_DATA/Build/Products/Debug-iphonesimulator/*.app | grep -v -- '-Runner.app' | head -1)
XCTESTRUN=$(ls $DERIVED_DATA/Build/Products/*.xctestrun | head -1)

# MARK: - Host capture

# The test stages each shot and drops <shot>.pending; the host takes the screenshot and removes it.
# XCUIScreen captures render Liquid Glass wrong, so the shot always comes from simctl on the host.
serve_captures() {
  local udid=$1 dir=$2 pending
  while true; do
    for pending in $dir/*.pending(N); do
      xcrun simctl io $udid screenshot --type=png "${pending%.pending}.png" >/dev/null 2>&1
      rm -f $pending
    done
    sleep 0.3
  done
}

# MARK: - Test

# A freshly booted simulator now and then misses a tap, so a failed run gets one more go.
run_test() {
  run_test_once "$@" || run_test_once "$@"
}

run_test_once() {
  local log=$(mktemp) test_status=0 server
  serve_captures $1 $3 &
  server=$!
  TEST_RUNNER_SCREENSHOT_DIR=$3 TEST_RUNNER_SCREENSHOT_LANGUAGE=$2 TEST_RUNNER_SCREENSHOT_ONLY=$ONLY \
    xcodebuild test-without-building -xctestrun $XCTESTRUN -destination "id=$1" \
    -only-testing:$UI_TESTS/AppStoreScreenshots/testScreens -collect-test-diagnostics never \
    -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 >$log 2>&1 || test_status=$?
  kill $server 2>/dev/null; wait $server 2>/dev/null || true
  rm -f $3/*.pending(N)
  # -quiet would hide the assertion that failed.
  grep -E "error: -\[|Test Case .* failed" $log || true
  rm -f $log
  return $test_status
}

# MARK: - Capture

capture() {
  local device=$1 udid=$(simulator $1) language samples documents raw_dir
  for language in $LANGUAGES; do
    raw_dir="$SCRIPT_DIR/Raw/$device/$language"
    mkdir -p "$raw_dir"
    boot $udid $language

    # A fresh install, so nothing from an earlier run (recents, restored documents, settings) shows.
    xcrun simctl terminate $udid $BUNDLE_ID 2>/dev/null || true
    xcrun simctl uninstall $udid $BUNDLE_ID 2>/dev/null || true
    xcrun simctl install $udid $APP

    if [[ -x $SCRIPT_DIR/samples.sh ]]; then
      samples=$("$SCRIPT_DIR/samples.sh" $device $language)
      documents="$(xcrun simctl get_app_container $udid $BUNDLE_ID data)/Documents"
      mkdir -p "$documents"
      cp -cR "$samples/"* "$documents/"
      rm -rf "$samples"
      touch -t $FILE_TIME "$documents/"*
    fi

    run_test $udid $language "$raw_dir"
    echo "captured $device/$language"
  done
  xcrun simctl shutdown $udid 2>/dev/null || true
}

# iPhone and iPad side by side; each is waited on by itself, as a bare `wait` succeeds when one fails.
# Set SERIAL=1 when the UI test misses taps with two runs at once.
pids=() failed=0
for device in ${=DEVICES:-iPhone iPad}; do
  if [[ -n $SERIAL ]]; then
    capture $device || failed=1
  else
    capture $device &
    pids+=($!)
  fi
done
for pid in $pids; do
  wait $pid || failed=1
done
exit $failed
