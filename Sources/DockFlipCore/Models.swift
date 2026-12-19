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
    public var title: String { L10n.string("flip_action.\(rawValue).title") }
    public var shortTitle: String { L10n.string("flip_action.\(rawValue).short") }
    public var subtitle: String { L10n.string("flip_action.\(rawValue).subtitle") }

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
    private var localizationKey: String { self == .allWindows ? "all" : "front" }
    public var title: String { L10n.string("minimize_scope.\(localizationKey).title") }
    public var subtitle: String { L10n.string("minimize_scope.\(localizationKey).subtitle") }
}

/// 指定应用独享的点击行为。移除规则即恢复全局偏好。
public enum ApplicationBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, hide, minimizeAll, minimizeFront, managed

    /// 全局默认行为的可选列表（设置页与菜单栏共用唯一来源）
    public static let defaultChoices: [ApplicationBehavior] = [.hide, .minimizeAll, .minimizeFront]

    public var id: String { rawValue }
    public var title: String { L10n.string("rules.mode.\(rawValue).title") }
    public var subtitle: String { L10n.string("rules.mode.\(rawValue).subtitle") }

    /// 常规最小化行为对应的窗口处理范围；`.managed` 拥有独立固定策略，返回 `nil`
    public var minimizeScope: MinimizeScope? {
        switch self {
        case .minimizeAll: return .allWindows
        case .minimizeFront: return .frontWindowOnly
        case .system, .hide, .managed: return nil
        }
    }

    public init(flipAction: FlipAction, minimizeScope: MinimizeScope) {
        switch flipAction {
        case .hide:
            self = .hide
        case .minimize:
            self = minimizeScope == .allWindows ? .minimizeAll : .minimizeFront
        }
    }

    /// 专用模式不适用于当前应用自身
    public func isAvailable(
        forApplicationAt url: URL,
        currentAppBundleURL: URL = Bundle.main.bundleURL
    ) -> Bool {
        guard self == .managed else { return true }
        return ApplicationRule.lookupPath(url.path) != ApplicationRule.lookupPath(currentAppBundleURL.path)
    }
}

