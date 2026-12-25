#!/usr/bin/env bash
# AE (AfterEdit) unsigned .ipa build — mirrors the proven Jarvis Pop route:
# XcodeGen generates the project, xcodebuild builds with signing OFF,
# siboot signs on install. Run on a macOS GitHub Actions runner.
set -euo pipefail
trap 'echo "::error::AE build.sh failed at line $LINENO: $BASH_COMMAND"' ERR
cd "$(dirname "$0")"
aecap_exit() { rc=$?; if [ $rc -ne 0 ]; then echo "::error::aecap-exit rc=$rc sim=$(tail -c 500 /tmp/aecap-sim.log 2>/dev/null | tr "\n" " ") build=$(grep -m3 'error:' /tmp/aecap-build.log 2>/dev/null | tr "\n" " ") tests=$(grep -m3 -E '^FAIL|error:' /tmp/aecap-tests.log 2>/dev/null | tr "\n" " ")"; fi; }
trap aecap_exit EXIT
trap 'echo "::error::aecap-fail line $LINENO: $(tail -c 900 /tmp/aecap-build.log 2>/dev/null | tr "\n" " ")"' ERR

# App icon ships as base64 text (snapshot pushes are UTF-8 only); decode it.
ICON_DIR="JarvisEdit/Assets.xcassets/AppIcon.appiconset"
# .b64 is the source of truth (snapshot pushes exclude the PNG):
# always decode over any stale PNG so an icon update can't ship old art.
if [ -f "$ICON_DIR/icon-1024.png.b64" ]; then
  # Decode to temp + mv: a corrupt .b64 must not truncate a good PNG.
  base64 -D -i "$ICON_DIR/icon-1024.png.b64" -o "$ICON_DIR/icon-1024.png.tmp" 2>/dev/null \
    || base64 -d "$ICON_DIR/icon-1024.png.b64" > "$ICON_DIR/icon-1024.png.tmp"
  mv "$ICON_DIR/icon-1024.png.tmp" "$ICON_DIR/icon-1024.png"
fi

# --- Pure-logic unit tests (gate: failure fails the build) ---
echo "== AE unit tests ==" | tee /tmp/aecap-tests.log
if ! swiftc -swift-version 5 -O JarvisEdit/Models.swift Tests/main.swift -o /tmp/aecap-tests >> /tmp/aecap-tests.log 2>&1; then
  echo "::error::unit test compile failed: $(grep -m5 'error:' /tmp/aecap-tests.log | tr '\n' ' ' | cut -c1-900)"
  exit 1
fi
if ! /tmp/aecap-tests >> /tmp/aecap-tests.log 2>&1; then
  echo "::error::unit tests failed: $(grep -E '^FAIL' /tmp/aecap-tests.log | head -10 | tr '\n' ' ' | cut -c1-900)"
  exit 1
fi
echo "::notice::unit tests passed"

if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi

xcodegen generate

# Clean derived data: a leftover Assets.car/AppIcon from a previous
# build must never satisfy the icon gate for a broken current build.
rm -rf build build-sim Payload
# Icon source must be exactly 1024x1024.
if command -v sips >/dev/null 2>&1; then
  IW=$(sips -g pixelWidth "$ICON_DIR/icon-1024.png" 2>/dev/null | awk '/pixelWidth/{print $2}') || IW=""
  IH=$(sips -g pixelHeight "$ICON_DIR/icon-1024.png" 2>/dev/null | awk '/pixelHeight/{print $2}') || IH=""
  if [ "$IW" != "1024" ] || [ "$IH" != "1024" ]; then
    echo "::error::ICON GATE FAILED: icon-1024.png is ${IW}x${IH}, need 1024x1024"
    exit 1
  fi
fi

xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO OTHER_SWIFT_FLAGS='-Xfrontend -solver-expression-time-threshold=100000' \
  build > /tmp/aecap-build.log 2>&1 || {
    echo "::error::xcodebuild failed: $(grep -m8 'error:' /tmp/aecap-build.log | tr '\n' ' ' | cut -c1-1200)"
    exit 1
  }

