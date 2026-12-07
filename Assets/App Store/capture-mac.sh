#!/bin/zsh
# Captures raw Mac App Store screenshots in the Parallels VM into Raw/Mac/<language>/, then run compose.swift Mac.
# Usage: ./capture-mac.sh [languages...]   (defaults to en ja)
#        VM=…                              (defaults to macOS)
#        ONLY=02-export ./capture-mac.sh
# The VM has no developer tools: the app and vmtool are built here and sent in. The screen is captured from the host
# with prlctl capture and crop.swift cuts the window out, so the VM needs no Screen Recording access.
set -e

SCRIPT_DIR=${0:A:h}
PROJECT_DIR=${SCRIPT_DIR:h:h}
PROJECT=$PROJECT_DIR/Oak.xcodeproj
SCHEME=Oak
APP_NAME=Oak
DERIVED_DATA=${DERIVED_DATA:-/tmp/OakMacScreenshotsDD}
VM=${VM:-macOS}
LANGUAGES=($@)
(( $# )) || LANGUAGES=(en ja)
WORK=$(mktemp -d /tmp/Oak-mac-screenshots.XXXXXX)
REMOTE='$HOME/OakScreenshots'
APP_PROCESS=OakScreenshots/$APP_NAME.app/Contents/MacOS/$APP_NAME
WINDOW_WIDTH=1280 WINDOW_HEIGHT=800

typeset -A STAGES=(
  01-browsing ""
  04-result-page ""
  07-skills ""
)
SHOTS=(01-browsing 04-result-page 07-skills)

# MARK: - The VM

# prlctl exec now and then fails before running ("Invalid argument") or hangs; a command's own failure is passed on.
vm() {
  local out try
  for try in 1 2 3 4 5; do
    out=$(timeout 60 prlctl exec $VM --current-user "$1; echo __status=\$?" 2>&1) || true
    if [[ $out == *__status=* ]]; then
      print -rn -- "${out%%__status=*}"
      return ${${out##*__status=}%%[^0-9]*}
    fi
    sleep 2
  done
  echo "$VM isn't answering" >&2
  return 1
}

# Large piped copies jam the channel for every thread using the VM, so files go in a megabyte at a time, checksummed.
send() {
  local pieces=$(mktemp -d $WORK/pieces.XXXXXX) piece try attempt
  local remote="$REMOTE/$2" checksum=$(shasum -a 256 "$1" | cut -d' ' -f1)
  split -b 1m "$1" "$pieces/"
  vm "mkdir -p \"$remote.pieces\""
  for try in 1 2 3 4 5; do
    for piece in $pieces/*(N); do
      for attempt in 1 2 3; do
        timeout 60 prlctl exec $VM --current-user "cat > \"$remote.pieces/${piece:t}\"" < $piece >/dev/null 2>&1 && break
        sleep 2
      done
    done
    [[ $(vm "cd \"$remote.pieces\" && cat * > \"$remote\" && shasum -a 256 \"$remote\"" | cut -d' ' -f1) == $checksum ]] \
      && break
    (( try < 5 )) || { echo "$1 arrived damaged" >&2; return 1; }
  done
  vm "rm -r \"$remote.pieces\""
  rm -r $pieces
}

pid="" cleaned=0
# zsh skips the EXIT trap when set -e stops on a function's failure, hence ZERR too.
clean_up() {
  (( cleaned )) && return
  cleaned=1
  set +e
  [[ -n $pid ]] && vm "kill $pid" >/dev/null 2>&1
  vm "rm -rf $REMOTE" >/dev/null 2>&1 || echo "couldn't remove $REMOTE from $VM" >&2
  rm -rf $WORK
}
trap clean_up EXIT
trap 'clean_up; exit 1' ZERR

# MARK: - Build

# Ad-hoc signed without the sandbox: a sandboxed ad-hoc app won't start outside /Applications.
# Its own bundle ID, so it never meets the container of a signed Oak tested in the VM.
xcodebuild build -project "$PROJECT" -scheme "$SCHEME" -configuration Debug \
  -destination "platform=macOS" -derivedDataPath $DERIVED_DATA \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= \
  ENABLE_APP_SANDBOX=NO PRODUCT_BUNDLE_IDENTIFIER=com.tsubuzaki.Oak.Screenshots -quiet
APP=$DERIVED_DATA/Build/Products/Debug/$APP_NAME.app
tar -C ${APP:h} -czf $WORK/app.tgz $APP_NAME.app
swiftc -O "$SCRIPT_DIR/vmtool.swift" -o $WORK/vmtool

vm "rm -rf $REMOTE && mkdir -p $REMOTE"
send $WORK/app.tgz app.tgz
send $WORK/vmtool vmtool
vm "cd $REMOTE && tar xzf app.tgz && rm app.tgz && chmod +x vmtool && xattr -cr $APP_NAME.app"

read display_width display_height <<< "$(vm "$REMOTE/vmtool display")"
if (( display_width < WINDOW_WIDTH + 20 || display_height < WINDOW_HEIGHT + 51 )); then
  echo "$VM's display is $display_width × $display_height points; the window needs more" >&2
  exit 1
fi

# MARK: - Capture

for language in $LANGUAGES; do
  raw_dir="$SCRIPT_DIR/Raw/Mac/$language"
  mkdir -p "$raw_dir"
  locale=$([[ $language == ja ]] && echo ja_JP || echo en_US)

  for shot in $SHOTS; do
    [[ -z $ONLY || ,$ONLY, == *,$shot,* ]] || continue
    vm "mkdir -p $REMOTE/work/$shot"
    if [[ -x $SCRIPT_DIR/samples.sh ]]; then
      samples=$("$SCRIPT_DIR/samples.sh" Mac $language)
      tar -C "$samples" -czf $WORK/samples.tgz .
      rm -rf "$samples"
      send $WORK/samples.tgz work/$shot/samples.tgz
      vm "cd $REMOTE/work/$shot && tar xzf samples.tgz && rm samples.tgz"
    fi

    # Through LaunchServices, so the app belongs to the logged-in session rather than prlctl exec's.
    vm "$REMOTE/vmtool park-pointer; open -n -a \"$REMOTE/$APP_NAME.app\" --args \
      -ScreenshotMode YES -ScreenshotStage $shot -ScreenshotAppearance light ${=STAGES[$shot]} -ScreenshotDirectory \"$REMOTE/work/$shot\" \
      -AppleLanguages \"($language)\" -AppleLocale $locale \
      -NSNavPanelExpandedStateForSaveMode NO -NSNavLastRootDirectory \"$REMOTE/work/$shot\" \
      -ApplePersistenceIgnoreState YES -NSQuitAlwaysKeepsWindows NO"

    # Titles need Screen Recording access, so the window is known by the size the stage gives it.
    window=""
    for second in {1..60}; do
      sleep 1
      [[ -n $pid ]] || pid=$(vm "pgrep -n -f $APP_PROCESS" || true)
      [[ -n $pid ]] || continue
      window=$(vm "$REMOTE/vmtool windows $pid" | awk -v w=$WINDOW_WIDTH -v h=$WINDOW_HEIGHT '$4 == w && $5 == h' | head -1)
      [[ -n $window ]] && break
    done
    [[ -n $window ]] || { echo "no window for $shot ($language)" >&2; exit 1 }
    sleep 4

    # The VM is shared between threads; wait for anything else to move off the window.
    for second in {1..120}; do
      covered=$(vm "$REMOTE/vmtool covered $pid" || true)
      [[ -z $covered ]] && break
      (( second == 1 )) && echo "waiting for this to move off the window: $covered" >&2
      sleep 5
    done
    [[ -z $covered ]] || { echo "the window for $shot ($language) stayed covered" >&2; exit 1 }

    for try in 1 2 3; do
      prlctl capture $VM --file $WORK/screen.png >/dev/null 2>&1 && break
      sleep 2
    done
    scale=$(( $(sips -g pixelWidth $WORK/screen.png | awk '/pixelWidth/ { print $2 }') / display_width ))
    read -r _ x y width height <<< "$window"
    "$SCRIPT_DIR/crop.swift" $WORK/screen.png $x $y $width $height $scale "$raw_dir/$shot.png"
    rm -f "$raw_dir/$shot-sheet.png" "$raw_dir/$shot-sheet.txt"

    vm "kill $pid; while kill -0 $pid 2>/dev/null; do sleep 0.2; done; rm -rf $REMOTE/work"
    pid=""
    echo "captured Mac/$language/$shot"
  done
done
