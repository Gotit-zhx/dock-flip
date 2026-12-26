# DockFlip — Agent Engineering Guide

macOS 13.0+ Dock click-to-toggle & Mission Control preview-close utility. Zero third-party deps · Bundle ID `com.dockflip.app` · SwiftPM 5.9+ (`StrictConcurrency`, zero warnings).

## 1. Architecture & Compatibility
- One-way targets: `DockFlipCore` (hot-path geometry/decision, EventTap, SkyLight/AX window logic, settings, L10n, `Log`; never imports SwiftUI) ← `DockFlipApp` (`@MainActor` AppKit/SwiftUI lifecycle, settings panes, ports) ← `DockFlip` (thin `main.swift`).
- Preserve `UserDefaults` keys/migrations, bundle ID, `Resources/Info.plist` metadata, and macOS 13.0+ support.

## 2. Concurrency, Locks & Hot Path
- **Locks**: `os.OSAllocatedUnfairLock` only (no raw `os_unfair_lock_s()` or hot-path `NSLock`; enforced by `lint_hot_path.sh`). Release objects with reentrant `deinit` (e.g., AX observers) outside locks.
- **Isolation**: UI/AppKit controllers, view models, `AppState`, `AppDelegate` are `@MainActor`; run WindowServer / AX / file I/O on explicit background queues or `Task.detached(priority: .utility)`.
- **Hot path (`DockFlipCore`)**:
  - Zero `DispatchQueue.main.sync`, `Thread.sleep`, `usleep`, or `sleep` anywhere in `DockFlipCore`.
  - `DockHitZoneTester` + `DockClickDecisionEngine`: **0 heap allocations** (verified by `ExposeCloseAndPerformanceTests`).
  - No `NSLog`, `print`, or `UserDefaults.standard` on hot path outside `#if DEBUG`; use `os.Logger` (`Log.*`) off-hot-path only.
  - Zero `as!`, `try!`, or `URL(...)!` in production code; keep `--preview-welcome` / `--slow-motion` inside `#if DEBUG`.

## 3. Testing & DI
- **Swift Testing** (`Tests/DockFlipCoreTests`, `Tests/DockFlipAppTests`); mock OS boundaries via `package` protocol ports (no `sed`/`cat >>` harnesses).
- Serialize all AppKit/UI tests under `@Suite("DockFlipApp", .serialized) enum DockFlipAppSuite` and keep Core/App test runs isolated in `make test`.
- Use isolated `UserDefaults(suiteName:)` (cleaned via `defer`), set `isReleasedWhenClosed = false` on offscreen test `NSWindow`s, and never install live global event taps in tests.

## 4. UI, Design System & Localization
- Keep layout/motion/opacity/window constants in `DesignTokens`; honor `InterfaceDisplay` (`highContrast`, `reduceTransparency`, `reduceMotion`).
- Manage settings/onboarding via `NSWindowController` subclasses with concrete root views (no `AnyView`) and `SettingsWindow.minSize`. Measure grouped `Form` height via `PreferenceKey` (`SettingsContentBoundsKey`) — never traverse private `NSScrollView` trees or `.scrollDisabled(true).fixedSize(...)`.
- Attach `accessibilityIdentifier` to interactive controls. Maintain 100% key and format-specifier parity across `en.lproj` and `zh-Hans.lproj` (never `zh_CN`), formatted via `L10n.format(_:_:)`.

## 5. Release Policy & Local Cleanup
- **GitHub Actions default**: Push `vX.Y.Z` tag → `release.yml` (shared `macOS Plugins Signing` cert → GitHub Release → `Casks/dockflip.rb` → `Gotit-zhx/homebrew-tap` → `brew upgrade --cask dockflip`; refresh `pages.yml` after bot Cask bump). Build locally only on explicit user request (`~/.config/macos-plugins/signing.env`, fallback `~/.config/dockflip/signing.env`).
- **Mandatory post-release local cleanup**: After releasing or any local build/packaging, unregister local `.app`/`.previous` bundles under `build/` with `lsregister -u` and delete `build/` so macOS never keeps duplicate `DockFlip.app` copies alongside `/Applications/DockFlip.app`.

## 6. Verification & Sister-Repo (`top-switch`) Sync
```bash
make lint-hot-path   # Hot-path, lock-safety & #if DEBUG boundary check
make lint            # xcrun swift-format lint --strict --parallel
make test            # lint-hot-path + isolated Core & App Swift Testing suites
make bench-core      # -O WMO hot-path micro-benchmark
make build           # Release .app, verify_linked_sdk, ICNS, codesign --verify
```
Keep aligned with `top-switch`: `.swift-format`, strict `Makefile` lint, `.gitignore` (`output/`), shared `scripts/*.sh`, CI/Dependabot/security hygiene (`paths-ignore`, `concurrency`, Node 24 Actions), `.serialized` AppKit test suites, `OSAllocatedUnfairLock` / `DesignTokens` / `InterfaceDisplay` / `PreferenceKey` form sizing, and Section 5 release + cleanup policy.
