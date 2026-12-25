#!/usr/bin/env bash
# AE (AfterEdit) unsigned .ipa build — mirrors the proven Jarvis Pop route:
# XcodeGen generates the project, xcodebuild builds with signing OFF,
# siboot signs on install. Run on a macOS GitHub Actions runner.
set -euo pipefail
cd "$(dirname "$0")"

# App icon ships as base64 text (snapshot pushes are UTF-8 only); decode it.
ICON_DIR="JarvisEdit/Assets.xcassets/AppIcon.appiconset"
if [ ! -f "$ICON_DIR/icon-1024.png" ] && [ -f "$ICON_DIR/icon-1024.png.b64" ]; then
  base64 -D -i "$ICON_DIR/icon-1024.png.b64" -o "$ICON_DIR/icon-1024.png" 2>/dev/null \
    || base64 -d "$ICON_DIR/icon-1024.png.b64" > "$ICON_DIR/icon-1024.png"
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi

xcodegen generate

xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  build 2>&1 | tee /tmp/ae-build.log

rm -rf Payload AE-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/JarvisEdit.app Payload/
zip -r AE-unsigned.ipa Payload
echo "Built AE-unsigned.ipa"

# --- Simulator smoke test (best effort; never fails the .ipa build) ---
# Boots an iPhone simulator, installs, launches, screenshots. Evidence lands
# in /tmp/ae-sim.png + /tmp/ae-sim.log for the publish step to pick up.
set +e
{
  echo "== simulator smoke test $(date) =="
  xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
    -configuration Debug -sdk iphonesimulator \
    -derivedDataPath build-sim \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    build
  echo "sim build exit: $?"
  UDID=$(xcrun simctl list devices available | grep -Eo '\([0-9A-F]{8}-[0-9A-F-]{27}\)' | head -1 | tr -d '()')
  echo "simulator UDID: $UDID"
  if [ -n "$UDID" ]; then
    xcrun simctl boot "$UDID"
    xcrun simctl bootstatus "$UDID" -b
    xcrun simctl install "$UDID" build-sim/Build/Products/Debug-iphonesimulator/JarvisEdit.app
    echo "install exit: $?"
    xcrun simctl launch "$UDID" com.exotic.afteredit
    echo "launch exit: $?"
    sleep 6
    xcrun simctl io "$UDID" screenshot /tmp/ae-sim.png
    echo "screenshot exit: $?"
    xcrun simctl terminate "$UDID" com.exotic.afteredit
  fi
  echo "== simulator smoke test done =="
} > /tmp/ae-sim.log 2>&1
tail -20 /tmp/ae-sim.log
exit 0
