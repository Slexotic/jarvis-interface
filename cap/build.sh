#!/usr/bin/env bash
# Cap unsigned .ipa build: XcodeGen + xcodebuild signing OFF; siboot signs.
set -euo pipefail
trap 'echo "::error::cap-fail line $LINENO: $(tail -c 900 /tmp/cap-build.log 2>/dev/null | tr "\n" " ")"' ERR
cd "$(dirname "$0")"

ICON_DIR="Cap/Assets.xcassets/AppIcon.appiconset"
if [ -f "$ICON_DIR/icon-1024.png.b64" ]; then
  base64 -D -i "$ICON_DIR/icon-1024.png.b64" -o "$ICON_DIR/icon-1024.png.tmp" 2>/dev/null \
    || base64 -d "$ICON_DIR/icon-1024.png.b64" > "$ICON_DIR/icon-1024.png.tmp"
  mv "$ICON_DIR/icon-1024.png.tmp" "$ICON_DIR/icon-1024.png"
fi

echo "== Cap unit tests ==" | tee /tmp/cap-tests.log
if ! swiftc -swift-version 5 -O Cap/Models.swift Tests/main.swift -o /tmp/cap-tests >> /tmp/cap-tests.log 2>&1; then
  echo "::error::unit test compile failed: $(grep -m5 'error:' /tmp/cap-tests.log | tr '\n' ' ' | cut -c1-900)"
  exit 1
fi
if ! /tmp/cap-tests >> /tmp/cap-tests.log 2>&1; then
  echo "::error::unit tests failed: $(grep -E '^FAIL' /tmp/cap-tests.log | head -10 | tr '\n' ' ')"
  exit 1
fi
echo "::notice::unit tests passed"

command -v xcodegen >/dev/null 2>&1 || brew install xcodegen
xcodegen generate
rm -rf build build-sim Payload

if command -v sips >/dev/null 2>&1; then
  IW=$(sips -g pixelWidth "$ICON_DIR/icon-1024.png" 2>/dev/null | awk '/pixelWidth/{print $2}') || IW=""
  IH=$(sips -g pixelHeight "$ICON_DIR/icon-1024.png" 2>/dev/null | awk '/pixelHeight/{print $2}') || IH=""
  [ "$IW" = "1024" ] && [ "$IH" = "1024" ] || { echo "::error::ICON GATE ${IW}x${IH}"; exit 1; }
fi

xcodebuild -project Cap.xcodeproj -scheme Cap \
  -configuration Release -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  OTHER_SWIFT_FLAGS='-Xfrontend -solver-expression-time-threshold=100000' \
  build > /tmp/cap-build.log 2>&1 || {
    echo "::error::xcodebuild failed: $(grep -m8 'error:' /tmp/cap-build.log | tr '\n' ' ' | cut -c1-1400)"
    exit 1
  }

APP=build/Build/Products/Release-iphoneos/Cap.app
[ -f "$APP/Assets.car" ] || { echo "::error::ICON GATE Assets.car missing"; exit 1; }
ls "$APP"/AppIcon*.png >/dev/null 2>&1 || { echo "::error::ICON GATE AppIcon png missing"; exit 1; }
BID=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist" 2>/dev/null || true)
[ "$BID" = "com.exotic.cap" ] || { echo "::error::PLIST GATE bundle $BID"; exit 1; }
NAME=$(plutil -extract CFBundleDisplayName raw "$APP/Info.plist" 2>/dev/null || true)
[ "$NAME" = "Cap" ] || { echo "::error::PLIST GATE name $NAME"; exit 1; }
for KEY in NSPhotoLibraryAddUsageDescription NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription; do
  VAL=$(plutil -extract "$KEY" raw "$APP/Info.plist" 2>/dev/null || true)
  [ -n "$VAL" ] || { echo "::error::PLIST GATE $KEY empty"; exit 1; }
done
echo "::notice::plist+icon gates passed: $BID $NAME"

rm -rf Payload Cap-unsigned.ipa
mkdir -p Payload
cp -R "$APP" Payload/
zip -r Cap-unsigned.ipa Payload >/dev/null
unzip -t Cap-unsigned.ipa >/dev/null || { echo "::error::IPA GATE corrupt"; exit 1; }
unzip -l Cap-unsigned.ipa | grep -q 'Payload/Cap.app/Info.plist' || { echo "::error::IPA GATE no Info.plist"; exit 1; }
echo "::notice::Built Cap-unsigned.ipa"

# Simulator launch + self-test gate.
{
  echo "== simulator launch test $(date) =="
  xcodebuild -project Cap.xcodeproj -scheme Cap \
    -configuration Release -sdk iphonesimulator \
    -derivedDataPath build-sim \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    OTHER_SWIFT_FLAGS='-Xfrontend -solver-expression-time-threshold=100000' \
    build || exit 1
  UDID=$(xcrun simctl list devices available | grep -E 'iPhone' \
    | grep -Eo '\([0-9A-F]{8}-[0-9A-F-]{27}\)' | head -1 | tr -d '()')
  test -n "$UDID" || exit 1
  xcrun simctl boot "$UDID" || true
  xcrun simctl bootstatus "$UDID" -b || exit 1
  xcrun simctl uninstall "$UDID" com.exotic.cap || true
  xcrun simctl install "$UDID" build-sim/Build/Products/Release-iphonesimulator/Cap.app || exit 1
  xcrun simctl launch "$UDID" com.exotic.cap || exit 1
  sleep 6
  xcrun simctl spawn "$UDID" launchctl list | grep -E '^[0-9]+[[:space:]].*com\.exotic\.cap' || exit 1
  xcrun simctl io "$UDID" screenshot /tmp/cap-sim.png || exit 1
  test -s /tmp/cap-sim.png || exit 1
  CONTAINER=$(xcrun simctl get_app_container "$UDID" com.exotic.cap data) || exit 1
  rm -f "$CONTAINER/Documents/selftest.log" /tmp/cap-selftest.log || exit 1
  xcrun simctl launch --terminate-running-process "$UDID" com.exotic.cap -capSelfTest || exit 1
  for _ in $(seq 1 90); do
    if [ -f "$CONTAINER/Documents/selftest.log" ] \
       && grep -qE 'ALL SELFTESTS PASSED|SELFTEST\(S\) FAILED' \
            "$CONTAINER/Documents/selftest.log"; then
      break
    fi
    sleep 1
  done
  cp "$CONTAINER/Documents/selftest.log" /tmp/cap-selftest.log || exit 1
  cat /tmp/cap-selftest.log
  grep -q "ALL SELFTESTS PASSED" /tmp/cap-selftest.log || exit 1
  xcrun simctl terminate "$UDID" com.exotic.cap || true
  sleep 2
  xcrun simctl io "$UDID" screenshot /tmp/cap-home.png || true
  echo "== simulator launch test PASSED =="
} > /tmp/cap-sim.log 2>&1 || {
  tail -40 /tmp/cap-sim.log
  echo "::error::SIMULATOR TEST FAILED: $(grep -E 'FAIL|No such|error:' /tmp/cap-sim.log | tail -3 | tr '\n' ' ' | tr -d '%' | cut -c1-600)"
  echo "::error::cap-sim-selftest: $(cat /tmp/cap-selftest.log 2>/dev/null | tr '\n' ' ' | cut -c1-600)"
  exit 1
}
tail -20 /tmp/cap-sim.log
echo "Cap build + unit tests + simulator launch: ALL PASSED"
