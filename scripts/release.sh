#!/bin/bash
# Builds the disk image to attach to a GitHub release: universal, signed and notarized.
#
#   scripts/release.sh          needs a "Developer ID Application" certificate and, once,
#                               xcrun notarytool store-credentials fetcha --team-id V34B6J7FGG
#   scripts/release.sh --test   ad hoc signature, no notarization (used by CI)

set -euo pipefail
cd "$(dirname "$0")/.."

team=V34B6J7FGG
profile=fetcha
app=build/Release/FetchaStream.app

if [ "${1:-}" = --test ]; then
  test=true; identity=-; timestamp=--timestamp=none
else
  test=false; timestamp=--timestamp
  identity=$(security find-identity -v -p codesigning |
    sed -n "s/^ *[0-9]*) \([0-9A-F]*\) \"Developer ID Application: .*($team)\"$/\1/p" | head -1)
  [ -n "$identity" ] || { echo "No Developer ID Application certificate for team $team in the keychain." >&2; exit 1; }
  # Fails now rather than after the build
  xcrun notarytool history --keychain-profile "$profile" >/dev/null || {
    echo "Save your notarization login first: xcrun notarytool store-credentials $profile --team-id $team" >&2; exit 1; }
fi

rm -rf "$app"
xcodebuild -project yt-dlp-MAX.xcodeproj -target yt-dlp-MAX -configuration Release \
  CODE_SIGNING_ALLOWED=NO build

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
architectures=$(lipo -archs "$app/Contents/MacOS/FetchaStream")
[[ "$architectures" == *arm64* && "$architectures" == *x86_64* ]] || { echo "Not universal: $architectures" >&2; exit 1; }

# Outside the sandbox, starting yt-dlp needs no entitlements under the hardened runtime.
codesign --force --options runtime $timestamp --sign "$identity" "$app"
codesign --verify --strict --verbose=2 "$app"

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$profile" --wait | tee build/notary.log
  grep -q "status: Accepted" build/notary.log
}

if ! $test; then
  ditto -c -k --keepParent "$app" build/notarize.zip
  notarize build/notarize.zip
  xcrun stapler staple "$app"
fi

folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
ditto "$app" "$folder/FetchaStream.app"
ln -s /Applications "$folder/Applications"
image="build/FetchaStream_v$version.dmg"
hdiutil create -volname Fetcha -srcfolder "$folder" -fs HFS+ -format UDZO -ov "$image"

if ! $test; then
  codesign $timestamp --sign "$identity" "$image"
  notarize "$image"
  xcrun stapler staple "$image"
  spctl --assess --type execute --verbose "$app"
fi

echo "Ready: $PWD/$image ($architectures)"
