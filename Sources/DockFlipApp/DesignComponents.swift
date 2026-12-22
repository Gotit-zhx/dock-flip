import AppKit
import DockFlipCore
import SwiftUI

// Select the property wrapper explicitly. The command-line SDK lacks SwiftUI's State macro plug-in.
typealias ViewState<Value> = SwiftUI.State<Value>

/// Resolve system preferences at render time, including when a visible window changes appearance.
/// A preview can supply the same values locally without writing the user's accessibility settings.
struct InterfaceDisplay: Equatable, Sendable {
    let highContrast: Bool
    let reduceTransparency: Bool
    let reduceMotion: Bool
}

private enum DisplayOverride: EnvironmentKey {
    static let defaultValue: InterfaceDisplay? = nil
}

extension EnvironmentValues {
    var interfaceDisplay: InterfaceDisplay {
        get {
            self[DisplayOverride.self]
                ?? InterfaceDisplay(
                    highContrast: colorSchemeContrast == .increased,
                    reduceTransparency: accessibilityReduceTransparency,
                    reduceMotion: accessibilityReduceMotion
                )
        }
        set { self[DisplayOverride.self] = newValue }
    }
}

/// Form rows use semantic dynamic typography and consistent icon sizing.
struct SettingsRowIcon: View {
    let symbol: String
    var size: CGFloat = DesignTokens.Row.iconSize

    init(symbol: String, size: CGFloat = DesignTokens.Row.iconSize) {
        self.symbol = symbol
        self.size = size
    }

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.body)
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 交给 AppKit 选择合适的图标表示，按 pointSize 缓存缩放副本，避免在 SwiftUI body 中反复拷贝。
@MainActor
enum AppIconLoader {
    private static let baseIcon: NSImage? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap(NSImage.init(contentsOf:))
    private static var sizedCache: [CGFloat: NSImage] = [:]

    static var draggableBundleURL: URL {
        let bundle = Bundle.main
        return bundle.bundleURL.pathExtension == "app"
            ? bundle.bundleURL
            : (bundle.executableURL ?? bundle.bundleURL)
    }

    static func loadSmallIcon(pointSize: CGFloat) -> NSImage? {
        if let cached = sizedCache[pointSize] {
            return cached
        }
        guard let image = baseIcon?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: pointSize, height: pointSize)
        sizedCache[pointSize] = image
        return image
    }

    static func dragIcon(pointSize: CGFloat) -> NSImage {
        if let loaded = loadSmallIcon(pointSize: pointSize) {
            return loaded
        }
        let fallback = NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        if let copied = fallback.copy() as? NSImage {
            copied.size = NSSize(width: pointSize, height: pointSize)
            return copied
        }
        return fallback
    }
}

struct AppBrandIconView: View {
    let size: CGFloat

    init(size: CGFloat) {
        self.size = size
    }

