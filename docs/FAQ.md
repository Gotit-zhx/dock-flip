# DockFlip FAQ & Troubleshooting

[Overview](../README.md) · [Website](https://gotit-zhx.github.io/dock-flip/faq/) · [Docs Index](README.md) · [User Guide](GUIDE.md) · [Homebrew & SHA-256](HOMEBREW.md) · [Security & Privacy](SECURITY.md) · [简体中文](zh-Hans/FAQ.md)

[Permissions & privacy](#permissions-and-privacy) · [Install & upgrades](#installation-and-upgrades) · [Troubleshooting clicks](#troubleshooting-clicks) · [Windows & system behavior](#windows-and-system-behavior) · [Comparison](#comparison) · [Feedback](#feedback)

---

## Permissions and privacy

### Why does DockFlip need Accessibility permission, and does it collect data?

macOS requires Accessibility permission so DockFlip can identify clicked Dock icons, hide, minimize, cycle, or restore windows, and close windows or desktops when you right-click thumbnails in Mission Control or App Exposé.

DockFlip runs locally on your Mac:
- No network requests, analytics, or automatic crash uploads.
- Does not log keystrokes, read the clipboard, or capture screen images.
- Zero external Swift package dependencies (`Package.swift`). See [Security & Privacy](SECURITY.md) for the full source audit map.

### How do I grant Accessibility manually if the guide card doesn’t appear?

Click **Allow in System Settings** in the welcome window again, or open **System Settings → Privacy & Security**:
- **macOS 27 and later**: open **Device Control and Data Access**.
- **Earlier macOS versions**: open **Accessibility**.

Enable **DockFlip** in the list. If it is missing, click `+` below the list to add `/Applications/DockFlip.app`, then turn the switch on.

### How do I revoke Accessibility permission later?

Turn off **DockFlip** in the corresponding **System Settings → Privacy & Security** list. DockFlip stops monitoring, closes Settings, and hides its icons immediately.

---

## Installation and upgrades

### macOS says it can’t verify the developer on first launch — why?

DockFlip is signed with a persistent project self-signing certificate rather than Apple’s paid notarization program. Persistent signing preserves Accessibility permissions across updates while keeping the app free.

1. Confirm the `.dmg` came from official [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) and check its `.sha256` file ([instructions](HOMEBREW.md#checksum-verification)).
2. Allow opening it under **System Settings → Privacy & Security** per [Apple’s instructions](https://support.apple.com/en-us/102445).
3. If macOS reports the file is damaged or harmful, stop, delete it, and re-verify the download source.

### Why does it ask for Accessibility again after upgrading or building from source?

Quit the older DockFlip instance before replacing it. If macOS prompts again after an upgrade or a local source build (which uses a different signing identity), confirm you are launching `/Applications/DockFlip.app` and toggle Accessibility off and back on once.

### Launch at Login says “requires approval” — what should I do?

Open **Settings → General**, click **Open Login Items…**, and allow DockFlip in System Settings. If you do not want launch at login, turn off the switch to cancel the request.

### How do I reset settings or uninstall DockFlip?

- **Reset settings**: Click **Reset to Defaults…** at the bottom of **Settings → General** (resets preferences, shortcuts, and App Rules while keeping Login Items and permissions).
- **Manual uninstall**: Quit DockFlip and move `/Applications/DockFlip.app` to the Trash.
- **Homebrew uninstall**: Run `brew uninstall --cask dockflip` (add `--zap` to also remove `~/Library/Preferences/com.dockflip.app.plist`). See [Homebrew & SHA-256](HOMEBREW.md#upgrade-and-uninstall).

---

## Troubleshooting clicks

| Symptom | Check |
| --- | --- |
| Menu bar icon is missing | Reopen DockFlip from Applications or Spotlight. Complete onboarding if prompted, or enable **Show Icon in Menu Bar** in **Settings → General**. |
| Menu shows **Resume DockFlip** | DockFlip is paused. Click **Resume DockFlip** or turn on **Enable DockFlip** in **Settings → General**. |
| Menu shows **Restart Monitoring** | Click **Restart Monitoring**, or click **Retry** in **Settings → General**. |
| Enabled, but clicking an app does nothing | 1. Confirm that app is currently **frontmost**.<br>2. Check **Settings → App Rules** to ensure it is not set to **Use macOS**.<br>3. Test with a regular non-full-screen window. |

### Why does my trackpad work while an external mouse button doesn’t?

DockFlip reads left-click press and release events across both the HID and login-session layers and deduplicates forwarded clicks. If a mouse driver maps a button to a shortcut, modifier-click, or omits the release event, DockFlip cannot recognize a standard single click. Map that button back to a standard left click to compare.

---

## Windows and system behavior

### Will Cycle Windows bring back windows I minimized?

No. Cycle Windows switches only among visible windows on the current desktop (including windows covered by others) and skips minimized windows. When one visible window remains, clicking minimizes it and clicking again restores only that window. If you manually minimized every window, macOS handles the click.

### Why didn’t changing the default action affect a specific app?

Check **Settings → App Rules**. Per-app rules take precedence over the default action, including **Use macOS**. Remove the app’s rule to make it follow the global default.

### What is the difference between Smart Minimize and Minimize All?

Suppose Preview has 10 PDF windows open on the current desktop and you manually minimized 1 of them earlier:
- **Minimize All** (with bulk restore enabled) can restore all 10 windows on the next click.
- **Smart Minimize** minimizes the 9 visible windows on the first click and restores **only those 9 windows** on the next click, leaving the manually minimized window minimized.

> [!NOTE]
> Smart Minimize records live in memory for the current session only and are cleared when the target app quits, the rule is removed, or Accessibility is revoked. DockFlip’s own Settings window does not support Smart Minimize.

### How does right-click to close windows and desktops in Mission Control work?

In Mission Control or App Exposé, right-clicking any window thumbnail triggers its native `AXCloseButton` on mouse-down while keeping the overview open (verifying active Space ownership and visual z-order for overlapping previews). In Mission Control’s expanded top Spaces bar, right-clicking a removable desktop thumbnail triggers macOS’s native `AXRemoveDesktop`—matching the hover `×` button so windows move to the remaining desktop without closing apps, while skipping the last remaining desktop, full-screen app spaces, and the `+` button. Regular desktop right-clicks pass through via SkyLight hit-testing in roughly `23 µs` without Accessibility queries. Both toggles can be switched independently under **Settings → Behavior** or the menu bar right-click menu.

### Why didn’t a native full-screen window minimize?

macOS cannot minimize native full-screen windows. Even with **Hide App If Windows Can’t Minimize** enabled, DockFlip skips hiding when doing so would also hide windows on another Space (with **Current Desktop Only** on) or hide other visible windows in **Minimize Front** mode. To hide a full-screen app consistently, assign **Hide App** in **Settings → App Rules**. Modal confirmation dialogs must also be dismissed first.

### Does DockFlip affect native Dock right-clicks, long presses, or drag-and-drop?

No. Clicking background, hidden, or unlaunched apps, right-clicking, modifier-clicks (`⌘ / ⌥ / ⌃ / ⇧`), long-press menus, icon reordering, and file drag-and-drop are handled by macOS.

### Minimized thumbnails are piling up on the right side of the Dock — how do I keep it tidy?

Enable **System Settings → Desktop & Dock → Minimize windows into application icon**, or use DockFlip’s default **Hide App** mode.

---

## Comparison

### How does DockFlip compare to Click2Minimize, Supercharge, DockDoor, or uBar?

- **DockFlip** is free, MIT open source, runs offline, keeps the native macOS Dock, and combines Hide App, Minimize All/Front, Cycle Windows, per-app Smart Minimize and `Use macOS` overrides, and Mission Control right-click window & desktop closing.
- **Click2Minimize** and **Supercharge** are paid closed-source utilities; **uBar** is a paid Dock replacement; **DockDoor** focuses on hover thumbnail previews and can be used alongside DockFlip.
- See the full comparison table at [gotit-zhx.github.io/dock-flip/compare/](https://gotit-zhx.github.io/dock-flip/compare/).

### Is DockFlip (Gotit-zhx/dock-flip) the same project as geezery/DockFlip?

No. **DockFlip by Gotit-zhx** (`github.com/Gotit-zhx/dock-flip`, MIT license, bundle ID `com.dockflip.app`, sibling to TopSwitch) is an independent project focused on clicking active Dock icons (hide, minimize, Smart Minimize, cycle windows) and right-clicking Mission Control previews to close them. It is unrelated to `geezery/DockFlip` and does not include Dock hover window lists, Flip 3D `⌘Tab`, or window snapping.

---

## Feedback

Open **Settings → About → Feedback** or submit an issue on [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose). Option-click the menu bar icon and choose **Copy Diagnostic Summary** to include status details (redact private paths and document titles from screenshots).
