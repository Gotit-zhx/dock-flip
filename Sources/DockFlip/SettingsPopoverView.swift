import AppKit
import DockFlipCore

/// 纯原生 AppKit 菜单栏弹窗控制器（零 SwiftUI / AttributeGraph / RenderBox 加载，
/// 日常点击状态栏切换模式或启停不引入 ~25 MB SwiftUI 堆内存，毫秒级瞬时弹出）
@MainActor
final class StatusPopoverViewController: NSViewController {
    private let settings: DockFlipSettings
    private let isTrusted: Bool
    private let isRunning: Bool
    private let onOpenSettings: () -> Void
    private let onOpenOnboarding: () -> Void
    private let onQuit: () -> Void

    private let statusDotView = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let modeCardBox = NSView()
    private let hidePillButton = ModePillButton(actionMode: .hide)
    private let minimizePillButton = ModePillButton(actionMode: .minimize)
    private var enableSwitch: NSSwitch?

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
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 268, height: 184))
        root.translatesAutoresizingMaskIntoConstraints = false
        self.view = root

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 10
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 268),
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])

        // 1. 顶部标题与启停开关
        let headerRow = makeHeaderRow()
        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 2. 快捷模式切换卡片（隐藏 / 最小化）
        let modeCard = makeModeCard()
        mainStack.addArrangedSubview(modeCard)
        modeCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 3. 细分隔线
        let separator = NSBox()
        separator.boxType = .separator
        separator.alphaValue = 0.55
        mainStack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 4. 设置与退出快捷行
        let actionsStack = NSStackView()
        actionsStack.orientation = .vertical
        actionsStack.alignment = .leading
        actionsStack.spacing = 2
        actionsStack.translatesAutoresizingMaskIntoConstraints = false

        let settingsRow = PopoverActionRowButton(
            symbol: "gearshape",
            title: L10n.string("menu.settings"),
            shortcut: "⌘,",
            isSecondary: false
        ) { [weak self] in
            self?.onOpenSettings()
        }
        let quitRow = PopoverActionRowButton(
            symbol: "power",
            title: L10n.string("action.quit_app"),
            shortcut: "⌘Q",
            isSecondary: true
        ) { [weak self] in
            self?.onQuit()
        }

        actionsStack.addArrangedSubview(settingsRow)
        actionsStack.addArrangedSubview(quitRow)
        settingsRow.widthAnchor.constraint(equalTo: actionsStack.widthAnchor).isActive = true
        quitRow.widthAnchor.constraint(equalTo: actionsStack.widthAnchor).isActive = true

        mainStack.addArrangedSubview(actionsStack)
        actionsStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        refreshVisualState()
        root.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: 268, height: root.fittingSize.height)
    }

    private func makeHeaderRow() -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = AppIconLoader.loadSmallIcon(pointSize: 28)
            ?? NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: nil)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: L10n.string("app.name"))
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        statusDotView.wantsLayer = true
        statusDotView.layer?.cornerRadius = 3
        statusDotView.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(iconView)
        row.addSubview(titleLabel)
        row.addSubview(statusDotView)
        row.addSubview(statusLabel)

        let trailingControl: NSView
        if !isTrusted {
            let authBtn = NSButton(title: L10n.string("action.authorize"), target: self, action: #selector(handleAuthorizeTap))
            authBtn.bezelStyle = .rounded
            authBtn.controlSize = .small
            authBtn.keyEquivalent = "\r"
            authBtn.translatesAutoresizingMaskIntoConstraints = false
            trailingControl = authBtn
        } else {
            let toggle = NSSwitch()
            toggle.controlSize = .small
            toggle.state = settings.isEnabled ? .on : .off
            toggle.target = self
            toggle.action = #selector(handleToggleChanged(_:))
            toggle.translatesAutoresizingMaskIntoConstraints = false
            self.enableSwitch = toggle
            trailingControl = toggle
        }
        row.addSubview(trailingControl)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 32),

            iconView.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 2),
            iconView.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 1),

            statusDotView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            statusDotView.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            statusDotView.widthAnchor.constraint(equalToConstant: 6),
            statusDotView.heightAnchor.constraint(equalToConstant: 6),

            statusLabel.leadingAnchor.constraint(equalTo: statusDotView.trailingAnchor, constant: 4),
            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),

            trailingControl.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -2),
            trailingControl.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        return row
    }

    private func makeModeCard() -> NSView {
        modeCardBox.wantsLayer = true
        modeCardBox.layer?.cornerRadius = 9
        modeCardBox.layer?.cornerCurve = .continuous
        modeCardBox.layer?.borderWidth = 0.5
        modeCardBox.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: L10n.string("popover.mode.label"))
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.textColor = .secondaryLabelColor
        caption.translatesAutoresizingMaskIntoConstraints = false

        hidePillButton.onClick = { [weak self] in
            self?.settings.flipAction = .hide
            self?.refreshVisualState()
        }
        minimizePillButton.onClick = { [weak self] in
            self?.settings.flipAction = .minimize
            self?.refreshVisualState()
        }

        let pillsRow = NSStackView(views: [hidePillButton, minimizePillButton])
        pillsRow.orientation = .horizontal
        pillsRow.distribution = .fillEqually
        pillsRow.spacing = 6
        pillsRow.translatesAutoresizingMaskIntoConstraints = false

        modeCardBox.addSubview(caption)
        modeCardBox.addSubview(pillsRow)

        NSLayoutConstraint.activate([
            caption.topAnchor.constraint(equalTo: modeCardBox.topAnchor, constant: 8),
            caption.leadingAnchor.constraint(equalTo: modeCardBox.leadingAnchor, constant: 10),
            caption.trailingAnchor.constraint(equalTo: modeCardBox.trailingAnchor, constant: -10),

            pillsRow.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 7),
            pillsRow.leadingAnchor.constraint(equalTo: modeCardBox.leadingAnchor, constant: 10),
            pillsRow.trailingAnchor.constraint(equalTo: modeCardBox.trailingAnchor, constant: -10),
            pillsRow.bottomAnchor.constraint(equalTo: modeCardBox.bottomAnchor, constant: -8),
            pillsRow.heightAnchor.constraint(equalToConstant: 26)
        ])

        return modeCardBox
    }

    private func refreshVisualState() {
        let statusText: String
        let statusColor: NSColor
        if !isTrusted {
            statusText = L10n.string("status.permission_needed")
            statusColor = .systemOrange
        } else if !settings.isEnabled {
            statusText = L10n.string("status.paused")
            statusColor = .secondaryLabelColor
        } else if isRunning {
            statusText = L10n.string("status.active")
            statusColor = .systemGreen
        } else {
            statusText = L10n.string("status.stopped")
            statusColor = .systemOrange
        }

        statusLabel.stringValue = statusText
        statusDotView.layer?.backgroundColor = statusColor.cgColor

        enableSwitch?.state = settings.isEnabled ? .on : .off
        enableSwitch?.toolTip = settings.isEnabled
            ? L10n.string("popover.toggle.pause_help")
            : L10n.string("popover.toggle.resume_help")

        modeCardBox.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
        modeCardBox.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        modeCardBox.alphaValue = (isTrusted && settings.isEnabled) ? 1.0 : 0.6

        hidePillButton.isSelected = (settings.flipAction == .hide)
        minimizePillButton.isSelected = (settings.flipAction == .minimize)
    }

    @objc private func handleAuthorizeTap() {
        onOpenOnboarding()
    }

    @objc private func handleToggleChanged(_ sender: NSSwitch) {
        settings.isEnabled = (sender.state == .on)
        refreshVisualState()
    }
}

