cask "dockflip" do
  version "1.3.5"
  sha256 "ed9fcde87663bed1a2a4a505ffe4fb3aaacdc292203f617f0553734bff40611e"

  url "https://github.com/Gotit-zhx/dock-flip/releases/download/v#{version}/DockFlip-#{version}.dmg"
  name "DockFlip"
  desc "Click active Dock icons to hide/minimize apps and right-click previews to close"
  homepage "https://gotit-zhx.github.io/dock-flip/"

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
