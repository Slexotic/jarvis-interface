#!/usr/bin/env bash
# Jarvis Edit unsigned .ipa build — mirrors the proven Jarvis Pop route:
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
  build

rm -rf Payload JarvisEdit-unsigned.ipa
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/JarvisEdit.app Payload/
zip -r JarvisEdit-unsigned.ipa Payload
echo "Built JarvisEdit-unsigned.ipa"
