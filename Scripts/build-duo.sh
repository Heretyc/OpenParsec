#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
build_number=${1:-321}
[[ "$build_number" =~ ^[1-9][0-9]*$ ]] || { echo 'Expected a positive build number.' >&2; exit 1; }
xcodebuild -version
test "$(xcrun --sdk iphoneos --show-sdk-version)" = 27.2
bash Tests/run-stream-viewport-tests.sh

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
cp OpenParsec/Info.plist "$staging/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" "$staging/Info.plist"
xcodebuild archive -archivePath "$PWD/archive.xcarchive" -scheme OpenParsec \
    -project OpenParsec.xcodeproj -sdk iphoneos -arch arm64 -configuration Release \
    INFOPLIST_FILE="$staging/Info.plist" CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

app="$PWD/archive.xcarchive/Products/Applications/OpenParsec.app"
test "$(/usr/libexec/PlistBuddy -c 'Print :DTSDKName' "$app/Info.plist")" = iphoneos27.2
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")" = "$build_number"
xcrun lipo -verify_arch arm64 "$app/OpenParsec"
mkdir "$staging/Payload"
ditto "$app" "$staging/Payload/OpenParsec.app"
ditto -c -k --keepParent --norsrc "$staging/Payload" OpenParsec-Duo.ipa
shasum -a 256 OpenParsec-Duo.ipa
