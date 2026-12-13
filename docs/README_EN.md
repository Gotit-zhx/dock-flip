<p align="center">
  <img src="assets/app-icon.png" width="104" height="104" alt="DockFlip app icon">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  <strong>Click an active app’s Dock icon to tuck it out of the way.</strong><br>
  Brings click-to-hide and click-to-minimize to the macOS Dock — one click to put it away, one click to bring it back.
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=release&color=0EA5E9&style=flat-square" alt="Latest Release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-334155?style=flat-square" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-334155?style=flat-square" alt="Apple Silicon and Intel">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/license-MIT-16A34A?style=flat-square" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Native%20Swift-0%20Dependencies-0284C7?style=flat-square" alt="Native Swift Zero Dependencies">
  <img src="https://img.shields.io/badge/100%25%20local-no%20tracking-0F766E?style=flat-square" alt="100% Local">
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>Download</strong></a> ·
  <a href="#see-how-it-works">See it in action</a> ·
  <a href="#install">Install</a> ·
  <a href="#first-time-setup">First-time setup</a> ·
  <a href="#companion-app">Companion app</a> ·
  <a href="../README.md">简体中文</a>
</p>

<br>

<p align="center">
  <a href="assets/settings-window-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/settings-window-en-dark.png">
      <source media="(prefers-color-scheme: light)" srcset="assets/settings-window-en.png">
      <img src="assets/settings-window-en.png" alt="DockFlip Behavior settings" width="620">
    </picture>
  </a>
</p>

<br>

---

## Why DockFlip?

If you’ve ever used Windows, you’ve probably clicked an active app’s icon on the macOS Dock expecting it to tuck away — only for nothing to happen. When you just want to peek at the document behind your browser, reaching for `⌘H` or aiming at the tiny yellow traffic-light button breaks your flow.

**DockFlip** fixes that small daily paper cut. Click the active app’s Dock icon to hide or minimize it; click again to bring it right back. It sits quietly in your menu bar, runs completely offline, and leaves right-clicks, long-presses, and drag-and-drop untouched.

---

## See how it works

In **Settings → Behavior**, choose **Hide App**, **Minimize All**, or **Minimize Front**. Choosing a minimize action reveals options for Spaces and window restoration.

<table>
  <tr>
    <td width="50%" align="center">
      <img src="assets/demo-hide.svg" alt="Hide App mode demo" width="100%">
      <br>
      <strong>Hide App (default)</strong><br>
      <sub>Tucks every window of the app away cleanly without cluttering the right side of the Dock. Click again to bring it back.</sub>
    </td>
    <td width="50%" align="center">
      <img src="assets/demo-minimize.svg" alt="Minimize Windows mode demo" width="100%">
      <br>
      <strong>Minimize Windows</strong><br>
      <sub>Sends windows into the Dock just like the yellow button. Choose between minimizing all visible windows or just the front one.</sub>
    </td>
  </tr>
</table>

### Different rules for different apps

In **Settings → App Rules**, click **Add App…** or press `⌘N` to choose an action for one app. Choose **Use Default** to remove the rule.

| Rule | Works well for | What happens when you click its Dock icon |
| --- | --- | --- |
| **Hide App** | Browsers, messaging apps | Hides the entire app cleanly with no extra Dock thumbnails |
| **Minimize All / Minimize Front** | Notes, Calculator, side-by-side docs | Minimizes windows on the current desktop, or peels away only the front document |
| **Smart Minimize** | Preview, document-heavy apps | Minimizes visible windows on this desktop; clicking again **restores only the batch DockFlip minimized** |
| **Use macOS** | Finder or apps you want untouched | Hands clicks straight back to macOS |

<p align="center">
  <img src="assets/demo-smart-minimize.svg" alt="Smart Minimize demo: restores only DockFlip's last minimized batch, leaving manually minimized windows alone" width="68%">
  <br>
  <sub><strong>What makes Smart Minimize handy?</strong> Say you have a few PDFs open in Preview, plus one older PDF you already minimized by hand. Smart Minimize collapses the visible ones and brings only those back — the one you tucked away earlier stays quietly parked.</sub>
</p>

> [!TIP]
> Right-clicks, modifier-clicks (`⌘ / ⌥ / ⌃ / ⇧`), long-press menus, and icon dragging keep their normal macOS behavior. Drop one or more `.app` bundles onto **App Rules** and choose an action for each new app. Existing rules stay unchanged.

### Background activity

DockFlip passes clicks outside the Dock straight to macOS. It tracks dragging only while checking a potential Dock click and releases the welcome and Settings views when you close them.

---

## Install

Requires **macOS 13 or later** (native on both Apple Silicon and Intel Macs).

### Option 1: Direct download (recommended for most people)

1. Grab the latest `.dmg` file from [**Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest).
2. Double-click the DMG and drag **DockFlip** into your **Applications** folder.
3. Open DockFlip from Applications or Spotlight.

<details>
<summary><strong>macOS says it can’t verify the developer?</strong></summary>

DockFlip is a free, self-signed open-source app and isn’t notarized through Apple’s paid program, so macOS may pause the first time you open it.

