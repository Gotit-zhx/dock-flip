# Contributing to DockFlip

[Overview](../README.md) · [Docs Index](README.md) · [User Guide](GUIDE.md) · [Security & Privacy](SECURITY.md) · [Homebrew & SHA-256](HOMEBREW.md) · [AGENTS.md](../AGENTS.md)

Contributions of all kinds are welcome—bug reports, documentation improvements, localization fixes, and Swift patches. Please review our [Code of Conduct](../CODE_OF_CONDUCT.md) before participating.

---

## Non-Code Contributions

- **Questions & ideas**: Use **Settings → About → Feedback** or [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) (English or Chinese are both welcome). Include your DockFlip version, macOS version, reproduction steps, and status summary; redact personal data from screenshots.
- **Docs & localization**: PRs improving English or Simplified Chinese (`zh-Hans`) copy are always appreciated.
- **Security vulnerabilities**: Never post exploit details in public Issues—see [Security & Privacy](SECURITY.md#reporting-bugs-and-security-vulnerabilities).

---

## Local Build & Checks

DockFlip targets **macOS 13+** (Apple Silicon & Intel) using SwiftPM 5.9+ ([`Package.swift`](../Package.swift)) with **zero third-party dependencies**. Apple Command Line Tools are sufficient to compile, test, and package locally; distribution verification expects macOS SDK 26+.

Run from the repository root (no Accessibility permission required):

```bash
make test
make build
```

[`make build`](../scripts/build_app.sh) produces and verifies `build/DockFlip.app` (using ad-hoc signing unless persistent signing env is configured).

Common targets:
- `make lint-hot-path`: Verifies hot-path, lock-safety, and `#if DEBUG` boundaries (also runs inside `make test`).
- `make lint`: Strict `xcrun swift-format lint --strict --parallel` across `Sources/` and `Tests/`.
- `make bench-core`: Optimized (`-O -whole-module-optimization`) hot-path micro-benchmark.
- `DOCKFLIP_UNIVERSAL=1 make build`: Builds a Universal (`arm64` + `x86_64`) bundle.
- `make run`: Builds and launches `build/DockFlip.app`.
- `make install`: Builds and replaces `/Applications/DockFlip.app`, then unregisters and deletes `build/DockFlip.app`.
- `make clean`: Unregisters `build/DockFlip.app` and removes `.build/` and `build/`.

---

## Targeted Test Suites

`make test` runs `lint-hot-path` followed by isolated Swift Testing runs for `DockFlipCoreTests` and `DockFlipAppTests` (AppKit UI tests require an active macOS desktop session):

| Command | Coverage |
| --- | --- |
| `make test` | `lint-hot-path` + full [`DockFlipCoreTests`](../Tests/DockFlipCoreTests/) and [`DockFlipAppTests`](../Tests/DockFlipAppTests/) |
| `make test-interactions` | Event tap, window actions, settings, lifecycle, and status menus (via protocol DI) |
| `make test-first-launch` | Isolated-defaults onboarding, unauthorized close-to-quit, revocation, reopen, and upgrade flows |
| `make test-rules-ui` | App Rules list, drag-and-drop validation, search, and behavior selection |
| `make test-appearance` | Bilingual (`en` / `zh-Hans`), light/dark/high-contrast profiles, and auto-resizing Settings window |

Offscreen rendering cannot cover live Dock hit-testing, cross-Space focus transitions, system permission prompts, or live menu bar compositing. Note any areas needing real-Mac verification in your PR.

---

## Architecture & PR Conventions

See [`AGENTS.md`](../AGENTS.md) for the full engineering specification. Key expectations:

- **One-way targets**: [`DockFlipCore`](../Sources/DockFlipCore/) (never imports SwiftUI) ← [`DockFlipApp`](../Sources/DockFlipApp/) (`@MainActor` AppKit/SwiftUI) ← [`DockFlip`](../Sources/DockFlip/main.swift).
- **DI & test isolation**: Mock OS boundaries through `package` protocol ports; never add `sed` source-rewriting or `cat >>` probe scripts. Always isolate `UserDefaults(suiteName:)` and nest AppKit tests under `@Suite("DockFlipApp", .serialized) enum DockFlipAppSuite`.
- **Concurrency & hot path**: Zero warnings under `StrictConcurrency`, `OSAllocatedUnfairLock` only, zero blocking calls in `DockFlipCore`, and 0 heap allocations in `DockHitZoneTester` / `DockClickDecisionEngine`.
- **Bilingual parity**: Keep `en.lproj` and `zh-Hans.lproj` in [`Sources/DockFlipCore/Resources/`](../Sources/DockFlipCore/Resources/) 100% synced in keys and format specifiers.
- **Before opening a PR**: Run `make lint-hot-path`, `make lint`, `make test`, and `make build`. For user-visible changes, update `README.md`, `docs/zh-Hans/README.md`, `docs/GUIDE.md`, `docs/zh-Hans/GUIDE.md`, `docs/FAQ.md`, `docs/zh-Hans/FAQ.md`, `site/content.json`, and `docs/CHANGELOG.md` as applicable, and complete the [PR template](../.github/PULL_REQUEST_TEMPLATE.md).

---

## Maintainer Release Process

Official releases run via **GitHub Actions** by default (shared persistent signing certificate `macOS Plugins Signing`):

1. Bump `CFBundleShortVersionString` and increment `CFBundleVersion` in [`Resources/Info.plist`](../Resources/Info.plist).
2. Add a `## vX.Y.Z` bilingual entry to [`docs/CHANGELOG.md`](CHANGELOG.md), update [`CITATION.cff`](../CITATION.cff) and `site/content.json`, then run `python3 scripts/build_site.py --out _site --sync-root --check`.
3. Push `main` and an annotated `vX.Y.Z` tag. [`.github/workflows/release.yml`](../.github/workflows/release.yml) runs `make test`, builds and signs the Universal `.dmg`, verifies it with [`Tests/Distribution/run.sh`](../Tests/Distribution/run.sh), publishes the GitHub Release, and updates [`Casks/dockflip.rb`](../Casks/dockflip.rb).
4. Trigger/confirm `Gotit-zhx/homebrew-tap` sync and refresh `pages.yml` after the Cask bump commit so the website displays the latest SHA-256.
5. **Post-release local cleanup (mandatory)**: If any local build or packaging was run, unregister local `.app`/`.previous` bundles under `build/` with `lsregister -u` and remove `build/` so macOS never keeps duplicate copies alongside `/Applications/DockFlip.app`.

### Optional Local Distribution Check

Requires persistent signing identity (`~/.config/macos-plugins/signing.env`); ad-hoc builds will fail distribution verification:

```bash
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
make release VERSION="$version"
bash Tests/Distribution/run.sh "build/release/DockFlip-$version.dmg"
```

Pass a previous release `.dmg` as the second argument to verify upgrade designated-requirement continuity and build-number increment. Use [`scripts/update_cask.sh`](../scripts/update_cask.sh) only with the SHA-256 of the published release `.dmg`, then clean up `build/` when done.
