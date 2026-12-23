# DockFlip Engineering Guidelines (AGENTS.md)

## Architecture & Module Boundaries
- **Zero third-party dependencies**, **macOS 13.0+** deployment target, bundle ID `com.dockflip.app`, SwiftPM 5.9+ (`StrictConcurrency` enabled on every target).
- Three production targets with strict one-way dependencies:
  - `DockFlipCore` — pure hot-path geometry (`DockGeometry`), click decision state machine (`DockClickDecision`), EventTap service (`DockEventTapService*`), WindowServer/SkyLight bridge (`SkyLightBridge`, `SpaceWindowResolver`), AX/Window controllers (`SystemDockItemInspector`, `SystemExposeWindowInspector`, `SystemAppFlipper`, `WindowMinimizer`, `WindowRestorer`, `WindowEligibilityInspector`, `ExposeWindowCloser`), settings & localization (`Models`, `Shortcuts`, `Localization`, `Log`). Never imports SwiftUI.
  - `DockFlipApp` — AppKit window/menu lifecycle (`AppDelegate`, `SettingsToolbar`, `PermissionOnboardingController`, `StatusMenuController`, `GlobalHotKeyMonitor`, `LaunchAtLoginManager`), state & ports (`AppState`, `AppSystemPorts`, `RuntimeStatusStore`, `AccessibilityRecoveryCoordinator`, `SystemSuspensionCoordinator`), SwiftUI settings panes & design system (`DesignTokens`, `DesignComponents`, `SettingsWindowView`, `BehaviorSettingsPane`, `GeneralSettingsPane`, `ApplicationRulesView`, `AboutView`).
  - `DockFlip` — thin executable entry point (`main.swift`) invoking `DockFlipApplication.run()`.
- Preserve all existing `UserDefaults` keys, upgrade migrations, and `Resources/Info.plist` version/build metadata.

## Strict Concurrency, Lock Safety & Hot-Path Discipline
- **Locks**: Use `OSAllocatedUnfairLock` exclusively. Raw `os_unfair_lock_s()` stored properties and `NSLock` in hot paths are forbidden (enforced by `scripts/lint_hot_path.sh`). Never drop objects with reentrant `deinit` (e.g., AX observation tokens) while holding an unfair lock — move them out and release after unlocking.
- **UI isolation**: Mark all UI controllers, view models, `AppState`, and `AppDelegate` `@MainActor`. Offload WindowServer / AX / file I/O to explicit background queues or `Task.detached(priority: .utility)`.
- **Hot-path boundaries (`DockFlipCore`)**:
  - ZERO `DispatchQueue.main.sync`, `Thread.sleep`, `usleep`, or `sleep` anywhere in `DockFlipCore`.
  - Pure hot-path (`DockHitZoneTester` + `DockClickDecisionEngine`) must perform **0 heap allocations** (verified by `ExposeCloseAndPerformanceTests`).
  - No `NSLog`, `print`, or `UserDefaults.standard` in hot-path files outside `#if DEBUG`. Use `os.Logger` (`Log.*`) off the hot path only.
  - Zero `as!`, `try!`, or `URL(...)!` in production code; use typed bridges (`AXElementBridge`, `URLComponents`).
  - Keep debug CLI flags (`--preview-welcome`, `--slow-motion`) strictly inside `#if DEBUG`.

## Dependency Injection & Testing
- Use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) in `Tests/DockFlipCoreTests` and `Tests/DockFlipAppTests`.
- Isolate OS boundaries behind `package` protocol ports (`EventTapPort`, `AXSystemPort`, `WorkspacePort`, `SpaceWindowResolving`, `ActionWaitScheduling`, `AppLifecyclePort`, `EventTapControlling`, `LoginServiceProviding`, `HotKeyRegistering`).
- **NEVER** add `sed` source-rewriting scripts or `cat >>` probe concatenation harnesses; inject mocks through protocol ports and `package` test hooks.
- Always test with isolated `UserDefaults(suiteName:)` domains (removed via `defer`) and never mutate live user preferences or install real global event taps during tests.

## UI, Design System & Localization
- **Single Source of Truth**: Keep spacing, row geometry, corner radii, animation durations, opacity, and window dimensions in `DesignTokens`. Respect `InterfaceDisplay` (`highContrast`, `reduceTransparency`, `reduceMotion`) across all custom views and animations.
- **Window management**: Manage settings and onboarding windows via `NSWindowController` subclasses (`SettingsWindowController`, `PermissionOnboardingController`) with concrete root views (no `AnyView`) and `SettingsWindow.minSize` floor enforcement.
- **Auto-sizing grouped Forms**: Measure real grouped `Form` content bounds via `PreferenceKey` (`SettingsContentBoundsKey` + `.trackFormContentBounds(in:)` + `.observeGroupedFormContentHeight(...)`) inside a named coordinate space — never traverse private `NSScrollView` hierarchies and never wrap grouped `Form` inside `.scrollDisabled(true).fixedSize(...)`.
- **Accessibility**: Attach explicit `accessibilityIdentifier`s to interactive controls and honor VoiceOver labels/announcements.
- **Localization**: Maintain 100% key and format-specifier parity between `en.lproj/Localizable.strings` and `zh-Hans.lproj/Localizable.strings` (use `zh-Hans`, never `zh_CN`, in `Info.plist` and resources). Format parameterized strings via `L10n.format(_:_:)`.

## Verification Commands & Sister-Repo Sync
Run all checks before completing changes:
- `make lint-hot-path` — static hot-path, lock-safety, and zero-leak boundary check
- `make lint` — strict `xcrun swift-format lint --configuration .swift-format -s -r Sources Tests`
- `make test` — `lint-hot-path` + full Swift Testing suites (`DockFlipCoreTests` & `DockFlipAppTests`)
- `make bench-core` — `-O -whole-module-optimization` hot-path micro-benchmark
- `make build` — Release `.app` assembly, `verify_linked_sdk`, icon generation, and codesign verification

### Sister-Repo (`top-switch`) Sync Checklist
When updating shared engineering infrastructure, keep these aligned between `dock-flip` and `top-switch`:
1. `.swift-format` formatting and lint rules
2. `scripts/macos_sdk.sh`, `scripts/lint_hot_path.sh`, `scripts/build_app.sh` (explicit codesign without `--deep`, dynamic `LSMinimumSystemVersion`, exact resource bundle lookup), `scripts/package_release.sh` (`EXIT` trap + `ditto`), `scripts/update_cask.sh` (semver validation + safe `re.subn`)
3. `.github/workflows/ci.yml` (`permissions: contents: read`, `timeout-minutes`, `lint-hot-path` + `lint` + `test` + Universal `build`)
4. Swift Testing + protocol-port DI standards, `OSAllocatedUnfairLock` hygiene, `DesignTokens`, `InterfaceDisplay`, and `PreferenceKey` grouped-`Form` sizing
5. **Release Policy**: Always release via **GitHub Actions** (`release.yml` on `vX.Y.Z` tags → persistent signing → GitHub Release → `Gotit-zhx/homebrew-tap` → `brew upgrade --cask`) by default. Only build or package locally when the user explicitly requests a local build (`scripts/build_app.sh` auto-loads `~/.config/macos-plugins/signing.env`, falling back to `~/.config/dockflip/signing.env`).
