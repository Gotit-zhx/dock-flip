cask "dockflip" do
  version "1.0.8"
  sha256 "f3a8afc69eb771ff14b00be72a72610dcd36c93fab8398c83b806af2b5dc6508"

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
