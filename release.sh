#!/bin/sh
# Makes a signed and notarized release: ./release.sh 1.0
# It ends as a draft on GitHub, so nobody gets it before you publish it there.
#
# Needed once:
#   - a "Developer ID Application" certificate: Xcode > Settings > Accounts > Manage Certificates
#   - your Apple login for notarization: xcrun notarytool store-credentials patchino
set -eu
cd "$(dirname "$0")"

fail() { echo "$1" >&2; exit 1; }
version=${1:-}
identity="Developer ID Application"
app=build/Patchino.app
zip=build/Patchino-$version.zip

echo "$version" | grep -Eqx '[0-9]+(\.[0-9]+){1,2}' || fail "Usage: ./release.sh 1.0"
[ -z "$(git status --porcelain)" ] || fail "Commit your changes first"
git fetch -q origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/master)" ] || fail "Release from the latest master"
security find-identity -v -p codesigning | grep -q "$identity" || fail "There is no $identity certificate on this Mac"
gh auth status >/dev/null || fail "Log in with: gh auth login"
if gh release view "v$version" >/dev/null 2>&1; then fail "Version $version already exists"; fi

swift test
VERSION=$version ./build.sh
codesign --force --options runtime --timestamp --sign "$identity" "$app"

ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile patchino --wait
# Also fails when Apple rejected the app. The ticket goes into the app, so it needs a new zip.
xcrun stapler staple "$app"
rm "$zip"
ditto -c -k --keepParent "$app" "$zip"
spctl --assess --type execute "$app"

gh release create "v$version" "$zip" --draft --target "$(git rev-parse HEAD)" --title "Patchino $version" --generate-notes
echo "Version $version is a draft. Check it on GitHub and publish it there."
