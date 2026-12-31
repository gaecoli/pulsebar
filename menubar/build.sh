#!/bin/bash
set -euo pipefail

VERSION="${PULSEBAR_VERSION:-2.2.11}"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
APP="$DIR/build/PulseBar.app"
BIN="$APP/Contents/MacOS/PulseBar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>PulseBar</string>
  <key>CFBundleIdentifier</key>
  <string>dev.gaecoli.pulsebar</string>
  <key>CFBundleName</key>
  <string>PulseBar</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>LSUIElement</key>
  <true/>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
</dict>
</plist>
EOF

# 1. Bundle Chrome AI Shield extension inside app resources
if [ -d "$ROOT/chrome-ext" ]; then
  cp -R "$ROOT/chrome-ext" "$APP/Contents/Resources/chrome-ext"
fi

# 2. Generate macOS squircle AppIcon.icns + Retina MenuBarIcon@2x.png
ICONSET="$DIR/build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swift "$DIR/gen_icon.swift" \
  "$DIR/assets/app_icon.jpg" \
  "$DIR/assets/menubar_eagle.jpg" \
  "$ICONSET" \
  "$APP/Contents/Resources/MenuBarIcon@2x.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# 3. Compile Pure-Swift Micro-Host (`PulseBar`, zero SwiftUI) + On-Demand UI/CLI (`PulseBarUI`)
UIBIN="$APP/Contents/MacOS/PulseBarUI"
SWIFT_SOURCES=()
while IFS= read -r f; do
  SWIFT_SOURCES+=("$f")
done < <(find "$DIR/Sources" -name '*.swift' | sort)

compile_host_arch() {
  local arch="$1"
  local out="$2"
  swiftc -O -whole-module-optimization \
    -parse-as-library \
    -target "${arch}-apple-macos14.0" \
    -Xlinker -dead_strip \
    -Xlinker -dead_strip_dylibs \
    -framework AppKit \
    -framework Carbon \
    -framework IOKit \
    -framework ServiceManagement \
    "$DIR/Host/HostMain.swift" \
    -o "$out"
}

compile_ui_arch() {
  local arch="$1"
  local out="$2"
  swiftc -O -whole-module-optimization \
    -parse-as-library \
    -target "${arch}-apple-macos14.0" \
    -Xlinker -dead_strip \
    -Xlinker -dead_strip_dylibs \
    -lsqlite3 \
    -framework Carbon \
    -framework IOKit \
    -framework CoreAudio \
    -framework ServiceManagement \
    "${SWIFT_SOURCES[@]}" \
    -o "$out"
}

if [ "${PULSEBAR_UNIVERSAL:-0}" = "1" ]; then
  compile_host_arch "arm64" "$BIN.arm64"
  compile_host_arch "x86_64" "$BIN.x86_64"
  lipo -create "$BIN.arm64" "$BIN.x86_64" -output "$BIN"
  rm -f "$BIN.arm64" "$BIN.x86_64"

  compile_ui_arch "arm64" "$UIBIN.arm64"
  compile_ui_arch "x86_64" "$UIBIN.x86_64"
  lipo -create "$UIBIN.arm64" "$UIBIN.x86_64" -output "$UIBIN"
  rm -f "$UIBIN.arm64" "$UIBIN.x86_64"
else
  compile_host_arch "arm64" "$BIN"
  compile_ui_arch "arm64" "$UIBIN"
fi

strip -x "$BIN" "$UIBIN" 2>/dev/null || true

# 4. Inside-out code signing (preserves `dev.gaecoli.pulsebar` identifier on PulseBarUI and TCC grants across rebuilds)
SIGN_ID="${PULSEBAR_CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | sed -nE 's/.*"((Developer ID Application|Apple Development|PulseBar Local Dev)[^"]*)".*/\1/p' | head -n 1 || true)
fi
if [ -n "$SIGN_ID" ]; then
  codesign --force --sign "$SIGN_ID" --identifier "dev.gaecoli.pulsebar" "$UIBIN" 2>/dev/null || codesign --force --sign - --identifier "dev.gaecoli.pulsebar" "$UIBIN" 2>/dev/null || true
  codesign --force --sign "$SIGN_ID" "$APP" 2>/dev/null || codesign --force --sign - "$APP" 2>/dev/null || true
  echo "Signed with identity: $SIGN_ID"
else
  codesign --force --sign - --identifier "dev.gaecoli.pulsebar" "$UIBIN" 2>/dev/null || true
  codesign --force --sign - "$APP" 2>/dev/null || true
fi

echo "Built Native App: $APP (Host $(du -sh "$BIN" | awk '{print $1}'), UI $(du -sh "$UIBIN" | awk '{print $1}'), Total Bundle $(du -sh "$APP" | awk '{print $1}'))"
