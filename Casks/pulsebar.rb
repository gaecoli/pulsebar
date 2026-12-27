cask "pulsebar" do
  version "1.0.1"
  sha256 "1b4b95a27e31382e6d0350bc80b99a6fb2dd1fa010c443f5aaa5ac6ee63a564b"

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
