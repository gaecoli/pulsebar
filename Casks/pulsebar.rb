cask "pulsebar" do
  version "1.2.0"
  sha256 "f77d5211e90d0aebcb3c045bf1d5a75234be723741fcf5bc7a543d7c4d70324c"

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
