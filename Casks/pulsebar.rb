cask "pulsebar" do
  version "2.1.5"
  sha256 "92b10f6b875779b223552f188ba73384eecbe5f9bca76b503493b36c71a823a4"

  url "https://github.com/gaecoli/pulsebar/releases/download/v#{version}/PulseBar-v#{version}-arm64.zip"
  name "PulseBar"
  desc "Tiny single-process macOS monitor: SoC telemetry, AI token ledger & Soft-KVM"
  homepage "https://github.com/gaecoli/pulsebar"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "PulseBar.app"
  binary "#{appdir}/PulseBar.app/Contents/MacOS/PulseBar", target: "pulsebar"

  zap trash: [
    "~/.cache/pulsebar",
    "~/Library/Caches/PulseBar",
  ]
end
