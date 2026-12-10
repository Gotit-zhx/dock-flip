cask "dockflip" do
  version "1.0.6"
  sha256 "6dd542fcf0441e44c67cb2cff055285fc40c5ee88afdb4b90a1de52b3d669730"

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
    DockFlip is signed with a persistent self-signed certificate (open-source without an Apple Developer ID),
    so upgrading via Homebrew preserves your granted Accessibility permission across updates.
    If macOS Gatekeeper reports that DockFlip is damaged or cannot be verified on first install, run:
      xattr -cr /Applications/DockFlip.app

    DockFlip requires Accessibility permission to detect Dock icon clicks and minimize windows.
    On first launch, click "打开系统设置" and enable DockFlip (or drag its icon into the list).
  EOS
end
