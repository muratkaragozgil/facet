#!/bin/bash
# Builds Facet (Release) and packs it into dist/Facet-<version>.dmg: the app and a link to
# /Applications, compressed. Signing follows Config/Signing.xcconfig; pass --adhoc to sign ad hoc
# instead (no Apple developer team needed).
#
#   scripts/make-dmg.sh [--adhoc]
set -euo pipefail
cd "$(dirname "$0")/.."

signing=()
if [[ "${1:-}" == "--adhoc" ]]; then
  signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
fi

xcodebuild -project Facet.xcodeproj -scheme Facet -configuration Release \
  -derivedDataPath build -allowProvisioningUpdates build -quiet ${signing[@]+"${signing[@]}"}

APP=build/Build/Products/Release/Facet.app
codesign --verify --strict "$APP"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Facet.app"
ln -s /Applications "$STAGE/Applications"

mkdir -p dist
DMG="dist/Facet-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Facet $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" -quiet
hdiutil verify "$DMG" -quiet
echo "Wrote $DMG ($(du -h "$DMG" | cut -f1))"
shasum -a 256 "$DMG"
