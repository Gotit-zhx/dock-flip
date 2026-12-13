<p align="center">
  <img src="assets/app-icon.png" width="104" height="104" alt="DockFlip app icon">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  Click the active app’s Dock icon to hide its windows. Click again to bring them back.
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=release&color=0EA5E9&style=flat-square" alt="Latest Release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-334155?style=flat-square" alt="macOS 13+">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/license-MIT-16A34A?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>Download</strong></a> ·
  <a href="#see-how-it-works">Screenshots</a> ·
  <a href="#install">Install</a> ·
  <a href="../README.md">中文</a>
</p>

<p align="center">
  <a href="assets/app-rules-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/app-rules-en-dark.png">
      <img src="assets/app-rules-en.png" width="792" alt="DockFlip App Rules with macOS behavior for Finder, Smart Minimize for Preview and Minimize Front for Mail">
    </picture>
  </a>
</p>

## See how it works

DockFlip hides the whole app by default. To minimize just the front window in Mail and keep Finder’s usual behavior, choose a separate action for each in **App Rules**.

<table>
  <tr>
    <th width="50%" align="center">Behavior</th>
    <th width="50%" align="center">General</th>
  </tr>
  <tr>
    <td width="50%" align="center" valign="middle">
      <a href="assets/settings-window-en.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="assets/settings-window-en-dark.png">
          <img src="assets/settings-window-en.png" width="420" alt="Minimize All with options for restoring windows and limiting the action to the current desktop">
        </picture>
      </a>
    </td>
    <td width="50%" align="center" valign="middle">
      <a href="assets/general-en.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="assets/general-en-dark.png">
          <img src="assets/general-en.png" width="420" alt="Menu bar and Dock icon visibility, language and the shortcut for opening Settings">
        </picture>
      </a>
    </td>
  </tr>
</table>

- **Minimize** all windows or just the front one. Turn on **Current Desktop Only** to leave other Spaces alone.
- **Smart Minimize** remembers which windows it put away. If you’re comparing two PDFs in Preview and a third was already minimized, only those two come back.
- **Dock controls** still work as usual, including right-clicks, long presses, modifier-clicks and dragging to reorder icons.

Press `⌘N` in **App Rules** or drag an `.app` into the list. Choose **Use Default** to remove its rule.

<details>
<summary>View animated examples</summary>

<table>
  <tr>
    <td width="33%" align="center">
      <img src="assets/demo-hide.svg" width="100%" alt="Hide an app"><br>
      <sub>Hide an app</sub>
    </td>
    <td width="33%" align="center">
      <img src="assets/demo-minimize.svg" width="100%" alt="Minimize windows"><br>
      <sub>Minimize windows</sub>
    </td>
    <td width="33%" align="center">
      <img src="assets/demo-smart-minimize.svg" width="100%" alt="Smart Minimize and restore"><br>
      <sub>Smart Minimize and restore</sub>
    </td>
  </tr>
</table>

</details>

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
  <a href="assets/onboarding-sheet-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/onboarding-sheet-en-dark.png">
      <img src="assets/onboarding-sheet-en.png" width="480" alt="DockFlip welcome window with Allow in System Settings">
    </picture>
  </a>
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

Use the links below or choose a form from [**Settings → About**](assets/about-en.png) under **Feedback**. GitHub issues are public, so please leave out personal information.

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
