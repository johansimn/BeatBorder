#!/bin/zsh
# Compiles the Metal shader source offline; catches shader errors without launching the app.
set -euo pipefail
cd "${0:A:h}/.."
SDK=$(xcrun --show-sdk-path 2>/dev/null || echo /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk)
[[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk ]] && SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk
mkdir -p build
sed -n '/^struct GlowUniforms {/,/^}/p' Sources/Overlay.swift > build/ShaderCheckUniforms.swift
swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos26.0 -module-cache-path build/ModuleCache \
  Sources/Shader.swift build/ShaderCheckUniforms.swift tools/shadercheck/*.swift -framework Metal -o build/shadercheck
build/shadercheck
