import Combine
import Foundation
import os

/// 点击已显示应用的 Dock 图标时执行的动作
public enum FlipAction: String, CaseIterable, Identifiable, Equatable, Sendable {
    /// 隐藏应用（类似 ⌘H）
    case hide
    /// 最小化窗口（类似 ⌘M）
    case minimize
    /// 循环切换当前桌面的可见窗口，只剩一个时最小化
    case cycle

    /// Stable `Identifiable` key backed by `rawValue`.
    public var id: String { rawValue }
    /// Localized full title for this flip action.
    public var title: String { L10n.string("flip_action.\(rawValue).title") }
    /// Localized compact label for segmented controls and menu items.
    public var shortTitle: String { L10n.string("flip_action.\(rawValue).short") }
    /// Localized explanatory subtitle for this flip action.
    public var subtitle: String { L10n.string("flip_action.\(rawValue).subtitle") }

    /// SF Symbol name representing this flip action.
    public var symbol: String {
        switch self {
        case .hide:
            return "eye.slash.fill"
        case .minimize:
            return "arrow.down.right.and.arrow.up.left"
        case .cycle:
            return "arrow.triangle.2.circlepath"
        }
    }
}

/// 最小化模式下的窗口处理范围
public enum MinimizeScope: String, CaseIterable, Identifiable, Equatable, Sendable {
    /// 最小化该应用当前桌面上的所有可见窗口
    case allWindows
    /// 仅最小化当前最前面的窗口
    case frontWindowOnly

    /// Stable `Identifiable` key backed by `rawValue`.
    public var id: String { rawValue }
    private var localizationKey: String { self == .allWindows ? "all" : "front" }
    /// Localized title describing this minimize scope.
    public var title: String { L10n.string("minimize_scope.\(localizationKey).title") }
    /// Localized subtitle describing this minimize scope.
    public var subtitle: String { L10n.string("minimize_scope.\(localizationKey).subtitle") }
}

