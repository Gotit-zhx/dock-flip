# DockFlip User Guide

[Overview](../README.md) · [Website](https://gotit-zhx.github.io/dock-flip/) · [Docs Index](README.md) · [FAQ](FAQ.md) · [Homebrew & SHA-256](HOMEBREW.md) · [Security & Privacy](SECURITY.md) · [简体中文](zh-Hans/GUIDE.md)

[Install](#install) · [First-time setup](#first-time-setup) · [Menu bar & General](#menu-bar-and-general-settings) · [Click modes](#click-modes) · [App Rules](#app-rules-and-smart-minimize) · [Spaces & Mission Control](#spaces-mission-control-and-native-gestures) · [Shortcuts & reset](#shortcuts-and-reset) · [Feedback](#troubleshooting-and-feedback)

---

## Install

Requires **macOS 13 or later** (Apple Silicon and Intel Universal).

- **Direct download**: Download the latest `.dmg` from [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest), drag **DockFlip.app** into **Applications**, and launch it from Applications or Spotlight.
- **Homebrew**: Install in one command via [`Gotit-zhx/homebrew-tap`](https://github.com/Gotit-zhx/homebrew-tap) (synced with [`Casks/dockflip.rb`](../Casks/dockflip.rb)):

```bash
brew install --cask gotit-zhx/tap/dockflip
```

> [!NOTE]
> DockFlip uses a project self-signing certificate and is not notarized by Apple. If macOS pauses on first launch, see [Checksum verification](HOMEBREW.md#checksum-verification) and [Apple’s instructions](https://support.apple.com/en-us/102445).

---

## First-time setup

DockFlip requires macOS **Accessibility** permission to recognize Dock clicks and manage windows. Before permission is granted, only the welcome window is shown; menu bar icons, settings, and shortcuts remain unavailable.

1. Launch **DockFlip** from **Applications**.
2. Click **Allow in System Settings** (or press Return). A guide card appears beside System Settings.
3. Turn on the switch next to **DockFlip**. If it is not listed, drag the DockFlip row from the guide card into the list—or click `+` to add it from Applications—then enable its switch.
4. Once **Access granted** appears, click **Get Started** (if previously paused, click **Resume** first).
5. Click the active app’s Dock icon: by default, DockFlip hides the app on the first click and shows it again on the next.

<p align="center">
  <a href="assets/onboarding-sheet-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/onboarding-sheet-en-dark.png">
      <img src="assets/onboarding-sheet-en.png" width="480" alt="DockFlip welcome window with Allow in System Settings">
    </picture>
  </a>
</p>

> [!NOTE]
> - **Guide card did not appear?** Click **Allow in System Settings** again, or open **System Settings → Privacy & Security → Accessibility** (**Device Control and Data Access** on macOS 27+).
> - **Closing the welcome window**: Closing the window, pressing `⌘W`, or pressing `Esc` before granting access quits DockFlip.
> - **Permission changes**: Once granted, future launches skip onboarding. If access is revoked later, DockFlip stops monitoring and returns to the welcome window; re-enabling restores your saved preferences.

---

## Menu bar and General settings

- **Left-click**: Pause or resume DockFlip, open **Settings…** (`⌘,`), or **Quit DockFlip** (`⌘Q`). If monitoring is interrupted, choose **Restart Monitoring**.
- **Right-click** (or **Control-click**): Switch the default click action, open **Manage App Rules…**, toggle Mission Control right-click window/desktop close, or open **About DockFlip**.
- **Option-click**: Choose **Copy Diagnostic Summary** or **Manage App Rules…**.

The default global shortcut for Settings is **`⌃⌥⌘.`**. If you hide the menu bar icon and disable the shortcut, reopen DockFlip from Applications or Spotlight to open Settings.

After resizing the Settings window vertically, longer content scrolls within your chosen height; when content shrinks below that height, the window shrinks to fit. Switching tabs or languages recalculates window size automatically.

In **Settings → General**, you can:
- Enable or pause DockFlip, switch between English and Simplified Chinese, and enable **Launch at Login**.
- Configure the global Settings shortcut.
- Toggle **Show Icon in Menu Bar** and **Show Icon in Dock** independently (hiding the menu bar icon reveals a **Quit DockFlip** button at the bottom left of General; enabling the Dock icon also shows DockFlip in `⌘Tab`).

<p align="center">
  <a href="assets/general-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/general-en-dark.png">
      <img src="assets/general-en.png" width="560" alt="DockFlip General settings: icon visibility, language, and Settings shortcut">
    </picture>
  </a>
</p>

---

## Click modes

**Settings → Behavior** and the menu bar right-click menu share the same default action. Per-app [App Rules](#app-rules-and-smart-minimize) take precedence over the default. To use **Smart Minimize**, assign it to specific apps in **App Rules**.

When a Minimize mode is selected, additional options appear for restore behavior, desktop scope, and non-minimizable windows. When the default is **Hide App** or **Cycle Windows** but some App Rules use Minimize, you can expand **Minimize Options** to configure those shared settings.

<p align="center">
  <a href="assets/settings-window-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/settings-window-en-dark.png">
      <img src="assets/settings-window-en.png" width="560" alt="DockFlip Behavior settings">
    </picture>
  </a>
</p>

| Default click action | Effect when clicking the active app’s Dock icon |
| --- | --- |
| **Hide App (default)** | Hides the entire app without adding Dock thumbnails; click again to show it. |
| **Minimize All** | Minimizes all eligible visible windows in scope. |
| **Minimize Front** | Minimizes only the frontmost window; click again to minimize the next. |
| **Cycle Windows** | Cycles through visible windows on the current desktop; minimizes the last visible window and restores only that window on the next click. |

**Cycle Windows** skips minimized windows and includes windows covered by others. For example, if window A covers B and C is minimized, clicking alternates between A and B. If the app was hidden with `⌘H`, the first click lets macOS show it.

**Minimize All / Minimize Front** can enable **Restore All Minimized Windows on Next Click**. When **Current Desktop Only** is on and bulk restore is off, clicking restores the previously frontmost minimized window first.

> [!TIP]
> To avoid minimized thumbnails accumulating on the right side of the Dock in Minimize modes, enable **System Settings → Desktop & Dock → Minimize windows into application icon**.

---

## App Rules and Smart Minimize

Open **Settings → App Rules**, or right-click the menu bar icon and choose **Manage App Rules…**.

- Click **Add App…** (or press `⌘N`) to choose from running apps, or pick another `.app` from disk.
- Drag one or more `.app` bundles onto the list; DockFlip prompts for each new app while preserving existing rules.
- Click the behavior menu on any row to change it, or click the minus button to remove the rule. When more than 5 rules exist, search by app name or path.

Rules match by **bundle path**, so copies in different locations can have separate rules. If an app moves, its rule shows as not found and can be re-added from the new location.

| Rule option | Behavior |
| --- | --- |
| **Use macOS** | Passes the click through to macOS natively (useful for Finder). |
| **Hide App** | Hides the entire app, including windows on other desktops. |
| **Minimize All / Minimize Front** | Overrides minimize scope while using the global Minimize Options. |
| **Cycle Windows** | Cycles visible windows on the current desktop; minimizes the last visible window and restores only that window. |
| **Smart Minimize** | Minimizes visible windows on the current desktop and restores **only the window group minimized by DockFlip**, leaving manually minimized windows alone and never auto-hiding the app. |

### Smart Minimize example

Suppose Preview has 10 PDFs open on the current desktop and you manually minimized 1 of them earlier. With **Smart Minimize** assigned to Preview:
1. First click minimizes the 9 visible PDFs.
2. Next click restores **only those 9 PDFs**, leaving the manually minimized PDF minimized.

> [!NOTE]
> Smart Minimize records exist in memory for the current session only; quitting the app, removing the rule, or revoking Accessibility clears them. When no visible windows or tracked records exist on the current desktop, clicks fall back to macOS. DockFlip’s own Settings window does not support Smart Minimize.

---

## Spaces, Mission Control, and native gestures

Minimize modes keep **Current Desktop Only** enabled by default so actions on Space 1 do not affect windows on Space 2. When displays have separate Spaces, the active Space on each display is included.

| State on current desktop (standard Minimize) | Behavior on Dock click |
| --- | --- |
| Visible windows present | Minimizes according to selected scope when frontmost |
| Only minimized windows present | Restores one or all minimized windows on this desktop |
| No windows here, visible windows on another Space | Lets macOS switch to that Space |
| No windows here, other Spaces only have minimized windows | Lets macOS switch Spaces; if bulk restore is enabled, attempts to restore minimized windows from the most recently used Space |

### Right-click to close windows and desktops

**Right-Click to Close Windows** and **Right-Click to Close Desktops** are both enabled by default and can be toggled independently under **Settings → Behavior → Mission Control & App Exposé** or from the menu bar right-click menu.

- **Close windows**: In Mission Control or App Exposé, right-click any window thumbnail to send its native close request immediately on mouse-down (dragging away before release does not cancel it). DockFlip verifies Space ownership and WindowServer visual z-order for overlapping previews.
- **Close desktops**: In Mission Control’s expanded top Spaces bar, right-click any removable desktop thumbnail to trigger macOS’s native `AXRemoveDesktop` action—identical to clicking the top-left hover `×` button. Windows on that desktop move automatically to the remaining desktop, while the last remaining desktop, full-screen app spaces, and the `+` button are left untouched. Right-clicking Dock icons still opens the system menu.

### Native gestures and safeguards

- Works with trackpads and external mice. If a mouse utility remaps buttons, keep standard left-button press and release intact (see [mouse mapping troubleshooting](FAQ.md#why-does-my-trackpad-work-while-an-external-mouse-button-doesnt)).
- Clicking background, hidden, or unlaunched apps is passed through to macOS.
- Modifier-clicks (`⌘ / ⌥ / ⌃ / ⇧`), drags over `14 pt`, holds over `0.45 s`, or releasing outside the icon pass through to macOS—preserving context menus, long-press menus, icon reordering, and file drag-and-drop.
- Short guard windows after app activation (`250 ms`) and after toggling (`300 ms`) prevent accidental double-triggers.

---

## Shortcuts and reset

In **Settings → General**, click the **Settings Shortcut** field to record a new shortcut (recording while disabled enables it automatically):
- Press `Esc` to cancel; press `Delete` or click **Clear** while recording to clear it.
- Turning off the switch disables the shortcut while keeping the recorded key combination. If a new combination is already claimed by macOS or another app, the prior setting is preserved.

Clicking **Reset to Defaults…** at the bottom of **General** asks for confirmation, then resets preferences, shortcuts, and all App Rules without changing Login Items or Accessibility permissions.

---

## Troubleshooting and feedback

For missed clicks, full-screen windows, upgrade re-authorization, or Login Items, see the [FAQ & Troubleshooting](FAQ.md).

Open [**Settings → About**](assets/about-en.png) (or right-click the menu bar icon → **About DockFlip**) or use GitHub directly (issues are public; redact personal details):

- [Ask a question](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.yml) · [Suggest a feature](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.yml) · [Report a bug](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.yml) · [Browse issues](https://github.com/Gotit-zhx/dock-flip/issues)

---

**Companion app**: [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) scrolls anywhere on the menu bar to switch Spaces or native `⌘Tab` apps. [Download TopSwitch](https://github.com/Gotit-zhx/top-switch/releases/latest) · [Docs Index](README.md) · [@Gotit-zhx](https://github.com/Gotit-zhx) · [MIT License](../LICENSE)
