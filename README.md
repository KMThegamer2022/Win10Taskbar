# Win10Taskbar

Turns the macOS Dock into a Windows 10 or Windows 11 taskbar. Native Swift (AppKit and SwiftUI).
Quitting the app puts the Dock back.

Needs macOS 14 or later on an Apple silicon or Intel Mac.

## Install

1. Download `Win10Taskbar.zip` from [Releases](../../releases/latest), unzip it and move the app to your Applications folder.
2. Open it. The app is not notarised, so the first time go to System Settings > Privacy & Security and choose **Open Anyway**.
3. Allow Accessibility, and Screen Recording for window previews, when asked.

The app checks for updates at launch and every few hours, and asks before installing one.
You can also right-click the taskbar and choose **Check for updates**.

## Build

    ./build.sh

Publishing an update (needs the same signing certificate as earlier releases, or installed copies will refuse it):

    ./release.sh 1.1 "What changed"

## Credits

Windows, its logos, icons, fonts, cursors and wallpapers belong to Microsoft. This is an unofficial
fan project, not affiliated with or endorsed by Microsoft.

`./snapshot.sh <folder>` draws every surface offscreen at one pixel per point, to compare with Windows screenshots.

**Weather (Windows 11 theme):** with location access allowed, the taskbar sends your location, rounded to about 11 km, to [open-meteo.com](https://open-meteo.com) every half hour. Without access it shows nothing and sends nothing.
