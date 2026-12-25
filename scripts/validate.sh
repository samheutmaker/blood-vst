#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.blood/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> [1/5] blood check"
blood check

echo "==> [2/5] blood test (all workspace packages + @budget RT zero-alloc gate)"
blood test

echo "==> [3/5] Building & installing .vst3 and .component"
./scripts/build.sh
./scripts/install.sh

echo "==> [4/5] Running C VST3 Host Validator against installed LittleBloodBoy.vst3"
clang -O2 -Wall -Wextra tests/vst3_host_harness.c -lm -o build/vst3_host_harness
./build/vst3_host_harness "$HOME/Library/Audio/Plug-Ins/VST3/LittleBloodBoy.vst3/Contents/MacOS/LittleBloodBoy"

echo "==> [5/5] Running Apple auval against installed LittleBloodBoy.component (aufx + aumf)"
auval -v aufx LBBf BldA
auval -v aumf LBBm BldA

echo ""
echo "ALL VALIDATION CHECKS PASSED!"