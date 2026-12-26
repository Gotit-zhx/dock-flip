<p align="center">
  <img src="docs/assets/app-icon.png" width="84" height="84" alt="DockFlip app icon">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  Click the active app’s Dock icon to hide, minimize, or cycle through windows. Right-click Mission Control previews to close them.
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

DockFlip (by **Gotit-zhx**, `Gotit-zhx/dock-flip`) is a free, native Swift utility for **macOS 13+** (Apple Silicon & Intel) that turns clicking the active app’s Dock icon into a clean toggle — without replacing the system Dock. Zero external dependencies, 100% offline, and MIT open source.

<p align="center">
  <img src="docs/assets/demo-hide.svg" width="264" alt="Hide App mode">
  <img src="docs/assets/demo-minimize.svg" width="264" alt="Minimize All and Minimize Front">
  <img src="docs/assets/demo-smart-minimize.svg" width="264" alt="Smart Minimize and restore">
</p>

## Highlights

- **Cycle Windows** — Click to switch between visible windows on this desktop. With one left, click to minimize it and click again to restore just that window.
- **Hide or minimize** — Choose **Hide App** (default), **Minimize All / Front**, or per-app **Smart Minimize** to restore only the windows it minimized.
- **Right-click to close previews** — Close windows directly from Mission Control or App Exposé with Space verification (`~23 µs` desktop right-click passthrough).
- **Per-app rules & multi-Space aware** — Assign distinct actions per app (including **Use macOS** for Finder) while keeping other desktops and external displays untouched.
- **Native feel, zero clutter** — Preserves right-click menus, long presses, modifier-clicks, drag-and-drop, and mouse remappers.
- **Private & offline** — Uses Accessibility only for Dock clicks and window actions; persistent signing preserves permissions across updates.

<p align="center">
  <a href="docs/assets/app-rules-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-rules-en-dark.png">
      <img src="docs/assets/app-rules-en.png" width="740" alt="DockFlip App Rules settings">
    </picture>
  </a>
</p>

## Install

Requires **macOS 13+** (Apple Silicon & Intel Universal).

**Homebrew**

```bash
brew install --cask gotit-zhx/tap/dockflip
```

**Direct download** — Grab the latest `.dmg` from [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest), drag **DockFlip.app** to **Applications**, and grant **Accessibility** when prompted.

<details>
<summary>First launch shows “unidentified developer”?</summary>

DockFlip is a free, self-signed open-source app without paid Apple notarization. After confirming the release source (or checking the `.sha256` file in [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest)), allow it under **System Settings → Privacy & Security** per [Apple’s instructions](https://support.apple.com/en-us/102445).

</details>

## Companion

**DockFlip** activates the bottom edge (the Dock). Its independent sibling [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) ([Website](https://gotit-zhx.github.io/top-switch/)) activates the top edge — scroll anywhere on the menu bar to switch Spaces or native `⌘Tab` apps.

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
