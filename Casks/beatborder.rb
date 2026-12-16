cask "beatborder" do
  version :latest
  sha256 :no_check

  url "https://github.com/johansimn/BeatBorder/releases/latest/download/BeatBorder.zip"
  name "BeatBorder"
  desc "Album-colored glow around your screen that follows the beat"
  homepage "https://github.com/johansimn/BeatBorder"

  depends_on macos: ">= :tahoe"

  app "BeatBorder.app"

  caveats <<~EOS
    BeatBorder is ad-hoc signed and not notarized.
    On first launch, open System Settings > Privacy & Security and click "Open Anyway".
    It reads Spotify's or Apple Music's output only, with no microphone and no saved audio.
  EOS

  zap trash: [
    "~/Library/Preferences/local.beatborder.app.plist",
    "~/Library/Saved Application State/local.beatborder.app.savedState",
  ]
end
