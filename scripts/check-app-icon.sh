#!/usr/bin/env bash
# Refuses an app that App Store Connect would reject for its icon (errors 90713, 90022): no
# CFBundleIconName, or no AppIcon images in Assets.car.
# Usage: check-app-icon.sh APP
set -euo pipefail
app=$1

name=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconName" "$app/Info.plist" 2> /dev/null) || name="<absent>"
if [[ "$name" != AppIcon ]]; then
  echo "::error::$app/Info.plist CFBundleIconName is '$name', not 'AppIcon'"
  exit 1
fi
sizes=$(xcrun --sdk iphoneos assetutil --info "$app/Assets.car" |
  jq -r '[.[] | select(.Name == "AppIcon") | .PixelWidth] | unique | map(tostring) | join(" ")')
if [[ " $sizes " != *" 120 "* ]]; then
  echo "::error::$app/Assets.car has no 120x120 AppIcon image (AppIcon widths: ${sizes:-none})"
  exit 1
fi
echo "$app: CFBundleIconName AppIcon; AppIcon widths in Assets.car: $sizes"
