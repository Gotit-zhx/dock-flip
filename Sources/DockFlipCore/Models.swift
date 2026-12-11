import Combine
import Foundation
import os

/// 点击已显示应用的 Dock 图标时执行的动作
public enum FlipAction: String, CaseIterable, Identifiable, Equatable, Sendable {
    /// 隐藏应用（类似 ⌘H）
    case hide
    /// 最小化窗口（类似 ⌘M）
    case minimize

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hide:
            return L10n.string("flip_action.hide.title")
        case .minimize:
            return L10n.string("flip_action.minimize.title")
        }
    }

    public var shortTitle: String {
        switch self {
        case .hide:
            return L10n.string("flip_action.hide.short")
        case .minimize:
            return L10n.string("flip_action.minimize.short")
        }
    }

    public var subtitle: String {
        switch self {
        case .hide:
            return L10n.string("flip_action.hide.subtitle")
        case .minimize:
            return L10n.string("flip_action.minimize.subtitle")
        }
    }

    public var symbol: String {
        switch self {
        case .hide:
            return "eye.slash.fill"
        case .minimize:
            return "arrow.down.right.and.arrow.up.left"
        }
    }
}

/// 最小化模式下的窗口处理范围
public enum MinimizeScope: String, CaseIterable, Identifiable, Equatable, Sendable {
    /// 最小化该应用当前桌面上的所有可见窗口
    case allWindows
    /// 仅最小化当前最前面的窗口
    case frontWindowOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .allWindows:
            return L10n.string("minimize_scope.all.title")
        case .frontWindowOnly:
            return L10n.string("minimize_scope.front.title")
        }
    }

    public var subtitle: String {
        switch self {
        case .allWindows:
            return L10n.string("minimize_scope.all.subtitle")
        case .frontWindowOnly:
            return L10n.string("minimize_scope.front.subtitle")
        }
    }
}

/// 不可变配置快照，供 CGEventTap 专用线程无锁/极短锁安全读取
public struct DockFlipConfig: Equatable, Sendable {
    public var isEnabled: Bool
    public var flipAction: FlipAction
    public var minimizeScope: MinimizeScope
    public var fallbackToHideOnNonMinimizable: Bool
    public var restoreAllMinimizedOnClick: Bool
    public var currentSpaceOnly: Bool

    public init(
        isEnabled: Bool = true,
        flipAction: FlipAction = .hide,
        minimizeScope: MinimizeScope = .allWindows,
        fallbackToHideOnNonMinimizable: Bool = true,
        restoreAllMinimizedOnClick: Bool = true,
        currentSpaceOnly: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.flipAction = flipAction
        self.minimizeScope = minimizeScope
        self.fallbackToHideOnNonMinimizable = fallbackToHideOnNonMinimizable
        self.restoreAllMinimizedOnClick = restoreAllMinimizedOnClick
        self.currentSpaceOnly = currentSpaceOnly
    }
}

/// 持久化设置与线程安全快照容器
public final class DockFlipSettings: ObservableObject {
    private enum Keys {
        static let isEnabled = "dockflip.isEnabled"
        static let flipAction = "dockflip.flipAction"
        static let minimizeScope = "dockflip.minimizeScope"
        static let fallbackToHideOnNonMinimizable = "dockflip.fallbackToHideOnNonMinimizable"
        static let restoreAllMinimizedOnClick = "dockflip.restoreAllMinimizedOnClick"
        static let currentSpaceOnly = "dockflip.currentSpaceOnly"
        static let hideStatusBarIcon = "dockflip.hideStatusBarIcon"
        static let showInDock = "dockflip.showInDock"
        static let appLanguage = "dockflip.appLanguage"
        static let enableSettingsHotKey = "dockflip.enableSettingsHotKey"
        static let settingsHotKeyKeyCode = "dockflip.settingsHotKeyKeyCode"
        static let settingsHotKeyModifiersRaw = "dockflip.settingsHotKeyModifiersRaw"
    }

    private let defaults: UserDefaults
    private let syncsGlobalLanguage: Bool
    private var snapshotLock = os_unfair_lock_s()
    private var cachedConfig: DockFlipConfig

