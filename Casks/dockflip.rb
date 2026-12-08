cask "dockflip" do
  version "1.0.0"
  sha256 :no_check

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
    DockFlip is ad-hoc signed (open-source without an Apple Developer ID).
    If macOS Gatekeeper reports that DockFlip is damaged or cannot be verified, run:
      xattr -cr /Applications/DockFlip.app

    DockFlip also requires Accessibility permission to detect Dock icon clicks and minimize windows.
    On first launch, click "打开系统设置" and enable DockFlip (or drag its icon into the list).
  EOS
end
