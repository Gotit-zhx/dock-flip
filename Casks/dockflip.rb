cask "dockflip" do
  version "1.1.3"
  sha256 "b5b9abd911257f0ce7e573569276e97a3e6b02902fcbf94b742fd2e4bb0e2052"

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
    See https://support.apple.com/en-us/102445 for Apple's guidance.

    DockFlip needs Accessibility permission to identify Dock clicks and manage windows.
    Open System Settings > Privacy & Security > Accessibility to enable DockFlip.
  EOS
end
