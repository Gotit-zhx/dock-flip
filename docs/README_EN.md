<div align="center">

<img src="assets/app-icon.png" alt="DockFlip Icon" width="112" height="112" />

# DockFlip

**Click active macOS Dock icons to hide or minimize applications instantly**

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Arch](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-Universal-111827)](#installation)
[![Homebrew](https://img.shields.io/badge/Homebrew-Cask-FBB040?logo=homebrew&logoColor=white)](HOMEBREW.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-34C759.svg)](../LICENSE)

[简体中文](../README.md) | English

</div>

---

Clicking an already-active app in the macOS Dock normally does nothing. **DockFlip** makes it toggleable: click an active app's Dock icon to **Hide** or **Minimize** it, and click again to bring it right back.

Part of the same lightweight native macOS utility family as [TopSwitch](https://github.com/Gotit-zhx/top-switch) — pure Swift, zero third-party dependencies, under 1 MB app bundle, near-zero background CPU & memory footprint, and 100% offline.

## Highlights

- **Choose Hide or Minimize**:
  - **Hide Application (`⌘H`)**: Hides the whole app cleanly without cluttering the Dock with minimized thumbnails.
  - **Minimize Windows (`⌘M`)**: Minimizes windows into the Dock, with options for **All Visible Windows** or **Front Window Only**, plus optional fallback to Hide for full-screen / non-minimizable windows.
- **One-Click Mode Switcher**: Switch between Hide and Minimize directly from the menu bar popover or context menu.
- **100% Native macOS Compatibility**:
  - Only intercepts when the clicked app is frontmost and has visible window(s) on the current Space.
  - Preserves `⌘+Click`, `⌥+Click`, `⌃+Click`, right-click menus, double-clicks, folders, Trash, and minimized window items.
  - Works seamlessly with Bottom/Left/Right Dock, Auto-Hide Dock, Magnification, and Multi-Monitor setups.
- **Ultra-Lightweight**:
  - ~830 KB native `.app` bundle; zero external dependencies.
  - O(1) pure-memory Dock-edge spatial pre-filter skips 99%+ of clicks with zero IPC.
  - UI controllers and SwiftUI views are lazily created and deallocated immediately on close.
  - Default global Settings shortcut `⌃⌥⌘ .` sits right next to TopSwitch's `⌃⌥⌘ ,` with zero conflict.

## Installation

### Homebrew

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust gotit-zhx/dock-flip
brew install --cask dockflip
```

### Build from Source (Command Line Tools only, no full Xcode needed)

```bash
git clone https://github.com/Gotit-zhx/dock-flip.git
cd dock-flip
make install
```

## License

MIT License — see [LICENSE](../LICENSE).
