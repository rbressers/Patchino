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
zip=build/Patchino.zip
dmg=build/Patchino-$version.dmg

echo "$version" | grep -Eqx '[0-9]+(\.[0-9]+){1,2}' || fail "Usage: ./release.sh 1.0"
[ -z "$(git status --porcelain)" ] || fail "Commit your changes first"
git fetch -q origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/master)" ] || fail "Release from the latest master"
security find-identity -v -p codesigning | grep -q "$identity" || fail "There is no $identity certificate on this Mac"
gh auth status >/dev/null || fail "Log in with: gh auth login"
if gh release view "v$version" >/dev/null 2>&1; then fail "Version $version already exists"; fi

swift test
VERSION=$version ./build.sh
if LC_ALL=C grep -rqaF "$HOME" "$app"; then fail "The app contains the path of your home folder"; fi
codesign --force --options runtime --timestamp --sign "$identity" "$app"

# Sends $1 to Apple, and puts the approval in $2. That also fails when Apple rejected it.
notarize() {
    xcrun notarytool submit "$1" --keychain-profile patchino --wait
    xcrun stapler staple "$2"
}

# First the app by itself, so the copy in Applications has its own approval and opens without a connection.
ditto -c -k --keepParent "$app" "$zip"
notarize "$zip" "$app"
spctl --assess --type execute "$app"

./dmg.sh "$app" "$dmg"
codesign --timestamp --sign "$identity" "$dmg"
notarize "$dmg" "$dmg"
spctl --assess --type open --context context:primary-signature "$dmg"

gh release create "v$version" "$dmg" --draft --target "$(git rev-parse HEAD)" --title "Patchino $version" --generate-notes
echo "Version $version is a draft. Check it on GitHub and publish it there."
