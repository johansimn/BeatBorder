#!/bin/zsh
# Renders the parity frame specs through the Mac's Metal shader and each port's renderer, then
# diffs every port against the Mac. Usage: tools/parity/run.sh [outdir] [port ...]
#   ports: windows (needs the .NET 8 SDK), linux (needs Pillow + numpy), flutter (needs Flutter)
# Fails when a frame's mean error exceeds 2 steps or its 99th percentile exceeds 6 steps (8-bit).
set -euo pipefail
cd "${0:A:h}/../.."
OUT=${1:-/tmp/beatborder-parity}
shift $(( $# > 0 ? 1 : 0 ))
PORTS=(${@:-windows linux})
PY=${PYTHON:-python3}
mkdir -p "$OUT" build
"$PY" tools/parity/frames.py "$OUT/frames.json"
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
[[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]] && SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
sed -n '/^struct GlowUniforms {/,/^}/p' Sources/Overlay.swift > build/ParityUniforms.swift
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -module-cache-path build/ModuleCache \
  Sources/Shader.swift build/ParityUniforms.swift tools/parity/macrender/main.swift -framework Metal -o build/macrender
build/macrender "$OUT/frames.json" "$OUT/mac"
for p in $PORTS; do
  case $p in
    windows) ${DOTNET:-dotnet} run --project windows/tests/BeatBorder.ParityTests.csproj -c Release -- render "$OUT/frames.json" "$OUT/windows" ;;
    linux) "$PY" tools/parity/linux_render.py "$OUT/frames.json" "$OUT/linux" ;;
    flutter) (abs=${OUT:A}; cd mobile && ${FLUTTER:-flutter} test test/parity_render_test.dart --dart-define=PARITY_FRAMES="$abs/frames.json" --dart-define=PARITY_OUT="$abs/flutter") ;;
    *) echo "unknown port $p"; exit 2 ;;
  esac
done
"$PY" tools/parity/compare.py "$OUT" $PORTS --sheets "$OUT/sheets" --max-mean 2 --max-p99 6
