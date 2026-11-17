#!/bin/sh
# Builds Oak for macOS on the host, copies it into the Parallels "macOS" VM and launches it.
# Usage: scripts/vm-run.sh [screenshot.png]
set -e
cd "$(dirname "$0")/.."
VM="${OAK_VM:-macOS}"
xcodebuild -project Oak.xcodeproj -scheme Oak -destination 'platform=macOS' -derivedDataPath build/dd build -quiet
prlctl exec "$VM" --current-user "pkill -x Oak; true" >/dev/null 2>&1 || true
(cd build/dd/Build/Products/Debug && tar czf - Oak.app) | prlctl exec "$VM" --current-user "mkdir -p ~/OakTest && cd ~/OakTest && rm -rf Oak.app && tar xzf -"
prlctl exec "$VM" --current-user "/usr/bin/open /Users/\$(whoami)/OakTest/Oak.app"
if [ -n "$1" ]; then sleep 4; prlctl capture "$VM" --file "$1" >/dev/null; echo "$1"; fi
