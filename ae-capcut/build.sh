#!/usr/bin/env bash
# AE Cap (CapCut-look AfterEdit copy) unsigned .ipa build — mirrors the proven Jarvis Pop route:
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

# --- Pure-logic unit tests (gate: failure fails the build) ---
echo "== AE Cap unit tests ==" | tee /tmp/aecap-tests.log
swiftc -O JarvisEdit/Models.swift Tests/main.swift -o /tmp/aecap-tests 2>&1 | tee -a /tmp/aecap-tests.log
/tmp/aecap-tests 2>&1 | tee -a /tmp/aecap-tests.log
echo "unit tests passed"

if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi

xcodegen generate

xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  build 2>&1 | tee /tmp/aecap-build.log

# Icon gate: the compiled asset catalog must be in the app bundle.
# (A malformed AppIcon Contents.json once made actool silently drop the
# icon, shipping a blank home-screen icon.)
if [ ! -f build/Build/Products/Release-iphoneos/JarvisEdit.app/Assets.car ]; then
  echo "ICON GATE FAILED: Assets.car missing from JarvisEdit.app"
  ls -la build/Build/Products/Release-iphoneos/JarvisEdit.app
  exit 1
fi
echo "icon gate passed: Assets.car present"

rm -rf Payload AE-Cap-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/JarvisEdit.app Payload/
zip -r AE-Cap-unsigned.ipa Payload
echo "Built AE-Cap-unsigned.ipa"

# --- Simulator launch test (gate: failure fails the build) ---
# Boots an iPhone simulator, installs, launches, screenshots. Evidence:
# /tmp/aecap-sim.png + /tmp/aecap-sim.log, bundled into the artifact by the
# wrapper so the launch can be eyeballed, not just claimed.
{
  echo "== simulator launch test $(date) =="
  xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
    -configuration Debug -sdk iphonesimulator \
    -derivedDataPath build-sim \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    build
  echo "sim build exit: $?"
  UDID=$(xcrun simctl list devices available | grep -E 'iPhone' | grep -Eo '\([0-9A-F]{8}-[0-9A-F-]{27}\)' | head -1 | tr -d '()')
  if [ -z "$UDID" ]; then
    UDID=$(xcrun simctl list devices available | grep -Eo '\([0-9A-F]{8}-[0-9A-F-]{27}\)' | head -1 | tr -d '()')
  fi
  echo "simulator UDID: $UDID"
  test -n "$UDID"
  xcrun simctl boot "$UDID" || true
  xcrun simctl bootstatus "$UDID" -b
  xcrun simctl install "$UDID" build-sim/Build/Products/Debug-iphonesimulator/JarvisEdit.app
  echo "install exit: $?"
  LAUNCH_OUT=$(xcrun simctl launch "$UDID" com.exotic.afteredit.cap)
  echo "launch: $LAUNCH_OUT"
  sleep 6
  # App must still be running (not crashed on launch).
  xcrun simctl spawn "$UDID" launchctl list | grep -i afteredit
  xcrun simctl io "$UDID" screenshot /tmp/aecap-sim.png
  echo "screenshot exit: $?"
  ls -lh /tmp/aecap-sim.png
  test -s /tmp/aecap-sim.png
  xcrun simctl terminate "$UDID" com.exotic.afteredit.cap || true
  # Home-screen screenshot: proves the AE icon renders (not blank/default).
  sleep 3
  xcrun simctl io "$UDID" screenshot /tmp/aecap-home.png || true
  ls -lh /tmp/aecap-home.png || true
  echo "== simulator launch test PASSED =="
} > /tmp/aecap-sim.log 2>&1 || { tail -40 /tmp/aecap-sim.log; echo "SIMULATOR TEST FAILED"; exit 1; }
tail -20 /tmp/aecap-sim.log
echo "AE Cap build + unit tests + simulator launch: ALL PASSED"
