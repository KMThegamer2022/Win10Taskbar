#!/bin/sh
# Builds and installs ~/Applications/Win10Taskbar.app (outside Documents: iCloud xattrs break code signing there).
set -eu
cd "$(dirname "$0")"
# One app for both chips: build each, then glue them with lipo.
# (separate build folders: sharing one gives "not registered" errors)
for arch in arm64 x86_64; do swift build -c release --triple $arch-apple-macosx14.0 --scratch-path .build/universal-$arch; done
APP="${APP:-$HOME/Applications/Win10Taskbar.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create -output "$APP/Contents/MacOS/Win10Taskbar" \
    .build/universal-arm64/release/Taskbar .build/universal-x86_64/release/Taskbar
cp Resources/* "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.win10taskbar</string>
<key>CFBundleName</key><string>Win10Taskbar</string>
<key>CFBundleExecutable</key><string>Win10Taskbar</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>CFBundleShortVersionString</key><string>@VERSION@</string>
<key>NSDesktopFolderUsageDescription</key><string>Used to give Desktop items Windows icons while the taskbar runs.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Used to give items Windows icons while the taskbar runs.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Used to give items Windows icons while the taskbar runs.</string>
<key>NSLocationUsageDescription</key><string>For Wi-Fi network names, and the Windows 11 weather widget, which sends your location rounded to about 11 km to open-meteo.com.</string>
<key>NSLocationWhenInUseUsageDescription</key><string>For Wi-Fi network names, and the Windows 11 weather widget, which sends your location rounded to about 11 km to open-meteo.com.</string>
<key>NSAppleEventsUsageDescription</key><string>Used to arrange desktop icons and to show the Restart and Shut Down dialogs.</string>
</dict></plist>
EOF
plutil -replace CFBundleShortVersionString -string "$(cat VERSION)" "$APP/Contents/Info.plist"
# The Recycle Bin droplet the app copies onto the Desktop.
BIN="$APP/Contents/Resources/Recycle Bin.app"
rm -rf "$BIN"
osacompile -o "$BIN" -e 'on run
tell application "Finder"
activate
open trash
end tell
end run
on open theItems
tell application "Finder" to delete theItems
end open'
plutil -replace CFBundleIdentifier -string local.win10taskbar.recyclebin "$BIN/Contents/Info.plist"
plutil -replace LSUIElement -bool true "$BIN/Contents/Info.plist"
xattr -cr "$APP"
# A real signing identity keeps Accessibility and Screen Recording granted across rebuilds; ad-hoc does not.
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)}"
codesign -f -s "${SIGN_ID:--}" "$BIN"
codesign -f -s "${SIGN_ID:--}" "$APP"
echo "Built $APP"
