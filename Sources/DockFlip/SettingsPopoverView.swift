import AppKit
import DockFlipCore

/// 菜单栏弹窗只加载 AppKit。控件的选中、按下、键盘焦点和对比度由系统绘制。
@MainActor
final class StatusPopoverViewController: NSViewController {
    private let settings: DockFlipSettings
    private var isTrusted: Bool
    private var isRunning: Bool
    private let onOpenSettings: () -> Void
    private let onOpenOnboarding: () -> Void
    private let onQuit: () -> Void

    var onRetry: (() -> Void)?
    var ruleTarget: (url: URL, name: String)?
    var onManageRules: (() -> Void)?

    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let enableSwitch = NSSwitch()
    private let authorizeButton = NSButton()
    private let retryButton = NSButton()
    private let modePicker = NSSegmentedControl()
    private let rulePicker = NSPopUpButton(frame: .zero, pullsDown: false)

    init(
        settings: DockFlipSettings,
        isTrusted: Bool,
        isRunning: Bool,
        onOpenSettings: @escaping () -> Void,
        onOpenOnboarding: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.settings = settings
        self.isTrusted = isTrusted
        self.isRunning = isRunning
        self.onOpenSettings = onOpenSettings
        self.onOpenOnboarding = onOpenOnboarding
        self.onQuit = onQuit
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        // NSPopover draws the system material. Keep its content transparent so there
        // is a single background on both Liquid Glass and earlier macOS versions.
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])

        func addRow(_ row: NSView) {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        addRow(makeHeader())
        let caption = NSTextField(labelWithString: L10n.string(
            ruleTarget == nil ? "popover.mode.label" : "rules.default.action"
        ))
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = .secondaryLabelColor
        stack.addArrangedSubview(caption)
        stack.setCustomSpacing(6, after: caption)

        modePicker.segmentCount = FlipAction.allCases.count
        modePicker.segmentDistribution = .fillEqually
        modePicker.trackingMode = .selectOne
        modePicker.target = self
        modePicker.action = #selector(selectMode)
        modePicker.cell?.setAccessibilityLabel(caption.stringValue)
        for (index, mode) in FlipAction.allCases.enumerated() {
            modePicker.setLabel(mode.title, forSegment: index)
            modePicker.setToolTip(mode.subtitle, forSegment: index)
        }
        modePicker.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        addRow(modePicker)

        if let ruleTarget {
            addRow(makeRuleRow(url: ruleTarget.url, name: ruleTarget.name))
        }
        let separator = NSBox()
        separator.boxType = .separator
        addRow(separator)
        addRow(makeActions())

        refreshVisualState()
        let width = max(308, ceil(modePicker.intrinsicContentSize.width) + 28)
        root.widthAnchor.constraint(equalToConstant: width).isActive = true
        preferredContentSize = NSSize(width: width, height: ceil(root.fittingSize.height))
        root.setFrameSize(preferredContentSize)
        root.layoutSubtreeIfNeeded()
    }

    private func makeHeader() -> NSView {
        let icon = NSImageView()
        icon.image = AppIconLoader.loadSmallIcon(pointSize: 32)
            ?? NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: nil)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.cell?.setAccessibilityElement(false)
        icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let title = NSTextField(labelWithString: L10n.string("app.name"))
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        statusIcon.cell?.setAccessibilityElement(false)
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        let status = NSStackView(views: [statusIcon, statusLabel])
        status.alignment = .centerY
        status.spacing = 4
        let description = NSStackView(views: [title, status])
        description.orientation = .vertical
        description.alignment = .leading
        description.spacing = 1

        retryButton.title = L10n.string("action.retry")
        retryButton.action = #selector(handleRetry)
        authorizeButton.title = L10n.string("action.authorize")
        authorizeButton.action = #selector(handleAuthorizeTap)
        for button in [retryButton, authorizeButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        enableSwitch.target = self
        enableSwitch.action = #selector(handleToggleChanged(_:))
        enableSwitch.setAccessibilityLabel(L10n.string("behavior.enable.title"))

        let spacer = NSView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        let row = NSStackView(views: [icon, description, spacer, retryButton, enableSwitch, authorizeButton])
        row.alignment = .centerY
        row.spacing = 9
        return row
    }

    private func makeRuleRow(url: URL, name: String) -> NSView {
        let label = NSTextField(labelWithString: name)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.toolTip = url.path
        rulePicker.cell?.setAccessibilityLabel(L10n.format("rules.action", name))
        rulePicker.target = self
        rulePicker.action = #selector(selectRule)
        rulePicker.addItem(withTitle: L10n.string("rules.inherit"))
        rulePicker.menu?.addItem(.separator())
        for behavior in ApplicationBehavior.allCases {
            rulePicker.addItem(withTitle: behavior.title)
            rulePicker.lastItem?.representedObject = behavior.rawValue
            rulePicker.lastItem?.toolTip = behavior.subtitle
        }
        rulePicker.menu?.addItem(.separator())
        rulePicker.addItem(withTitle: L10n.string("rules.manage"))
        rulePicker.lastItem?.representedObject = "manage"
        rulePicker.widthAnchor.constraint(greaterThanOrEqualToConstant: 124).isActive = true
        let spacer = NSView()
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        let row = NSStackView(views: [label, spacer, rulePicker])
        row.alignment = .centerY
        row.spacing = 5
        return row
    }

    private func makeActions() -> NSView {
        func button(_ key: String, symbol: String, shortcut: String, action: Selector) -> NSButton {
            let button = NSButton(title: L10n.string(key), target: self, action: action)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.cell?.setAccessibilityLabel(button.title)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            button.keyEquivalent = shortcut
            button.keyEquivalentModifierMask = .command
            button.toolTip = "\(button.title)  ⌘\(shortcut.uppercased())"
            return button
        }
        let open = button("menu.settings", symbol: "gearshape", shortcut: ",", action: #selector(handleOpenSettings))
        let quit = button("action.quit_app", symbol: "power", shortcut: "q", action: #selector(handleQuit))
        let row = NSStackView(views: [open, quit])
        row.distribution = .fillEqually
        row.spacing = 10
        return row
    }

    func updateStatus(isTrusted: Bool, isRunning: Bool) {
        self.isTrusted = isTrusted
        self.isRunning = isRunning
        if isViewLoaded { refreshVisualState() }
    }

    private func refreshVisualState() {
        let status = MonitoringStatus(isTrusted: isTrusted, isEnabled: settings.isEnabled, isRunning: isRunning)
        statusLabel.stringValue = status.title
        statusIcon.image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        statusIcon.contentTintColor = status.color
        retryButton.isHidden = status != .stopped
        authorizeButton.isHidden = isTrusted
        authorizeButton.keyEquivalent = isTrusted ? "" : "\r"
        enableSwitch.isHidden = !isTrusted
        enableSwitch.state = settings.isEnabled ? .on : .off
        enableSwitch.toolTip = L10n.string(settings.isEnabled ? "popover.toggle.pause_help" : "popover.toggle.resume_help")

        modePicker.selectedSegment = FlipAction.allCases.firstIndex(of: settings.flipAction) ?? 0
        refreshRule()
    }

    @objc private func selectMode() {
        let index = modePicker.selectedSegment
        guard FlipAction.allCases.indices.contains(index) else { return }
        settings.flipAction = FlipAction.allCases[index]
    }

    private func refreshRule() {
        guard let target = ruleTarget else { return }
        let rule = settings.applicationRule(for: target.url)
        let index = rulePicker.itemArray.firstIndex { ($0.representedObject as? String) == rule?.behavior.rawValue }
        rulePicker.selectItem(at: index ?? 0)
        rulePicker.toolTip = rule?.behavior.subtitle ?? target.url.path
    }

    @objc private func selectRule() {
        guard let target = ruleTarget else { return }
        if let value = rulePicker.selectedItem?.representedObject as? String {
            if let behavior = ApplicationBehavior(rawValue: value) {
                settings.setApplicationRule(for: target.url, behavior: behavior)
            } else {
                refreshRule()
                onManageRules?()
                return
            }
        } else {
            settings.removeApplicationRule(for: target.url)
        }
        refreshRule()
    }

    @objc private func handleOpenSettings() { onOpenSettings() }
    @objc private func handleQuit() { onQuit() }
    @objc private func handleRetry() { onRetry?() }
    @objc private func handleAuthorizeTap() { onOpenOnboarding() }

    @objc private func handleToggleChanged(_ sender: NSSwitch) {
        settings.isEnabled = sender.state == .on
        refreshVisualState()
    }
}
