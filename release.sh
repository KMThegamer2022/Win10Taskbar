#!/bin/sh
# ./release.sh 1.1 "What changed"  -- tests, builds, tags and publishes a release the app can update to.
set -eu
cd "$(dirname "$0")"
VER="$1"; NOTES="$2"
echo "$VER" > VERSION
swift build -c release
if .build/release/Taskbar --selftest | grep FAIL; then exit 1; fi
OUT="$(mktemp -d)"
APP="$OUT/Win10Taskbar.app" ./build.sh
ditto -c -k --norsrc --keepParent "$OUT/Win10Taskbar.app" "$OUT/Win10Taskbar.zip"
# The pets are photos of real people and must never be published.
if { git ls-files -co --exclude-standard; unzip -Z1 "$OUT/Win10Taskbar.zip"; } | grep -i 'peopletb-.*\.png'; then echo "Photos would be published; stopping."; exit 1; fi
git add -A
git diff --cached --quiet || git commit -m "Release $VER"
git push -u origin main
gh release create "v$VER" "$OUT/Win10Taskbar.zip" --title "$VER" --notes "$NOTES"
