# DockFlip User Guide

[Overview](../README.md) · [Website](https://gotit-zhx.github.io/dock-flip/) · [Install](#install) · [First-time setup](#first-time-setup) · [Menu bar](#menu-bar-controls) · [Settings](#settings) · [FAQ](FAQ.md) · [Feedback](#feedback) · [简体中文](zh-Hans/GUIDE.md)

---

## Install

Requires **macOS 13 or later** (native on both Apple silicon and Intel Macs).

### Direct download

1. Download the latest `.dmg` from [**GitHub Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest).
2. Open the DMG and drag **DockFlip** into **Applications**.
3. Launch DockFlip from Applications or Spotlight.

<details>
<summary><strong>macOS says it can’t verify the developer?</strong></summary>

DockFlip is a free, self-signed open-source app and isn’t notarized through Apple’s paid program, so macOS may pause on first launch.

- Confirm you downloaded it from this repository’s [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) (you can also verify the matching `.sha256` file).
- Follow [Apple’s official instructions](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security** to allow it.
- If macOS ever warns that the file is damaged or harmful, stop and delete it instead of opening it.

</details>

### Homebrew

> Review the [cask definition](../Casks/dockflip.rb) (mirrored in [`Gotit-zhx/homebrew-tap`](https://github.com/Gotit-zhx/homebrew-tap)). Using the fully qualified cask name taps the repository and authorizes only `dockflip` automatically — no separate `brew tap` or `brew trust` step needed.

```bash
brew install --cask gotit-zhx/tap/dockflip
```

For upgrading, uninstalling, or verifying checksums, see [Homebrew & Verification (中文)](HOMEBREW.md).

---

## First-time setup

Until you grant Accessibility access, only the welcome window is available. Closing it quits DockFlip.

<p align="center">
  <a href="assets/onboarding-sheet-en.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/onboarding-sheet-en-dark.png">
      <img src="assets/onboarding-sheet-en.png" width="480" alt="DockFlip welcome window with Allow in System Settings">
    </picture>
  </a>
</p>

1. Click **Allow in System Settings** or press Return.
2. Turn on **DockFlip** in the permission list. If it’s missing, drag the DockFlip row from the guide card into the list or click `+` to add it from Applications, then make sure its switch is on.
3. When you see **Access granted**, click **Get Started** (if previously paused, click **Resume** first).
4. Click the frontmost app’s Dock icon to hide it, and click again to bring it back.

If the pane doesn’t open automatically, go to **System Settings → Privacy & Security** and choose **Accessibility** (**Device Control and Data Access** on macOS 27 or later).

Once granted, DockFlip unlocks Settings and applies your preferences. If you revoke access later, DockFlip stops monitoring, closes Settings, hides its icons, and returns to the welcome window.

---

## Menu bar controls

- **Click** — Pause or resume DockFlip, open **Settings…** (`⌘,`), or **Quit DockFlip** (`⌘Q`). If monitoring is interrupted, choose **Restart Monitoring**.
- **Right-click** (or **Control-click**) — Change the default action, open **Manage App Rules…**, or open **About DockFlip**.
- **Option-click** — Choose **Copy Diagnostic Summary** or **Manage App Rules…**.

The default global shortcut for Settings is **`⌃⌥⌘.`**. If you hide the menu bar icon, reopen DockFlip from Applications or Spotlight to reach Settings.

---

## Settings

DockFlip hides the whole app by default. Use **Behavior**, **App Rules**, and **General** to tailor it to your workflow.

You can change the default action in **Settings → Behavior** or by right-clicking the menu bar icon. An app with its own rule keeps that rule when you change the default. To use **Smart Minimize**, select it for that app in **App Rules**.

After you resize Settings vertically, longer content scrolls within the height you chose. The window shrinks when the content gets shorter than that height. Changing tabs or languages recalculates the height.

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
          <img src="assets/settings-window-en.png" width="420" alt="Minimize All with restore and current desktop options">
        </picture>
      </a>
    </td>
    <td width="50%" align="center" valign="middle">
      <a href="assets/general-en.png">
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="assets/general-en-dark.png">
          <img src="assets/general-en.png" width="420" alt="Menu bar and Dock icon visibility, language, and Settings shortcut">
        </picture>
      </a>
    </td>
  </tr>
</table>

- **Minimize All / Minimize Front** — Put away all visible windows or just the frontmost one. Keep **Current Desktop Only** enabled to leave other Spaces untouched.
- **Cycle Windows** — Bring the next visible window on this desktop to the front. Covered windows count, and minimized windows stay minimized. When only one window is visible, click to minimize it and click again to restore just that window. If you hid the app with `⌘H`, the first click lets macOS show it again.
- **Smart Minimize** — Remembers only the windows it minimized on the current desktop. If you’re comparing two PDFs in Preview while a third was already minimized manually, only those two come back.
- **App Rules** — Press `⌘N` or drag an `.app` into **Settings → App Rules** to set per-app actions (including **Use macOS** for apps like Finder). Click the minus button to remove a rule.
- **Right-Click to Close Windows** — This is on by default. To disable it, go to **Behavior → Mission Control & App Exposé**. DockFlip sends the close request as soon as you press the right mouse button on a window preview. Dragging away before releasing the button won’t cancel it.
- **Native Dock gestures** — Right-clicks, long presses, modifier-clicks (`⌘ / ⌥ / ⌃ / ⇧`), icon reordering, and file drag-and-drop continue to work natively.

> [!TIP]
> If you prefer Minimize mode and want to avoid Dock thumbnails piling up, enable **Minimize windows into application icon** in **System Settings → Desktop & Dock**.

---

## FAQ & Troubleshooting

<details>
<summary><strong>Why does DockFlip need Accessibility access? Does it collect data?</strong></summary>

DockFlip uses Accessibility access to identify the Dock icon you clicked, hide apps, minimize or switch windows, and close windows when you right-click their previews.

DockFlip runs 100% locally without network requests, analytics, or automatic crash reporting. It never logs keystrokes, reads your clipboard, or captures the screen. See [Security & Privacy (中文)](SECURITY.md) for full details.

</details>

<details>
<summary><strong>Why didn’t a native full-screen window minimize?</strong></summary>

macOS can’t minimize native full-screen windows. Even with **Hide App If Windows Can’t Minimize** enabled, DockFlip skips hiding if it would also hide windows on another desktop (with **Current Desktop Only** on) or hide other visible windows in **Minimize Front** mode. To hide a full-screen app reliably, assign **Hide App** to it in **App Rules**.

</details>

<details>
<summary><strong>Clicking a Dock icon didn’t do anything — what should I check?</strong></summary>

1. If the menu bar icon is missing, reopen DockFlip from Applications and finish setup if prompted, or turn on **Show Icon in Menu Bar** under **General**.
2. Make sure DockFlip is enabled in **Settings → General**. If **Restart Monitoring** appears in the menu bar, click it.
3. Confirm the app is currently frontmost and its rule in **Settings → App Rules** isn’t set to **Use macOS**.
4. If only one mouse fails, check its button mapping. DockFlip accepts left clicks from the HID and session layers. A shortcut or a press without a matching release won’t trigger a normal click.

</details>

<details>
<summary><strong>How do I reset settings or uninstall DockFlip?</strong></summary>

- **Reset**: Click **Reset to Defaults…** at the bottom of **Settings → General** (keeps Login Items and system permissions intact).
- **Uninstall**: Quit DockFlip and move it to the Trash, or run `brew uninstall --cask dockflip` (add `--zap` to also remove preferences).

</details>

---

## Feedback

You can reach feedback forms from [**Settings → About**](assets/about-en.png) or directly on GitHub (issues are public; please omit personal info):

- [Ask a question](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.yml) · [Suggest a feature](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.yml) · [Report a bug](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.yml) · [Browse issues](https://github.com/Gotit-zhx/dock-flip/issues)

---

**Companion app**: [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) lets you scroll in the menu bar to switch Spaces or apps. Both work independently. [Download TopSwitch](https://github.com/Gotit-zhx/top-switch/releases/latest) · [Docs Index](README.md) · [@Gotit-zhx](https://github.com/Gotit-zhx) · [MIT License](../LICENSE)
