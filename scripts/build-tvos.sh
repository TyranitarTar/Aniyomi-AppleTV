#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
build_number="${GITHUB_RUN_NUMBER:-$(date +%Y%m%d%H%M)}"
xcodebuild -version
if ! xcrun --sdk appletvos --show-sdk-path; then
  xcodebuild -downloadPlatform tvOS
fi
xcodebuild \
  -project AppleTV.xcodeproj \
  -scheme AppleTV \
  -configuration Release \
  -sdk appletvos \
  -destination 'generic/platform=tvOS' \
  -derivedDataPath "$work/Build" \
  ARCHS=arm64 \
  CODE_SIGNING_ALLOWED=NO \
  CURRENT_PROJECT_VERSION="$build_number" \
  build

app="$work/Build/Build/Products/Release-appletvos/AppleTV.app"
plist="$app/Info.plist"
# Xcode generates the short bundle name from the AppleTV target. Keep the
# executable path stable and match the fallback name to the Home Screen label.
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$plist")" == Mizuyomi ]]
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Mizuyomi' "$plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$plist")" == Mizuyomi ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms:0' "$plist")" == AppleTVOS ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :UIDeviceFamily:0' "$plist")" == 3 ]]
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
test -s "$app/Assets.car"
xcrun lipo "$app/$executable" -verify_arch arm64
xcrun vtool -show-build "$app/$executable"
mkdir -p "$work/Staging/Payload" build
ditto "$app" "$work/Staging/Payload/AppleTV.app"
ditto -c -k --keepParent "$work/Staging/Payload" "$work/Mizuyomi-tvOS.ipa"
mv "$work/Mizuyomi-tvOS.ipa" build/Mizuyomi-tvOS.ipa
unzip -tq build/Mizuyomi-tvOS.ipa
shasum -a 256 build/Mizuyomi-tvOS.ipa