/// 指定应用独享的点击行为。移除规则即恢复全局偏好。
public enum ApplicationBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, hide, minimizeAll, minimizeFront, cycle, managed

    /// 全局默认行为的可选列表（设置页与菜单栏共用唯一来源）
    public static let defaultChoices: [ApplicationBehavior] = [.hide, .minimizeAll, .minimizeFront, .cycle]

    /// Stable `Identifiable` key backed by `rawValue`.
    public var id: String { rawValue }
    /// Localized title for this per-application behavior.
    public var title: String { L10n.string("rules.mode.\(rawValue).title") }
    /// Localized subtitle explaining this per-application behavior.
    public var subtitle: String { L10n.string("rules.mode.\(rawValue).subtitle") }

    /// 仅常规最小化行为使用全局最小化选项。
    public var minimizeScope: MinimizeScope? {
        switch self {
        case .minimizeAll: return .allWindows
        case .minimizeFront: return .frontWindowOnly
        case .system, .hide, .cycle, .managed: return nil
        }
    }

    /// Maps a global `FlipAction` and `MinimizeScope` pair into the corresponding `ApplicationBehavior`.
    public init(flipAction: FlipAction, minimizeScope: MinimizeScope) {
        switch flipAction {
        case .hide:
            self = .hide
        case .minimize:
            self = minimizeScope == .allWindows ? .minimizeAll : .minimizeFront
        case .cycle:
            self = .cycle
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

/// Per-application Dock click override rule persisted by canonical local `.app` bundle path.
public struct ApplicationRule: Identifiable, Equatable, Codable, Sendable {
    /// Canonicalized local `.app` bundle path.
    public let path: String
    /// Configured Dock click behavior override for this application.
    public var behavior: ApplicationBehavior
    /// Stable `Identifiable` key backed by `path`.
    public var id: String { path }
    /// Directory file URL pointing to the application bundle.
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// Creates a per-application rule for `path` and `behavior`.
    public init(path: String, behavior: ApplicationBehavior) {
        self.path = path
        self.behavior = behavior
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case behavior
    }

    /// Decodes and validates a persisted `ApplicationRule`, rejecting malformed paths.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let savedPath = try container.decode(String.self, forKey: .path)
        guard Self.validPath(savedPath) else {
            throw DecodingError.dataCorruptedError(
                forKey: .path,
                in: container,
                debugDescription: "Invalid application bundle path"
            )
        }
        self.path = Self.lookupPath(savedPath)
        self.behavior = try container.decode(ApplicationBehavior.self, forKey: .behavior)
    }

    // 载入偏好时只做格式检查，不访问可能离线的卷。
    private static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0") && !path.contains("/../")
            && !path.contains("/./") && !path.contains("//")
            && path.lowercased().hasSuffix(".app")
    }

    /// Normalizes `/private/var/` and `/private/tmp/` prefixes without disk I/O for hot-path rule lookup.
    public static func lookupPath(_ path: String) -> String {
        guard path.hasPrefix("/private/var/") || path.hasPrefix("/private/tmp/") else { return path }
        return String(path.dropFirst("/private".count))
    }

    /// Returns whether `url` refers to a local filesystem path (`file://` with empty or `localhost` host).
    public static func isLocal(_ url: URL) -> Bool {
        let host = url.host ?? ""
        return url.isFileURL && (host.isEmpty || host.lowercased() == "localhost")
    }

    static func selectedPath(_ url: URL) -> String? {
        guard isLocal(url) else { return nil }
        let path = url.resolvingSymlinksInPath().path
        return validPath(path) ? lookupPath(path) : nil
    }

    private struct LossyRule: Decodable {
        let rule: ApplicationRule?
        init(from decoder: Decoder) {
            self.rule = try? ApplicationRule(from: decoder)
        }
    }

    static func encode(_ rules: [Self]) -> Data? {
        do {
            return try JSONEncoder().encode(rules)
        } catch {
            Log.settings.error("Failed to encode application rules: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Loads `Codable` JSON data or migrates legacy `[String: String]` arrays from UserDefaults.
    static func load(from defaults: UserDefaults, key: String) -> [Self] {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: key) {
            if let decoded = try? decoder.decode([LossyRule].self, from: data) {
                return deduplicated(decoded.compactMap(\.rule))
            }
            Log.settings.warning("Corrupted Codable applicationRules payload ignored")
            return []
        }
        if let legacy = defaults.array(forKey: key) {
            return load(legacy)
        }
        return []
    }

    static func load(_ values: [Any]) -> [Self] {
        let decoder = JSONDecoder()
        let decoded: [Self] = values.compactMap { raw in
            guard let dict = raw as? [String: String],
                let data = try? JSONSerialization.data(withJSONObject: dict)
            else {
                return nil
            }
            return try? decoder.decode(Self.self, from: data)
        }
        return deduplicated(decoded)
    }

    private static func deduplicated(_ rules: [Self]) -> [Self] {
        var seen = Set<String>()
        return rules.filter { seen.insert($0.path).inserted }
    }
}

/// 不可变配置快照，供 CGEventTap 专用线程极短锁安全读取
public struct DockFlipConfig: Equatable, Sendable {
    /// Master toggle enabling or pausing DockFlip click interception.
    public var isEnabled: Bool
    /// Default Dock click action.
    public var flipAction: FlipAction
    /// Window scope used when `flipAction == .minimize`.
    public var minimizeScope: MinimizeScope
    /// Whether non-minimizable applications fall back to hiding (`⌘H`).
    public var fallbackToHideOnNonMinimizable: Bool
    /// Whether clicking a minimized application's Dock icon restores all minimized windows at once.
    public var restoreAllMinimizedOnClick: Bool
    /// Whether minimize and restore actions are scoped to active Spaces only.
    public var currentSpaceOnly: Bool
    /// Whether right-clicking a window thumbnail in Mission Control / App Exposé closes that window.
    public var rightClickCloseInExpose: Bool
    /// Whether right-clicking a desktop thumbnail in the Mission Control Spaces bar removes that desktop.
    public var rightClickCloseSpaceInExpose: Bool
    /// Whether the resolved rule uses Smart Minimize managed ownership tracking.
    public private(set) var managedOnly = false
    private var behaviors: [String: ApplicationBehavior] = [:]
    private(set) var hasMinimizeOverrides = false
    var hasRules: Bool { !behaviors.isEmpty }
    var needsBackgroundInspection: Bool {
        hasMinimizeOverrides || flipAction == .cycle
            || (flipAction == .minimize && (restoreAllMinimizedOnClick || currentSpaceOnly))
    }

    // 自身窗口由 AppKit 处理，不能使用针对其他进程的 AX 观察者。
    func usesManagedRestore(pid: pid_t) -> Bool {
        managedOnly || (flipAction == .cycle && pid != ProcessInfo.processInfo.processIdentifier)
    }

    package func trackedBehavior(for path: String) -> ApplicationBehavior? {
        let behavior =
            behaviors[ApplicationRule.lookupPath(path)]
            ?? ApplicationBehavior(flipAction: flipAction, minimizeScope: minimizeScope)
        return behavior == .managed || behavior == .cycle ? behavior : nil
    }

    fileprivate func mayDropWindowTracking(comparedTo next: Self) -> Bool {
        if flipAction == .cycle && next.flipAction != .cycle { return true }
        guard behaviors != next.behaviors else { return false }
        return flipAction == .cycle || behaviors.values.contains { $0 == .managed || $0 == .cycle }
    }

    /// 只将当前目标的生效偏好交给异步操作，既可复核改动，也不必保留整个规则表。
    public func resolved(for applicationPath: String?) -> Self {
        guard !behaviors.isEmpty else { return applyingActionPolicy }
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
        case .cycle: config.flipAction = .cycle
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
        return config.applyingActionPolicy
    }

    // 最后应用固定策略，避免全局循环切换覆盖单独指定的普通最小化偏好。
    private var applyingActionPolicy: Self {
        guard flipAction == .cycle else { return self }
        var config = self
        config.minimizeScope = .frontWindowOnly
        config.fallbackToHideOnNonMinimizable = false
        config.currentSpaceOnly = true
        config.restoreAllMinimizedOnClick = false
        return config
    }

    /// Creates an immutable runtime configuration snapshot.
    public init(
        isEnabled: Bool = true,
        flipAction: FlipAction = .hide,
        minimizeScope: MinimizeScope = .allWindows,
        fallbackToHideOnNonMinimizable: Bool = true,
        restoreAllMinimizedOnClick: Bool = true,
        currentSpaceOnly: Bool = true,
        rightClickCloseInExpose: Bool = true,
        rightClickCloseSpaceInExpose: Bool = true,
        applicationRules: [ApplicationRule] = []
    ) {
        self.isEnabled = isEnabled
        self.flipAction = flipAction
        self.minimizeScope = minimizeScope
        self.fallbackToHideOnNonMinimizable = fallbackToHideOnNonMinimizable
        self.restoreAllMinimizedOnClick = restoreAllMinimizedOnClick
        self.currentSpaceOnly = currentSpaceOnly
        self.rightClickCloseInExpose = rightClickCloseInExpose
        self.rightClickCloseSpaceInExpose = rightClickCloseSpaceInExpose
        for rule in applicationRules { behaviors[ApplicationRule.lookupPath(rule.path)] = rule.behavior }
        hasMinimizeOverrides = behaviors.values.contains { $0 != .system && $0 != .hide }
    }
}

/// Post-mutation change events emitted strictly after persistence and snapshot sync complete.
package enum DockFlipSettingsChange: Equatable, Sendable {
    case isEnabled(Bool)
    case windowTracking(previous: DockFlipConfig, current: DockFlipConfig)
    case hideStatusBarIcon(Bool)
    case showInDock(Bool)
    case enableSettingsHotKey(Bool)
    case settingsHotKey(KeyCombo?)
    case appLanguage(String)
}

/// 持久化设置与线程安全快照容器
@MainActor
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
        static let rightClickCloseSpaceInExpose = "dockflip.rightClickCloseSpaceInExpose"
        static let hideStatusBarIcon = "dockflip.hideStatusBarIcon"
        static let showInDock = "dockflip.showInDock"
        static let appLanguage = "dockflip.appLanguage"
        static let enableSettingsHotKey = "dockflip.enableSettingsHotKey"
        static let settingsHotKeyKeyCode = "dockflip.settingsHotKeyKeyCode"
        static let settingsHotKeyModifiersRaw = "dockflip.settingsHotKeyModifiersRaw"
    }

    private struct SnapshotState: Sendable {
        var config: DockFlipConfig
        var version: UInt64 = 1
    }

    private let defaults: UserDefaults
    private let syncsGlobalLanguage: Bool
    private let snapshotLock: OSAllocatedUnfairLock<SnapshotState>
    private var deferringSnapshotSync = false
    private var snapshotSyncNeeded = false

    /// Emits post-`didSet` mutations after UserDefaults persistence and `configSnapshot()` sync.
    package let didChange = PassthroughSubject<DockFlipSettingsChange, Never>()

    /// 全局默认点击行为（保留原有持久化键，并在设置页、菜单栏与应用规则间共用同一定义）
    public var defaultBehavior: ApplicationBehavior {
        get { ApplicationBehavior(flipAction: flipAction, minimizeScope: minimizeScope) }
        set {
            withBatchedSnapshotSync {
                switch newValue {
                case .hide:
                    if flipAction != .hide { flipAction = .hide }
                case .cycle:
                    if flipAction != .cycle { flipAction = .cycle }
                case .minimizeAll, .minimizeFront:
                    if let scope = newValue.minimizeScope, minimizeScope != scope { minimizeScope = scope }
                    if flipAction != .minimize { flipAction = .minimize }
                case .system, .managed:
                    break  // Per-app only.
                }
            }
        }
    }

    /// Per-application behavior override rules in display order.
    @Published public private(set) var applicationRules: [ApplicationRule] {
        didSet {
            if let encoded = ApplicationRule.encode(applicationRules) {
                defaults.set(encoded, forKey: Keys.applicationRules)
            }
            syncSnapshot()
        }
    }

    /// Returns the configured per-application rule matching `url`, if any.
    public func applicationRule(for url: URL) -> ApplicationRule? {
        guard ApplicationRule.isLocal(url) else { return nil }
        let directPath = ApplicationRule.lookupPath(url.path)
        if let match = applicationRules.first(where: { $0.path == directPath }) { return match }
        guard !applicationRules.isEmpty, let path = ApplicationRule.selectedPath(url) else { return nil }
        return applicationRules.first { $0.path == path }
    }

    /// Inserts or updates a per-application behavior override rule for a local `.app` bundle `url`.
    public func setApplicationRule(for url: URL, behavior: ApplicationBehavior) {
        guard let path = ApplicationRule.selectedPath(url) else { return }
        if let index = applicationRules.firstIndex(where: { $0.path == path }) {
            if applicationRules[index].behavior != behavior { applicationRules[index].behavior = behavior }
        } else {
            applicationRules.append(ApplicationRule(path: path, behavior: behavior))
        }
    }

    /// Removes any per-application rule matching `url`.
    public func removeApplicationRule(for url: URL) {
        guard let path = applicationRule(for: url)?.path else { return }
        applicationRules.removeAll { $0.path == path }
    }

    /// Master switch enabling or pausing DockFlip monitoring.
    @Published public var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            syncSnapshot()
            if isEnabled != oldValue {
                didChange.send(.isEnabled(isEnabled))
            }
        }
    }

    /// Default Dock click action.
    @Published public var flipAction: FlipAction {
        didSet {
            defaults.set(flipAction.rawValue, forKey: Keys.flipAction)
            syncSnapshot()
        }
    }

    /// Window scope used when `flipAction` is `.minimize`.
    @Published public var minimizeScope: MinimizeScope {
        didSet {
            defaults.set(minimizeScope.rawValue, forKey: Keys.minimizeScope)
            syncSnapshot()
        }
    }

    /// Whether non-minimizable apps fall back to hiding when minimize fails.
    @Published public var fallbackToHideOnNonMinimizable: Bool {
        didSet {
            defaults.set(fallbackToHideOnNonMinimizable, forKey: Keys.fallbackToHideOnNonMinimizable)
            syncSnapshot()
        }
    }

    /// Whether clicking a minimized app restores all minimized windows in one click.
    @Published public var restoreAllMinimizedOnClick: Bool {
        didSet {
            defaults.set(restoreAllMinimizedOnClick, forKey: Keys.restoreAllMinimizedOnClick)
            syncSnapshot()
        }
    }

    /// Whether minimize and restore operations are restricted to active Spaces.
    @Published public var currentSpaceOnly: Bool {
        didSet {
            defaults.set(currentSpaceOnly, forKey: Keys.currentSpaceOnly)
            syncSnapshot()
        }
    }

    /// Whether right-clicking a window preview in Mission Control or App Exposé closes it.
    @Published public var rightClickCloseInExpose: Bool {
        didSet {
            defaults.set(rightClickCloseInExpose, forKey: Keys.rightClickCloseInExpose)
            syncSnapshot()
        }
    }

    /// Whether right-clicking a desktop thumbnail in the Mission Control Spaces bar removes it.
    @Published public var rightClickCloseSpaceInExpose: Bool {
        didSet {
            defaults.set(rightClickCloseSpaceInExpose, forKey: Keys.rightClickCloseSpaceInExpose)
            syncSnapshot()
        }
    }

    /// Whether the menu bar status icon is hidden.
    @Published public var hideStatusBarIcon: Bool {
        didSet {
            defaults.set(hideStatusBarIcon, forKey: Keys.hideStatusBarIcon)
            if hideStatusBarIcon != oldValue {
                didChange.send(.hideStatusBarIcon(hideStatusBarIcon))
            }
        }
    }

    /// Whether DockFlip displays its own application icon in the Dock.
    @Published public var showInDock: Bool {
        didSet {
            defaults.set(showInDock, forKey: Keys.showInDock)
            if showInDock != oldValue {
                didChange.send(.showInDock(showInDock))
            }
        }
    }

    /// Preferred interface localization code or `L10n.systemLanguageOption`.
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
            if appLanguage != oldValue {
                didChange.send(.appLanguage(appLanguage))
            }
        }
    }

    /// Whether the global shortcut for opening DockFlip Settings is active.
    @Published public var enableSettingsHotKey: Bool {
        didSet {
            defaults.set(enableSettingsHotKey, forKey: Keys.enableSettingsHotKey)
            if enableSettingsHotKey != oldValue {
                didChange.send(.enableSettingsHotKey(enableSettingsHotKey))
            }
        }
    }

    /// Configured global shortcut combination for opening Settings, or `nil` when cleared.
    @Published public var settingsHotKey: KeyCombo? {
        didSet {
            if let combo = settingsHotKey {
                defaults.set(Int(combo.keyCode), forKey: Keys.settingsHotKeyKeyCode)
                defaults.set(Int(combo.modifiers.rawValue), forKey: Keys.settingsHotKeyModifiersRaw)
            } else {
                defaults.set(-1, forKey: Keys.settingsHotKeyKeyCode)
                defaults.set(0, forKey: Keys.settingsHotKeyModifiersRaw)
            }
            if settingsHotKey != oldValue {
                didChange.send(.settingsHotKey(settingsHotKey))
            }
        }
    }

    /// Loads persisted preferences from `userDefaults` and initializes the thread-safe config snapshot.
    public init(userDefaults: UserDefaults = .standard, syncsGlobalLanguage: Bool? = nil) {
        self.defaults = userDefaults
        let shouldSyncGlobalLanguage = syncsGlobalLanguage ?? (userDefaults === UserDefaults.standard)
        self.syncsGlobalLanguage = shouldSyncGlobalLanguage

        let defaultsConfig = DockFlipConfig()
        let initialEnabled = userDefaults.object(forKey: Keys.isEnabled) as? Bool ?? defaultsConfig.isEnabled
        let initialAction =
            userDefaults.string(forKey: Keys.flipAction)
            .flatMap(FlipAction.init(rawValue:)) ?? defaultsConfig.flipAction
        let initialScope =
            userDefaults.string(forKey: Keys.minimizeScope)
            .flatMap(MinimizeScope.init(rawValue:)) ?? defaultsConfig.minimizeScope
        let initialFallback =
            userDefaults.object(forKey: Keys.fallbackToHideOnNonMinimizable) as? Bool
            ?? defaultsConfig.fallbackToHideOnNonMinimizable
        let initialRestoreAllMinimized =
            userDefaults.object(forKey: Keys.restoreAllMinimizedOnClick) as? Bool
            ?? defaultsConfig.restoreAllMinimizedOnClick
        let initialCurrentSpaceOnly =
            userDefaults.object(forKey: Keys.currentSpaceOnly) as? Bool
            ?? defaultsConfig.currentSpaceOnly
        let initialRightClickCloseInExpose =
            userDefaults.object(forKey: Keys.rightClickCloseInExpose) as? Bool
            ?? defaultsConfig.rightClickCloseInExpose
        let initialRightClickCloseSpaceInExpose =
            userDefaults.object(forKey: Keys.rightClickCloseSpaceInExpose) as? Bool
            ?? defaultsConfig.rightClickCloseSpaceInExpose
        let initialHideStatusBarIcon = userDefaults.object(forKey: Keys.hideStatusBarIcon) as? Bool ?? false
        let initialShowInDock = userDefaults.object(forKey: Keys.showInDock) as? Bool ?? false
        let initialAppLanguage = L10n.normalizedAppLanguageSetting(userDefaults.string(forKey: Keys.appLanguage))
        if shouldSyncGlobalLanguage {
            L10n.preferredLanguageOverride =
                (initialAppLanguage == L10n.systemLanguageOption) ? nil : initialAppLanguage
        }
        let initialEnableSettingsHotKey = userDefaults.object(forKey: Keys.enableSettingsHotKey) as? Bool ?? true
        let initialSettingsHotKey = Self.loadSettingsHotKey(from: userDefaults)
        let initialRules = ApplicationRule.load(from: userDefaults, key: Keys.applicationRules)

        let initialConfig = DockFlipConfig(
            isEnabled: initialEnabled,
            flipAction: initialAction,
            minimizeScope: initialScope,
            fallbackToHideOnNonMinimizable: initialFallback,
            restoreAllMinimizedOnClick: initialRestoreAllMinimized,
            currentSpaceOnly: initialCurrentSpaceOnly,
            rightClickCloseInExpose: initialRightClickCloseInExpose,
            rightClickCloseSpaceInExpose: initialRightClickCloseSpaceInExpose,
            applicationRules: initialRules
        )

        self.snapshotLock = OSAllocatedUnfairLock(initialState: SnapshotState(config: initialConfig))
        self.applicationRules = initialRules
        self.isEnabled = initialConfig.isEnabled
        self.flipAction = initialConfig.flipAction
        self.minimizeScope = initialConfig.minimizeScope
        self.fallbackToHideOnNonMinimizable = initialConfig.fallbackToHideOnNonMinimizable
        self.restoreAllMinimizedOnClick = initialConfig.restoreAllMinimizedOnClick
        self.currentSpaceOnly = initialConfig.currentSpaceOnly
        self.rightClickCloseInExpose = initialConfig.rightClickCloseInExpose
        self.rightClickCloseSpaceInExpose = initialConfig.rightClickCloseSpaceInExpose
        self.hideStatusBarIcon = initialHideStatusBarIcon
        self.showInDock = initialShowInDock
        self.appLanguage = initialAppLanguage
        self.enableSettingsHotKey = initialEnableSettingsHotKey
        self.settingsHotKey = initialSettingsHotKey
    }

    /// 线程安全获取当前配置快照（使用 `OSAllocatedUnfairLock`，零 ObjC 分发）
    nonisolated public func configSnapshot() -> DockFlipConfig {
        snapshotLock.withLock(\.config)
    }

    /// 获取配置快照与单调版本号，供热路径单槽位缓存做 O(1) 命中校验
    nonisolated internal func configSnapshotWithVersion() -> (config: DockFlipConfig, version: UInt64) {
        snapshotLock.withLock { ($0.config, $0.version) }
    }

    private static func loadSettingsHotKey(from defaults: UserDefaults) -> KeyCombo? {
        func storedInteger(_ key: String) -> Int? {
            guard let value = defaults.object(forKey: key) as? NSNumber,
                CFGetTypeID(value) != CFBooleanGetTypeID()
            else { return nil }
            return value as? Int
        }

        let savedCode = storedInteger(Keys.settingsHotKeyKeyCode)
        if savedCode == -1 { return nil }  // 用户主动清空，不恢复默认键。
        guard let rawCode = savedCode, let code = UInt32(exactly: rawCode),
            let rawMask = storedInteger(Keys.settingsHotKeyModifiersRaw),
            let mask = UInt32(exactly: rawMask)
        else { return .defaultSettingsHotKey }

        let combo = KeyCombo(keyCode: code, modifiers: ModifierKeyMask(rawValue: mask))
        // 不把损坏的掩码裁剪成另一个组合。临时占用由注册时处理，不改写用户偏好。
        guard combo.modifiers.rawValue == mask,
            ShortcutConflictDetector.validateGlobalSettingsHotKey(combo, systemHotKeys: []).severity != .blocking
        else { return .defaultSettingsHotKey }
        return combo
    }

    /// Resets all preferences (and optionally the global shortcut) back to factory defaults.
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
            rightClickCloseSpaceInExpose = defaultsConfig.rightClickCloseSpaceInExpose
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
            rightClickCloseSpaceInExpose: rightClickCloseSpaceInExpose,
            applicationRules: applicationRules
        )
        let previous = snapshotLock.withLock { state in
            let previous = state.config
            state.config = next
            state.version &+= 1
            return previous
        }
        // 只在整批偏好生效后核对窗口归属，避免把旧的智能收起组交给循环切换。
        if previous.mayDropWindowTracking(comparedTo: next) {
            didChange.send(.windowTracking(previous: previous, current: next))
        }
    }
}
