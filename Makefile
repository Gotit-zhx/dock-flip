.PHONY: build test lint-hot-path lint format-check bench-core test-interactions test-first-launch test-rules-ui test-appearance run install release clean

SWIFT_MODULE_CACHE := $(CURDIR)/.build/swift-module-cache
CLANG_MODULE_CACHE := $(CURDIR)/.build/clang-cache
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

SWIFT_TEST_CMD = mkdir -p "$(SWIFT_MODULE_CACHE)" "$(CLANG_MODULE_CACHE)" && \
	CLANG_MODULE_CACHE_PATH="$(CLANG_MODULE_CACHE)" \
	swift test --disable-sandbox --enable-swift-testing --disable-xctest --scratch-path .build \
		-Xswiftc -module-cache-path -Xswiftc "$(SWIFT_MODULE_CACHE)"

build:
	@./scripts/build_app.sh

lint-hot-path:
	@./scripts/lint_hot_path.sh

lint:
	@xcrun swift-format lint --strict --parallel --configuration .swift-format -r Sources Tests

format-check: lint

bench-core:
	@./scripts/bench_core.sh

test: lint-hot-path
	@$(SWIFT_TEST_CMD) --filter "DockFlipCoreTests"
	@$(SWIFT_TEST_CMD) --filter "DockFlipAppTests"

test-interactions: lint-hot-path
	@$(SWIFT_TEST_CMD) --filter "EventTapServiceInteractionTests|SystemInspectorsAndWindowsTests|AppLifecycleAndFirstLaunchTests|SettingsAndControlsTests"

test-first-launch:
	@$(SWIFT_TEST_CMD) --filter "firstLaunchAndGuidePlacement"

test-rules-ui:
	@$(SWIFT_TEST_CMD) --filter "RulesEditorTests"

test-appearance:
	@$(SWIFT_TEST_CMD) --filter "appearanceProfilesAndBilingualLabels|settingsNavigationAndWindowAutoResize|statusItemIconsAndAboutLinks"

run: build
	@open build/DockFlip.app

install: build
	@rm -rf /Applications/DockFlip.app
	@ditto build/DockFlip.app /Applications/DockFlip.app
	@if [ -x "$(LSREGISTER)" ]; then "$(LSREGISTER)" -u "$(CURDIR)/build/DockFlip.app" >/dev/null 2>&1 || true; fi
	@rm -rf build/DockFlip.app
	@echo "✅ 已安装到 /Applications/DockFlip.app"

release:
	@./scripts/package_release.sh "$(VERSION)"

clean:
	@if [ -x "$(LSREGISTER)" ]; then "$(LSREGISTER)" -u "$(CURDIR)/build/DockFlip.app" >/dev/null 2>&1 || true; fi
	@rm -rf .build build
