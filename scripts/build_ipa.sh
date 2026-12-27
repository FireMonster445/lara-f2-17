#!/bin/bash
set -euo pipefail

rm -rf build/
mkdir -p build

echo "Build Started!"
echo

XCODEBUILD_ARGS=(
  -project lara.xcodeproj
  -scheme lara
  -configuration Debug
  -sdk iphoneos
  -arch arm64e
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  CODE_SIGN_ENTITLEMENTS="Config/lara.entitlements"
  archive
  -archivePath "$PWD/build/lara.xcarchive"
)

BUILD_LOG="$PWD/build/xcodebuild.log"
if command -v xcpretty >/dev/null 2>&1; then
  xcodebuild "${XCODEBUILD_ARGS[@]}" 2>&1 | tee "$BUILD_LOG" | xcpretty
else
  xcodebuild "${XCODEBUILD_ARGS[@]}" 2>&1 | tee "$BUILD_LOG"
fi

APP_PATH="$PWD/build/lara.xcarchive/Products/Applications/lara.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Missing app at $APP_PATH"
  exit 1
fi
rm -rf "$PWD/build/Payload"
mkdir -p "$PWD/build/Payload"
cp -R "$APP_PATH" "$PWD/build/Payload/"

plutil -replace UIFileSharingEnabled -bool YES "$PWD/build/Payload/lara.app/Info.plist"

if command -v ldid >/dev/null 2>&1; then
  ldid -SConfig/lara.entitlements "$PWD/build/Payload/lara.app/lara"
else
  # Ad-hoc sign the app with its entitlements when ldid is not installed.
  codesign --force --sign - --timestamp=none \
    --entitlements Config/lara.entitlements \
    "$PWD/build/Payload/lara.app/lara"
fi
(cd "$PWD/build" && /usr/bin/zip -qry lara.ipa Payload)

echo
echo "build successful!"
echo "ipa at: build/lara.ipa"
exit 0
