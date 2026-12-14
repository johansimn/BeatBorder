#!/bin/zsh
# Offline beat-sync bench: runs the app's real BeatDetector and LightEngine on synthetic songs and
# Apple Loops (no audio permission needed). `./beatbench.sh check` fails on regressions.
#   ./beatbench.sh [synth|check|scenarios|latency|intro|loops|e2e|flash|idle|wake|cpu] [-quality extreme] [-mode musicSync]
set -euo pipefail
cd "${0:A:h}"
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
[[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]] && SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
mkdir -p build
BIN=build/beatbench
SRC=(tools/beatbench/*.swift Sources/BeatState.swift Sources/BeatDetector.swift Sources/LightEngine.swift
     Sources/Settings.swift Sources/ColorScience.swift Sources/Palette.swift Sources/Log.swift)
if [[ ! -x $BIN || -n $(find $SRC -newer $BIN 2>/dev/null) ]]; then
  swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -module-cache-path build/ModuleCache \
    -framework AppKit -framework AudioToolbox -framework Accelerate -framework MediaAccessibility \
    $SRC -o $BIN
fi
exec $BIN "$@"
