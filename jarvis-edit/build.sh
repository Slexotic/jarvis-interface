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

# --- Pure-logic unit tests (gate: failure fails the build) ---
echo "== AE unit tests ==" | tee /tmp/ae-tests.log
if ! swiftc -O JarvisEdit/Models.swift Tests/main.swift -o /tmp/ae-tests >> /tmp/ae-tests.log 2>&1; then
  echo "::error::unit test compile failed: $(grep -m5 'error:' /tmp/ae-tests.log | tr '\n' ' ' | cut -c1-900)"
  exit 1
fi
if ! /tmp/ae-tests >> /tmp/ae-tests.log 2>&1; then
  echo "::error::unit tests failed: $(grep -E '^FAIL' /tmp/ae-tests.log | head -10 | tr '\n' ' ' | cut -c1-900)"
  exit 1
fi
echo "unit tests passed"

if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi

xcodegen generate

xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  build > /tmp/ae-build.log 2>&1 || {
    echo "::error::xcodebuild failed: $(grep -m8 'error:' /tmp/ae-build.log | tr '\n' ' ' | cut -c1-1200)"
    exit 1
  }

# Icon gate: the compiled asset catalog must be in the app bundle.
# (A malformed AppIcon Contents.json once made actool silently drop the
# icon, shipping a blank home-screen icon.)
if [ ! -f build/Build/Products/Release-iphoneos/JarvisEdit.app/Assets.car ]; then
  echo "ICON GATE FAILED: Assets.car missing from JarvisEdit.app"
  ls -la build/Build/Products/Release-iphoneos/JarvisEdit.app
  exit 1
fi
echo "icon gate passed: Assets.car present"

rm -rf Payload AE-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/JarvisEdit.app Payload/
zip -r AE-unsigned.ipa Payload
echo "Built AE-unsigned.ipa"

# --- Simulator launch test (gate: failure fails the build) ---
# Boots an iPhone simulator, installs, launches, screenshots. Evidence:
# /tmp/ae-sim.png + /tmp/ae-sim.log, bundled into the artifact by the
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
  LAUNCH_OUT=$(xcrun simctl launch "$UDID" com.exotic.afteredit)
  echo "launch: $LAUNCH_OUT"
  sleep 6
  # App must still be running (not crashed on launch).
  xcrun simctl spawn "$UDID" launchctl list | grep -i afteredit
  xcrun simctl io "$UDID" screenshot /tmp/ae-sim.png
  echo "screenshot exit: $?"
  ls -lh /tmp/ae-sim.png
  test -s /tmp/ae-sim.png
  xcrun simctl terminate "$UDID" com.exotic.afteredit || true
  # Every-effect self-test gate: renders the whole catalog in-app.
  xcrun simctl launch "$UDID" com.exotic.afteredit -aeSelfTest
  sleep 10
  CONTAINER=$(xcrun simctl get_app_container "$UDID" com.exotic.afteredit data)
  echo "app container: $CONTAINER"
  cp "$CONTAINER/Documents/selftest.log" /tmp/ae-selftest.log
  cat /tmp/ae-selftest.log
  grep -q "ALL SELFTESTS PASSED" /tmp/ae-selftest.log
  echo "self-test gate passed"
  xcrun simctl terminate "$UDID" com.exotic.afteredit || true
  # Home-screen screenshot: proves the AE icon renders (not blank/default).
  sleep 3
  xcrun simctl io "$UDID" screenshot /tmp/ae-home.png || true
  ls -lh /tmp/ae-home.png || true
  echo "== simulator launch test PASSED =="
} > /tmp/ae-sim.log 2>&1 || { tail -40 /tmp/ae-sim.log; echo "SIMULATOR TEST FAILED"; exit 1; }
tail -20 /tmp/ae-sim.log
echo "AE build + unit tests + simulator launch: ALL PASSED"