# Icon gate: the compiled asset catalog must be in the app bundle.
# (A malformed AppIcon Contents.json once made actool silently drop the
# icon, shipping a blank home-screen icon.)
if [ ! -f build/Build/Products/Release-iphoneos/JarvisEdit.app/Assets.car ]; then
  echo "::error::ICON GATE FAILED: Assets.car missing from JarvisEdit.app"
  ls -la build/Build/Products/Release-iphoneos/JarvisEdit.app
  exit 1
fi
if ! ls build/Build/Products/Release-iphoneos/JarvisEdit.app/AppIcon*.png >/dev/null 2>&1; then
  echo "::error::ICON GATE FAILED: no AppIcon png in JarvisEdit.app"
  ls -la build/Build/Products/Release-iphoneos/JarvisEdit.app
  exit 1
fi
echo "::notice::icon gate passed: Assets.car + AppIcon png present"

# Info.plist gate: verify generated bundle metadata, not just the
# project.yml declarations (a dropped Photos key crashes on-device).
APP=build/Build/Products/Release-iphoneos/JarvisEdit.app
BID=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist" 2>/dev/null || true)
[ "$BID" = "com.exotic.afteredit.cap" ] || { echo "::error::PLIST GATE FAILED: bundle id $BID"; exit 1; }
MINOS=$(plutil -extract MinimumOSVersion raw "$APP/Info.plist" 2>/dev/null || true)
[ "$MINOS" = "16.0" ] || { echo "::error::PLIST GATE FAILED: MinimumOSVersion $MINOS"; exit 1; }
PHOTO_ADD=$(plutil -extract NSPhotoLibraryAddUsageDescription raw "$APP/Info.plist" 2>/dev/null || true)
[ -n "$PHOTO_ADD" ] || { echo "::error::PLIST GATE FAILED: NSPhotoLibraryAddUsageDescription empty"; exit 1; }
EXEC_NAME=$(plutil -extract CFBundleExecutable raw "$APP/Info.plist" 2>/dev/null || true)
[ -x "$APP/$EXEC_NAME" ] || { echo "::error::PLIST GATE FAILED: executable $EXEC_NAME missing/not executable"; exit 1; }
UTI=$(plutil -extract UTImportedTypeDeclarations.0.UTTypeIdentifier raw "$APP/Info.plist" 2>/dev/null || true)
[ "$UTI" = "com.exotic.cube" ] || { echo "::error::PLIST GATE FAILED: cube UTI declaration missing ($UTI)"; exit 1; }
echo "::notice::plist gate passed: $BID iOS $MINOS"

rm -rf Payload AE-Cap-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/JarvisEdit.app Payload/
zip -r AE-Cap-unsigned.ipa Payload
unzip -t AE-Cap-unsigned.ipa >/dev/null || { echo "::error::IPA GATE FAILED: zip corrupt"; exit 1; }
unzip -l AE-Cap-unsigned.ipa | grep -q 'Payload/JarvisEdit.app/Info.plist' || { echo "::error::IPA GATE FAILED: Info.plist not in Payload"; exit 1; }
echo "::notice::Built AE-Cap-unsigned.ipa"

