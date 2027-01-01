# Security & Privacy

[Overview](../README.md) · [简体中文](zh-Hans/SECURITY.md) · [Docs Index](README.md) · [User Guide](GUIDE.md) · [FAQ](FAQ.md) · [Homebrew & SHA-256](HOMEBREW.md)

## Local-only operation

DockFlip runs locally on your Mac:

- **No network requests**: Does not connect to remote servers, collect analytics, or upload crash reports.
- **No content inspection**: Does not log keystrokes, read clipboard contents, or capture screen images.
- **User-initiated links only**: Opens external URLs in your default browser only when you click links in **Settings → About**.

---

## Accessibility permission and revocation

macOS requires **Accessibility** permission so DockFlip can identify clicked Dock icons and hide, minimize, cycle, restore, or close windows. Without permission, DockFlip shows only the welcome window and quits if closed.

- **During onboarding**: After clicking **Allow in System Settings**, DockFlip reads only the System Settings window’s bounds and z-order to position the guide card alongside it. It does not capture pixels and stops tracking as soon as the card closes or access is granted.
- **Revoking permission**: Open **System Settings → Privacy & Security → Accessibility** (**Device Control and Data Access** on macOS 27+) and turn off **DockFlip**. DockFlip stops event monitoring, closes Settings, hides its status icon, and disables its global shortcut.

---

## Event and API scope

| Feature or state | Information processed |
| --- | --- |
| Dock click monitoring enabled | Reads left-mouse down/up events across HID and login-session taps, tracking drag briefly only when a click may trigger an action. Deduplication checks recent event numbers, timestamps, sources, coordinates, and modifiers in memory only. |
| Identifying the clicked app | Queries the Dock item’s role, running state, and bundle path, plus the frontmost app’s window positions, Space membership, minimized, full-screen, and focus states. |
| Hiding, minimizing, cycling, and restoring | Calls system APIs to hide apps or minimize, focus, and restore windows; falls back to an app’s menu minimize item when direct AX minimization is unsupported. |
| Right-click close in Mission Control / Exposé | Identifies the window preview or Spaces bar desktop tile under the pointer, verifies owning PID / window ID / active Space (for windows) or `AXRemoveDesktop` support (for removable desktops), then triggers `AXCloseButton` or `AXRemoveDesktop`. Each can be turned off independently in **Settings → Behavior**. |
| Recording the Settings shortcut | Receives key events inside DockFlip only while recording; stops when finished or unfocused. |
| Menu bar menu | Uses native `NSMenu` managed by macOS; installs no extra outside-click monitors. |
| **Copy Diagnostic Summary** | Writes only version, monitoring state, Dock position, and rule count to the pasteboard; does not read existing clipboard contents or upload data. |
| Paused | Stops handling Dock clicks immediately (an enabled Settings shortcut remains active). Choose **Quit DockFlip** to exit the process. |

---

## Locally stored data

All stored state remains on your Mac:

- **Preferences** (`~/Library/Preferences/com.dockflip.app.plist`): Default click action, interface language, icon visibility, global shortcut, and last selected Settings tab.
- **App Rules**: Stores only the bundle paths and actions you add (deleted when the rule is removed). The running-apps list is held only while the picker sheet is open.
- **Smart Minimize and Cycle state**: Window order, Space ownership, and tracked window references are kept in memory only and cleared on quit, rule removal, mode change, or permission revocation.
- **Reset and Login Items**: **Reset to Defaults…** clears preferences and App Rules without changing macOS Login Items or Accessibility permissions.

> [!NOTE]
> **System compatibility**: DockFlip uses private WindowServer/SkyLight bridges for Space verification, shortcut conflict checks, and current-Space focus restoration. Major macOS updates may require bridge updates, which are addressed with OS compatibility releases.

<details>
<summary>Source audit map</summary>

- Onboarding and guide placement: [`PermissionOnboardingController.swift`](../Sources/DockFlipApp/PermissionOnboardingController.swift), [`PermissionGuide.swift`](../Sources/DockFlipApp/PermissionGuide.swift)
- Lifecycle, menu bar, and About links: [`AppDelegate.swift`](../Sources/DockFlipApp/AppDelegate.swift), [`StatusMenuController.swift`](../Sources/DockFlipApp/StatusMenuController.swift), [`AboutView.swift`](../Sources/DockFlipApp/AboutView.swift)
- Event taps and Exposé closing: [`DockEventTapService.swift`](../Sources/DockFlipCore/DockEventTapService.swift), [`DockEventTapService+DockClick.swift`](../Sources/DockFlipCore/DockEventTapService+DockClick.swift), [`DockEventTapService+ExposeClose.swift`](../Sources/DockFlipCore/DockEventTapService+ExposeClose.swift), [`ExposeWindowCloser.swift`](../Sources/DockFlipCore/ExposeWindowCloser.swift)
- Window actions and Space resolution: [`SystemAppFlipper.swift`](../Sources/DockFlipCore/SystemAppFlipper.swift), [`WindowMinimizer.swift`](../Sources/DockFlipCore/WindowMinimizer.swift), [`WindowRestorer.swift`](../Sources/DockFlipCore/WindowRestorer.swift), [`SpaceWindowResolver.swift`](../Sources/DockFlipCore/SpaceWindowResolver.swift)
- Shortcuts and local storage: [`Shortcuts.swift`](../Sources/DockFlipCore/Shortcuts.swift), [`GlobalHotKeyMonitor.swift`](../Sources/DockFlipApp/GlobalHotKeyMonitor.swift), [`ShortcutRecorderComponents.swift`](../Sources/DockFlipApp/ShortcutRecorderComponents.swift), [`Models.swift`](../Sources/DockFlipCore/Models.swift), [`LaunchAtLoginManager.swift`](../Sources/DockFlipApp/LaunchAtLoginManager.swift)

</details>

---

## Reporting bugs and security vulnerabilities

- **General bugs and feedback**: Open **Settings → About → Feedback** or use [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose). Redact personal usernames, paths, and document contents from screenshots and avoid posting raw system logs.
- **Security vulnerabilities**: Do not report security issues in public Issues. Submit a private report via [GitHub Security Advisories](https://github.com/Gotit-zhx/dock-flip/security/advisories/new).
