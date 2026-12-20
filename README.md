<p align="center">
  <img src="docs/assets/app-icon.png" width="88" height="88" alt="DockFlip macOS app icon">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  <strong>Click the active macOS Dock icon to hide, minimize, or Smart Minimize windows — and right-click Mission Control previews to close.</strong>
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=Release&color=0EA5E9&style=flat-square" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Universal-475569?style=flat-square" alt="macOS 13+ Apple Silicon and Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A?style=flat-square" alt="MIT License"></a>
  <a href="https://gotit-zhx.github.io/dock-flip/"><img src="https://img.shields.io/badge/Website-gotit--zhx.github.io-0284C7?style=flat-square" alt="Official Website"></a>
</p>

<p align="center">
  <a href="https://gotit-zhx.github.io/dock-flip/"><strong>Website</strong></a> ·
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>Download</strong></a> ·
  <a href="#features">Features</a> ·
  <a href="#comparison">Compare</a> ·
  <a href="#install--setup">Install</a> ·
  <a href="docs/GUIDE_EN.md">User Guide</a> ·
  <a href="docs/FAQ_EN.md">FAQ</a> ·
  <a href="docs/README_ZH.md">简体中文</a>
</p>

---

> **What is DockFlip?** DockFlip is a free, MIT-licensed native Swift utility for **macOS 13+** (Apple Silicon & Intel) that brings Windows taskbar-style **click-to-minimize / click-to-hide** behavior to the native macOS Dock—plus **right-click to close windows** directly in Mission Control and App Exposé. It ships as a **2.8 MB** Universal DMG with **zero external Swift dependencies**, **zero network requests**, and **zero telemetry**.

| Requirement | Installer | Dependencies | Right-Click Overhead | Privacy | License |
| --- | --- | --- | --- | --- | --- |
| macOS 13+ (Ventura – Tahoe) · Apple Silicon & Intel | 2.8 MB Universal DMG | 0 external Swift packages | ~23 µs desktop passthrough | 100% offline · 0 telemetry | Free · MIT |

## Three Ways to Toggle Windows from the Dock

By default, clicking the active app’s Dock icon on macOS does nothing. DockFlip turns that click into a predictable toggle without replacing the native system Dock:

- **Hide App (Default)** — Hide all windows of the active app without piling up minimized thumbnails on the Dock, then click again to bring them straight back.
- **Minimize All / Minimize Front** — Put away every visible window on the current Space at once, or minimize just the frontmost window one click at a time.
- **Smart Minimize (Per-App)** — Enable in **App Rules** for specific apps. Click once to minimize visible windows on this desktop; click again to restore **only that exact group**, leaving manually minimized windows untouched.

<p align="center">
  <img src="docs/assets/demo-hide.svg" width="264" alt="DockFlip Hide App mode animation">
  <img src="docs/assets/demo-minimize.svg" width="264" alt="DockFlip Minimize All and Minimize Front animation">
  <img src="docs/assets/demo-smart-minimize.svg" width="264" alt="DockFlip Smart Minimize and restore animation">
</p>

## Features

