#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.blood/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
NATIVE="$ROOT/examples/little-blood-boy/plugin/native"

mkdir -p "$BUILD"

echo "==> [1/4] Building Blood staticlib + C header (alterboy_plugin)..."
(cd "$ROOT" && blood build alterboy_plugin --emit staticlib --emit-header "$BUILD/lbb_blood.h" -o "$BUILD/libalterboy_plugin.a")

echo "==> [2/4] Building LittleBloodBoy.vst3 (macOS arm64 Mach-O bundle)..."
VST3="$BUILD/LittleBloodBoy.vst3"
rm -rf "$VST3"
mkdir -p "$VST3/Contents/MacOS" "$VST3/Contents/Resources"

clang -bundle -arch arm64 -O2 -Wall -Wextra -fobjc-arc \
    -I"$BUILD" -I"$NATIVE" \
    "$NATIVE/vst3_entry.c" \
    "$NATIVE/ui_cocoa.m" \
    "$BUILD/libalterboy_plugin.a" \
    -framework AppKit -framework CoreFoundation -framework AudioToolbox -framework AudioUnit \
    -lm -lpthread \
    -o "$VST3/Contents/MacOS/LittleBloodBoy"

printf 'BNDL????' > "$VST3/Contents/PkgInfo"
cat > "$VST3/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>English</string>
    <key>CFBundleExecutable</key>
    <string>LittleBloodBoy</string>
    <key>CFBundleIdentifier</key>
    <string>dev.blood-lang.audio.littlebloodboy.vst3</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LittleBloodBoy</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleSignature</key>
    <string>????</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$VST3"

echo "==> [3/4] Building LittleBloodBoy.component (macOS arm64 AUv2: aufx + aumf)..."
AU="$BUILD/LittleBloodBoy.component"
rm -rf "$AU"
mkdir -p "$AU/Contents/MacOS" "$AU/Contents/Resources"

clang -bundle -arch arm64 -O2 -Wall -Wextra -fobjc-arc \
    -I"$BUILD" -I"$NATIVE" \
    "$NATIVE/au_entry.c" \
    "$NATIVE/ui_cocoa.m" \
    "$BUILD/libalterboy_plugin.a" \
    -framework AudioToolbox -framework AudioUnit -framework CoreFoundation -framework AppKit \
    -lm -lpthread \
    -o "$AU/Contents/MacOS/LittleBloodBoy"

printf 'BNDL????' > "$AU/Contents/PkgInfo"
cat > "$AU/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>English</string>
    <key>CFBundleExecutable</key>
    <string>LittleBloodBoy</string>
    <key>CFBundleIdentifier</key>
    <string>dev.blood-lang.audio.littlebloodboy.au</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LittleBloodBoy</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleSignature</key>
    <string>????</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
    <key>AudioComponents</key>
    <array>
        <dict>
            <key>type</key>
            <string>aufx</string>
            <key>subtype</key>
            <string>LBBf</string>
            <key>manufacturer</key>
            <string>BldA</string>
            <key>name</key>
            <string>BloodAudio: LittleBloodBoy</string>
            <key>description</key>
            <string>Blood Vocal Pitch, Formant and Tube Drive Effect</string>
            <key>version</key>
            <integer>65536</integer>
            <key>factoryFunction</key>
            <string>LittleBloodBoyAUFactory</string>
            <key>sandboxSafe</key>
            <true/>
        </dict>
        <dict>
            <key>type</key>
            <string>aumf</string>
            <key>subtype</key>
            <string>LBBm</string>
            <key>manufacturer</key>
            <string>BldA</string>
            <key>name</key>
            <string>BloodAudio: LittleBloodBoy (MIDI)</string>
            <key>description</key>
            <string>Blood MIDI-Controlled Vocal Pitch, Formant and Robot Effect</string>
            <key>version</key>
            <integer>65536</integer>
            <key>factoryFunction</key>
            <string>LittleBloodBoyAUMidiFactory</string>
            <key>sandboxSafe</key>
            <true/>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$AU"

echo "==> [4/4] Verifying exported bundle symbols..."
echo "  VST3 symbols:"
nm -gU "$VST3/Contents/MacOS/LittleBloodBoy" | grep -E "GetPluginFactory|bundleEntry|bundleExit"
echo "  AUv2 symbols:"
nm -gU "$AU/Contents/MacOS/LittleBloodBoy" | grep -E "LittleBloodBoyAU"
echo "==> Done! Artifacts in $BUILD"