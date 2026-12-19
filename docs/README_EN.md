<p align="center">
  <img src="assets/app-icon.png" width="88" height="88" alt="DockFlip app icon">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  Click the active app’s Dock icon to hide or restore its windows.
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=Release&color=0EA5E9&style=flat-square" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Universal-475569?style=flat-square" alt="macOS 13+ Apple silicon and Intel">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>Download</strong></a> ·
  <a href="#features">Features</a> ·
  <a href="#install--setup">Install</a> ·
  <a href="GUIDE_EN.md">User Guide</a> ·
  <a href="GUIDE_EN.md#faq--troubleshooting">FAQ</a> ·
  <a href="../README.md">中文</a>
</p>

---

## Three ways to manage windows

By default, clicking the active app’s Dock icon on macOS does nothing. DockFlip turns that click into a clean toggle with three behaviors:

- **Hide App (Default)** — Hide the frontmost app’s windows and click again to bring them back, without adding Dock thumbnails.
- **Minimize** — Put away all windows at once, or minimize just the frontmost window one at a time.
- **Smart Minimize** — Enable it for a specific app in **App Rules**. Click once to minimize its visible windows on this desktop, then click again to restore just that group.

<p align="center">
  <img src="assets/demo-hide.svg" width="264" alt="Hide an app">
  <img src="assets/demo-minimize.svg" width="264" alt="Minimize windows">
  <img src="assets/demo-smart-minimize.svg" width="264" alt="Smart Minimize and restore">
</p>

## Features

- **Per-app rules** — Assign different actions to individual apps: for example, Smart Minimize for Preview, Minimize Front for Mail, and native macOS behavior for Finder.
- **Close windows from previews** — Right-click a window preview in Mission Control or App Exposé to close it. You can turn this off in [Settings → Behavior](GUIDE_EN.md#settings).
- **Multi-Space & multi-display aware** — Minimize stays on the current desktop by default so windows in other Spaces remain untouched.
- **Mouse remapping** — DockFlip can pick up left clicks forwarded by mouse utilities and filter duplicate deliveries.
- **Preserves native Dock gestures** — Right-clicks, long presses, modifier-clicks, icon reordering, and drag-and-drop continue to work normally.
- **Native, lightweight, and offline** — Built in native Swift with zero network requests, no analytics, no keystroke logging, and no clipboard reading.

<p align="center">
  <a href="assets/app-rules-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/app-rules-en-dark.png">
      <img src="assets/app-rules-en.png" width="760" alt="DockFlip App Rules settings window">
    </picture>
  </a>
</p>

<p align="center">
  <sub>Drag an app into <strong>App Rules</strong> or press <code>⌘N</code> to customize its behavior · <a href="GUIDE_EN.md#settings">Explore Settings &amp; App Rules</a></sub>
</p>

## Install & Setup

Requires **macOS 13 or later** (native on both Apple silicon and Intel Macs).

### Direct download (Recommended)

Download the latest `.dmg` from [**GitHub Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest), drag **DockFlip** into **Applications**, and open it.

### Homebrew

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

> If your Homebrew version doesn’t include `brew trust`, skip the second line. For upgrades, uninstalling, and SHA-256 checks, see [Homebrew & Verification (中文)](HOMEBREW.md).

### First launch & permissions

On first launch, follow the welcome window to grant **Accessibility** access in System Settings, then click **Get Started**. See [First-time setup](GUIDE_EN.md#first-time-setup) for step-by-step instructions.

<details>
<summary>macOS says it can’t verify the developer?</summary>

DockFlip is a free, self-signed open-source app and isn’t notarized through Apple’s paid program. After verifying you downloaded it from [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) (you can also check the matching `.sha256` file), follow [Apple’s official instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security** to open it.

</details>

> **Privacy**: Accessibility access is used only to detect Dock clicks and manage windows. DockFlip runs 100% locally with no telemetry or network traffic. See [Security & Privacy (中文)](SECURITY.md).

## Companion App

**DockFlip** activates the bottom edge of your screen (the Dock), while its sibling [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) activates the top edge — scroll in the menu bar to switch Spaces or apps. Both tools work independently or together.

<p align="center">
  <a href="https://github.com/Gotit-zhx/top-switch">
    <img src="assets/series-companion.svg" width="760" alt="TopSwitch and DockFlip companion animation">
  </a>
</p>

## Documentation & Support

| Document | What’s inside |
| --- | --- |
| [User Guide](GUIDE_EN.md) | First-time setup, menu bar controls, window behaviors, App Rules, and shortcuts |
| [FAQ & Troubleshooting](GUIDE_EN.md#faq--troubleshooting) | Common questions, full-screen windows, and quick troubleshooting checks |
| [Homebrew & Verification (中文)](HOMEBREW.md) | Installing, upgrading, uninstalling, and SHA-256 verification |
| [Security & Privacy (中文)](SECURITY.md) | Permission scope, input event handling, local data, and vulnerability reporting |
| [Changelog](CHANGELOG.md) | Settings window fixes, performance improvements, and release history |
| [Feedback & Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) | Ask a question, suggest a feature, or report a bug (also in **Settings → About**) |
| [Contributing (中文)](CONTRIBUTING.md) | Local builds, tests, and release workflow (for developers) |

---

<p align="center">
  <sub><a href="README.md">Docs Index (中文)</a> · <a href="../README.md">中文主页</a> · <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> · <a href="../LICENSE">MIT License</a></sub>
</p>
