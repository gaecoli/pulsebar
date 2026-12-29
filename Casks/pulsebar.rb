cask "pulsebar" do
  version "2.1.0"
  sha256 "eb378e9992f9a40ab01d84e789fb69406f7b68eacc935b7cf1650aff226f0264"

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