- **Right-click to close in Mission Control & App Exposé** — Right-click any window thumbnail in Mission Control or App Exposé to close it immediately while keeping the overview open (verifies Space ownership in v1.3.4; normal desktop right-clicks pass through in ~23 µs via SkyLight hit-testing with zero Accessibility overhead). Toggle anytime in [Settings → Behavior](docs/GUIDE_EN.md#settings).
- **Per-app rules with native override** — Assign distinct actions to individual apps: e.g., **Smart Minimize** for Preview, **Minimize Front** for Mail, **Hide App** for Messages, and **Use macOS** for Finder.
- **Multi-Space & multi-display aware** — With **Current Desktop Only** enabled (default), minimizing never disturbs windows on other Spaces or external displays.
- **External mouse & remapper compatible** — Reads left clicks across both macOS HID and login-session layers, accepting clicks forwarded by mouse utilities while filtering duplicates.
- **Preserves every native Dock gesture** — Right-click menus, long presses, modifier-clicks (`⌘ / ⌥ / ⌃ / ⇧`), Dock icon reordering, and file drag-and-drop continue working natively.
- **Persistent signing & 100% offline** — Built in pure Swift (`0` external packages) with persistent signing (`com.dockflip.app`) so Accessibility permissions survive updates, zero network traffic, and zero analytics.

<p align="center">
  <a href="docs/assets/app-rules-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-rules-en-dark.png">
      <img src="docs/assets/app-rules-en.png" width="760" alt="DockFlip App Rules settings window">
    </picture>
  </a>
</p>

<p align="center">
  <sub>Drag an app into <strong>App Rules</strong> or press <code>⌘N</code> to customize its behavior · <a href="docs/GUIDE_EN.md#settings">Explore Settings &amp; App Rules</a></sub>
</p>

## Comparison

Looking for a free, open-source alternative to Click2Minimize, Supercharge, or uBar that keeps the native macOS Dock?

| Tool | Price & License | Click Dock to Hide / Minimize | Smart Minimize & Per-App Rules | Mission Control Right-Click Close | Keeps Native Dock |
| --- | --- | --- | --- | --- | --- |
| **DockFlip** | **Free · MIT Open Source** | **Hide, Min All, Min Front** | **Both built-in (`Use macOS` override)** | **Yes (~23 µs desktop passthrough)** | **Yes** |
| macOS Native | Built-in | No (`⌥`-click hides only) | No | No | Yes |
| Click2Minimize | Paid (~$9.99, closed) | Yes | Exclude list | No | Yes |
| Supercharge | Paid / Setapp (closed) | Hide or Minimize | Global tweak | No | Yes |
| DockDoor | Free · GPL-3.0 | Hover preview actions | Preview exclusions | From Dock hover popup | Yes |
| uBar | Paid (~$39, closed) | Yes (custom taskbar) | Taskbar rules | No | No (replaces Dock) |

> Read the full side-by-side breakdown and recommendations on the [DockFlip Comparison Page](https://gotit-zhx.github.io/dock-flip/compare/).

## Install & Setup

Requires **macOS 13 or later** (native Universal Binary for Apple Silicon & Intel Macs).

### Direct download (Recommended)

Download the latest `.dmg` from [**GitHub Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest), drag **DockFlip.app** into **Applications**, and open it.

### Homebrew Cask

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

> Skip `brew trust` if your Homebrew version does not include it. For upgrades, uninstalling (`--zap`), and SHA-256 verification, see [Homebrew & Verification](docs/HOMEBREW.md).

### First launch & Accessibility permission

On first launch, follow the welcome window to grant **Accessibility** access in **System Settings → Privacy & Security** (**Device Control and Data Access** on macOS 27+), then click **Get Started**. See [First-time setup](docs/GUIDE_EN.md#first-time-setup) for step-by-step instructions.

<details>
<summary>macOS says it can’t verify the developer?</summary>

DockFlip is a free, self-signed open-source app and is not notarized through Apple’s paid program. After confirming you downloaded it from [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) (and optionally verifying the `.sha256` file), follow [Apple’s official instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security** to allow opening it.

</details>

> **Privacy**: Accessibility access is used only to detect Dock clicks, toggle windows, and close Mission Control / App Exposé previews on right-click. DockFlip runs 100% locally with zero network requests and zero analytics. See [Security & Privacy](docs/SECURITY.md).

## Companion App

**DockFlip** activates the bottom edge of your screen (the Dock), while its independent sibling [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) ([Website](https://gotit-zhx.github.io/top-switch/)) activates the top edge — scroll anywhere on the macOS menu bar to switch Spaces or drive native `⌘Tab` app switching. Use either tool standalone or pair both together.

<p align="center">
  <a href="https://gotit-zhx.github.io/top-switch/">
    <img src="docs/assets/series-companion.svg" width="760" alt="TopSwitch top menu bar and DockFlip bottom Dock companion animation">
  </a>
</p>

## Documentation & Resources

| Resource | What’s inside |
| --- | --- |
| [Official Website](https://gotit-zhx.github.io/dock-flip/) ([中文官网](https://gotit-zhx.github.io/dock-flip/zh/)) | Bilingual landing page, comparison matrix, structured FAQ, [Changelog](https://gotit-zhx.github.io/dock-flip/changelog/) ([Atom](https://gotit-zhx.github.io/dock-flip/feed.xml)), and direct download |
| [Workflow Guides](https://gotit-zhx.github.io/dock-flip/guides/windows-taskbar-minimize-on-mac/) | [Windows Taskbar Minimize on Mac](https://gotit-zhx.github.io/dock-flip/guides/windows-taskbar-minimize-on-mac/) · [Mission Control Right-Click Close](https://gotit-zhx.github.io/dock-flip/guides/mission-control-right-click-close/) |
| [User Guide (English)](docs/GUIDE_EN.md) · [使用指南（中文）](docs/GUIDE.md) | First-time setup, menu bar controls, window behaviors, App Rules, and shortcuts |
| [FAQ & Troubleshooting (English)](docs/FAQ_EN.md) · [常见问题（中文）](docs/FAQ.md) | Accessibility privacy, Gatekeeper, Smart Minimize, full-screen windows, and mouse fixes |
| [Homebrew & SHA-256 Verification](docs/HOMEBREW.md) | Installing, upgrading, uninstalling, and verifying `.dmg` checksums |
| [Security & Privacy](docs/SECURITY.md) | Permission scope, input event handling, local data, source audit map, and vulnerability reporting |
| [Changelog](docs/CHANGELOG.md) | Release history, Mission Control Space verification, and performance notes |
| [AI & LLM Index (`llms.txt`)](llms.txt) · [Full Reference (`llms-full.txt`)](llms-full.txt) | Machine-readable specifications and documentation for AI assistants and search agents |
| [Feedback & Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) | Ask a question, suggest a feature, or report a bug (also in **Settings → About**) |
| [Contributing](docs/CONTRIBUTING.md) | Local builds, tests, and release workflow (for developers) |

---

<p align="center">
  <sub><a href="https://gotit-zhx.github.io/dock-flip/">Website</a> · <a href="docs/README_ZH.md">简体中文主页</a> · <a href="docs/README.md">Docs Index</a> · <a href="CITATION.cff">Cite</a> · <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> · <a href="LICENSE">MIT License</a></sub>
</p>
