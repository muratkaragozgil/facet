#!/bin/bash
# Builds Facet (Release), signed by your team in Config/Signing.local.xcconfig (see
# Config/Signing.xcconfig), and installs it in /Applications. Quits a running Facet first and opens
# the new one afterwards.
#
#   scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."

xcodebuild -project Facet.xcodeproj -scheme Facet -configuration Release \
  -derivedDataPath build -allowProvisioningUpdates build -quiet

APP=build/Build/Products/Release/Facet.app
codesign --verify --strict --verbose=1 "$APP"
codesign -dv "$APP" 2>&1 | grep -E "^(Identifier|Authority=Apple Development|TeamIdentifier)"

if pgrep -xq Facet; then
  osascript -e 'tell application id "io.target1m.facet" to quit' || true
  for _ in $(seq 1 50); do pgrep -xq Facet || break; sleep 0.1; done
fi
rm -rf /Applications/Facet.app
ditto "$APP" /Applications/Facet.app
echo "Installed /Applications/Facet.app"
open /Applications/Facet.app
