#!/bin/bash
set -euo pipefail

REPO="gaecoli/pulsebar"
APP_DST="/Applications/PulseBar.app"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "PulseBar supports macOS 14+ (Apple Silicon & Intel)." >&2
  exit 1
fi

ARCH="$(uname -m)"
if [ "$ARCH" = "arm64" ]; then
  ASSET_SUFFIX="arm64"
else
  ASSET_SUFFIX="universal"
fi

echo "==> Checking latest PulseBar release..."
# Use /releases/latest redirect instead of api.github.com to avoid shared-IP 403 rate limits
FINAL_URL=$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/${REPO}/releases/latest" || true)
TAG=$(basename "$FINAL_URL")
if [ -z "$TAG" ] || [ "$TAG" = "latest" ] || [ "$TAG" = "releases" ]; then
  TAG=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true)
fi
if [ -z "$TAG" ]; then
  echo "Failed to detect latest release tag from GitHub." >&2
  exit 1
fi

ZIP_URL="https://github.com/${REPO}/releases/download/${TAG}/PulseBar-${TAG}-${ASSET_SUFFIX}.zip"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Downloading PulseBar ${TAG}..."
curl -fL --progress-bar "$ZIP_URL" -o "$TMP_DIR/PulseBar.zip"

echo "==> Installing to ${APP_DST}..."
ditto -xk "$TMP_DIR/PulseBar.zip" "$TMP_DIR/out"
if [ ! -x "$TMP_DIR/out/PulseBar.app/Contents/MacOS/PulseBar" ]; then
  echo "Archive verification failed." >&2
  exit 1
fi

for label in com.peter.muse-monitor com.peter.muse-exporter com.peter.pulsebar dev.gaecoli.pulsebar; do
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/${label}.plist"
done
pkill -x pulsebar-daemon 2>/dev/null || true
pkill -x PulseBarUI 2>/dev/null || true
pkill -x PulseBar 2>/dev/null || true
sleep 0.5
rm -rf "$APP_DST"
mv "$TMP_DIR/out/PulseBar.app" "$APP_DST"
xattr -dr com.apple.quarantine "$APP_DST" 2>/dev/null || true

if [ -d "/opt/homebrew/bin" ] && [ -w "/opt/homebrew/bin" ]; then
  ln -sf "$APP_DST/Contents/MacOS/PulseBar" /opt/homebrew/bin/pulsebar
  echo "==> Linked CLI: /opt/homebrew/bin/pulsebar"
fi

echo "==> Running post-install hygiene self-check..."
"$APP_DST/Contents/MacOS/PulseBar" doctor --clean || true

echo "==> Launching PulseBar ${TAG}..."
open "$APP_DST"
echo "Done! Press ⌘⇧M or click the eagle icon in the Menu Bar."