    var body: some View {
        Group {
            if let icon = AppIconLoader.loadSmallIcon(pointSize: size) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "dock.rectangle").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct KeycapComboBadge: View {
    let keys: [String]

    init(keys: [String]) {
        self.keys = keys
    }

    var body: some View {
        Text(verbatim: keys.joined())
            .font(.body.monospacedDigit())
            .lineLimit(1)
            .fixedSize()
    }
}

/// Shared AppKit bundle drag source respecting Reduce Motion and first-mouse activation.
final class BundleDragSourceView: NSView, NSDraggingSource {
    private var start: CGPoint?
    var iconSize: CGFloat = 42
    var bundleURL: URL = AppIconLoader.draggableBundleURL
    var icon: NSImage?
    var ignoreWindowMouseWhileDragging: Bool = true
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((Bool) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { start = nil }

    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let start, hypot(point.x - start.x, point.y - start.y) >= 3,
            let image = icon?.copy() as? NSImage
        else { return }
        self.start = nil
        let item = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        let cursor = convert(point, from: nil)
        image.size = NSSize(width: iconSize, height: iconSize)
        item.setDraggingFrame(
            NSRect(x: cursor.x - iconSize / 2, y: cursor.y - iconSize / 2, width: iconSize, height: iconSize),
            contents: image
        )
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        if ignoreWindowMouseWhileDragging {
            window?.ignoresMouseEvents = true
        }
        onDragBegan?()
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if ignoreWindowMouseWhileDragging {
            window?.ignoresMouseEvents = false
        }
        onDragEnded?(!operation.isEmpty)
    }
}

struct AppBundleDragView: NSViewRepresentable {
    var iconSize: CGFloat = 42
    var ignoreWindowMouseWhileDragging: Bool = true
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((Bool) -> Void)?

    func makeNSView(context: Context) -> BundleDragSourceView {
        BundleDragSourceView()
    }

    func updateNSView(_ view: BundleDragSourceView, context: Context) {
        view.iconSize = iconSize
        view.bundleURL = AppIconLoader.draggableBundleURL
        view.icon = AppIconLoader.dragIcon(pointSize: iconSize)
        view.ignoreWindowMouseWhileDragging = ignoreWindowMouseWhileDragging
        view.onDragBegan = onDragBegan
        view.onDragEnded = onDragEnded
    }
}

/// Shared toggle row used across Settings panes (SSOT for icon/title/subtitle/error/link layout).
struct SettingsToggleRow: View {
    struct ActionLink {
        let title: String
        let identifier: String?
        let action: () -> Void

        init(title: String, identifier: String? = nil, action: @escaping () -> Void) {
            self.title = title
            self.identifier = identifier
            self.action = action
        }
    }

    let symbol: String
    let title: String
    var subtitle: String?
    var subtitleIsError: Bool = false
    var hint: String?
    var link: ActionLink?
    var accessibilityID: String?
    @Binding var isOn: Bool
    @Environment(\.interfaceDisplay) private var display

    var body: some View {
        let content = VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Toggle(isOn: $isOn) {
                HStack(spacing: DesignTokens.Row.iconSpacing) {
                    SettingsRowIcon(symbol: symbol)
                    Text(title)
                    Spacer(minLength: DesignTokens.Spacing.standard)
                }
                .contentShape(Rectangle())
            }
            .toggleStyle(.switch)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title)
            .accessibilityHint(subtitle ?? hint ?? "")
            .modifier(OptionalAccessibilityIdentifier(id: accessibilityID))

            if let subtitle, !subtitle.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.sm) {
                    if subtitleIsError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(display.highContrast ? Color.primary : .orange)
                            .accessibilityHidden(true)
                    }
                    Text(subtitle)
                        .foregroundStyle(subtitleIsError ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                    if let link {
                        Button(link.title, action: link.action)
                            .buttonStyle(.link)
                            .fixedSize()
                            .modifier(OptionalAccessibilityIdentifier(id: link.identifier))
                    }
                }
                .font(.callout)
                .padding(.leading, DesignTokens.Row.indent)
            }
        }
        .padding(.vertical, DesignTokens.Row.verticalPadding)

        if let hint {
            content.help(hint)
        } else {
            content
        }
    }
}

struct OptionalAccessibilityIdentifier: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

// MARK: - SwiftUI PreferenceKey Height Measurement (Zero Private NSScrollView Traversal)

struct SettingsContentBounds: Equatable, Sendable {
    var minY: CGFloat
    var maxY: CGFloat

    var span: CGFloat { max(0, maxY - minY) }
}

struct SettingsContentBoundsKey: PreferenceKey {
    static let defaultValue: SettingsContentBounds? = nil
    static func reduce(value: inout SettingsContentBounds?, nextValue: () -> SettingsContentBounds?) {
        guard let next = nextValue() else { return }
        if let current = value {
            value = SettingsContentBounds(minY: min(current.minY, next.minY), maxY: max(current.maxY, next.maxY))
        } else {
            value = next
        }
    }
}

extension View {
    /// Tracks this view's vertical extent inside a grouped `Form`'s named coordinate space.
    func trackFormContentBounds(in space: String) -> some View {
        background(
            GeometryReader { geo in
                let frame = geo.frame(in: .named(space))
                Color.clear.preference(
                    key: SettingsContentBoundsKey.self,
                    value: SettingsContentBounds(minY: frame.minY, maxY: frame.maxY)
                )
            }
        )
    }

    /// Reports grouped `Form` document height computed from `SettingsContentBoundsKey`.
    func observeGroupedFormContentHeight(
        in space: String,
        verticalPadding: CGFloat,
        onChange: ((CGFloat) -> Void)?
    ) -> some View {
        coordinateSpace(name: space)
            .onPreferenceChange(SettingsContentBoundsKey.self) { bounds in
                guard let bounds, bounds.span > 1 else { return }
                let height = ceil(bounds.span + verticalPadding)
                if height.isFinite, height > 1 {
                    onChange?(height)
                }
            }
    }
}
