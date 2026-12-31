#!/bin/sh
# Builds build/Patchino.app. A stable signature keeps the App Management permission across builds.
set -eu
cd "$(dirname "$0")"
version=${VERSION:-0.1}
# SwiftPM records the oldest supported macOS as the SDK version too, and then macOS gives the app the look of that version.
# -S leaves out debug information, which has the folders of the Mac it was built on.
swift build -c release -Xlinker -S -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"
app=build/Patchino.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Icon/AppIcon.icns Icon/MenuBarIcon.svg "$app/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Patchino" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.rbressers.Patchino</string>
<key>CFBundleName</key><string>Patchino</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>Patchino</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
if security find-identity -v -p codesigning | grep -q "Apple Development"; then identity="Apple Development"; else identity=-; fi
# The hardened runtime is required for a release, so use it here too.
codesign --force --options runtime --sign "$identity" "$app"
echo "$app"
