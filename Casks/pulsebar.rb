cask "pulsebar" do
  version "2.1.1"
  sha256 "06f7e2fae065440a8c4691811947b4c6608455bbbd5d42c317a49ed461b6a556"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-arm64.zip"
  name "PulseBar"
  desc "Tiny single-process macOS monitor: SoC telemetry, AI token ledger & Soft-KVM"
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
