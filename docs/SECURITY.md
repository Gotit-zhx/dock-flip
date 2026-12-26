# Security & Privacy

[Overview](../README.md) · [简体中文](zh-Hans/SECURITY.md) · [Docs Index](README.md) · [User Guide](GUIDE.md) · [FAQ](FAQ.md) · [Homebrew & SHA-256](HOMEBREW.md)

## Core Commitments

DockFlip runs **100% locally on your Mac**:

- **Zero networking**: Never connects to remote servers, sends analytics, or uploads crash reports.
- **No content inspection**: Never logs keystrokes, reads your clipboard, or captures screen images.
- **User-initiated links only**: Opens external pages in your default browser only when you explicitly click links under **Settings → About**.

---

## Why Accessibility Permission Is Required & How to Revoke It

macOS requires **Accessibility** permission so DockFlip can identify which Dock icon you clicked and hide, minimize, cycle, or close windows on your behalf. Without permission, DockFlip shows only the welcome onboarding window and quits if closed.

- **During onboarding**: After clicking **Allow in System Settings**, DockFlip reads only the System Settings window's frame and z-order to position the guide card alongside it—never capturing pixels—and stops tracking immediately once the card closes or access is granted.
- **Revoking access anytime**: Open **System Settings → Privacy & Security → Accessibility** (**Device Control and Data Access** on macOS 27+) and turn off **DockFlip**. DockFlip immediately stops event monitoring, closes Settings, hides its status icon, and disables its global shortcut.

---

## Exact Event & API Scope

| Feature / State | Information Processed by DockFlip |
| --- | --- |
| Dock click toggling enabled | Receives left-mouse down/up events across HID and login-session taps, tracking drag briefly only when a toggle may fire. Deduplication inspects recent event numbers, timestamps, sources, coordinates, and modifiers strictly in memory. |
| Identifying the clicked app | Queries the Dock hit item's role, running state, and bundle path, plus the frontmost app's window positions, Space membership, minimized, fullscreen, and focus states. |
| Hiding, minimizing, cycling & restoring | Calls system APIs to hide apps or minimize/focus/restore windows; falls back to the app's native menu minimize command if direct AX minimization is unsupported. |
| Right-click close in Mission Control / Exposé | Identifies the preview under the pointer, verifies owning PID, window ID, and active Space membership, then invokes that window's native `AXCloseButton`. Can be disabled in **Settings → Behavior**. |
| Recording Settings shortcut | Receives key events inside DockFlip only while the recorder is active; stops immediately when finished or unfocused. |
| Menu bar menu | Uses native `NSMenu` handled by macOS; installs no extra outside-click monitors. |
| **Copy Diagnostic Summary** | Writes only app version, monitoring state, Dock position, and rule count to the pasteboard; never reads existing clipboard content or uploads anything. |
| Paused | Immediately stops processing Dock clicks (enabled Settings hotkey remains available). Choose **Quit DockFlip** to exit completely. |

---

## Local-Only Data Storage

All state stays strictly on your Mac:

- **Preferences** (`~/Library/Preferences/com.dockflip.app.plist`): Default click action, interface language, icon visibility, global shortcut, and last selected Settings tab.
- **App Rules**: Stores only the bundle paths and actions you explicitly add (removed immediately when deleted). The running-apps list is held transiently only while the picker sheet is open.
- **Smart Minimize / Cycle state**: Window order, Space ownership, and tracked window references live in memory only and are cleared on quit, rule removal, mode change, or permission revocation.
- **Reset & Login Items**: **Reset to Defaults…** clears preferences and App Rules without altering macOS Login Items or Accessibility permissions.

> [!NOTE]
> **System Compatibility**: DockFlip uses private WindowServer/SkyLight bridges solely for Space membership verification, shortcut conflict checks, and reliable current-Space focus restoration. Major macOS updates may require adapter updates, which are tracked with each OS release.

<details>
<summary>Source Audit Map</summary>

- Onboarding & guide placement: [`PermissionOnboardingController.swift`](../Sources/DockFlipApp/PermissionOnboardingController.swift), [`PermissionGuide.swift`](../Sources/DockFlipApp/PermissionGuide.swift)
- Lifecycle, menu bar & About links: [`AppDelegate.swift`](../Sources/DockFlipApp/AppDelegate.swift), [`StatusMenuController.swift`](../Sources/DockFlipApp/StatusMenuController.swift), [`AboutView.swift`](../Sources/DockFlipApp/AboutView.swift)
- Event taps & Exposé closing: [`DockEventTapService.swift`](../Sources/DockFlipCore/DockEventTapService.swift), [`DockEventTapService+DockClick.swift`](../Sources/DockFlipCore/DockEventTapService+DockClick.swift), [`DockEventTapService+ExposeClose.swift`](../Sources/DockFlipCore/DockEventTapService+ExposeClose.swift), [`ExposeWindowCloser.swift`](../Sources/DockFlipCore/ExposeWindowCloser.swift)
- Window actions & Space resolution: [`SystemAppFlipper.swift`](../Sources/DockFlipCore/SystemAppFlipper.swift), [`WindowMinimizer.swift`](../Sources/DockFlipCore/WindowMinimizer.swift), [`WindowRestorer.swift`](../Sources/DockFlipCore/WindowRestorer.swift), [`SpaceWindowResolver.swift`](../Sources/DockFlipCore/SpaceWindowResolver.swift)
- Shortcuts & local storage: [`Shortcuts.swift`](../Sources/DockFlipCore/Shortcuts.swift), [`GlobalHotKeyMonitor.swift`](../Sources/DockFlipApp/GlobalHotKeyMonitor.swift), [`ShortcutRecorderComponents.swift`](../Sources/DockFlipApp/ShortcutRecorderComponents.swift), [`Models.swift`](../Sources/DockFlipCore/Models.swift), [`LaunchAtLoginManager.swift`](../Sources/DockFlipApp/LaunchAtLoginManager.swift)

</details>

---

## Reporting Bugs & Security Vulnerabilities

- **General bugs & feedback**: Open **Settings → About → Feedback** or use [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose). Redact personal usernames, paths, or document contents from screenshots and avoid posting raw system logs.
- **Security vulnerabilities**: **Do not report security issues in public Issues.** Please submit a private report via [GitHub Security Advisories](https://github.com/Gotit-zhx/dock-flip/security/advisories/new).
