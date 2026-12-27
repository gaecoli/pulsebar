cask "pulsebar" do
  version "1.0.8"
  sha256 "7b7a22d46a0d6c5d2aeb988c7dd207e4a4b5727b07ba217fc5bbf851b8b5aea9"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-arm64.zip"
  name "PulseBar"
  desc "Local-first macOS Liquid Glass AI telemetry, cost monitor & zero-invasion timezone launcher"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "PulseBar.app"
  binary "#{appdir}/PulseBar.app/Contents/MacOS/pulsebar-daemon", target: "pulsebar"

  zap trash: [
    "~/.cache/mac-muse-exporter",
    "~/Library/Caches/PulseBar",
  ]
end
