#!/bin/sh
# Makes AppIcon.icns from AppIcon.svg. Only needed after changing the drawing; requires rsvg-convert (brew install librsvg).
set -eu
cd "$(dirname "$0")"
icons=$(mktemp -d)/AppIcon.iconset
mkdir "$icons"
# No 16 and 32 px versions: macOS doesn't recognize the shape in those and puts them on a gray tile. It scales these down instead.
for size in 128 256 512; do
  rsvg-convert -w $size AppIcon.svg -o "$icons/icon_${size}x$size.png"
  rsvg-convert -w $((size * 2)) AppIcon.svg -o "$icons/icon_${size}x$size@2x.png"
done
iconutil -c icns "$icons" -o AppIcon.icns
