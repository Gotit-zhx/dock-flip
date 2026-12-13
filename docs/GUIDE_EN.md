# DockFlip user guide

[Overview](README_EN.md) · [Install](#install) · [First launch](#first-time-setup) · [Menu bar](#menu-bar-controls) · [Settings](#settings) · [FAQ](#quick-faq) · [Feedback](#feedback) · [中文](GUIDE.md)

## Install

Requires **macOS 13 or later** (native on both Apple Silicon and Intel Macs).

### Direct download

1. Download the latest `.dmg` file from [**Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest).
2. Double-click the DMG and drag **DockFlip** into your **Applications** folder.
3. Open DockFlip from Applications or Spotlight.

<details>
<summary><strong>macOS says it can’t verify the developer?</strong></summary>

DockFlip is a free, self-signed open-source app and isn’t notarized through Apple’s paid program, so macOS may pause the first time you open it.

- Make sure you downloaded it from this repository’s [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) (you can also verify the accompanying `.sha256` checksum file).
- To allow it once, follow [Apple’s official instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security**.
- If macOS ever warns that the file is damaged or harmful, stop and delete it instead of opening it.

</details>

### Homebrew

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

## Settings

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

---

## Quick FAQ

<details>
<summary><strong>Why does it need Accessibility access? What data does it collect?</strong></summary>

macOS requires Accessibility access for an app to tell which Dock icon you clicked and to hide or minimize another app’s windows.

DockFlip runs locally without analytics or automatic crash reporting. It doesn’t record keystrokes, read your clipboard, or capture the screen. For details, see [Security & Privacy (中文)](SECURITY.md).

</details>

<details>
<summary><strong>Why didn’t a full-screen window minimize?</strong></summary>

macOS can’t minimize native full-screen windows. With **Hide App If Windows Can’t Minimize** enabled, DockFlip may hide the whole app. It skips this fallback if **Current Desktop Only** is on and the app has windows on another desktop, or if **Minimize Front** would also hide other visible windows.

</details>

<details>
<summary><strong>Clicking a Dock icon didn’t do anything — what should I check?</strong></summary>

1. If the menu bar icon is missing, reopen DockFlip from Applications. Complete the welcome steps if prompted.
2. Check that DockFlip is enabled in **Settings → General**. Choose **Restart Monitoring** in the menu bar if it appears.
3. Make sure the app is in front and its rule in **Settings → App Rules** isn’t set to **Use macOS**.

</details>

---

## Feedback

You can also submit feedback from [**Settings → About**](assets/about-en.png). GitHub issues are public. Please leave out personal information.

- [Ask a question](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.md) · [Suggest a feature](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.md) · [Report a bug](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.md) · [Browse issues](https://github.com/Gotit-zhx/dock-flip/issues)

## Related links

[**TopSwitch**](https://github.com/Gotit-zhx/top-switch) lets you scroll in the menu bar to switch Spaces or apps. Both apps work independently. [Download TopSwitch](https://github.com/Gotit-zhx/top-switch/releases/latest) · [See both apps](assets/series-companion.svg)

More documentation in Chinese is available in the [docs index](README.md), including [security and privacy](SECURITY.md), the [changelog](CHANGELOG.md) and the [contributing guide](CONTRIBUTING.md).

---

[@Gotit-zhx](https://github.com/Gotit-zhx) · [MIT License](../LICENSE)
