#!/bin/zsh
# Offline 4K media renderer for BeatBorder (real Metal glow shader over a realistic desktop scene):
#   tools/render4k.sh images /tmp/beat-media
#   tools/render4k.sh stills /tmp/beat-media
#   tools/render4k.sh diagrams /tmp/beat-media
#   tools/render4k.sh video hero /tmp/BeatBorder-Hero-4K60.mp4 26 60
#   tools/render4k.sh bench
set -euo pipefail
cd "${0:A:h}/.."
BIN=${RENDER4K_BIN:-build/render4k}
mkdir -p "${BIN:h}"
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 \
  -module-cache-path build/ModuleCache \
  -framework AppKit -framework SwiftUI -framework Metal -framework QuartzCore \
  -framework AVFoundation -framework CoreMedia -framework CoreVideo \
  Sources/Shader.swift tools/render4k/main.swift -o "$BIN"
"$BIN" "$@"
