#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"

VST3_DIR="$HOME/Library/Audio/Plug-Ins/VST3"
AU_DIR="$HOME/Library/Audio/Plug-Ins/Components"

mkdir -p "$VST3_DIR" "$AU_DIR"

rm -rf "$VST3_DIR/LittleBloodBoy.vst3" "$AU_DIR/LittleBloodBoy.component"
cp -R "$BUILD/LittleBloodBoy.vst3" "$VST3_DIR/"
cp -R "$BUILD/LittleBloodBoy.component" "$AU_DIR/"

codesign --force --deep --sign - "$VST3_DIR/LittleBloodBoy.vst3"
codesign --force --deep --sign - "$AU_DIR/LittleBloodBoy.component"

killall -9 AudioComponentRegistrar 2>/dev/null || true

echo "Installed:"
echo "  VST3: $VST3_DIR/LittleBloodBoy.vst3"
echo "  AUv2: $AU_DIR/LittleBloodBoy.component"