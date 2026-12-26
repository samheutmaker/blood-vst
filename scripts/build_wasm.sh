#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.blood/bin:/opt/homebrew/opt/lld/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ -z "${BLOOD_WASM_LD:-}" ]; then
    if [ -x "/opt/homebrew/opt/lld/bin/wasm-ld" ]; then
        export BLOOD_WASM_LD="/opt/homebrew/opt/lld/bin/wasm-ld"
    elif command -v wasm-ld >/dev/null 2>&1; then
        export BLOOD_WASM_LD="$(command -v wasm-ld)"
    else
        echo "error: wasm-ld not found. Install via: brew install lld" >&2
        exit 1
    fi
fi

echo "==> Building Blood WASM32 SIMD128 module (alterboy_wasm)..."
blood build alterboy_wasm --target wasm32-unknown-unknown --emit cdylib -o web/little_blood_boy.wasm
ls -lh web/little_blood_boy.wasm

echo "==> Verifying WASM DSP & telemetry..."
if command -v bun >/dev/null 2>&1; then
    bun tests/test_wasm.mjs web/little_blood_boy.wasm
else
    node tests/test_wasm.mjs web/little_blood_boy.wasm
fi