    @Published public var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            syncSnapshot()
        }
    }

    @Published public var flipAction: FlipAction {
        didSet {
            defaults.set(flipAction.rawValue, forKey: Keys.flipAction)
            syncSnapshot()
        }
    }

    @Published public var minimizeScope: MinimizeScope {
        didSet {
            defaults.set(minimizeScope.rawValue, forKey: Keys.minimizeScope)
            syncSnapshot()
        }
    }

    @Published public var fallbackToHideOnNonMinimizable: Bool {
        didSet {
            defaults.set(fallbackToHideOnNonMinimizable, forKey: Keys.fallbackToHideOnNonMinimizable)
            syncSnapshot()
        }
    }

    @Published public var restoreAllMinimizedOnClick: Bool {
        didSet {
            defaults.set(restoreAllMinimizedOnClick, forKey: Keys.restoreAllMinimizedOnClick)
            syncSnapshot()
        }
    }

    @Published public var currentSpaceOnly: Bool {
        didSet {
            defaults.set(currentSpaceOnly, forKey: Keys.currentSpaceOnly)
            syncSnapshot()
        }
    }

    @Published public var hideStatusBarIcon: Bool {
        didSet {
            defaults.set(hideStatusBarIcon, forKey: Keys.hideStatusBarIcon)
        }
    }

    @Published public var showInDock: Bool {
        didSet {
            defaults.set(showInDock, forKey: Keys.showInDock)
        }
    }

    @Published public var appLanguage: String {
        willSet {
            if syncsGlobalLanguage {
                let normalized = L10n.normalizedAppLanguageSetting(newValue)
                L10n.preferredLanguageOverride = (normalized == L10n.systemLanguageOption) ? nil : normalized
            }
        }
        didSet {
            let normalized = L10n.normalizedAppLanguageSetting(appLanguage)
            if normalized != appLanguage {
                appLanguage = normalized
                return
            }
            defaults.set(appLanguage, forKey: Keys.appLanguage)
            if syncsGlobalLanguage {
                L10n.preferredLanguageOverride = (appLanguage == L10n.systemLanguageOption) ? nil : appLanguage
            }
        }
    }

    @Published public var enableSettingsHotKey: Bool {
        didSet {
            defaults.set(enableSettingsHotKey, forKey: Keys.enableSettingsHotKey)
        }
    }

    @Published public var settingsHotKey: KeyCombo? {
        didSet {
            if let combo = settingsHotKey {
                defaults.set(Int(combo.keyCode), forKey: Keys.settingsHotKeyKeyCode)
                defaults.set(Int(combo.modifiers.rawValue), forKey: Keys.settingsHotKeyModifiersRaw)
            } else {
                defaults.set(-1, forKey: Keys.settingsHotKeyKeyCode)
                defaults.set(0, forKey: Keys.settingsHotKeyModifiersRaw)
            }
        }
    }

    public init(userDefaults: UserDefaults = .standard, syncsGlobalLanguage: Bool? = nil) {
        self.defaults = userDefaults
        let shouldSyncGlobalLanguage = syncsGlobalLanguage ?? (userDefaults === UserDefaults.standard)
        self.syncsGlobalLanguage = shouldSyncGlobalLanguage

        let initialEnabled = userDefaults.object(forKey: Keys.isEnabled) as? Bool ?? true
        let initialAction = userDefaults.string(forKey: Keys.flipAction)
            .flatMap(FlipAction.init(rawValue:)) ?? .hide
        let initialScope = userDefaults.string(forKey: Keys.minimizeScope)
            .flatMap(MinimizeScope.init(rawValue:)) ?? .allWindows
        let initialFallback = userDefaults.object(forKey: Keys.fallbackToHideOnNonMinimizable) as? Bool ?? true
        let initialRestoreAllMinimized = userDefaults.object(forKey: Keys.restoreAllMinimizedOnClick) as? Bool ?? true
        let initialCurrentSpaceOnly = userDefaults.object(forKey: Keys.currentSpaceOnly) as? Bool ?? true
        let initialHideStatusBarIcon = userDefaults.object(forKey: Keys.hideStatusBarIcon) as? Bool ?? false
        let initialShowInDock = userDefaults.object(forKey: Keys.showInDock) as? Bool ?? false
        let initialAppLanguage = L10n.normalizedAppLanguageSetting(userDefaults.string(forKey: Keys.appLanguage))
        if shouldSyncGlobalLanguage {
            L10n.preferredLanguageOverride = (initialAppLanguage == L10n.systemLanguageOption) ? nil : initialAppLanguage
        }
        let initialEnableSettingsHotKey = userDefaults.object(forKey: Keys.enableSettingsHotKey) as? Bool ?? true

        let initialSettingsHotKey: KeyCombo? = {
            if let codeRaw = userDefaults.object(forKey: Keys.settingsHotKeyKeyCode) as? Int {
                guard codeRaw >= 0 else { return nil }
                let modRaw = userDefaults.object(forKey: Keys.settingsHotKeyModifiersRaw) as? Int ?? 0
                let mods = ModifierKeyMask(rawValue: UInt32(bitPattern: Int32(truncatingIfNeeded: modRaw)))
                return KeyCombo(keyCode: UInt32(codeRaw), modifiers: mods)
            }
            return .defaultSettingsHotKey
        }()

        let initialConfig = DockFlipConfig(
            isEnabled: initialEnabled,
            flipAction: initialAction,
            minimizeScope: initialScope,
            fallbackToHideOnNonMinimizable: initialFallback,
            restoreAllMinimizedOnClick: initialRestoreAllMinimized,
            currentSpaceOnly: initialCurrentSpaceOnly
        )

        self.cachedConfig = initialConfig
        self.isEnabled = initialConfig.isEnabled
        self.flipAction = initialConfig.flipAction
        self.minimizeScope = initialConfig.minimizeScope
        self.fallbackToHideOnNonMinimizable = initialConfig.fallbackToHideOnNonMinimizable
        self.restoreAllMinimizedOnClick = initialConfig.restoreAllMinimizedOnClick
        self.currentSpaceOnly = initialConfig.currentSpaceOnly
        self.hideStatusBarIcon = initialHideStatusBarIcon
        self.showInDock = initialShowInDock
        self.appLanguage = initialAppLanguage
        self.enableSettingsHotKey = initialEnableSettingsHotKey
        self.settingsHotKey = initialSettingsHotKey
    }

    /// 线程安全获取当前配置快照（使用 os_unfair_lock，零 ObjC 分发）
    public func configSnapshot() -> DockFlipConfig {
        os_unfair_lock_lock(&snapshotLock)
        let snapshot = cachedConfig
        os_unfair_lock_unlock(&snapshotLock)
        return snapshot
    }

    public func resetToDefaults() {
        let defaultsConfig = DockFlipConfig()
        isEnabled = defaultsConfig.isEnabled
        flipAction = defaultsConfig.flipAction
        minimizeScope = defaultsConfig.minimizeScope
        fallbackToHideOnNonMinimizable = defaultsConfig.fallbackToHideOnNonMinimizable
        restoreAllMinimizedOnClick = defaultsConfig.restoreAllMinimizedOnClick
        currentSpaceOnly = defaultsConfig.currentSpaceOnly
        hideStatusBarIcon = false
        showInDock = false
        appLanguage = L10n.systemLanguageOption
        enableSettingsHotKey = true
        settingsHotKey = .defaultSettingsHotKey
    }

    private func syncSnapshot() {
        let next = DockFlipConfig(
            isEnabled: isEnabled,
            flipAction: flipAction,
            minimizeScope: minimizeScope,
            fallbackToHideOnNonMinimizable: fallbackToHideOnNonMinimizable,
            restoreAllMinimizedOnClick: restoreAllMinimizedOnClick,
            currentSpaceOnly: currentSpaceOnly
        )
        os_unfair_lock_lock(&snapshotLock)
        cachedConfig = next
        os_unfair_lock_unlock(&snapshotLock)
    }
}
