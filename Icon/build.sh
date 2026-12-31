#!/bin/sh
# Makes AppIcon.icns and the background of the disk image. Only needed after changing a drawing; requires rsvg-convert (brew install librsvg).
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

# One file with both sizes, so the background is sharp on every screen.
for scale in 1 2; do
  rsvg-convert -z $scale DiskImage.svg -o "$icons/../$scale.png"
  sips -s format tiff -s dpiWidth $((72 * scale)) -s dpiHeight $((72 * scale)) "$icons/../$scale.png" --out "$icons/../$scale.tiff" >/dev/null
done
tiffutil -cat "$icons/../1.tiff" "$icons/../2.tiff" -out DiskImage.tiff