# --- Simulator launch test (gate: failure fails the build) ---
# Boots an iPhone simulator, installs, launches, screenshots. Evidence:
# /tmp/aecap-sim.png + /tmp/aecap-sim.log, bundled into the artifact by the
# wrapper so the launch can be eyeballed, not just claimed.
{
  echo "== simulator launch test $(date) =="
  trap 'echo "::error::simulator gate failed near line $LINENO: $(tail -5 /tmp/aecap-sim.log 2>/dev/null | tr "\n" " " | cut -c1-900)"' ERR
  xcodebuild -project JarvisEdit.xcodeproj -scheme JarvisEdit \
    -configuration Release -sdk iphonesimulator \
    -derivedDataPath build-sim \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO OTHER_SWIFT_FLAGS='-Xfrontend -solver-expression-time-threshold=100000' \
    build || exit 1
  echo "sim build exit: 0"
  UDID=$(xcrun simctl list devices available | grep -E 'iPhone' | grep -Eo '\([0-9A-F]{8}-[0-9A-F-]{27}\)' | head -1 | tr -d '()')
  if [ -z "$UDID" ]; then
    UDID=$(xcrun simctl list devices available | grep -Eo '\([0-9A-F]{8}-[0-9A-F-]{27}\)' | head -1 | tr -d '()')
  fi
  echo "simulator UDID: $UDID"
  test -n "$UDID" || exit 1
  xcrun simctl boot "$UDID" || true
  xcrun simctl bootstatus "$UDID" -b || exit 1
  # Clean-state gate: install-over preserves Documents and masks
  # first-run/migration crashes on a reused simulator.
  xcrun simctl uninstall "$UDID" com.exotic.afteredit.cap || true
  if xcrun simctl listapps "$UDID" 2>/dev/null | grep -q 'com.exotic.afteredit.cap'; then
    echo "::error::SIM GATE FAILED: uninstall left AE installed (clean-state broken)"
    exit 1
  fi
  xcrun simctl install "$UDID" build-sim/Build/Products/Release-iphonesimulator/JarvisEdit.app || exit 1
  echo "install exit: 0"
  LAUNCH_OUT=$(xcrun simctl launch "$UDID" com.exotic.afteredit.cap) || exit 1
  echo "launch: $LAUNCH_OUT"
  sleep 6
  # App must still be running (not crashed on launch).
  xcrun simctl spawn "$UDID" launchctl list | grep -E '^[0-9]+[[:space:]].*afteredit' || exit 1
  xcrun simctl io "$UDID" screenshot /tmp/aecap-sim.png || exit 1
  echo "screenshot exit: 0"
  ls -lh /tmp/aecap-sim.png || exit 1
  test -s /tmp/aecap-sim.png || exit 1
  xcrun simctl terminate "$UDID" com.exotic.afteredit.cap || true
  # Every-effect self-test gate: renders the whole catalog in-app.
  CONTAINER=$(xcrun simctl get_app_container "$UDID" com.exotic.afteredit.cap data) || exit 1
  rm -f "$CONTAINER/Documents/selftest.log" /tmp/ae-selftest.log || exit 1
  xcrun simctl launch "$UDID" com.exotic.afteredit.cap -aeSelfTest || exit 1
  # SelfTest writes a RUNNING marker first (stale-log guard), so wait
  # for the final verdict line, not mere file existence — breaking on
  # the marker copies "SELFTEST RUNNING" and false-fails the gate.
  for _ in $(seq 1 120); do
    if [ -f "$CONTAINER/Documents/selftest.log" ] \
       && grep -qE 'ALL SELFTESTS PASSED|SELFTEST\(S\) FAILED' \
            "$CONTAINER/Documents/selftest.log"; then
      break
    fi
    sleep 1
  done
  test -f "$CONTAINER/Documents/selftest.log" || exit 1
  echo "app container: $CONTAINER"
  cp "$CONTAINER/Documents/selftest.log" /tmp/ae-selftest.log || exit 1
  cat /tmp/ae-selftest.log
  grep -q "ALL SELFTESTS PASSED" /tmp/ae-selftest.log || exit 1
  echo "self-test gate passed"
  xcrun simctl terminate "$UDID" com.exotic.afteredit.cap || true
  # Home-screen screenshot: proves the AE icon renders (not blank/default).
  sleep 3
  xcrun simctl io "$UDID" screenshot /tmp/aecap-home.png || true
  ls -lh /tmp/aecap-home.png || true
  echo "== simulator launch test PASSED =="
} > /tmp/aecap-sim.log 2>&1 || { tail -40 /tmp/aecap-sim.log; echo "::error::SIMULATOR TEST FAILED: $(grep -iE 'error:|FAIL|crash' /tmp/aecap-sim.log /tmp/ae-selftest.log 2>/dev/null | head -8 | tr '\n' ' ' | cut -c1-1100)"; exit 1; }
tail -20 /tmp/aecap-sim.log
echo "AE build + unit tests + simulator launch: ALL PASSED"
