<p align="center">
  <img src="docs/assets/app-icon.png" width="84" height="84" alt="DockFlip app icon">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  Click the active app’s Dock icon to hide, minimize, or cycle windows. Right-click Mission Control windows or desktops to close them.
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=Release&color=0EA5E9&style=flat-square" alt="Latest release"></a>
  <a href="https://github.com/Gotit-zhx/dock-flip/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Gotit-zhx/dock-flip/ci.yml?branch=main&label=CI&style=flat-square" alt="CI status"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Universal-475569?style=flat-square" alt="macOS 13+ Apple Silicon & Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://gotit-zhx.github.io/dock-flip/"><strong>Website</strong></a> ·
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>Download</strong></a> ·
  <a href="https://gotit-zhx.github.io/dock-flip/compare/">Compare</a> ·
  <a href="docs/GUIDE.md">Guide</a> ·
  <a href="docs/FAQ.md">FAQ</a> ·
  <a href="docs/zh-Hans/README.md">简体中文</a>
</p>

---

DockFlip (by **Gotit-zhx**, `Gotit-zhx/dock-flip`) is an open-source Swift utility for **macOS 13+** (Apple Silicon and Intel). It adds click-to-toggle actions to the active app’s Dock icon without replacing the system Dock, with no third-party dependencies, no network requests, and an MIT license.

<p align="center">
  <img src="docs/assets/demo-hide.svg" width="264" alt="Hide App mode">
  <img src="docs/assets/demo-minimize.svg" width="264" alt="Minimize All and Minimize Front">
  <img src="docs/assets/demo-smart-minimize.svg" width="264" alt="Smart Minimize and restore">
</p>

## Features

- **Cycle Windows** — Switch between visible windows on the current desktop while skipping minimized ones. When one visible window remains, click to minimize it and click again to restore only that window.
- **Hide or minimize** — Choose **Hide App** (default), **Minimize All**, **Minimize Front**, or per-app **Smart Minimize**, which restores only the window group minimized by DockFlip.
- **Right-click to close windows & desktops** — Close windows directly from Mission Control or App Exposé after verifying Space ownership and visual z-order, or right-click desktop thumbnails in the Mission Control Spaces bar to close desktops (`~23 µs` passthrough for regular desktop right-clicks, with independent toggles).
- **Per-app rules and Spaces** — Assign separate actions per app (including **Use macOS** for apps such as Finder) and keep actions scoped to the current desktop by default.
- **Native Dock behavior preserved** — Right-click menus, long presses, modifier-clicks, icon reordering, file drag-and-drop, and standard mouse button mappings continue to work as usual.
- **Offline and local** — Uses Accessibility only for Dock clicks and window actions, sends no telemetry, and uses a persistent signing certificate to keep permissions across updates.

<p align="center">
  <a href="docs/assets/app-rules-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-rules-en-dark.png">
      <img src="docs/assets/app-rules-en.png" width="740" alt="DockFlip App Rules settings">
    </picture>
  </a>
</p>

## Install

Requires **macOS 13+** (Apple Silicon and Intel Universal).

**Homebrew**

```bash
brew install --cask gotit-zhx/tap/dockflip
```

**Direct download** — Download the latest `.dmg` from [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest), drag **DockFlip.app** to **Applications**, and grant **Accessibility** permission when prompted.

<details>
<summary>First launch shows “unidentified developer”?</summary>

DockFlip is distributed with a self-signed certificate and is not notarized by Apple. After confirming the release source (or verifying the `.sha256` file in [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest)), allow it under **System Settings → Privacy & Security** per [Apple’s instructions](https://support.apple.com/en-us/102445).

</details>

## Companion

**DockFlip** handles the bottom edge (the Dock). Its independent sibling [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) ([Website](https://gotit-zhx.github.io/top-switch/)) handles the top edge, allowing you to scroll anywhere on the menu bar to switch Spaces or native `⌘Tab` apps.

<p align="center">
  <a href="https://gotit-zhx.github.io/top-switch/">
    <img src="docs/assets/series-companion.svg" width="740" alt="TopSwitch and DockFlip companion suite">
  </a>
</p>

---

<p align="center">
  <a href="https://gotit-zhx.github.io/dock-flip/">Website</a> ·
  <a href="https://gotit-zhx.github.io/dock-flip/compare/">Compare</a> ·
  <a href="docs/GUIDE.md">User Guide</a> ·
  <a href="docs/FAQ.md">FAQ</a> ·
  <a href="docs/HOMEBREW.md">Homebrew &amp; SHA-256</a> ·
  <a href="docs/SECURITY.md">Security</a> ·
  <a href="docs/CHANGELOG.md">Changelog</a> ·
  <a href="https://github.com/Gotit-zhx/dock-flip/issues/new/choose">Issues</a>
</p>

<p align="center">
  <sub><a href="docs/zh-Hans/README.md">简体中文</a> · <a href="docs/README.md">Docs</a> · <a href="docs/CONTRIBUTING.md">Contributing</a> · <a href="llms.txt">llms.txt</a> · <a href="CITATION.cff">Cite</a> · <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> · <a href="LICENSE">MIT</a></sub>
</p>
