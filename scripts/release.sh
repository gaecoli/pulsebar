#!/bin/bash
set -euo pipefail

VERSION="${1:-2.0.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$ROOT/menubar/build/PulseBar.app"

rm -rf "$DIST"
mkdir -p "$DIST"

echo "==> Building Pure-Swift Single-Binary PulseBar.app v${VERSION}..."
chmod +x "$ROOT/menubar/build.sh"
PULSEBAR_VERSION="${VERSION}" "$ROOT/menubar/build.sh"

echo "==> Smoke-testing built-in headless CLI..."
"$APP/Contents/MacOS/PulseBar" help >/dev/null

# 1. Create clean drag-to-Applications DMG
STAGE="$DIST/dmg-stage"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/PulseBar.app"
ln -s /Applications "$STAGE/Applications"
DMG="$DIST/PulseBar-v${VERSION}-arm64.dmg"
hdiutil create -volname "PulseBar" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

# 2. Create Homebrew Cask zip archive
ZIP="$DIST/PulseBar-v${VERSION}-arm64.zip"
(cd "$ROOT/menubar/build" && ditto -c -k --sequesterRsrc --keepParent PulseBar.app "$ZIP")

DMG_SHA=$(shasum -a 256 "$DMG" | awk '{print $1}')
ZIP_SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')

# 3. Update Homebrew Cask formula with exact version & SHA256 (single binary target!)
mkdir -p "$ROOT/Casks"
cat > "$ROOT/Casks/pulsebar.rb" <<EOF
cask "pulsebar" do
  version "${VERSION}"
  sha256 "${ZIP_SHA}"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-arm64.zip"
  name "PulseBar"
  desc "Open-source single-process macOS menu bar monitor, AI token ledger & Soft-KVM"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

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
