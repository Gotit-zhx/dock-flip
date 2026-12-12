<div align="center">

<img src="assets/app-icon.png" alt="DockFlip Icon" width="112" height="112" />

# DockFlip

**Click an active app in the macOS Dock to hide or minimize it**

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Arch](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-Universal-111827)](#install)
[![Homebrew](https://img.shields.io/badge/Homebrew-Cask-FBB040?logo=homebrew&logoColor=white)](HOMEBREW.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-34C759.svg)](../LICENSE)

[简体中文](../README.md) | English

[Install](#install) · [Quick Start](#quick-start) · [Guide](GUIDE.md)

</div>

---

Clicking an app in the macOS Dock brings it to the front—but clicking it again does nothing. If you want to put the window out of the way, you still have to reach for the yellow button or press `⌘H` / `⌘M`.

**DockFlip** adds that missing toggle: click an already active app's Dock icon to **hide** or **minimize** it, and click it again to bring it right back.

It is a lightweight companion to [TopSwitch](https://github.com/Gotit-zhx/top-switch), built to sit quietly in the background with almost no resource usage and zero network access.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="assets/demo-hide.svg" alt="Click active Dock icon to hide app" width="420" />
      <br />
      <sub><strong>Hide App</strong>: Click again to hide cleanly like <code>⌘H</code> without cluttering the Dock</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/demo-minimize.svg" alt="Click active Dock icon to minimize window" width="420" />
      <br />
      <sub><strong>Minimize Window</strong>: Click again to tuck windows into the Dock, and click once more to restore</sub>
    </td>
  </tr>
</table>

---

## What It Does

- **App Rules** let Finder keep its usual Dock behavior while your editor minimizes only the front window. Choose a rule from the menu bar for the current app or open **Settings → App Rules**. Apps without a rule keep the global behavior.
- **Smart Minimize** restores only the last group DockFlip minimized on the current desktop. If you already minimized one of ten documents yourself, the other nine can move together while that one stays put. Group history lasts for the current session. Apps with incomplete Accessibility support may miss manual changes between clicks.
- **Hide or Minimize, your choice**:
  - **Hide Application**: Works like `⌘H`—tucks the whole app away cleanly without adding extra minimized thumbnails to the Dock.
  - **Minimize Windows**: Works like `⌘M`—minimizes either all visible windows of the app or just the frontmost one, with an option to fall back to Hide for fullscreen windows that cannot be minimized.
- **Quick switch from the menu bar**: Click (or right-click) the menu bar icon anytime to switch between Hide and Minimize or pause DockFlip without opening Settings.
- **Native macOS appearance.** Settings and the popover follow light and dark appearances and use the system accent color. The menu bar symbol changes when DockFlip is paused, needs permission, or has stopped. See the [preview and appearance checks](NATIVE_UI.md).
- **Stays out of macOS's way**:
  - Only hides or minimizes an app when it is active and visible. By default, minimized windows on the current desktop take priority. If the app has no windows here, the Dock can still switch desktops.
  - When several windows are minimizing on the current desktop, clicking again after 300 ms requests a restore once the batch is confirmed. Switching apps or pausing cancels a pending restore.
  - Leaves folders, Trash, right-click menus, and modifier clicks (`⌘ + Click`, `⌥ + Click`, `⌃ + Click`) untouched.
  - Works with Bottom, Left, and Right Docks, Auto-Hide, and multi-monitor setups.
- **Quiet and flexible**: Barely uses any CPU or memory when running. Hide the menu bar icon or show DockFlip in the Dock—whichever fits your setup. Its default Settings shortcut (`⌃⌥⌘ .`) sits right next to TopSwitch's (`⌃⌥⌘ ,`) with no overlap.
- **Offline and private**: No network requests, no analytics, and no keystroke logging. See [SECURITY.md](SECURITY.md).

---

## Install

### Option 1: Homebrew (Recommended)

Works on Apple Silicon and Intel Macs. Releases use the same signing identity to help preserve Accessibility access when upgrading. If macOS asks for permission again, review it in System Settings.

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust gotit-zhx/dock-flip
brew install --cask dockflip
```

> Note: Homebrew 7+ asks you to run `brew trust` once for third-party taps (skip that line on older Homebrew versions). Upgrade with `brew upgrade --cask dockflip`, or uninstall completely with `brew uninstall --cask --zap dockflip`. See [HOMEBREW.md](HOMEBREW.md) for more.

### Option 2: Download DMG (GitHub Releases)

1. Download the latest `DockFlip-x.y.z.dmg` from [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases).
2. Open the DMG and drag `DockFlip.app` into **Applications**.
3. Releases are self-signed and have not been notarized by Apple. If macOS cannot verify the developer, check the source and the matching SHA-256 first, then follow [Apple’s instructions](https://support.apple.com/en-us/102445). Stop if the system reports damage or malware.
4. Follow the [Quick Start](#quick-start) steps to grant access on first launch. Quit the old version before upgrading.

<details>
<summary><strong>Option 3: Build from Source (Command Line Tools only, no full Xcode needed)</strong></summary>

```bash
git clone https://github.com/Gotit-zhx/dock-flip.git
cd dock-flip
make install
```

</details>

---

## Quick Start

1. Open **DockFlip** from Applications or Spotlight.
2. Click **Open System Settings** and enable **DockFlip** under **Privacy & Security → Device Control and Data Access**. On older versions of macOS, choose **Accessibility**. If DockFlip is missing, drag its icon from the setup window into the list.
3. Click the Dock icon of whatever app you are currently using, then click it once more to bring it back.

| Action | How |
| --- | --- |
| Hide / minimize the active app | Click its icon in the Dock |
| Restore the app you just tucked away | Click the same Dock icon again |
| Switch between Hide and Minimize | Click the **DockFlip** icon in the top menu bar |
| Remove an app's override | Choose **Use Global** from its menu bar control or remove the rule in Settings |
| Open Settings (even with icon hidden) | Press **`⌃⌥⌘ .`** or launch **DockFlip** again |

---

## Companion App

- **[TopSwitch](https://github.com/Gotit-zhx/top-switch)** — Scroll on the macOS menu bar to switch Spaces and apps

## Documentation

- [User Guide & FAQ (Chinese)](GUIDE.md)
- [Homebrew & Release Guide](HOMEBREW.md)
- [Changelog](CHANGELOG.md)
- [Security & Privacy](SECURITY.md)

## License

[MIT License](../LICENSE)