- Make sure you downloaded it from this repository’s [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) (you can also verify the accompanying `.sha256` checksum file).
- To allow it once, follow [Apple’s official instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security**.
- If macOS ever warns that the file is damaged or harmful, stop and delete it instead of opening it.

</details>

### Option 2: Homebrew

> Review the [cask definition](../Casks/dockflip.rb) before trusting it. If your Homebrew version doesn’t include `brew trust`, skip the second line.

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

For upgrading or uninstalling, see [Homebrew & Verification (中文)](HOMEBREW.md).

---

## First-time setup

Until you grant access, only the welcome window is available. Closing it quits DockFlip.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/onboarding-sheet-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/onboarding-sheet-en.png">
    <img src="assets/onboarding-sheet-en.png" alt="DockFlip welcome window and access request" width="380">
  </picture>
</p>

1. Click **Allow in System Settings** or press Return.
2. Turn on **DockFlip** in the permission list. If it’s missing, drag the DockFlip row from the guide into the list or click `+` to add the app. Make sure its switch is on.
3. When you see **Access granted**, click **Get Started**. If you previously paused DockFlip, click **Resume** first.
4. Click the frontmost app’s Dock icon to hide it. Click again to bring it back.

If the pane doesn’t open, go to **System Settings → Privacy & Security**. Choose **Device Control and Data Access** on macOS 27 or later, or **Accessibility** on earlier versions.

Granting access unlocks Settings. DockFlip then uses your preferences for its menu bar icon and global shortcut. If you revoke access, DockFlip stops monitoring, closes Settings, hides its icons, and returns to the welcome window.

### Menu bar controls

- **Click** the icon to pause or resume DockFlip, open **Settings…** (`⌘,`), or choose **Quit DockFlip** (`⌘Q`). If monitoring stops unexpectedly, choose **Restart Monitoring**.
- **Right-click** or **Control-click** to choose **Hide App**, **Minimize All**, **Minimize Front**, **Manage App Rules…**, or **About DockFlip**.
- **Option-click** to choose **Copy Diagnostic Summary** or **Manage App Rules…**.

The default global shortcut for Settings is `⌃⌥⌘.`. If you hide the menu bar icon, you can also reopen DockFlip from Applications or Spotlight.

---

## Quick FAQ

<details>
<summary><strong>Why does it need Accessibility permission? Does it phone home?</strong></summary>

macOS requires Accessibility access for an app to tell which Dock icon you clicked and to hide or minimize another app’s windows.

DockFlip runs locally without analytics or automatic crash reporting. It doesn’t record keystrokes, read your clipboard, or capture the screen. For details, see [Security & Privacy (中文)](SECURITY.md).

</details>

<details>
<summary><strong>Why didn’t a full-screen window minimize?</strong></summary>

Native macOS full-screen windows can’t be minimized directly. To avoid unexpectedly pulling away windows on other Spaces, DockFlip leaves native full-screen windows alone in Minimize mode. If you’d rather tuck them away too, set that app’s rule to **Hide App**.

</details>

<details>
<summary><strong>Clicking a Dock icon didn’t do anything — what should I check?</strong></summary>

1. If the menu bar icon is missing, reopen DockFlip from Applications. Complete the welcome steps if prompted.
2. Check that DockFlip is enabled in **Settings → General**. Choose **Restart Monitoring** in the menu bar if it appears.
3. Make sure the app is in front and its rule in **Settings → App Rules** isn’t set to **Use macOS**.

</details>

---

## Companion app

DockFlip and [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) are sister open-source utilities for the two edges of your Mac screen — **DockFlip handles the bottom edge (the Dock), and TopSwitch handles the top edge (the menu bar)**. Each works completely on its own, and together they make one-handed mouse navigation feel effortless.

<p align="center">
  <img src="assets/series-companion.svg" alt="TopSwitch and DockFlip macOS screen-edge companion suite" width="100%">
</p>

| App | Screen edge | What it does | Links |
| --- | --- | --- | --- |
| **DockFlip** (this repo) | Bottom · Dock | Click the active app’s Dock icon to hide or minimize it | [Download](https://github.com/Gotit-zhx/dock-flip/releases/latest) |
| [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) | Top · Menu Bar | Scroll in the menu bar to switch Spaces, or hold `⌥ Option` to switch apps | [Repo](https://github.com/Gotit-zhx/top-switch) · [Download](https://github.com/Gotit-zhx/top-switch/releases/latest) |

---

## Feedback & docs

Use the links below or choose a form from [**Settings → About**](assets/about.png) under **Feedback**. GitHub issues are public, so please leave out personal information.

- [Ask a question](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.md) · [Suggest a feature](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.md) · [Report a bug](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.md) · [Browse issues](https://github.com/Gotit-zhx/dock-flip/issues)

<p align="center">
  <a href="GUIDE.md">User Guide (中文)</a> ·
  <a href="README.md">Docs Index</a> ·
  <a href="HOMEBREW.md">Homebrew</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <sub>Made by <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> &nbsp;·&nbsp; <a href="../LICENSE">MIT License</a></sub>
</p>