/// 原生 AppKit 圆角模式切换胶囊按钮
private final class ModePillButton: NSControl {
    private let actionMode: FlipAction
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")

    var onClick: (() -> Void)?
    var isSelected: Bool = false {
        didSet { updateAppearance() }
    }

    init(actionMode: FlipAction) {
        self.actionMode = actionMode
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: actionMode.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = actionMode.shortTitle
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let contentStack = NSStackView(views: [iconView, titleLabel])
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 5
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    private func updateAppearance() {
        if isSelected {
            layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            iconView.contentTintColor = .white
            titleLabel.textColor = .white
            titleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        } else {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            iconView.contentTintColor = .labelColor
            titleLabel.textColor = .labelColor
            titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        }
    }
}

/// 原生 AppKit 弹窗操作行（带鼠标悬停高亮）
private final class PopoverActionRowButton: NSControl {
    private let onClick: () -> Void
    private var isHovered: Bool = false {
        didSet { updateHoverBackground() }
    }

    init(symbol: String, title: String, shortcut: String, isSecondary: Bool, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        let symCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .regular)
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(symCfg)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 12)
        titleField.textColor = isSecondary ? .secondaryLabelColor : .labelColor
        titleField.translatesAutoresizingMaskIntoConstraints = false

        let shortcutField = NSTextField(labelWithString: shortcut)
        shortcutField.font = .systemFont(ofSize: 11)
        shortcutField.textColor = .tertiaryLabelColor
        shortcutField.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleField)
        addSubview(shortcutField)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),

            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),

            shortcutField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            shortcutField.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }

    private func updateHoverBackground() {
        layer?.backgroundColor = isHovered
            ? NSColor.labelColor.withAlphaComponent(0.065).cgColor
            : NSColor.clear.cgColor
    }
}
