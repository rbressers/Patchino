#!/bin/sh
# Makes the disk image people download: ./dmg.sh build/Patchino.app build/Patchino.dmg
# Finder sets up the window, so macOS may ask once if your terminal can control it.
set -eu
app=$1 dmg=$2
here=$(cd "$(dirname "$0")" && pwd)
volume=/Volumes/Patchino
# Finder stores the place of the background picture, so the name has to be free.
[ ! -e "$volume" ] || { echo "Eject $volume first" >&2; exit 1; }

work=$(mktemp -d)
trap 'hdiutil detach -quiet -force "$volume" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir -p "$work/files/.background"
ditto "$app" "$work/files/Patchino.app"
ln -s /Applications "$work/files/Applications"
cp "$here/Icon/DiskImage.tiff" "$work/files/.background/"
hdiutil create -quiet -srcfolder "$work/files" -volname Patchino -fs HFS+ -format UDRW "$work/new.dmg"
hdiutil attach -quiet -noautoopen "$work/new.dmg"

# The delays: Finder forgets settings that come before the window is there, or right before it closes.
osascript <<'APPLESCRIPT'
tell application "Finder" to tell disk "Patchino"
    open
    delay 1
    tell container window
        set current view to icon view
        set toolbar visible to false
        set statusbar visible to false
        set bounds to {300, 200, 900, 610}
    end tell
    set options to icon view options of container window
    set arrangement of options to not arranged
    set icon size of options to 128
    set text size of options to 13
    set background picture of options to file ".background:DiskImage.tiff"
    set position of item "Patchino.app" to {160, 175}
    set position of item "Applications" to {440, 175}
    update without registering applications
    delay 2
    close
end tell
APPLESCRIPT
tries=0
until grep -q DiskImage.tiff "$volume/.DS_Store" 2>/dev/null; do
    tries=$((tries + 1))
    [ $tries -lt 20 ] || { echo "Finder did not save the layout of the window" >&2; exit 1; }
    sleep 1
done
sync
hdiutil detach -quiet "$volume"
rm -f "$dmg"
hdiutil convert -quiet "$work/new.dmg" -format ULMO -o "$dmg"
echo "$dmg"
