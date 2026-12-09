#!/bin/sh
# Renders the App Store icon from icon.svg. Runs inside the image built from ./Dockerfile; the
# command is in README.md.
set -eu
cd "$(dirname "$0")"
out=../Frict/Assets.xcassets/AppIcon.appiconset/icon-1024.png

rsvg-convert -w 1024 -h 1024 icon.svg -o icon-1024.raw.png
# 24-bit PNG: App Store Connect refuses an icon with an alpha channel. No timestamps, so re-renders
# are byte-identical.
magick icon-1024.raw.png -alpha off -define png:color-type=2 \
  -define png:exclude-chunks=date,time,tIME "$out"
rm icon-1024.raw.png
