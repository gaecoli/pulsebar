#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
DEFAULT_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null || echo "2.2.21")"
VERSION="${PULSEBAR_VERSION:-$DEFAULT_VERSION}"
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

# 1. Bundle Chrome AI Shield extension + official AI provider icons inside app resources
if [ -d "$ROOT/chrome-ext" ]; then
  cp -R "$ROOT/chrome-ext" "$APP/Contents/Resources/chrome-ext"
fi
if [ -d "$DIR/assets/providers" ]; then
  cp -R "$DIR/assets/providers" "$APP/Contents/Resources/providers"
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

# 3. Compile 100% Pure-Swift Single-Binary App (Host + On-Demand Self-Spawned UI Worker + Headless CLI)
SWIFT_SOURCES=()
while IFS= read -r f; do
  SWIFT_SOURCES+=("$f")
done < <(find "$DIR/Sources" -name '*.swift' | sort)

compile_arch() {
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
  compile_arch "arm64" "$BIN.arm64"
  compile_arch "x86_64" "$BIN.x86_64"
  lipo -create "$BIN.arm64" "$BIN.x86_64" -output "$BIN"
  rm -f "$BIN.arm64" "$BIN.x86_64"
else
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = "1" ]; then
    HOST_ARCH="arm64"
  else
    HOST_ARCH="$(uname -m)"
  fi
  case "$HOST_ARCH" in
    arm64|x86_64) compile_arch "$HOST_ARCH" "$BIN" ;;
    *) echo "Unsupported macOS architecture: $HOST_ARCH" >&2; exit 1 ;;
  esac
fi

strip -x "$BIN" 2>/dev/null || true

# 4. Sign with a stable certificate when available (preserves macOS TCC permissions across rebuilds), else ad-hoc
SIGN_ID="${PULSEBAR_CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | sed -nE 's/.*"((Developer ID Application|Apple Development|PulseBar Local Dev)[^"]*)".*/\1/p' | head -n 1 || true)
fi
if [ -n "$SIGN_ID" ]; then
  # Sign with a stable Designated Requirement (identifier + certificate leaf hash, NO cdhash!)
  # so macOS TCC Full Disk Access persists permanently across all rebuilds, upgrades & reboots.
  codesign --force --deep --sign "$SIGN_ID" "$APP"
  echo "Signed with stable identity: $SIGN_ID"
else
  codesign --force --deep --sign - "$APP" 2>/dev/null || true
  echo "Note: ad-hoc signed (run 'make setup-signing' once to keep Full Disk Access across rebuilds)"
fi

echo "Built Single-Binary Native App: $APP (Binary $(du -sh "$BIN" | awk '{print $1}'), Total Bundle $(du -sh "$APP" | awk '{print $1}'))"
