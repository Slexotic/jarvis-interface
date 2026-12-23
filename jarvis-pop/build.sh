#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
echo "Jarvis Pop build v3"
brew install xcodegen
base64 -D -i JarvisPop/jarvis-orb.png.b64 -o JarvisPop/jarvis-orb.png
mkdir -p JarvisPop/Assets.xcassets/AppIcon.appiconset
sips -z 920 920 JarvisPop/jarvis-orb.png --out /tmp/orb920.png
sips --padToHeightWidth 1024 1024 --padColor 000000 /tmp/orb920.png --out /tmp/icon-alpha.png
sips -s format jpeg /tmp/icon-alpha.png --out /tmp/icon-flat.jpg
sips -s format png /tmp/icon-flat.jpg --out JarvisPop/Assets.xcassets/AppIcon.appiconset/icon-1024.png
printf '%s' '{"images":[{"filename":"icon-1024.png","idiom":"ios-marketing","scale":"1x","size":"1024x1024"}],"info":{"author":"xcode","version":1}}' > JarvisPop/Assets.xcassets/AppIcon.appiconset/Contents.json
printf '%s' '{"info":{"author":"xcode","version":1}}' > JarvisPop/Assets.xcassets/Contents.json
xcodegen generate
xcodebuild -project JarvisPop.xcodeproj -scheme JarvisPop -configuration Release -sdk iphoneos -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
rm -rf Payload
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/JarvisPop.app Payload/
zip -r JarvisPop-unsigned.ipa Payload
