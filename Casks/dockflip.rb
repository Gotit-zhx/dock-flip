cask "dockflip" do
  version "1.1.10"
  sha256 "782dbeb613fab90d5f31ac95c7b008cfb984c290d8687521eff011eb99b90a1e"

  url "https://github.com/Gotit-zhx/dock-flip/releases/download/v#{version}/DockFlip-#{version}.dmg"
  name "DockFlip"
  desc "Click active macOS Dock icons to hide or minimize applications"
  homepage "https://github.com/Gotit-zhx/dock-flip"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "DockFlip.app"

  uninstall quit: "com.dockflip.app"

  zap trash: [
    "~/Library/Preferences/com.dockflip.app.plist",
  ]

  caveats <<~EOS
    DockFlip is self-signed and has not been notarized by Apple.
    If macOS cannot verify the developer, check the source and SHA-256 first.
    If macOS reports damage or malware, stop and check the download.
    See https://support.apple.com/en-us/102445 for Apple's guidance.

    DockFlip uses Accessibility permission to recognize Dock clicks and manage windows.
    Follow the setup window to open the correct pane in System Settings.
  EOS
end
