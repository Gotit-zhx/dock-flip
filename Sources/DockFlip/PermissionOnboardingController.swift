import AppKit
import Combine
import CoreGraphics
import DockFlipCore
import Foundation
import SwiftUI

/// 原生 AppKit 文件拖拽图标视图：支持直接将 DockFlip.app 拖入「系统设置 → 辅助功能」列表
private final class DraggableAppIconNSView: NSView, NSDraggingSource {
    private let appIcon: NSImage

    override init(frame frameRect: NSRect) {
        self.appIcon = AppIconLoader.loadSmallIcon(pointSize: frameRect.width)
            ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool {
        false
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        appIcon.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    override func mouseDown(with event: NSEvent) {
        let bundleURL = Bundle.main.bundleURL as NSURL
        let draggingItem = NSDraggingItem(pasteboardWriter: bundleURL)
        let dragImage = appIcon.copy() as? NSImage ?? appIcon
        dragImage.size = bounds.size
        draggingItem.setDraggingFrame(bounds, contents: dragImage)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

struct DraggableAppBundleIconView: NSViewRepresentable {
    let size: CGFloat

    func makeNSView(context: Context) -> NSView {
        DraggableAppIconNSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.invalidateIntrinsicContentSize()
    }
}

@MainActor
final class PermissionOnboardingViewModel: ObservableObject {
    @Published var isAuthorized: Bool = false

    let systemSettingsIcon: NSImage = {
        let paths = [
            "/System/Applications/System Settings.app",
            "/System/Applications/System Preferences.app"
        ]
        for path in paths where FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        return NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: L10n.string("onboarding.system_settings_a11y")) ?? NSImage()
    }()

    var onOpenSystemSettings: (() -> Void)?
}

/// 聚焦授权所需的一个动作。图标本身也能拖到系统设置中。
struct PermissionSheetView: View {
    @ObservedObject var viewModel: PermissionOnboardingViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static let size = NSSize(width: 400, height: 324)
    private let iconSize: CGFloat = 64

    var body: some View {
        Group {
            if viewModel.isAuthorized {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(L10n.string("onboarding.authorized"))
                        .font(.title2.weight(.semibold))
                }
            } else {
                instructions
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.vertical, 20)
        .frame(width: Self.size.width)
        .frame(minHeight: Self.size.height)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: viewModel.isAuthorized)
    }

    private var instructions: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                DraggableAppBundleIconView(size: iconSize)
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.string("app.name"))
                    .accessibilityHint(L10n.string("onboarding.drag_help"))
                    .accessibilityAddTraits(.isImage)
                    .help(L10n.string("onboarding.drag_help"))

                Image(systemName: "arrow.right")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Image(nsImage: viewModel.systemSettingsIcon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityLabel(L10n.string("onboarding.system_settings_a11y"))
            }

            VStack(spacing: 8) {
                Text(L10n.string("onboarding.title"))
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilitySortPriority(1)

                Text(L10n.string("onboarding.explanation"))
                    .font(.body)
            }
            .fixedSize(horizontal: false, vertical: true)

            Button {
                viewModel.onOpenSystemSettings?()
            } label: {
                Text(L10n.string("onboarding.open_settings"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            Text(L10n.string("onboarding.recovery"))
                .font(.callout)
                .foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 授权只由用户在系统设置中管理。
@MainActor
final class PermissionOnboardingController: NSObject, NSWindowDelegate {
    private let viewModel = PermissionOnboardingViewModel()
    private var permissionWindow: NSWindow?
    private var autoCloseWorkItem: DispatchWorkItem?

    var onCompletedAuthorization: (() -> Void)?
    var onDidClose: (() -> Void)?

    override init() {
        super.init()
        viewModel.onOpenSystemSettings = { [weak self] in
            self?.openSystemSettingsAndDock()
        }
    }

    var isShowingAnyUI: Bool {
        permissionWindow?.isVisible ?? false
    }

    func showWelcome() {
        autoCloseWorkItem?.cancel()
        if DockEventTapService.isAccessibilityTrusted() {
            closeAll()
            onCompletedAuthorization?()
            onDidClose?()
            return
        }
        viewModel.isAuthorized = false

        ensureWindow()
        guard let window = permissionWindow else { return }
        window.level = .normal
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func handleAuthorizationGranted() {
        guard !viewModel.isAuthorized else { return }
        viewModel.isAuthorized = true

        guard isShowingAnyUI else {
            closeAll()
            onDidClose?()
            return
        }
        // 成功状态会自动关闭，主动通知 VoiceOver，以免错过短暂的文字反馈。
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: L10n.string("onboarding.authorized"),
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )

        autoCloseWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            // 用户在成功提示期间隐藏应用时，不要再次把设置带到前台。
            let shouldContinue = self.isShowingAnyUI
            self.releaseWindow()
            if shouldContinue { self.onCompletedAuthorization?() }
            self.onDidClose?()
        }
        autoCloseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }

    func handleAuthorizationRevoked() {
        autoCloseWorkItem?.cancel()
        autoCloseWorkItem = nil
        viewModel.isAuthorized = false
    }

    func closeAll() {
        autoCloseWorkItem?.cancel()
        autoCloseWorkItem = nil
        releaseWindow()
    }

    func windowWillClose(_ notification: Notification) {
        autoCloseWorkItem?.cancel()
        autoCloseWorkItem = nil
        permissionWindow?.contentViewController = nil
        permissionWindow?.delegate = nil
        permissionWindow = nil
        onDidClose?()
    }

    private func releaseWindow() {
        guard let window = permissionWindow else { return }
        window.delegate = nil
        window.orderOut(nil)
        window.contentViewController = nil
        window.close()
        permissionWindow = nil
    }

    private func ensureWindow() {
        guard permissionWindow == nil else { return }
        let hosting = NSHostingController(rootView: PermissionSheetView(viewModel: viewModel))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: PermissionSheetView.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.string("app.name")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentViewController = hosting
        // NSHostingController 首次布局可能晚于 showWelcome 中的 center()。
        window.setContentSize(hosting.view.fittingSize)
        self.permissionWindow = window
    }

    private func openSystemSettingsAndDock() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
              NSWorkspace.shared.open(url) else {
            // 直接跳转不可用时，用户可按窗口内的说明手动进入。
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
            return
        }

        ensureWindow()
        permissionWindow?.level = .floating
        permissionWindow?.orderFrontRegardless()
        for delay in [0.35, 0.90] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.dockWindowNearSystemSettings()
            }
        }
    }

    private func dockWindowNearSystemSettings() {
        guard let window = permissionWindow, window.isVisible else { return }
        let windowSize = window.frame.size

        if let settingsRect = findSystemSettingsWindowCocoaRect(),
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(settingsRect) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            let gap: CGFloat = 14
            var originX = settingsRect.minX - windowSize.width - gap
            if originX < visible.minX + 10 {
                originX = settingsRect.maxX + gap
            }
            if originX + windowSize.width > visible.maxX - 10 {
                originX = visible.maxX - windowSize.width - 20
            }
            var originY = settingsRect.midY - windowSize.height / 2.0
            originY = min(max(originY, visible.minY + 16), visible.maxY - windowSize.height - 16)
            window.setFrame(
                NSRect(x: round(originX), y: round(originY), width: windowSize.width, height: windowSize.height),
                display: true,
                animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            )
        }
    }

    private func findSystemSettingsWindowCocoaRect() -> CGRect? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height,
              let infoList = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]] else {
            return nil
        }

        for info in infoList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let owner = info[kCGWindowOwnerName as String] as? String,
                  (owner == "System Settings" || owner == "系统设置" || owner == "System Preferences" || owner == "系统偏好设置"),
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: boundsDict),
                  quartzRect.width >= 300, quartzRect.height >= 200 else {
                continue
            }
            let cocoaY = primaryHeight - quartzRect.maxY
            return CGRect(x: quartzRect.minX, y: cocoaY, width: quartzRect.width, height: quartzRect.height)
        }
        return nil
    }
}
