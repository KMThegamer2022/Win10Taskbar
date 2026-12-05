#!/bin/sh
# ./snapshot.sh <folder> -- renders the interface offscreen for comparing with Windows screenshots.
set -eu
cd "$(dirname "$0")"
swift build -c release
APP="$(mktemp -d)/Snap.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Taskbar "$APP/Contents/MacOS/Snap"
cp Resources/* "$APP/Contents/Resources/"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.win10taskbar.snapshot</string><key>CFBundleExecutable</key><string>Snap</string><key>LSUIElement</key><true/></dict></plist>' > "$APP/Contents/Info.plist"
"$APP/Contents/MacOS/Snap" --snapshot "$(mkdir -p "$1" && cd "$1" && pwd)"
