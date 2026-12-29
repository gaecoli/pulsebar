#!/bin/bash
set -euo pipefail

VERSION="${PULSEBAR_VERSION:-1.0.2}"
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
APP="$DIR/build/PulseBar.app"
BIN="$APP/Contents/MacOS/PulseBar"
DAEMON="$APP/Contents/MacOS/pulsebar-daemon"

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
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>PulseBar reads connected Bluetooth peripheral battery levels on demand when you open the Devices tab.</string>
</dict>
</plist>
EOF

# 1. Build bundled pure-Go telemetry daemon (CGO_ENABLED=0, arm64)
(cd "$ROOT" && CGO_ENABLED=0 GOARCH=arm64 GOOS=darwin go build -trimpath -ldflags="-s -w" -o "$DAEMON" ./cmd/exporter)

# 2. Bundle Chrome AI Shield extension inside app resources
if [ -d "$ROOT/chrome-ext" ]; then
  rm -rf "$APP/Contents/Resources/chrome-ext"
  cp -R "$ROOT/chrome-ext" "$APP/Contents/Resources/chrome-ext"
fi

# 3. Generate macOS squircle AppIcon.icns + Retina MenuBarIcon@2x.png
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

# 4. Compile native SwiftUI Liquid Glass app (layered Sources/**/*.swift)
SWIFT_SOURCES=()
while IFS= read -r f; do
  SWIFT_SOURCES+=("$f")
done < <(find "$DIR/Sources" -name '*.swift' | sort)

swiftc -O -whole-module-optimization \
  -parse-as-library \
  -target arm64-apple-macos14.0 \
  -framework Carbon \
  -framework IOKit \
  -framework CoreAudio \
  -framework IOBluetooth \
  -framework Network \
  -framework CryptoKit \
  "${SWIFT_SOURCES[@]}" \
  -o "$BIN"

# 5. Ad-hoc sign bundle cleanly so macOS Gatekeeper/LaunchServices recognize it consistently
codesign --force --deep --sign - "$APP" 2>/dev/null || true

echo "Built: $APP (UI $(du -sh "$BIN" | awk '{print $1}'), Daemon $(du -sh "$DAEMON" | awk '{print $1}'))"
