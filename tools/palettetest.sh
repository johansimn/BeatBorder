#!/bin/zsh
# Palette regression tests: color styles, True Whites & Blacks, and exact neutral presets.
set -euo pipefail
cd "${0:A:h}/.."
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
[[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]] && SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
mkdir -p build
swiftc -swift-version 5 -parse-as-library -sdk "$SDK" -target arm64-apple-macos26.0 \
  -module-cache-path "${MODULE_CACHE:-build/ModuleCache}" \
  -framework AppKit \
  Sources/ColorScience.swift Sources/Settings.swift Sources/Palette.swift \
  tools/palettetest/main.swift -o build/palettetest
build/palettetest
