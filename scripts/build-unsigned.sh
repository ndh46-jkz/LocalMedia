#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcodebuild -project LocalMedia.xcodeproj -scheme LocalMedia \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY='' \
  build
app='build/DerivedData/Build/Products/Release-iphoneos/LocalMedia.app'
test -d "$app"
if codesign -dv "$app" 2>/dev/null; then
  echo 'Expected an unsigned app.' >&2
  exit 1
fi
stage="$(mktemp -d "$PWD/build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Payload"
ditto "$app" "$stage/Payload/LocalMedia.app"
ditto -c -k --keepParent "$stage/Payload" build/LocalMedia-unsigned.ipa
unzip -t build/LocalMedia-unsigned.ipa
shasum -a 256 build/LocalMedia-unsigned.ipa > build/LocalMedia-unsigned.ipa.sha256
