cask "pulsebar" do
  version "2.2.23"
  sha256 "b344096c1df1b5d051fc66ad01afddd6e0eada84e96c21284ddc72960c5d2e86"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-universal.zip"
  name "PulseBar"
  desc "Tiny single-process macOS monitor: SoC telemetry, AI token ledger & Soft-KVM"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on macos: :sonoma

  app "PulseBar.app"
  binary "#{appdir}/PulseBar.app/Contents/MacOS/PulseBar", target: "pulsebar"

  zap trash: [
    "~/.cache/pulsebar",
    "~/Library/Caches/PulseBar",
  ]
end
