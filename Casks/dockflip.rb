cask "dockflip" do
  version "1.2.1"
  sha256 "e9c0b79a0604463f2912e283efae845e12503c43fc5535fd83b1e70b1e3f477e"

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
