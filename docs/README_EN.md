<p align="center">
  <img src="assets/app-icon.png" width="96" height="96" alt="">
</p>
<h1 align="center">DockFlip</h1>
<p align="center">
  <strong>Click the active app’s Dock icon to hide it or minimize its windows.</strong><br>
  <sub>macOS 13+ &nbsp; · &nbsp; Apple Silicon &amp; Intel &nbsp; · &nbsp; <a href="../LICENSE">MIT</a> &nbsp; · &nbsp; <a href="../README.md">简体中文</a></sub>
</p>
<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>Download</strong></a> ·
  <a href="#install">Homebrew</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#help-and-feedback">Feedback</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/overview-en-dark.jpg">
  <img src="assets/overview-en-light.jpg" alt="DockFlip’s per-app rules and menu bar controls" width="100%">
</picture>

## One click, different rules

Click the active app in the Dock to hide it. Click again to bring it back. Choose a different rule for the current app from the menu bar.

| Rule | Example |
| --- | --- |
| Hide App | Put all browser windows away without adding Dock thumbnails. |
| Minimize Front | Move the front document aside to see the next one. |
| Smart Minimize | In Preview, bring back only the PDFs DockFlip last minimized on this desktop. |
| System Default | Let macOS handle clicks on Finder. |

Right-clicks, modifier-clicks and drag and drop keep their usual macOS behavior.

<details>
<summary>See both modes in action</summary>

<p align="center">
  <img src="assets/demo-hide.svg" width="48%" alt="Hide App">
  <img src="assets/demo-minimize.svg" width="48%" alt="Minimize Windows">
</p>
</details>

## Install

**Homebrew** · Review the [cask](../Casks/dockflip.rb) before trusting it. Skip the second line if your version of Homebrew lacks `brew trust`.

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

**Manual install** · Download the DMG from [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) and drag `DockFlip.app` to Applications. The app is self-signed and has not been notarized by Apple. Verify the DMG against the SHA-256 file in the same release. If macOS reports damage or malware, stop and follow [Apple’s guidance](https://support.apple.com/en-us/102445).

## Quick start

1. Open DockFlip from Applications. You can set up Dock clicks before granting access.
2. Click **Open System Settings** and enable Accessibility so DockFlip can recognize Dock clicks and manage windows. On macOS 27 or later, look under **Device Control and Data Access**.
3. Open a window and click its app’s Dock icon. Press `⌃⌥⌘.` for Settings, or use the menu bar to switch between hiding and minimizing.

## Help and feedback

[Ask a question](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.md) · [Suggest a feature](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.md) · [Report a bug](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.md) · [Browse issues](https://github.com/Gotit-zhx/dock-flip/issues)

You can also open the three feedback forms from **Settings → About**. DockFlip processes input locally. Links open GitHub in your browser only when selected. Issues are public, so leave out personal details.

[Guide (中文)](GUIDE.md) · [Homebrew](HOMEBREW.md) · [Security](SECURITY.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Native UI](NATIVE_UI.md) · [Interaction tests](UX_TEST_PLAN.md)

---

**[TopSwitch](https://github.com/Gotit-zhx/top-switch)** · Scroll in the menu bar to switch Spaces or hold `⌥` to switch apps.

<sub>By <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> &nbsp;·&nbsp; <a href="../LICENSE">MIT License</a></sub>
