import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// Handles Mission Control & App Exposé right-click window close and background `AXCloseButton` warm-up.
package final class ExposeWindowCloser: ExposeWindowClosing, @unchecked Sendable {
    package static let removeDesktopAction = "AXRemoveDesktop"
    private static let closeButtonCacheTTL: TimeInterval = 8.0

    private struct CachedButton: @unchecked Sendable {
        let pid: pid_t
        let button: AXUIElement
        let expiresAt: TimeInterval
    }

    private let spaceResolver: SpaceWindowResolving
    private let minimizedRegistry: MinimizedWindowSpaceRegistry
    private let axPort: AXSystemPort
    private let workspacePort: WorkspacePort
    private let cacheLock = OSAllocatedUnfairLock(initialState: [CGWindowID: CachedButton]())

    package init(
        spaceResolver: SpaceWindowResolving = SpaceWindowResolver.shared,
        minimizedRegistry: MinimizedWindowSpaceRegistry = .shared,
        axPort: AXSystemPort = SystemAXPort.shared,
        workspacePort: WorkspacePort = SystemWorkspacePort.shared
    ) {
        self.spaceResolver = spaceResolver
        self.minimizedRegistry = minimizedRegistry
        self.axPort = axPort
        self.workspacePort = workspacePort
    }

    package func warmUpCloseTargets(
        _ targets: [ExposeWindowTarget],
        shouldContinue: @Sendable () -> Bool
    ) {
        guard !targets.isEmpty, shouldContinue() else { return }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var widsByPID: [pid_t: Set<CGWindowID>] = [:]
        for target in targets where target.ownerPID > 0 && target.ownerPID != selfPID && target.windowID != 0 {
            if cachedCloseButton(for: target.windowID, pid: target.ownerPID) != nil { continue }
            widsByPID[target.ownerPID, default: []].insert(target.windowID)
        }
        guard !widsByPID.isEmpty else { return }

        let entries = Array(widsByPID)
        DispatchQueue.concurrentPerform(iterations: entries.count) { index in
            let (pid, wantedWIDs) = entries[index]
            guard shouldContinue() else { return }
            guard let app = workspacePort.runningApplication(pid: pid), !app.isTerminated else { return }
            let axApp = AXUIElementCreateApplication(pid)
            AXElementBridge.setTimeout(axApp, seconds: 0.18, port: axPort)
            var remaining = wantedWIDs

            let (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
            if listErr == .success, let windows = windowsRef as? [AXUIElement] {
                for window in windows {
                    guard shouldContinue() else { return }
                    guard let wid = spaceResolver.windowID(for: window), remaining.remove(wid) != nil else { continue }
                    if let btn = extractEnabledCloseButton(from: window, timeout: 0.15) {
                        storeCachedCloseButton(btn, for: wid, pid: pid)
                    }
                }
            }

            for wid in remaining {
                guard shouldContinue() else { return }
                if let window = spaceResolver.findWindowViaRemoteToken(
                    pid: pid, windowID: wid, shouldContinue: shouldContinue),
                    let btn = extractEnabledCloseButton(from: window, timeout: 0.15)
                {
                    storeCachedCloseButton(btn, for: wid, pid: pid)
                }
            }
        }
    }

    @discardableResult
    package func closeWindow(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> Bool {
        guard pid > 0, windowID != 0, shouldContinue() else { return false }

        if pid == ProcessInfo.processInfo.processIdentifier {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let nsApp = NSApp else { return }
                    if let win = nsApp.windows.first(where: { CGWindowID($0.windowNumber) == windowID }) {
                        win.performClose(nil)
                    }
                }
            }
            return true
        }

        if let fastButton = cachedCloseButton(for: windowID, pid: pid) {
            AXElementBridge.setTimeout(fastButton, seconds: 0.25, port: axPort)
            let err = axPort.performAction(fastButton, action: kAXPressAction as CFString)
            removeCachedCloseButton(for: windowID)
            if err == .success {
                minimizedRegistry.removeRestored(pid: pid, windowIDs: [windowID])
                return true
            }
            guard err == .invalidUIElement, shouldContinue() else { return false }
        }

        guard let closeButton = resolveCloseButton(pid: pid, windowID: windowID, shouldContinue: shouldContinue),
            shouldContinue()
        else {
            return false
        }

        AXElementBridge.setTimeout(closeButton, seconds: 0.25, port: axPort)
        guard axPort.performAction(closeButton, action: kAXPressAction as CFString) == .success else { return false }

        minimizedRegistry.removeRestored(pid: pid, windowIDs: [windowID])
        return true
    }

    @discardableResult
    package func closeSpace(
        _ target: ExposeSpaceTarget,
        shouldContinue: () -> Bool
    ) -> Bool {
        guard shouldContinue(), let element = target.element else { return false }
        AXElementBridge.setTimeout(element, seconds: 0.25, port: axPort)
        return axPort.performAction(element, action: Self.removeDesktopAction as CFString) == .success
    }

    // MARK: - Helpers

    private func cachedCloseButton(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        let now = MonotonicClock.uptimeSeconds()
        let result: SendableAXElement? = cacheLock.withLock { cache in
            guard let entry = cache[windowID] else { return nil }
            if entry.pid == pid && now < entry.expiresAt {
                return SendableAXElement(entry.button)
            }
            cache.removeValue(forKey: windowID)
            return nil
        }
        return result?.element
    }

    private func storeCachedCloseButton(_ button: AXUIElement, for windowID: CGWindowID, pid: pid_t) {
        let now = MonotonicClock.uptimeSeconds()
        let entry = CachedButton(pid: pid, button: button, expiresAt: now + Self.closeButtonCacheTTL)
        cacheLock.withLock { cache in
            if cache.count >= 48 {
                cache = cache.filter { $0.value.expiresAt > now }
                if cache.count >= 48 { cache.removeAll(keepingCapacity: true) }
            }
            cache[windowID] = entry
        }
    }

    private func removeCachedCloseButton(for windowID: CGWindowID) {
        _ = cacheLock.withLock { $0.removeValue(forKey: windowID) }
    }

    private func extractEnabledCloseButton(from window: AXUIElement, timeout: Float) -> AXUIElement? {
        AXElementBridge.setTimeout(window, seconds: timeout, port: axPort)
        let (btnErr, closeBtnRef) = axPort.copyAttributeValue(window, attribute: kAXCloseButtonAttribute as CFString)
        guard btnErr == .success, let closeButton = AXElementBridge.asElement(closeBtnRef) else {
            return nil
        }
        AXElementBridge.setTimeout(closeButton, seconds: timeout, port: axPort)
        let (enabledErr, enabledRef) = axPort.copyAttributeValue(
            closeButton, attribute: kAXEnabledAttribute as CFString)
        if enabledErr == .success, (enabledRef as? NSNumber)?.boolValue == false {
            return nil
        }
        return closeButton
    }

    private func resolveCloseButton(
        pid: pid_t,
        windowID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        guard let app = workspacePort.runningApplication(pid: pid), !app.isTerminated else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        AXElementBridge.setTimeout(axApp, seconds: 0.25, port: axPort)
        guard let targetWindow = findAXWindow(in: axApp, pid: pid, matching: windowID, shouldContinue: shouldContinue),
            shouldContinue()
        else {
            return nil
        }
        return extractEnabledCloseButton(from: targetWindow, timeout: 0.20)
    }

    private func findAXWindow(
        in axApp: AXUIElement,
        pid: pid_t,
        matching targetWID: CGWindowID,
        shouldContinue: () -> Bool
    ) -> AXUIElement? {
        let (listErr, windowsRef) = axPort.copyAttributeValue(axApp, attribute: kAXWindowsAttribute as CFString)
        if listErr == .success, let windows = windowsRef as? [AXUIElement] {
            for window in windows {
                guard shouldContinue() else { return nil }
                if spaceResolver.windowID(for: window) == targetWID {
                    return window
                }
            }
        }
        guard shouldContinue() else { return nil }
        for fallbackAttr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            let (err, ref) = axPort.copyAttributeValue(axApp, attribute: fallbackAttr as CFString)
            if err == .success, let win = AXElementBridge.asElement(ref),
                spaceResolver.windowID(for: win) == targetWID
            {
                return win
            }
        }
        guard shouldContinue() else { return nil }
        return spaceResolver.findWindowViaRemoteToken(pid: pid, windowID: targetWID, shouldContinue: shouldContinue)
    }
}
