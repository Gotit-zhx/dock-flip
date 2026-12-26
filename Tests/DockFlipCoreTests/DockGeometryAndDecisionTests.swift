import CoreGraphics
import Foundation
import Testing

@testable import DockFlipCore

@Suite("Dock Geometry & Click Decision Engine")
struct DockGeometryAndDecisionTests {
    private let pid: pid_t = 4242

    private func app(
        pid: pid_t? = nil,
        front: Bool = true,
        hidden: Bool = false,
        visible: Bool = true,
        minimized: Bool = false,
        elsewhere: Bool = false
    ) -> DockClickedAppSnapshot {
        DockClickedAppSnapshot(
            pid: pid ?? self.pid,
            isRunning: true,
            isFrontmost: front,
            isHidden: hidden,
            hasVisibleWindowOnCurrentSpace: visible,
            hasMinimizedWindowOnCurrentSpace: minimized,
            hasWindowOnOtherSpace: elsewhere
        )
    }

    @Test("DockHitZoneTester handles bottom/left/right and multi-monitor Quartz rects")
    func dockHitZonesMultiMonitor() {
        let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let external = CGRect(x: 1728, y: 0, width: 2560, height: 1440)

        let bottomZones = DockHitZoneTester.computeDockZones(
            screenQuartzRects: [primary, external],
            orientation: .bottom,
            bandThickness: 200
        )
        #expect(bottomZones.count == 2)
        #expect(DockHitZoneTester.contains(point: CGPoint(x: 864, y: 1100), in: bottomZones))
        #expect(DockHitZoneTester.contains(point: CGPoint(x: 2400, y: 1420), in: bottomZones))
        #expect(!DockHitZoneTester.contains(point: CGPoint(x: 864, y: 500), in: bottomZones))
        #expect(!DockHitZoneTester.contains(point: CGPoint(x: 2400, y: 600), in: bottomZones))

        let leftZones = DockHitZoneTester.computeDockZones(
            screenQuartzRects: [primary],
            orientation: .left,
            bandThickness: 200
        )
        #expect(DockHitZoneTester.contains(point: CGPoint(x: 32, y: 550), in: leftZones))
        #expect(!DockHitZoneTester.contains(point: CGPoint(x: 400, y: 550), in: leftZones))

        let rightZones = DockHitZoneTester.computeDockZones(
            screenQuartzRects: [primary],
            orientation: .right,
            bandThickness: 200
        )
        #expect(DockHitZoneTester.contains(point: CGPoint(x: 1700, y: 550), in: rightZones))
        #expect(!DockHitZoneTester.contains(point: CGPoint(x: 1200, y: 550), in: rightZones))

        // Negative Quartz coordinates above or left of main display (D01)
        let screens = [
            CGRect(x: 0, y: 0, width: 1512, height: 982),
            CGRect(x: -1920, y: -200, width: 1920, height: 1080),
            CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        ]
        for edge in [DockOrientation.left, .bottom, .right] {
            let zones = DockHitZoneTester.computeDockZones(screenQuartzRects: screens, orientation: edge)
            for rect in screens {
                let x = edge == .left ? rect.minX + 1 : (edge == .right ? rect.maxX - 1 : rect.midX)
                let y = edge == .bottom ? rect.maxY - 1 : rect.midY
                #expect(DockHitZoneTester.contains(point: CGPoint(x: x, y: y), in: zones))
                #expect(!DockHitZoneTester.contains(point: CGPoint(x: rect.midX, y: rect.midY), in: zones))
            }
        }
    }

