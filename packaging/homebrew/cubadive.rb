# Homebrew cask template, filled at release: the Release workflow sets `version`
# and `sha256` (the SHA-256 of Cubadive-macOS.dmg as listed in SHA256SUMS) and
# attaches the filled cubadive.rb to the release. The zero placeholder below
# never matches a real download, so an unfilled cask fails closed.
cask "cubadive" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/NareshGane87/cubadive-jasviv/releases/download/v#{version}/Cubadive-macOS.dmg",
      verified: "github.com/NareshGane87/cubadive-jasviv/"
  name "Cubadive"
  desc "Open-source voice and screen agent that clicks and types in your apps"
  homepage "https://github.com/NareshGane87/cubadive-jasviv"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Cubadive.app"

  zap trash: [
    "~/.config/cubadive",
    "~/.cubadive",
    "~/Library/Application Support/Cubadive",
    "~/Library/Logs/Cubadive",
    "~/Library/Preferences/ai.cubadive.app.plist",
  ]

  caveats <<~EOS
    Cubadive is not notarized yet. The first time you open it, macOS blocks it:
    open System Settings > Privacy & Security and click Open Anyway.
  EOS
end
