#!/usr/bin/env bash
set -euo pipefail

# -O 全模块优化核心热路径微基准（不污染主工程 .build 目录）
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dockflip-bench.XXXXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/BenchMain.swift" <<'SWIFT'
import CoreGraphics
import Darwin
import Foundation

extension Bundle {
    static var module: Bundle { .main }
}

@inline(__always)
private func threadCpuNanos() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

@main
struct DockFlipCoreBench {
    static func main() {
        let zones = DockHitZoneTester.computeDockZones(
            screenQuartzRects: [
                CGRect(x: 0, y: 0, width: 1728, height: 1117),
                CGRect(x: 1728, y: 0, width: 2560, height: 1440),
            ],
            orientation: .bottom,
            bandThickness: 180
        )

        // 1. 非 Dock 区域快速拒绝微基准（占日常点击 99%+）
        let fastRejectN = 500_000
        var hits = 0
        for i in 0..<2_000 {
            if DockHitZoneTester.contains(point: CGPoint(x: Double(i % 1500), y: 500), in: zones) { hits &+= 1 }
        }
        let t0 = threadCpuNanos()
        for i in 0..<fastRejectN {
            let p = CGPoint(x: Double((i * 17) % 1700), y: 420.0 + Double(i & 255))
            if DockHitZoneTester.contains(point: p, in: zones) { hits &+= 1 }
        }
        let t1 = threadCpuNanos()
        let rejectNs = Double(t1 - t0) / Double(fastRejectN)

        // 2. 点击决策引擎热路径微基准
        let engine = DockClickDecisionEngine(debounceInterval: 0.18)
        let config = DockFlipConfig(isEnabled: true, flipAction: .hide)
        let clicked = DockClickedAppSnapshot(
            pid: 4242, isRunning: true, isFrontmost: true, isHidden: false, hasVisibleWindowOnCurrentSpace: true
        )
        let decisionN = 100_000
        var flips = 0
        var now = 100.0
        for _ in 0..<1_000 {
            now += 0.25
            if case .flip = engine.evaluate(event: DockClickEventSnapshot(timestamp: now), clickedApp: clicked, config: config) {
                flips &+= 1
            }
        }
        let t2 = threadCpuNanos()
        for _ in 0..<decisionN {
            now += 0.25
            if case .flip = engine.evaluate(event: DockClickEventSnapshot(timestamp: now), clickedApp: clicked, config: config) {
                flips &+= 1
            }
        }
        let t3 = threadCpuNanos()
        let decisionNs = Double(t3 - t2) / Double(decisionN)

        print(String(format: "DockFlipCore (-O WMO) | hit-zone fast-reject: %.2f ns/op (hits=%d) | decision-engine: %.2f ns/op (flips=%d)",
                     rejectNs, hits, decisionNs, flips))
    }
}
SWIFT

swiftc -O -whole-module-optimization -parse-as-library \
    -package-name dock_flip \
    "$ROOT_DIR/Sources/DockFlipCore/CoreConstants.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/Log.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/SkyLightBridge.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/Localization.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/Shortcuts.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/Models.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/DockGeometry.swift" \
    "$ROOT_DIR/Sources/DockFlipCore/DockClickDecision.swift" \
    "$TMP_DIR/BenchMain.swift" \
    -o "$TMP_DIR/dockflip-bench"

"$TMP_DIR/dockflip-bench"
