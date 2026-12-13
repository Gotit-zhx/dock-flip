.PHONY: build test lint-hot-path bench-core test-interactions test-first-launch test-rules-ui test-appearance test-native-windows run install release clean

SWIFT_MODULE_CACHE := $(CURDIR)/.build/swift-module-cache
CLANG_MODULE_CACHE := $(CURDIR)/.build/clang-cache
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

build:
	@./scripts/build_app.sh

lint-hot-path:
	@./scripts/lint_hot_path.sh

bench-core:
	@./scripts/bench_core.sh

test: lint-hot-path
	@mkdir -p "$(SWIFT_MODULE_CACHE)" "$(CLANG_MODULE_CACHE)"
	@CLANG_MODULE_CACHE_PATH="$(CLANG_MODULE_CACHE)" \
	swift run --disable-sandbox --scratch-path .build \
		-Xswiftc -module-cache-path -Xswiftc "$(SWIFT_MODULE_CACHE)" \
		DockFlipTests

test-interactions:
	@set -e; for group in events windows settings lifecycle tap-lifecycle; do \
		bash Tests/Interaction/run.sh "$$group"; \
	done

test-rules-ui:
	@bash Tests/RulesUI/run.sh

test-first-launch:
	@bash Tests/FirstLaunch/run.sh

test-appearance:
	@bash Tests/Appearance/run.sh "$(CURDIR)/build/appearance"

test-native-windows:
	@bash Tests/NativeWindows/run.sh

run: build
	@open build/DockFlip.app

install: build
	@rm -rf /Applications/DockFlip.app
	@cp -R build/DockFlip.app /Applications/DockFlip.app
	@if [ -x "$(LSREGISTER)" ]; then "$(LSREGISTER)" -u "$(CURDIR)/build/DockFlip.app" >/dev/null 2>&1 || true; fi
	@rm -rf build/DockFlip.app
	@echo "✅ 已安装到 /Applications/DockFlip.app"

release:
	@./scripts/package_release.sh "$(VERSION)"

clean:
	@if [ -x "$(LSREGISTER)" ]; then "$(LSREGISTER)" -u "$(CURDIR)/build/DockFlip.app" >/dev/null 2>&1 || true; fi
	@rm -rf .build build