public struct ApplicationRule: Identifiable, Equatable, Codable, Sendable {
    public let path: String
    public var behavior: ApplicationBehavior
    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    // 载入偏好时只做格式检查，不访问可能离线的卷。
    private static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0") && !path.contains("/../")
            && !path.contains("/./") && !path.contains("//")
            && path.lowercased().hasSuffix(".app")
    }

    // Foundation 返回 /var 或 /tmp，而进程有时报告带 /private 的同一条路径。
    // 这里不做磁盘 I/O，避免慢卷阻塞鼠标监听线程。
    public static func lookupPath(_ path: String) -> String {
        guard path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") else { return path }
        return String(path.dropFirst("/private".count))
    }

    public static func isLocal(_ url: URL) -> Bool {
        let host = url.host ?? ""
        return url.isFileURL && (host.isEmpty || host.lowercased() == "localhost")
    }

    static func selectedPath(_ url: URL) -> String? {
        guard isLocal(url) else { return nil }
        let path = url.resolvingSymlinksInPath().path
        return validPath(path) ? lookupPath(path) : nil
    }

    static func load(_ values: [Any]) -> [Self] {
        var seen = Set<String>()
        return values.compactMap {
            guard let value = $0 as? [String: String],
                  let savedPath = value["path"], validPath(savedPath),
                  let raw = value["behavior"], let behavior = ApplicationBehavior(rawValue: raw) else { return nil }
            let path = lookupPath(savedPath)
            guard seen.insert(path).inserted else { return nil }
            return Self(path: path, behavior: behavior)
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
    public var rightClickCloseInExpose: Bool
    public private(set) var managedOnly = false
    private var behaviors: [String: ApplicationBehavior] = [:]
    private(set) var hasMinimizeOverrides = false
    var hasRules: Bool { !behaviors.isEmpty }
    var needsBackgroundInspection: Bool {
        hasMinimizeOverrides || (flipAction == .minimize && (restoreAllMinimizedOnClick || currentSpaceOnly))
    }

    /// 只将当前目标的生效偏好交给异步操作，既可复核改动，也不必保留整个规则表。
    public func resolved(for applicationPath: String?) -> Self {
        guard !behaviors.isEmpty else { return self }
        var config = self
        config.behaviors = [:]
        config.hasMinimizeOverrides = false
        guard let path = applicationPath else {
            config.isEnabled = false
            return config
        }
        let behavior = behaviors[ApplicationRule.lookupPath(path)]
        switch behavior {
        case .system: config.isEnabled = false
        case .hide: config.flipAction = .hide
        case .minimizeAll, .minimizeFront:
            config.flipAction = .minimize
            if let scope = behavior?.minimizeScope { config.minimizeScope = scope }
        case .managed:
            config.flipAction = .minimize
            config.minimizeScope = .allWindows
            config.fallbackToHideOnNonMinimizable = false
            config.currentSpaceOnly = true
            config.restoreAllMinimizedOnClick = true
            config.managedOnly = true
        case .none: break
        }
        return config
    }

    public init(
        isEnabled: Bool = true,
        flipAction: FlipAction = .hide,
        minimizeScope: MinimizeScope = .allWindows,
        fallbackToHideOnNonMinimizable: Bool = true,
        restoreAllMinimizedOnClick: Bool = true,
        currentSpaceOnly: Bool = true,
        rightClickCloseInExpose: Bool = true,
        applicationRules: [ApplicationRule] = []
    ) {
        self.isEnabled = isEnabled
        self.flipAction = flipAction
        self.minimizeScope = minimizeScope
        self.fallbackToHideOnNonMinimizable = fallbackToHideOnNonMinimizable
        self.restoreAllMinimizedOnClick = restoreAllMinimizedOnClick
        self.currentSpaceOnly = currentSpaceOnly
        self.rightClickCloseInExpose = rightClickCloseInExpose
        for rule in applicationRules { behaviors[ApplicationRule.lookupPath(rule.path)] = rule.behavior }
        hasMinimizeOverrides = behaviors.values.contains { $0 != .system && $0 != .hide }
    }
}

/// 持久化设置与线程安全快照容器
public final class DockFlipSettings: ObservableObject {
    private enum Keys {
        static let applicationRules = "dockflip.applicationRules"
        static let isEnabled = "dockflip.isEnabled"
        static let flipAction = "dockflip.flipAction"
        static let minimizeScope = "dockflip.minimizeScope"
        static let fallbackToHideOnNonMinimizable = "dockflip.fallbackToHideOnNonMinimizable"
        static let restoreAllMinimizedOnClick = "dockflip.restoreAllMinimizedOnClick"
        static let currentSpaceOnly = "dockflip.currentSpaceOnly"
        static let rightClickCloseInExpose = "dockflip.rightClickCloseInExpose"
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
    private var cachedConfigVersion: UInt64 = 1
    private var deferringSnapshotSync = false
    private var snapshotSyncNeeded = false

    /// 全局默认点击行为（保留原有持久化键，并在设置页、菜单栏与应用规则间共用同一定义）
    public var defaultBehavior: ApplicationBehavior {
        get { ApplicationBehavior(flipAction: flipAction, minimizeScope: minimizeScope) }
        set {
            withBatchedSnapshotSync {
                switch newValue {
                case .hide:
                    if flipAction != .hide { flipAction = .hide }
                case .minimizeAll, .minimizeFront:
                    if let scope = newValue.minimizeScope, minimizeScope != scope { minimizeScope = scope }
                    if flipAction != .minimize { flipAction = .minimize }
                case .system, .managed:
                    break // Per-app only.
                }
            }
        }
    }

    @Published public private(set) var applicationRules: [ApplicationRule] {
        didSet {
            defaults.set(applicationRules.map { ["path": $0.path, "behavior": $0.behavior.rawValue] },
                         forKey: Keys.applicationRules)
            syncSnapshot()
        }
    }

    public func applicationRule(for url: URL) -> ApplicationRule? {
        guard ApplicationRule.isLocal(url) else { return nil }
        let directPath = ApplicationRule.lookupPath(url.path)
        if let match = applicationRules.first(where: { $0.path == directPath }) { return match }
        guard !applicationRules.isEmpty, let path = ApplicationRule.selectedPath(url) else { return nil }
        return applicationRules.first { $0.path == path }
    }

    public func setApplicationRule(for url: URL, behavior: ApplicationBehavior) {
        guard let path = ApplicationRule.selectedPath(url) else { return }
        if let index = applicationRules.firstIndex(where: { $0.path == path }) {
            if applicationRules[index].behavior != behavior { applicationRules[index].behavior = behavior }
        } else {
            applicationRules.append(ApplicationRule(path: path, behavior: behavior))
        }
    }

    public func removeApplicationRule(for url: URL) {
        guard let path = applicationRule(for: url)?.path else { return }
        applicationRules.removeAll { $0.path == path }
    }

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

    @Published public var rightClickCloseInExpose: Bool {
        didSet {
            defaults.set(rightClickCloseInExpose, forKey: Keys.rightClickCloseInExpose)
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
        let initialRightClickCloseInExpose = userDefaults.object(forKey: Keys.rightClickCloseInExpose) as? Bool ?? true
        let initialHideStatusBarIcon = userDefaults.object(forKey: Keys.hideStatusBarIcon) as? Bool ?? false
        let initialShowInDock = userDefaults.object(forKey: Keys.showInDock) as? Bool ?? false
        let initialAppLanguage = L10n.normalizedAppLanguageSetting(userDefaults.string(forKey: Keys.appLanguage))
        if shouldSyncGlobalLanguage {
            L10n.preferredLanguageOverride = (initialAppLanguage == L10n.systemLanguageOption) ? nil : initialAppLanguage
        }
        let initialEnableSettingsHotKey = userDefaults.object(forKey: Keys.enableSettingsHotKey) as? Bool ?? true

        let initialSettingsHotKey = Self.loadSettingsHotKey(from: userDefaults)

        let initialRules = ApplicationRule.load(userDefaults.array(forKey: Keys.applicationRules) ?? [])
        let initialConfig = DockFlipConfig(
            isEnabled: initialEnabled,
            flipAction: initialAction,
            minimizeScope: initialScope,
            fallbackToHideOnNonMinimizable: initialFallback,
            restoreAllMinimizedOnClick: initialRestoreAllMinimized,
            currentSpaceOnly: initialCurrentSpaceOnly,
            rightClickCloseInExpose: initialRightClickCloseInExpose,
            applicationRules: initialRules
        )

        self.cachedConfig = initialConfig
        self.applicationRules = initialRules
        self.isEnabled = initialConfig.isEnabled
        self.flipAction = initialConfig.flipAction
        self.minimizeScope = initialConfig.minimizeScope
        self.fallbackToHideOnNonMinimizable = initialConfig.fallbackToHideOnNonMinimizable
        self.restoreAllMinimizedOnClick = initialConfig.restoreAllMinimizedOnClick
        self.currentSpaceOnly = initialConfig.currentSpaceOnly
        self.rightClickCloseInExpose = initialConfig.rightClickCloseInExpose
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

    /// 获取配置快照与单调版本号，供热路径单槽位缓存做 O(1) 命中校验
    internal func configSnapshotWithVersion() -> (config: DockFlipConfig, version: UInt64) {
        os_unfair_lock_lock(&snapshotLock)
        let snapshot = cachedConfig
        let version = cachedConfigVersion
        os_unfair_lock_unlock(&snapshotLock)
        return (snapshot, version)
    }

    private static func loadSettingsHotKey(from defaults: UserDefaults) -> KeyCombo? {
        func storedInteger(_ key: String) -> Int? {
            guard let value = defaults.object(forKey: key) as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return value as? Int
        }

        let savedCode = storedInteger(Keys.settingsHotKeyKeyCode)
        if savedCode == -1 { return nil } // 用户主动清空，不恢复默认键。
        guard let rawCode = savedCode, let code = UInt32(exactly: rawCode),
              let rawMask = storedInteger(Keys.settingsHotKeyModifiersRaw),
              let mask = UInt32(exactly: rawMask) else { return .defaultSettingsHotKey }

        let combo = KeyCombo(keyCode: code, modifiers: ModifierKeyMask(rawValue: mask))
        // 不把损坏的掩码裁剪成另一个组合。临时占用由注册时处理，不改写用户偏好。
        guard combo.modifiers.rawValue == mask,
              ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: []).severity != .blocking
        else { return .defaultSettingsHotKey }
        return combo
    }

    public func resetToDefaults(resetHotKey: Bool = true) {
        let defaultsConfig = DockFlipConfig()
        withBatchedSnapshotSync {
            if !applicationRules.isEmpty { applicationRules = [] }
            isEnabled = defaultsConfig.isEnabled
            flipAction = defaultsConfig.flipAction
            minimizeScope = defaultsConfig.minimizeScope
            fallbackToHideOnNonMinimizable = defaultsConfig.fallbackToHideOnNonMinimizable
            restoreAllMinimizedOnClick = defaultsConfig.restoreAllMinimizedOnClick
            currentSpaceOnly = defaultsConfig.currentSpaceOnly
            rightClickCloseInExpose = defaultsConfig.rightClickCloseInExpose
        }
        hideStatusBarIcon = false
        showInDock = false
        appLanguage = L10n.systemLanguageOption
        if resetHotKey {
            settingsHotKey = .defaultSettingsHotKey
            enableSettingsHotKey = true
        }
    }

    private func withBatchedSnapshotSync(_ body: () -> Void) {
        let wasDeferring = deferringSnapshotSync
        deferringSnapshotSync = true
        defer {
            deferringSnapshotSync = wasDeferring
            if !wasDeferring && snapshotSyncNeeded {
                snapshotSyncNeeded = false
                syncSnapshot()
            }
        }
        body()
    }

    private func syncSnapshot() {
        if deferringSnapshotSync {
            snapshotSyncNeeded = true
            return
        }
        let next = DockFlipConfig(
            isEnabled: isEnabled,
            flipAction: flipAction,
            minimizeScope: minimizeScope,
            fallbackToHideOnNonMinimizable: fallbackToHideOnNonMinimizable,
            restoreAllMinimizedOnClick: restoreAllMinimizedOnClick,
            currentSpaceOnly: currentSpaceOnly,
            rightClickCloseInExpose: rightClickCloseInExpose,
            applicationRules: applicationRules
        )
        os_unfair_lock_lock(&snapshotLock)
        cachedConfig = next
        cachedConfigVersion &+= 1
        os_unfair_lock_unlock(&snapshotLock)
    }
}
