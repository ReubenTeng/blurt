#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
build_dir=$(swift build -c release --show-bin-path)
mkdir -p dist
scratch=$(mktemp -d "$PWD/dist/.bundle.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Blurt.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$scratch/Blurt.iconset"
cp "$build_dir/Blurt" "$contents/MacOS/Blurt"

# Embed binary frameworks (llama.cpp) and point the executable at Contents/Frameworks.
mkdir -p "$contents/Frameworks"
for framework in "$build_dir"/*.framework; do
    ditto "$framework" "$contents/Frameworks/$(basename "$framework")"
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$contents/MacOS/Blurt" 2>/dev/null || true

sips -s format png assets/blurt-icon.svg --out "$scratch/icon.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$scratch/icon.png" --out "$scratch/Blurt.iconset/icon_${size}x${size}.png" >/dev/null
    doubled=$((size * 2))
    sips -z "$doubled" "$doubled" "$scratch/icon.png" --out "$scratch/Blurt.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$scratch/Blurt.iconset" -o "$contents/Resources/Blurt.icns"

cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.blurt.app</string>
    <key>CFBundleName</key><string>Blurt</string>
    <key>CFBundleExecutable</key><string>Blurt</string>
    <key>CFBundleIconFile</key><string>Blurt.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSAudioCaptureUsageDescription</key><string>Blurt records call audio on this Mac to transcribe your meetings. Audio never leaves your Mac.</string>
    <key>NSMicrophoneUsageDescription</key><string>Blurt uses the microphone to turn your speech into text on this Mac.</string>
</dict>
</plist>
PLIST
cat > "$scratch/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict><key>com.apple.security.device.audio-input</key><true/></dict>
</plist>
PLIST

shopt -s nullglob
for resource in "$build_dir"/*.bundle; do
    name=$(basename "$resource")
    # Note: SwiftPM's Bundle.module looks beside the .app, which breaks signing; app code must not use Bundle.module.
    ditto "$resource" "$contents/Resources/$name"
done

identity=$(security find-identity -v -p codesigning | awk '/"Blurt Dev"$/ && !found { print $2; found=1 }')
for framework in "$contents/Frameworks"/*.framework; do
    codesign --force --sign "${identity:--}" "$framework"
done
codesign --force --sign "${identity:--}" --entitlements "$scratch/entitlements.plist" "$app"
codesign --verify --strict "$app"
if [[ -e dist/Blurt.app ]]; then mv dist/Blurt.app "$scratch/Previous.app"; fi
if ! mv "$app" dist/Blurt.app; then
    if [[ -e "$scratch/Previous.app" ]]; then mv "$scratch/Previous.app" dist/Blurt.app; fi
    exit 1
fi
printf '%s\n' "$PWD/dist/Blurt.app"