    @Test("DockClickDecisionEngine hide, minimize, debounce and pass-through edge cases")
    func hideMinimizeAndPassThrough() {
        let engine = DockClickDecisionEngine(debounceInterval: 0.18)
        let activeVisible = app(pid: 4242)
        let hideConfig = DockFlipConfig(
            isEnabled: true, flipAction: .hide, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true)

        #expect(
            engine.evaluate(
                event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.0), clickedApp: activeVisible,
                config: hideConfig)
                == .flip(pid: 4242, action: .hide, minimizeScope: .allWindows, fallbackToHide: true)
        )
        #expect(
            engine.evaluate(
                event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.10),
                clickedApp: activeVisible, config: hideConfig)
                == .passThrough
        )

        let minConfig = DockFlipConfig(
            isEnabled: true, flipAction: .minimize, minimizeScope: .frontWindowOnly,
            fallbackToHideOnNonMinimizable: false)
        #expect(
            engine.evaluate(
                event: DockClickEventSnapshot(modifiers: [], clickCount: 1, timestamp: 10.25),
                clickedApp: activeVisible, config: minConfig)
                == .flip(pid: 4242, action: .minimize, minimizeScope: .frontWindowOnly, fallbackToHide: false)
        )

        let edgeEngine = DockClickDecisionEngine(debounceInterval: 0.18)
        let target = app(pid: 1001)
        let disabledConfig = DockFlipConfig(isEnabled: false, flipAction: .hide)
        #expect(
            edgeEngine.evaluate(
                event: DockClickEventSnapshot(timestamp: 1.0), clickedApp: target, config: disabledConfig)
                == .passThrough)

        for mod in [ModifierKeyMask.command, .option, .control, .shift] {
            #expect(
                edgeEngine.evaluate(
                    event: DockClickEventSnapshot(modifiers: mod, clickCount: 1, timestamp: 2.0), clickedApp: target,
                    config: hideConfig) == .passThrough)
        }
        #expect(
            edgeEngine.evaluate(
                event: DockClickEventSnapshot(modifiers: [], clickCount: 3, timestamp: 3.0), clickedApp: target,
                config: hideConfig)
                == .flip(pid: 1001, action: .hide, minimizeScope: .allWindows, fallbackToHide: true)
        )
        #expect(
            edgeEngine.evaluate(
                event: DockClickEventSnapshot(timestamp: 4.0), clickedApp: app(pid: 1002, front: false),
                config: hideConfig) == .passThrough)
        #expect(
            edgeEngine.evaluate(
                event: DockClickEventSnapshot(timestamp: 5.0), clickedApp: app(pid: 1003, hidden: true, visible: false),
                config: hideConfig) == .passThrough)
        #expect(
            edgeEngine.evaluate(
                event: DockClickEventSnapshot(timestamp: 6.0), clickedApp: app(pid: 1004, visible: false),
                config: hideConfig) == .passThrough)
        let notRunning = DockClickedAppSnapshot(
            pid: 0, isRunning: false, isFrontmost: false, isHidden: false, hasVisibleWindowOnCurrentSpace: false)
        #expect(
            edgeEngine.evaluate(
                event: DockClickEventSnapshot(timestamp: 7.0), clickedApp: notRunning, config: hideConfig)
                == .passThrough)
    }

    @Test("Release trigger, drag tolerance, long-press protection and PendingDockClick Equatable")
    func releaseDragLongPressAndEquatable() {
        let engine = DockClickDecisionEngine(
            debounceInterval: 0.18, maxDragDistancePt: DockClickDecisionEngine.defaultMaxDragDistancePt,
            maxClickDurationSeconds: 0.45)
        let config = DockFlipConfig(
            isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true)
        let target = app(pid: 5555)

        let pDrag = engine.evaluatePress(
            event: DockClickEventSnapshot(timestamp: 20.0), downLocation: CGPoint(x: 500, y: 1080), clickedApp: target,
            config: config)
        #expect(pDrag != nil)
        #expect(DockClickDecisionEngine.defaultMaxDragDistancePt == 14.0)
        #expect(engine.isDragExceeded(from: CGPoint(x: 500, y: 1080), to: CGPoint(x: 520, y: 1080)))
        #expect(!engine.isDragExceeded(from: CGPoint(x: 500, y: 1080), to: CGPoint(x: 508, y: 1085)))
        if let pDrag {
            #expect(
                engine.evaluateRelease(pending: pDrag, upLocation: CGPoint(x: 525, y: 1080), upTime: 20.12)
                    == .passThrough)
            // Explicit Equatable must distinguish applicationPath and effectiveConfig
            let a = pDrag.withResolvedContext(applicationPath: "/Applications/A.app", effectiveConfig: config)
            let b = pDrag.withResolvedContext(applicationPath: "/Applications/B.app", effectiveConfig: config)
            #expect(a != b)
        }

        let pHold = engine.evaluatePress(
            event: DockClickEventSnapshot(timestamp: 21.0), downLocation: CGPoint(x: 500, y: 1080), clickedApp: target,
            config: config)
        #expect(pHold != nil)
        if let pHold {
            #expect(
                engine.evaluateRelease(pending: pHold, upLocation: CGPoint(x: 501, y: 1080), upTime: 21.60)
                    == .passThrough)
        }

        let pClick = engine.evaluatePress(
            event: DockClickEventSnapshot(timestamp: 22.0), downLocation: CGPoint(x: 500, y: 1080), clickedApp: target,
            config: config)
        #expect(pClick != nil)
        if let pClick {
            #expect(
                engine.evaluateRelease(pending: pClick, upLocation: CGPoint(x: 507, y: 1084), upTime: 22.09)
                    == .flip(pid: 5555, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true)
            )
        }
    }

    @Test("Rapid toggle, post-activation grace, and restore-all edge cases")
    func rapidToggleAndRestoreEdgeCases() {
        let engine = DockClickDecisionEngine()
        #expect(DockClickDecisionEngine.defaultDebounceIntervalSeconds == 0.30)
        #expect(DockClickDecisionEngine.defaultActivationGraceIntervalSeconds == 0.25)

        let config = DockFlipConfig(isEnabled: true, flipAction: .minimize)
        let appAVisible = app(pid: 7001)
        let appAMinimized = app(pid: 7001, visible: false, minimized: true)
        let appBVisible = app(pid: 7002)

        #expect(
            engine.evaluate(event: .init(clickCount: 1, timestamp: 100.00), clickedApp: appAVisible, config: config)
                == .flip(pid: 7001, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true))
        #expect(
            engine.evaluate(event: .init(clickCount: 2, timestamp: 100.20), clickedApp: appAVisible, config: config)
                == .passThrough)
        #expect(
            engine.evaluate(event: .init(clickCount: 2, timestamp: 100.22), clickedApp: appAMinimized, config: config)
                == .passThrough)
        #expect(
            engine.evaluate(event: .init(clickCount: 1, timestamp: 100.21), clickedApp: appBVisible, config: config)
                == .flip(pid: 7002, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true))
        #expect(
            engine.evaluate(event: .init(clickCount: 2, timestamp: 100.38), clickedApp: appAMinimized, config: config)
                == .restoreAllMinimized(pid: 7001))
        #expect(
            engine.evaluate(event: .init(clickCount: 3, timestamp: 100.50), clickedApp: appAVisible, config: config)
                == .passThrough)
        #expect(
            engine.evaluate(event: .init(clickCount: 3, timestamp: 100.70), clickedApp: appAVisible, config: config)
                == .flip(pid: 7001, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true))

        engine.recordApplicationActivated(pid: 7003, at: 200.00)
        let appC = app(pid: 7003)
        #expect(
            engine.evaluate(event: .init(clickCount: 2, timestamp: 200.12), clickedApp: appC, config: config)
                == .passThrough)
        #expect(
            engine.evaluate(event: .init(clickCount: 3, timestamp: 200.30), clickedApp: appC, config: config)
                == .flip(pid: 7003, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true))

        let restoreOnAll = DockFlipConfig(
            isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true,
            restoreAllMinimizedOnClick: true, currentSpaceOnly: false)
        let restoreOffAll = DockFlipConfig(
            isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true,
            restoreAllMinimizedOnClick: false, currentSpaceOnly: false)
        let restoreOnCurrent = DockFlipConfig(
            isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true,
            restoreAllMinimizedOnClick: true, currentSpaceOnly: true)
        let restoreOffCurrent = DockFlipConfig(
            isEnabled: true, flipAction: .minimize, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true,
            restoreAllMinimizedOnClick: false, currentSpaceOnly: true)
        let hideCfg = DockFlipConfig(
            isEnabled: true, flipAction: .hide, minimizeScope: .allWindows, fallbackToHideOnNonMinimizable: true,
            restoreAllMinimizedOnClick: true)

        let frontMin = app(pid: 8001, visible: false, minimized: true)
        let bgMin = app(pid: 8002, front: false, visible: false, minimized: true)
        let noWin = app(pid: 8005, front: false, visible: false)
        let otherSpace = app(pid: 8006, front: false, visible: false, elsewhere: true)

        let e2 = DockClickDecisionEngine()
        #expect(e2.evaluate(event: .init(timestamp: 10.0), clickedApp: frontMin, config: restoreOffAll) == .passThrough)
        #expect(e2.evaluate(event: .init(timestamp: 10.5), clickedApp: bgMin, config: restoreOffAll) == .passThrough)
        #expect(e2.evaluate(event: .init(timestamp: 11.0), clickedApp: frontMin, config: hideCfg) == .passThrough)
        #expect(
            e2.evaluate(event: .init(timestamp: 12.0), clickedApp: frontMin, config: restoreOnCurrent)
                == .restoreAllMinimized(pid: 8001))
        #expect(
            e2.evaluate(event: .init(timestamp: 12.0), clickedApp: bgMin, config: restoreOnCurrent)
                == .restoreAllMinimized(pid: 8002))
        #expect(
            e2.evaluate(event: .init(timestamp: 12.5), clickedApp: frontMin, config: restoreOffCurrent)
                == .restoreFrontMinimized(pid: 8001))
        #expect(e2.evaluate(event: .init(timestamp: 12.6), clickedApp: noWin, config: restoreOnCurrent) == .passThrough)
        #expect(
            e2.evaluate(event: .init(timestamp: 12.65), clickedApp: otherSpace, config: restoreOnCurrent)
                == .restoreOtherSpaceMRUMinimized(pid: 8006))
        #expect(
            e2.evaluate(event: .init(timestamp: 12.7), clickedApp: otherSpace, config: restoreOffCurrent)
                == .passThrough)
        #expect(
            e2.evaluate(event: .init(timestamp: 13.0), clickedApp: noWin, config: restoreOnAll)
                == .restoreAllMinimized(pid: 8005))
        #expect(
            e2.evaluate(event: .init(clickCount: 2, timestamp: 12.10), clickedApp: bgMin, config: restoreOnCurrent)
                == .passThrough)
        #expect(
            e2.evaluate(
                event: .init(timestamp: 14.0), clickedApp: app(pid: 8003, front: false), config: restoreOnCurrent)
                == .passThrough)
        #expect(
            e2.evaluate(
                event: .init(timestamp: 14.5), clickedApp: app(pid: 8004, front: false, hidden: true, visible: false),
                config: restoreOnCurrent) == .passThrough)

        let pDrag = e2.evaluatePress(
            event: .init(timestamp: 20.0), downLocation: CGPoint(x: 300, y: 1080), clickedApp: bgMin,
            config: restoreOnCurrent)
        #expect(pDrag?.currentSpaceOnly == true)
        if let pDrag {
            #expect(
                e2.evaluateRelease(pending: pDrag, upLocation: CGPoint(x: 330, y: 1080), upTime: 20.10) == .passThrough)
        }
        let pHold = e2.evaluatePress(
            event: .init(timestamp: 21.0), downLocation: CGPoint(x: 300, y: 1080), clickedApp: bgMin,
            config: restoreOnCurrent)
        #expect(pHold != nil)
        if let pHold {
            #expect(
                e2.evaluateRelease(pending: pHold, upLocation: CGPoint(x: 301, y: 1080), upTime: 21.60) == .passThrough)
        }
    }

    @Test("Exhaustive click state matrix and gesture boundaries")
    func clickStateMatrixAndGestureBoundaries() {
        let toggle = [false, true]
        for action in FlipAction.allCases {
            for scope in MinimizeScope.allCases {
                for local in toggle {
                    for all in toggle {
                        for fallback in toggle {
                            let config = DockFlipConfig(
                                flipAction: action, minimizeScope: scope, fallbackToHideOnNonMinimizable: fallback,
                                restoreAllMinimizedOnClick: all, currentSpaceOnly: local
                            )
                            let flip = DockClickDecision.flip(
                                pid: pid, action: action, minimizeScope: action == .cycle ? .frontWindowOnly : scope,
                                fallbackToHide: action == .cycle ? false : fallback)
                            let batch = DockClickDecision.restoreAllMinimized(pid: pid)
                            let global: DockClickDecision = action == .minimize && !local && all ? batch : .passThrough
                            let here: DockClickDecision =
                                if action == .cycle {
                                    .restoreFrontMinimized(pid: pid)
                                } else if action == .minimize && local {
                                    all ? batch : .restoreFrontMinimized(pid: pid)
                                } else { global }
                            let away: DockClickDecision =
                                action == .minimize && local && all ? .restoreOtherSpaceMRUMinimized(pid: pid) : global
                            let cases: [(DockClickedAppSnapshot?, DockClickDecision)] = [
                                (nil, .passThrough),
                                (app(), flip),
                                (app(minimized: true, elsewhere: true), flip),
                                (app(front: false, minimized: true, elsewhere: true), .passThrough),
                                (app(front: false, hidden: true, visible: false, minimized: true), .passThrough),
                                (app(visible: false, minimized: true), here),
                                (app(front: false, visible: false, minimized: true, elsewhere: true), here),
                                (app(visible: false, elsewhere: true), away),
                                (app(front: false, visible: false), global)
                            ]
                            for (target, expected) in cases {
                                let actual = DockClickDecisionEngine().evaluate(
                                    event: .init(timestamp: 1), clickedApp: target, config: config)
                                #expect(actual == expected)
                            }
                        }
                    }
                }
            }
        }

        // All 15 non-empty modifier masks + boundary gesture timing (C02–C05)
        let config = DockFlipConfig(flipAction: .minimize)
        let visible = app()
        let minimized = app(visible: false, minimized: true)
        let flip = DockClickDecision.flip(pid: pid, action: .minimize, minimizeScope: .allWindows, fallbackToHide: true)

        for raw in UInt32(1)...15 {
            let modifiers = ModifierKeyMask(rawValue: raw)
            #expect(ModifierKeyMask.from(cgEventFlags: modifiers.cgEventFlags) == modifiers)
            for target in [visible, minimized] {
                let engine = DockClickDecisionEngine()
                #expect(
                    engine.evaluate(event: .init(modifiers: modifiers), clickedApp: target, config: config)
                        == .passThrough)
                #expect(engine.evaluate(event: .init(timestamp: 0.01), clickedApp: visible, config: config) == flip)
            }
        }

        for target in [visible, minimized] {
            let expected: DockClickDecision = target == visible ? flip : .restoreAllMinimized(pid: pid)
            let boundaries: [(CGFloat, CGFloat, Double, Bool)] = [
                (13.9, 0, 0.449, true), (-14, 0, 0.450, true), (0, 14.1, 0.10, false),
                (10, -10, 0.1, false), (0, 0, 0.451, false), (0, 0, -0.01, false)
            ]
            for (x, y, time, accepted) in boundaries {
                let engine = DockClickDecisionEngine()
                let pending = engine.evaluatePress(
                    event: .init(), downLocation: .zero, clickedApp: target, config: config)
                #expect(pending != nil)
                if let pending {
                    let result = engine.evaluateRelease(pending: pending, upLocation: CGPoint(x: x, y: y), upTime: time)
                    #expect(result == (accepted ? expected : .passThrough))
                    if !accepted {
                        let next = engine.evaluate(
                            event: .init(timestamp: max(0, time) + 0.001), clickedApp: target, config: config)
                        #expect(next == expected)
                    }
                }
            }
        }

        for ms in [249, 250, 251, 299, 300, 301] {
            let event = DockClickEventSnapshot(clickCount: 4, timestamp: Double(ms) / 1000)
            let engine = DockClickDecisionEngine()
            engine.recordApplicationActivated(pid: pid, at: 0)
            #expect(
                engine.evaluate(event: event, clickedApp: visible, config: config) == (ms < 250 ? .passThrough : flip))
            engine.reset()
            _ = engine.evaluate(event: .init(), clickedApp: visible, config: config)
            #expect(
                engine.evaluate(event: event, clickedApp: minimized, config: config)
                    == (ms < 300 ? .passThrough : .restoreAllMinimized(pid: pid)))
            engine.reset()
            _ = engine.evaluate(event: .init(timestamp: 0), clickedApp: minimized, config: config)
            #expect((engine.evaluate(event: event, clickedApp: visible, config: config) == .passThrough) == (ms < 300))
        }
    }
}
