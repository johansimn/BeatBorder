#!/bin/zsh
# Renders the Mac's Settings, Welcome and Mini Player windows to PNGs (light and dark) for comparing
# the ports' windows. Builds from a copy of Sources with the views made file-visible; nothing is
# shown on screen. Usage: tools/parity/macui.sh [outdir]
set -euo pipefail
cd "${0:A:h}/../.."
OUT=${1:-/tmp/beatborder-macui}
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
[[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]] && SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
rm -rf build/macui-src && mkdir -p build/macui-src
for f in Sources/*.swift; do
  [[ ${f:t} == main.swift ]] && continue
  # Liquid Glass and materials don't draw into an offscreen bitmap: stand in a flat dark-glass fill.
  sed -E -e 's/content\.glassEffect\(\.regular\.tint\(accent\.opacity\(0\.18\)\), in: (RoundedRectangle\(cornerRadius: 22, style: \.continuous\))\)/content.background(Color(white: 0.13).opacity(0.86), in: \1)/' \
    -e 's/^private struct (SettingsView|WelcomeView|MiniPlayerView|LabeledSlider|Swatch|StepRow|MiniPlayerChrome)/struct \1/' "$f" > "build/macui-src/${f:t}"
done
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -module-cache-path build/ModuleCache \
  -framework AppKit -framework SwiftUI -framework Metal -framework QuartzCore \
  -framework CoreAudio -framework AudioToolbox -framework Accelerate -framework ServiceManagement \
  -framework MediaAccessibility \
  build/macui-src/*.swift tools/parity/macui/main.swift -o build/macui
build/macui "$OUT"
