cask "dockflip" do
  version "1.1.2"
  sha256 "8b23890c57ea3386546a925ed7c0edf51b69a66c400bfd8b8d80d19c30a5d40d"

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
