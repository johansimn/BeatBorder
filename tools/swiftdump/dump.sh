#!/bin/zsh
# Regenerates the Flutter port's test fixtures (mobile/test/fixtures) by running the Mac app's own
# Swift sources (Settings, ColorScience, Palette, BeatDetector, BeatState, LightEngine, Theme,
# Updater) headless on scripted inputs, and renders small glow frames with the Mac's Metal shader
# (tools/parity/macrender) for the Flutter shader test. Usage: tools/swiftdump/dump.sh [outdir] [part ...]
#   parts: settings color theme palette beat light glow (default: all)
set -euo pipefail
cd "${0:A:h}/../.."
OUT=${1:-mobile/test/fixtures}
shift $(( $# > 0 ? 1 : 0 ))
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
[[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]] && SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
mkdir -p build "$OUT"
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -module-cache-path build/ModuleCache \
  -framework AppKit -framework AudioToolbox -framework Accelerate -framework MediaAccessibility \
  Sources/ColorScience.swift Sources/Settings.swift Sources/Palette.swift Sources/BeatState.swift \
  Sources/BeatDetector.swift Sources/LightEngine.swift Sources/Theme.swift Sources/Updater.swift Sources/Log.swift \
  tools/beatbench/Synth.swift tools/swiftdump/*.swift -o build/swiftdump
PARTS=(${@:-settings color theme palette beat light glow})
CORE=(${PARTS:#glow})
(( ${#CORE} )) && build/swiftdump "$OUT" tools/render4k/assets/album.jpg $CORE
if (( ${PARTS[(Ie)glow]} )); then
  sed -n '/^struct GlowUniforms {/,/^}/p' Sources/Overlay.swift > build/ParityUniforms.swift
  swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -module-cache-path build/ModuleCache \
    Sources/Shader.swift build/ParityUniforms.swift tools/parity/macrender/main.swift -framework Metal -o build/macrender
  mkdir -p "$OUT/glow"
  ${PYTHON:-python3} tools/swiftdump/glow_frames.py "$OUT/glow/frames.json"
  build/macrender "$OUT/glow/frames.json" "$OUT/glow"
fi
