#!/bin/bash
# Draws the app icon (FlamingoArt.swift) into Resources/AppIcon.icns.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build.noindex
swiftc -O Sources/ContextLens/FlamingoArt.swift Scripts/make-icon/main.swift -o build.noindex/make-icon
build.noindex/make-icon
