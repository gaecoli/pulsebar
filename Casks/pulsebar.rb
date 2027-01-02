cask "pulsebar" do
  version "2.2.24"
  sha256 "de70c6470d1186ce1b1f4e578b7691a5a52560d24233d8b8dbee77c3c01be9bc"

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
