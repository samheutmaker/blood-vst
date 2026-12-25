# blood-vst

A Steinberg **VST3** (and macOS **AUv2**) audio plugin library for the [Blood](https://github.com/anomalyco/blood) programming language (`v0.0.20`), complete with **LittleBloodBoy** — an example Soundtoys Little AlterBoy-inspired vocal pitch, formant, quantize, robot, and tube-drive plugin that passes Apple `auval` and loads natively in **Logic Pro** and **GarageBand** on Apple Silicon macOS.

![LittleBloodBoy Vintage Cocoa UI](docs/little-blood-boy-ui.png)

## Install the Blood VST3 Library

Add the packages directly via Blood's built-in Git package manager:

```sh
# Pure-Blood VST3 SDK (zero capabilities, zero FFI required):
blood pkg add github:samheutmaker/blood-vst@v0.1.0 --path=packages/vst3

# Raw VST3 COM ABI + host COM trampolines (opt-in FFI):
blood pkg add github:samheutmaker/blood-vst@v0.1.0 --path=packages/vst3_sys --allow-ffi

blood pkg lock
```

## Repository Structure

Capability boundaries isolate all `ffi` / `std.Unsafe` code to the lowest layer:

```text
├── packages/
│   ├── vst3_sys/                  # Layer 1 (FFI): @repr(C) VST3 ABI structs, 18 Steinberg IIDs, UTF-16 helpers, host COM trampolines
│   └── vst3/                      # Layer 2 (Pure Blood, zero FFI/Unsafe): Plugin trait, ParamSpec, lock-free ParamStore, binary State
├── examples/
│   └── little-blood-boy/
│       ├── dsp/                   # Pure-Blood LittleBloodBoy DSP engine (zero FFI; reuses Blood pkg/audio primitives)
│       └── plugin/                # Blood C-ABI bridge (`std.hot` handles) + macOS VST3 / AUv2 (`aufx` + `aumf`) / Vintage Cocoa UI
├── scripts/
│   ├── build.sh                   # Builds Blood staticlib, LittleBloodBoy.vst3, and LittleBloodBoy.component
│   ├── install.sh                 # Installs into ~/Library/Audio/Plug-Ins/{VST3,Components}, codesigns, refreshes AU cache
│   └── validate.sh                # Runs blood check, blood test, C VST3 host validator, and Apple auval (aufx + aumf)
└── tests/
    ├── vst3_host_harness.c        # Standalone C VST3 host validator (dlopen, COM vtables, IBStream, IEventList, in-place DSP)
    └── render_ui_snapshot.m       # Renders the AUv2 AUCocoaUIBase NSView to PNG via AudioToolbox
```

## LittleBloodBoy Example Plugin

### Real-Time DSP Architecture (`examples/little-blood-boy/dsp`)
- Strictly effect-free (`needs {}`, `fails {}`) and verified in `blood test` under Blood's `@budget(max_heap_allocs: 0, max_buffer_copies: 0)` gate.
- **Pitch & Formant:** Dual-mono streaming STFT Phase Vocoder (`N = 2048`, 75% overlap, Laroche-Dolson identity phase locking) + liftered real cepstrum independent formant shifting.
- **Modes:** `Transpose` (-12..+12 st), `Quantize` (real-time mono-summed `audio.YinDetector` chromatic snap), and `Robot` (pitch-locked monotone / MIDI vocoder).
- **Drive & Mix:** 2× oversampled HIIR halfband asymmetric tube saturation (`audio.TapeSaturator`) + exact 2048-sample latency-compensated dry/wet crossfade.

### Build, Install & Validate (macOS arm64)

Requires Blood `0.0.20+` (`~/.blood/bin/blood`) and Apple Clang (`xcode-select --install`).

```sh
./scripts/build.sh      # Build LittleBloodBoy.vst3 & LittleBloodBoy.component into ./build/
./scripts/install.sh    # Install to ~/Library/Audio/Plug-Ins/{VST3,Components} & codesign
./scripts/validate.sh   # Run full Blood + VST3 + Apple auval validation suite
```

### Loading in Logic Pro & GarageBand

Logic Pro and GarageBand load Audio Units (`.component`) natively rather than `.vst3`. `LittleBloodBoy.component` registers **two** Apple-validated AUv2 plugins sharing the same Blood DSP engine and custom Cocoa faceplate:

1. **Audio / Vocal Tracks (`aufx`):** `Audio Units -> BloodAudio -> LittleBloodBoy` — drop directly onto any mono or stereo audio channel strip.
2. **MIDI-Controlled Robot (`aumf`):** Create a Software Instrument track, pick `AU MIDI-Controlled Effects -> BloodAudio -> LittleBloodBoy (MIDI)`, route vocals into Side Chain, set Mode to **ROBOT**, and play melodies over MIDI.

For VST3 hosts (Reaper, Ableton Live, Cubase, Bitwig, Studio One), use `~/Library/Audio/Plug-Ins/VST3/LittleBloodBoy.vst3`.

## License

MIT