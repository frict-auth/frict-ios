#!/usr/bin/env bash
# Refuses an app that App Store Connect would reject for its icon (errors 90713, 90022): no
# CFBundleIconName in CFBundleIcons, or no 120x120 AppIcon image in Assets.car.
# Usage: check-app-icon.sh APP
set -euo pipefail
app=$1
key=CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName

name=$(/usr/libexec/PlistBuddy -c "Print :$key" "$app/Info.plist" 2> /dev/null) || name="<absent>"
if [[ "$name" != AppIcon ]]; then
  echo "::error::$app/Info.plist $key is '$name', not 'AppIcon'"
  plutil -p "$app/Info.plist"
  exit 1
fi
info=$(xcrun --sdk iphoneos assetutil --info "$app/Assets.car")
sizes=$(jq -r '[.[] | select(.Name == "AppIcon") | .PixelWidth] | unique | map(tostring) | join(" ")' <<<"$info")
if [[ " $sizes " != *" 120 "* ]]; then
  echo "::error::$app/Assets.car has no 120x120 AppIcon image (AppIcon widths: ${sizes:-none})"
  echo "$info"
  exit 1
fi
echo "$app: $key AppIcon; AppIcon widths in Assets.car: $sizes"
