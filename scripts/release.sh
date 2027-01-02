#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null || true)"
VERSION="${1:-${PULSEBAR_VERSION:-$DEFAULT_VERSION}}"
if [ -z "$VERSION" ]; then
  echo "ERROR: Missing version (pass as arg or set VERSION file)" >&2
  exit 1
fi
DIST="$ROOT/dist"
APP="$ROOT/menubar/build/PulseBar.app"

rm -rf "$DIST"
mkdir -p "$DIST"

echo "==> Building Pure-Swift Single-Binary PulseBar.app v${VERSION}..."
chmod +x "$ROOT/menubar/build.sh"
PULSEBAR_VERSION="${VERSION}" PULSEBAR_UNIVERSAL=1 "$ROOT/menubar/build.sh"

echo "==> Smoke-testing built-in headless CLI..."
"$APP/Contents/MacOS/PulseBar" help >/dev/null

# 1. Create clean drag-to-Applications DMG
STAGE="$DIST/dmg-stage"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/PulseBar.app"
ln -s /Applications "$STAGE/Applications"
DMG="$DIST/PulseBar-v${VERSION}-universal.dmg"
hdiutil create -volname "PulseBar" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

# 2. Create Homebrew Cask zip archive
ZIP="$DIST/PulseBar-v${VERSION}-universal.zip"
(cd "$ROOT/menubar/build" && ditto -c -k --sequesterRsrc --keepParent PulseBar.app "$ZIP")

# Existing installations use these names for auto-update. Both aliases contain
# the same universal binaries and have the same hashes as the canonical assets.
cp "$DMG" "$DIST/PulseBar-v${VERSION}-arm64.dmg"
cp "$ZIP" "$DIST/PulseBar-v${VERSION}-arm64.zip"

DMG_SHA=$(shasum -a 256 "$DMG" | awk '{print $1}')
ZIP_SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')

# 3. Update Homebrew Cask formula with exact version & SHA256 (single binary target!)
mkdir -p "$ROOT/Casks"
cat > "$ROOT/Casks/pulsebar.rb" <<EOF
cask "pulsebar" do
  version "${VERSION}"
  sha256 "${ZIP_SHA}"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-universal.zip"
  name "PulseBar"
  desc "Tiny single-process macOS monitor: SoC telemetry, AI token ledger & Soft-KVM"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on macos: :sonoma

  app "PulseBar.app"
  binary "#{appdir}/PulseBar.app/Contents/MacOS/PulseBar", target: "pulsebar"

  zap trash: [
    "~/.cache/pulsebar",
    "~/Library/Caches/PulseBar",
  ]
end
EOF

echo "==> Release artifacts ready in $DIST:"
echo "    DMG: $DMG (sha256: $DMG_SHA)"
echo "    ZIP: $ZIP (sha256: $ZIP_SHA)"
echo "    Cask updated: $ROOT/Casks/pulsebar.rb"
