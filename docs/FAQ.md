# DockFlip FAQ & Troubleshooting

[Overview](../README.md) · [Website](https://gotit-zhx.github.io/dock-flip/faq/) · [User Guide](GUIDE.md) · [Comparison](https://gotit-zhx.github.io/dock-flip/compare/) · [Security & Privacy](SECURITY.md) · [简体中文](zh-Hans/FAQ.md)

[Permissions & Privacy](#permissions--privacy) · [Install & Gatekeeper](#install--gatekeeper) · [Troubleshooting Clicks](#clicking-a-dock-icon-does-nothing--what-should-i-check) · [Windows & System Behavior](#windows--system-behavior) · [Alternatives & Comparison](#alternatives--comparison)

---

## Permissions & Privacy

### Why does DockFlip need Accessibility permission? Does it collect any data?

macOS requires Accessibility permission so DockFlip can identify which Dock icon you clicked, hide or minimize windows, and close windows when you right-click previews in Mission Control or App Exposé.

DockFlip runs **100% locally** on your Mac:
- Zero network requests, zero analytics, and zero automatic crash uploads.
- Never logs keystrokes, never reads your clipboard, and never captures screen pixels.
- Zero external Swift package dependencies (`Package.swift`). Full source audit map is in [Security & Privacy](SECURITY.md).

### How do I grant Accessibility manually if the guide card doesn't appear?

Click **Allow in System Settings** in the welcome window, or open **System Settings → Privacy & Security**:
- **macOS 27 and later**: open **Device Control and Data Access**.
- **Earlier macOS versions**: open **Accessibility**.

Enable **DockFlip** in the list. If it is missing, click `+` below the list to add `/Applications/DockFlip.app` and turn the switch on.

### How do I revoke Accessibility permission later?

Turn off **DockFlip** under **System Settings → Privacy & Security → Accessibility**. DockFlip detects revocation immediately, stops event monitoring, closes Settings, and hides its icons.

---

## Install & Gatekeeper

### macOS says it can't verify the developer on first launch — why?

DockFlip is a free, MIT-licensed open-source app signed with a persistent project self-signing certificate instead of Apple's paid notarization program. Persistent signing keeps it free while preserving Accessibility permissions across updates.

1. Confirm you downloaded the `.dmg` from official [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) and verify the matching `.sha256` checksum ([instructions](HOMEBREW.md#checksum-verification)).
2. Follow [Apple's official Gatekeeper guide](https://support.apple.com/en-us/102445) under **System Settings → Privacy & Security** to allow opening it.
3. If macOS reports the file is damaged or harmful, stop immediately, delete it, and re-check the download source.

### Why does it ask for Accessibility again after upgrading or building from source?

Quit the older DockFlip instance before replacing it. If you compiled from source yourself (with a different signing identity) or launched a copy outside `/Applications`, ensure you are opening `/Applications/DockFlip.app` and toggle Accessibility off and back on once.

### How do I reset settings or completely uninstall DockFlip?

- **Reset settings**: Click **Reset to Defaults…** at the bottom of **Settings → General** (preserves Login Items and Accessibility permission).
- **Manual uninstall**: Quit DockFlip and move `/Applications/DockFlip.app` to the Trash.
- **Homebrew uninstall**: Run `brew uninstall --cask dockflip` (add `--zap` to also delete `~/Library/Preferences/com.dockflip.app.plist`).

---

## Clicking a Dock icon does nothing — what should I check?

| Symptom | Fix |
| --- | --- |
| Menu bar icon is missing | Reopen DockFlip from Applications or Spotlight. Complete onboarding if prompted, or turn on **Show Icon in Menu Bar** in **Settings → General**. |
| Menu shows **Resume DockFlip** | DockFlip was paused. Click **Resume DockFlip** or toggle **Enable DockFlip** in **Settings → General**. |
| Menu shows **Restart Monitoring** | Click **Restart Monitoring**, or click **Retry** in **Settings → General**. |
| Enabled, but clicking one app does nothing | 1. Confirm that app is currently **frontmost**.<br>2. Check **Settings → App Rules** to make sure it isn't set to **Use macOS**.<br>3. Test with a regular non-fullscreen window first. |

### Why does my trackpad work while an external mouse button doesn't?

DockFlip reads left-click press and release events across both the macOS HID and login-session layers (and deduplicates events forwarded by mouse utilities). If a mouse driver maps a button to a keyboard shortcut, modifier-click, or omits the release event, DockFlip cannot recognize a standard single click. Map that button back to a normal left click to verify.

---

## Windows & System Behavior

### Will Cycle Windows bring back windows I minimized?

Cycle Windows skips minimized windows and includes windows covered by others on this desktop. When only one window is visible, click the active app’s Dock icon to minimize it. Click again to restore only that window. If you minimized every window yourself, macOS handles the click.

### What is the difference between Smart Minimize and Minimize All?

Suppose you have 10 PDF windows open in Preview on your current desktop, and you manually minimized 1 of them earlier:
- **Minimize All** (with restore enabled) can un-minimize all 10 windows on the next click.
- **Smart Minimize** minimizes the 9 visible windows on your first click, and restores **only those 9 windows** on your second click—leaving the manually minimized window untouched.

Enable **Smart Minimize** per app under **Settings → App Rules**. Smart Minimize history stays in memory for the current session only.

### How does right-click to close windows in Mission Control & App Exposé work?

In Mission Control or App Exposé, right-click any window thumbnail to close that window immediately without leaving the overview. As of v1.3.4, DockFlip verifies which Space each window belongs to and skips closing if overlapping previews are ambiguous. On the regular desktop, right-clicks pass through in **~23 µs** via SkyLight hit-testing with zero Accessibility overhead. Toggle this anytime in **Settings → Behavior** or the menu bar right-click menu.

### Why didn't a native full-screen window minimize?

macOS cannot minimize native full-screen windows. Even with **Hide App If Windows Can't Minimize** enabled, DockFlip skips hiding when doing so would also hide windows on another desktop (with **Current Desktop Only** enabled) or hide other visible windows in **Minimize Front** mode. To toggle full-screen apps reliably, assign **Hide App** to that app in **Settings → App Rules**.

### Does DockFlip break native Dock right-clicks, long presses, or drag-and-drop?

No. Clicking background, hidden, or unlaunched apps, right-clicking, modifier-clicking (`⌘ / ⌥ / ⌃ / ⇧`), long-pressing for Dock menus, reordering Dock icons, and dragging files onto Dock icons all stay 100% native.

### Minimized thumbnails are piling up on the right side of the Dock — how do I keep it tidy?

Go to **System Settings → Desktop & Dock** and enable **Minimize windows into application icon**, or use DockFlip's default **Hide App** mode.

---

## Alternatives & Comparison

### How does DockFlip compare to Click2Minimize, Supercharge, DockDoor, or uBar?

- **DockFlip** is free, MIT open source, 100% offline, keeps the native macOS Dock, and uniquely combines Hide / Minimize All / Minimize Front, per-app **Smart Minimize**, per-app `Use macOS` overrides, and **right-click to close in Mission Control & App Exposé**.
- **Click2Minimize** and **Supercharge** are paid closed-source utilities; **uBar** is a paid Dock replacement; **DockDoor** focuses on live hover thumbnail previews (and pairs smoothly alongside DockFlip).
- See the full comparison table at [gotit-zhx.github.io/dock-flip/compare/](https://gotit-zhx.github.io/dock-flip/compare/).

### Is DockFlip (Gotit-zhx/dock-flip) the same project as geezery/DockFlip?

No. **DockFlip by Gotit-zhx** (`github.com/Gotit-zhx/dock-flip`, MIT license, bundle ID `com.dockflip.app`, companion to TopSwitch) is an independent project focused purely on zero-popup click-to-hide/minimize/Smart Minimize on active Dock icons and right-clicking Mission Control & App Exposé previews to close them. It is unrelated to `geezery/DockFlip` and does not include Dock hover window lists, Flip 3D `⌘Tab`, or window snapping.

---

## Still need help?

Open **Settings → About → Feedback** or submit an issue on [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose). Option-click the menu bar icon and choose **Copy Diagnostic Summary** to include status details (omit private paths or document titles from screenshots).
