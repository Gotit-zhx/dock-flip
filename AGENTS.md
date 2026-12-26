# DockFlip — Agent Engineering Guide

macOS 13.0+ Dock click-to-toggle and Mission Control preview-close utility. Zero third-party dependencies. Bundle ID: `com.dockflip.app`. SwiftPM 5.9+ (`StrictConcurrency` enabled on all targets; keep zero warnings).

## 1. Architecture & Boundaries
- Strict one-way targets:
  - `DockFlipCore` — pure hot-path geometry & click decision engine, EventTap service, SkyLight/Space/AX window controllers, settings, localization, logging. Never imports SwiftUI.
  - `DockFlipApp` — `@MainActor` AppKit/SwiftUI lifecycle (`AppDelegate`, `SettingsWindowController`, `PermissionOnboardingController`, `StatusMenuController`, `AppState`, `AppSystemPorts`) and settings panes.
  - `DockFlip` — thin executable entry (`main.swift`) calling `DockFlipApplication.run()`.
- Preserve existing `UserDefaults` keys/migrations, bundle ID, `Resources/Info.plist` version/build metadata, and macOS 13.0+ compatibility.

## 2. Concurrency, Locks & Hot Path
- **Locks**: Use `os.OSAllocatedUnfairLock` exclusively (raw `os_unfair_lock_s()` and hot-path `NSLock` are forbidden by `scripts/lint_hot_path.sh`). Never drop objects with reentrant `deinit` (e.g., AX observation tokens) while holding an unfair lock — move them out and release after unlocking.
- **Isolation**: Mark UI controllers, view models, `AppState`, and `AppDelegate` `@MainActor`. Run blocking WindowServer / AX / file I/O on explicit background queues or `Task.detached(priority: .utility)`.
- **Hot-path rules (`DockFlipCore`)**:
  - Zero `DispatchQueue.main.sync`, `Thread.sleep`, `usleep`, or `sleep` anywhere in `DockFlipCore`.
  - Pure hot path (`DockHitZoneTester`, `DockClickDecisionEngine`) must perform **0 heap allocations** (verified by `ExposeCloseAndPerformanceTests`).
  - No `NSLog`, `print`, or `UserDefaults.standard` on the hot path outside `#if DEBUG`; use `os.Logger` (`Log.*`) off-hot-path only.
  - Zero `as!`, `try!`, or `URL(...)!` in production code; use typed bridges (`AXElementBridge`, `URLComponents`).
  - Keep debug CLI flags (`--preview-welcome`, `--slow-motion`) strictly inside `#if DEBUG`.

## 3. Testing & Dependency Injection
- Use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) in `Tests/DockFlipCoreTests` and `Tests/DockFlipAppTests`.
- Mock OS boundaries via `package` protocol ports (`EventTapPort`, `AXSystemPort`, `WorkspacePort`, `SpaceWindowResolving`, `ActionWaitScheduling`, `AppLifecyclePort`, `EventTapControlling`, `LoginServiceProviding`, `HotKeyRegistering`). Never add `sed` source-rewriting or `cat >>` probe harnesses.
- Serialize all AppKit/UI test suites under `@Suite("DockFlipApp", .serialized) enum DockFlipAppSuite` (and keep `make test` running Core and App targets separately) to prevent `RunLoop.main.run` / `NSWindow` / `L10n` races.
- Isolate preferences with `UserDefaults(suiteName:)` (removed via `defer`), set `isReleasedWhenClosed = false` on offscreen test `NSWindow`s, and never install live global event taps in tests.

## 4. UI, Design System & Localization
- **Design System**: Keep spacing, row geometry, radii, animations, opacities, and window bounds in `DesignTokens`; honor `InterfaceDisplay` (`highContrast`, `reduceTransparency`, `reduceMotion`).
- **Windows & Forms**: Manage settings/onboarding via `NSWindowController` subclasses with concrete root views (no `AnyView`) and `SettingsWindow.minSize` enforcement. Measure grouped `Form` bounds via `PreferenceKey` (`SettingsContentBoundsKey`) — never traverse private `NSScrollView` trees or wrap grouped `Form` in `.scrollDisabled(true).fixedSize(...)`.
- **Accessibility & Localization**: Attach `accessibilityIdentifier` to interactive controls and honor VoiceOver labels/announcements. Maintain 100% key and format-specifier parity between `en.lproj` and `zh-Hans.lproj` (use `zh-Hans`, never `zh_CN`); format parameterized strings with `L10n.format(_:_:)`.

## 5. Release Policy & Local Artifact Cleanup
- **GitHub-first release**: Always release via **GitHub Actions** (`release.yml` on `vX.Y.Z` tag → shared persistent cert `macOS Plugins Signing` → GitHub Release → `Casks/dockflip.rb` → `Gotit-zhx/homebrew-tap` → `brew upgrade --cask dockflip`; refresh `pages.yml` after bot Cask bump so site SHA-256 matches). Build/package locally only when explicitly requested (`scripts/build_app.sh` loads `~/.config/macos-plugins/signing.env`, falling back to `~/.config/dockflip/signing.env`).
- **Post-release local cleanup (mandatory)**: After every release (or local build/packaging/verification), unregister any local app bundles under `build/` via `lsregister -u` and delete `build/` (including `.app`, `.previous`, staging dirs, and `.dmg` copies) so macOS never retains duplicate copies of `DockFlip.app` alongside `/Applications/DockFlip.app`.

## 6. Verification & Sister-Repo (`top-switch`) Sync
```bash
make lint-hot-path    # Static hot-path, lock-safety, and #if DEBUG zero-leak check
make lint             # xcrun swift-format lint --strict --parallel across Sources & Tests
make test             # lint-hot-path + DockFlipCoreTests + DockFlipAppTests (isolated runs)
make bench-core       # -O -whole-module-optimization hot-path micro-benchmark
make build            # Release .app bundle, verify_linked_sdk, ICNS, codesign --verify
```
Keep aligned with `top-switch`:
1. `.swift-format`, `Makefile` strict lint, `.gitignore` (`output/`), and shared shell scripts (`macos_sdk.sh`, `lint_hot_path.sh`, `build_app.sh`, `package_release.sh`, `update_cask.sh`).
2. GitHub workflows (`ci.yml` with `paths-ignore` + `concurrency`, Node 24 Actions, `timeout-minutes`, `dependabot.yml`, `CODE_OF_CONDUCT.md`, secret scanning).
3. Swift Testing + `.serialized` AppKit suites, `OSAllocatedUnfairLock`, `DesignTokens`, `InterfaceDisplay`, and `PreferenceKey` grouped-`Form` sizing.
4. Release policy (shared `macOS Plugins Signing` cert via GitHub Actions) and mandatory post-release local `build/` cleanup.
