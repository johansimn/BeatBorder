#!/bin/zsh
# Builds a shareable BeatBorder.zip in ./dist: a universal app (Apple silicon + Intel) plus a short
# "how to open" note. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "${0:A:h}"

./build.sh >/dev/null
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
APP=build/BeatBorder.app

# Rebuild the executable for Intel too and merge the two into one universal binary.
swiftc -O -swift-version 5 -sdk "$SDK" -target x86_64-apple-macos26.0 -module-cache-path build/ModuleCache-x86 \
  -framework AppKit -framework SwiftUI -framework Metal -framework QuartzCore \
  -framework CoreAudio -framework AudioToolbox -framework Accelerate -framework ServiceManagement -framework MediaAccessibility \
  Sources/*.swift -o build/BeatBorder-x86_64
lipo -create "$APP/Contents/MacOS/BeatBorder" build/BeatBorder-x86_64 -output build/BeatBorder-universal
mv build/BeatBorder-universal "$APP/Contents/MacOS/BeatBorder"
codesign --force --sign - --identifier local.beatborder.app "$APP"

rm -rf dist && mkdir -p dist/BeatBorder
cp -R "$APP" dist/BeatBorder/
cat > "dist/BeatBorder/How to open BeatBorder.txt" <<'NOTE'
BeatBorder: a neon glow around your screen that follows the album colors and the beat of whatever
you play in Spotify or Apple Music.

Needs: macOS 26 (Tahoe) or newer, and the Spotify desktop app or Apple Music.

1. Drag BeatBorder.app into your Applications folder.
2. Open it. macOS will say it can't check it for malware, because it isn't from the App Store or a
   paid Apple developer account. Click Done, then open System Settings > Privacy & Security, scroll
   down, and click "Open Anyway" next to BeatBorder. Confirm once more. You only do this once.
3. The welcome window asks for two permissions: reading your music app (for the song and album
   colors) and System Audio Recording (BeatBorder listens to Spotify and Apple Music only, to find the
   beat; nothing is saved).
4. Click the screen icon in the menu bar to turn the light on or off. Right-click it for settings.
   You can keep it in the Dock too and click it there to toggle.
NOTE
ditto -c -k --norsrc --noextattr --keepParent dist/BeatBorder dist/BeatBorder.zip
echo "Created dist/BeatBorder.zip"
