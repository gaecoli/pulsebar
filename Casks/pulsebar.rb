cask "pulsebar" do
  version "1.2.3"
  sha256 "70125666c9b8354df3ec503376aeefcc00d5c0f91157bf4f659f8c6f22c18ffb"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-arm64.zip"
  name "PulseBar"
  desc "Local-first macOS Liquid Glass AI telemetry, cost monitor & zero-invasion timezone launcher"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on arch: :arm64
  depends_on macos: ">= :ventura"

  app "PulseBar.app"
  binary "#{appdir}/PulseBar.app/Contents/MacOS/pulsebar-daemon", target: "pulsebar"

  zap trash: [
    "~/.cache/pulsebar",
    "~/Library/Caches/PulseBar",
  ]
end
