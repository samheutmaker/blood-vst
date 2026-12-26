# blood-vst

A Steinberg **VST3**, macOS **AUv2**, and **WebAssembly (`wasm32` SIMD128)** audio plugin SDK for the [Blood](https://github.com/anomalyco/blood) programming language (`v0.0.20`), complete with **LittleBloodBoy (Model 74)** — an example Soundtoys Little AlterBoy-inspired vocal pitch, formant, quantize, robot, and tube-drive processor that passes Apple `auval`, loads natively in **Logic Pro** and **GarageBand**, and runs live in any browser via Web Audio `AudioWorklet`.

**[Try the Live WASM Demo in Your Browser →](https://samheutmaker.github.io/blood-vst/)**

![LittleBloodBoy Model 74 Analog Studio UI](docs/little-blood-boy-ui.png)

## Install the Blood VST3 Library

Add the packages directly via Blood's built-in Git package manager:

```sh
# Pure-Blood VST3 SDK (zero capabilities, zero FFI required):
blood pkg add github:samheutmaker/blood-vst@v0.3.0 --path=packages/vst3

# Raw VST3 COM ABI + host COM trampolines (opt-in FFI):
blood pkg add github:samheutmaker/blood-vst@v0.3.0 --path=packages/vst3_sys --allow-ffi

blood pkg lock
```

## Repository Structure

Capability boundaries isolate all `ffi` / `std.Unsafe` code cleanly:

```text
├── packages/
│   ├── vst3_sys/                  # Layer 1 (FFI): @repr(C) VST3 ABI structs, 18 Steinberg IIDs, UTF-16 helpers, host COM trampolines
│   └── vst3/                      # Layer 2 (Pure Blood, zero FFI/Unsafe): Plugin trait, ParamSpec, lock-free ParamStore, binary State
├── examples/
│   └── little-blood-boy/
│       ├── dsp/                   # Pure-Blood LittleBloodBoy DSP engine (zero FFI; reuses Blood pkg/audio primitives)
│       ├── plugin/                # Blood C-ABI bridge (`std.hot` handles) + macOS VST3 / AUv2 (`aufx` + `aumf`) / Model 74 Cocoa UI
│       └── wasm/                  # Zero-import wasm32-unknown-unknown SIMD128 exports (75 KB .wasm)
├── web/                           # Zero-build Web Audio AudioWorklet + Model 74 browser studio (deployed to GitHub Pages)
├── scripts/
│   ├── build.sh                   # Builds Blood staticlib, LittleBloodBoy.vst3, and LittleBloodBoy.component
│   ├── build_wasm.sh              # Builds web/little_blood_boy.wasm (wasm32 SIMD128) & verifies DSP in Bun/Node
│   ├── install.sh                 # Installs into ~/Library/Audio/Plug-Ins/{VST3,Components}, codesigns, refreshes AU cache
│   └── validate.sh                # Full 6-stage gate: blood check, blood test, VST3 harness, Apple auval (aufx+aumf), WASM test
└── tests/
    ├── vst3_host_harness.c        # Standalone C VST3 host validator (dlopen, COM vtables, IBStream, IEventList, in-place DSP)
    ├── live_au_host.m             # Standalone macOS live AUv2 desktop host (AUGraph + Model 74 Cocoa UI)
    ├── render_ui_snapshot.m       # Renders live audio-driven AUv2 Cocoa UI to PNG
    └── test_wasm.mjs              # WebAssembly DSP & telemetry test harness
```

## Build, Install & Validate

### macOS Native (VST3 + AUv2 for Logic Pro & GarageBand)
Requires Blood `0.0.20+` (`~/.blood/bin/blood`) and Apple Clang (`xcode-select --install`).

```sh
./scripts/build.sh      # Build LittleBloodBoy.vst3 & LittleBloodBoy.component
./scripts/install.sh    # Install to ~/Library/Audio/Plug-Ins/{VST3,Components} & codesign
./scripts/validate.sh   # Run full Blood + VST3 + AUv2 + WASM validation suite
```

### WebAssembly (`wasm32-unknown-unknown` + SIMD128)
Requires `wasm-ld` (`brew install lld`).

```sh
./scripts/build_wasm.sh                # Compiles alterboy_wasm -> web/little_blood_boy.wasm (75 KB)
python3 -m http.server 8742 -d web     # Open http://localhost:8742 in Chrome/Safari
```

## Using in Logic Pro & GarageBand

`LittleBloodBoy.component` registers **two** Apple-validated AUv2 plugins sharing the same Blood DSP engine and 60 fps Model 74 Cocoa UI:

1. **Audio / Vocal Tracks (`aufx`):** `Audio Units -> BloodAudio -> LittleBloodBoy` — insert directly on any mono or stereo channel strip.
2. **MIDI-Controlled Robot (`aumf`):** Create a Software Instrument track, choose `AU MIDI-Controlled Effects -> BloodAudio -> LittleBloodBoy (MIDI)`, route vocals into Side Chain, set Mode to **ROBOT**, and play melodies over MIDI.

## License

MIT