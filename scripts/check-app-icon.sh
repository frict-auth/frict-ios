#!/usr/bin/env bash
# Refuses an app that App Store Connect would reject for its icon (errors 90713, 90022): no
# CFBundleIconName, no AppIcon in Assets.car, or no 120x120 PNG among CFBundleIconFiles.
# Usage: check-app-icon.sh APP
set -euo pipefail
app=$1
primary=CFBundleIcons:CFBundlePrimaryIcon

name=$(/usr/libexec/PlistBuddy -c "Print :$primary:CFBundleIconName" "$app/Info.plist" 2> /dev/null) ||
  name="<absent>"
if [[ "$name" != AppIcon ]]; then
  echo "::error::$app/Info.plist $primary:CFBundleIconName is '$name', not 'AppIcon'"
  plutil -p "$app/Info.plist"
  exit 1
fi
renditions=$(xcrun --sdk iphoneos assetutil --info "$app/Assets.car" | jq '[.[] | select(.Name == "AppIcon")] | length')
if [[ "$renditions" -eq 0 ]]; then
  echo "::error::$app/Assets.car has no AppIcon"
  exit 1
fi
files=$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconFiles json -o - "$app/Info.plist" | jq -r '.[]')
for base in $files; do
  for png in "$app/$base"*.png; do
    [[ -f "$png" ]] || continue
    size=$(sips -g pixelWidth -g pixelHeight "$png" | awk '/pixel(Width|Height)/ { printf "%s ", $2 }')
    if [[ "$size" == "120 120 " ]]; then
      echo "$app: CFBundleIconName AppIcon, $renditions AppIcon renditions in Assets.car, 120x120 $(basename "$png")"
      exit 0
    fi
  done
done
echo "::error::$app has no 120x120 PNG among CFBundleIconFiles ($files)"
ls "$app"
exit 1
