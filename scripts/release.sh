#!/bin/bash
set -euo pipefail

VERSION="${1:-1.0.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$ROOT/menubar/build/PulseBar.app"

rm -rf "$DIST"
mkdir -p "$DIST"

echo "==> Running Go vet & race tests..."
(cd "$ROOT" && go vet ./... && go test -race -count=1 ./...)

echo "==> Building PulseBar.app (UI + bundled Go daemon + Chrome AI Shield)..."
"$ROOT/menubar/build.sh"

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

# 3. Update Homebrew Cask formula with exact version & SHA256
mkdir -p "$ROOT/Casks"
cat > "$ROOT/Casks/pulsebar.rb" <<EOF
cask "pulsebar" do
  version "${VERSION}"
  sha256 "${ZIP_SHA}"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-arm64.zip"
  name "PulseBar"
  desc "Local-first macOS Liquid Glass AI telemetry, cost monitor & zero-invasion timezone launcher"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "PulseBar.app"
  binary "#{appdir}/PulseBar.app/Contents/MacOS/pulsebar-daemon", target: "pulsebar"

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/PulseBar.app"],
                   sudo: false
  end

  zap trash: [
    "~/.cache/mac-muse-exporter",
    "~/Library/Caches/PulseBar",
  ]
end
EOF

echo "==> Release artifacts ready in $DIST:"
echo "    DMG: $DMG (sha256: $DMG_SHA)"
echo "    ZIP: $ZIP (sha256: $ZIP_SHA)"
echo "    Cask updated: $ROOT/Casks/pulsebar.rb"
