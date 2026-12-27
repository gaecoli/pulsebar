cask "pulsebar" do
  version "1.1.3"
  sha256 "a07c979a90035a1bc3638f352f87903b0d459652b416e07c1528540224b7468d"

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
