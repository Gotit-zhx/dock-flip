import Foundation
import os

/// 多语言资源加载与系统语言解析器（标准 Apple `.lproj/Localizable.strings` 架构）
///
/// 新增语言只需在 `Sources/DockFlipCore/Resources/` 下添加 `<lang>.lproj/Localizable.strings`，
/// 运行时会自动发现并匹配系统首选语言（同时自动出现在设置页的“界面语言”选择器中），
/// 未收录语言自动回退至英文（`en.lproj`），无需修改任何业务 Swift 代码。
public enum L10n {
    /// Canonical fallback language code (`"en"`).
    public static let defaultLanguageCode = "en"
    /// Sentinel setting value indicating that DockFlip follows the macOS system language.
    public static let systemLanguageOption = "system"

    /// A bundled localization choice presented in the interface language picker.
    public struct LanguageOption: Identifiable, Equatable, Sendable {
        /// Canonical BCP-47 localization code (e.g. `"en"`, `"zh-Hans"`).
        public let code: String
        /// Autonym shown to the user (e.g. `"English"`, `"简体中文"`).
        public let displayName: String

        /// Stable `Identifiable` key backed by `code`.
        public var id: String { code }

        /// Creates a language picker option for `code` and `displayName`.
        public init(code: String, displayName: String) {
            self.code = code
            self.displayName = displayName
        }
    }

    private struct State: @unchecked Sendable {
        var overrideLanguageCodeForTesting: String?
        var preferredLanguageOverride: String?
        var cachedBundles: [String: Bundle] = [:]
    }

    private struct ResourceCatalog: Sendable {
        let availableLocalizations: [String]
        let normalizedAvailable: [(lower: String, original: String)]
        let canonicalByLowerCode: [String: String]
        let lprojURLByLowerCode: [String: URL]

        static func load() -> ResourceCatalog {
            let urls = L10n.discoveredLprojURLs()
            var urlByLower: [String: URL] = [:]
            urlByLower.reserveCapacity(urls.count)
            for url in urls {
                let key = L10n.normalizedLookupKey(url.deletingPathExtension().lastPathComponent)
                if !key.isEmpty, urlByLower[key] == nil {
                    urlByLower[key] = url
                }
            }

            var result: [String] = []
            var seenLower: Set<String> = []

            func appendIfNew(_ raw: String) {
                let canonical = L10n.canonicalCode(raw)
                let lower = canonical.lowercased()
                guard !canonical.isEmpty, lower != "base", seenLower.insert(lower).inserted else { return }
                result.append(canonical)
            }

            for url in urls {
                appendIfNew(url.deletingPathExtension().lastPathComponent)
            }
            for code in Bundle.module.localizations {
                appendIfNew(code)
            }

            let sorted = result.sorted { lhs, rhs in
                if lhs.caseInsensitiveCompare(L10n.defaultLanguageCode) == .orderedSame { return true }
                if rhs.caseInsensitiveCompare(L10n.defaultLanguageCode) == .orderedSame { return false }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            let normalized = sorted.map { (lower: $0.lowercased(), original: $0) }
            let byLower = Dictionary(uniqueKeysWithValues: normalized)
            return ResourceCatalog(
                availableLocalizations: sorted,
                normalizedAvailable: normalized,
                canonicalByLowerCode: byLower,
                lprojURLByLowerCode: urlByLower
            )
        }
    }

    private static let stateLock = OSAllocatedUnfairLock(initialState: State())
    private static let resourceCatalog = ResourceCatalog.load()
    private static let cachedBundledLanguageOptions: [LanguageOption] = resourceCatalog.availableLocalizations.map {
        code in
        LanguageOption(code: code, displayName: nativeDisplayName(forLocalization: code))
    }

    /// 供单元测试或离线截图临时覆盖语言代码（如 `"en"` / `"zh-Hans"`），优先级高于用户手动设置
    package static var overrideLanguageCodeForTesting: String? {
        get { stateLock.withLock { $0.overrideLanguageCodeForTesting } }
        set { stateLock.withLock { $0.overrideLanguageCodeForTesting = newValue } }
    }

    /// 用户在应用设置中手动选择的语言代码；`nil` 或 `"system"` 表示跟随系统语言
    public static var preferredLanguageOverride: String? {
        get { stateLock.withLock { $0.preferredLanguageOverride } }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized: String?
            if let value = trimmed, !value.isEmpty, value.caseInsensitiveCompare(systemLanguageOption) != .orderedSame {
                normalized = canonicalCode(value)
            } else {
                normalized = nil
            }
            stateLock.withLock { $0.preferredLanguageOverride = normalized }
        }
    }

    /// 自动发现当前资源 Bundle 中所有可用的 `.lproj` 语言代码（排除 Base，统一规范为标准 BCP-47 大小写）
    public static var availableLocalizations: [String] {
        resourceCatalog.availableLocalizations
    }

    /// 规范化 BCP-47 语言代码大小写（例如 `zh-hans` -> `zh-Hans`，`pt-br` -> `pt-BR`，`en` -> `en`）
    public static func canonicalCode(_ raw: String) -> String {
        let trimmed =
            raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty else { return "" }

        let parts = trimmed.split(separator: "-").map(String.init)
        return parts.enumerated().map { index, part in
            if index == 0 {
                return part.lowercased()
            }
            if part.count == 4 {
                return part.prefix(1).uppercased() + part.dropFirst().lowercased()
            }
            if part.count == 2 {
                return part.uppercased()
            }
            return part
        }.joined(separator: "-")
    }

    /// 返回某语种的原生自称（Autonym，例如 `English`、`简体中文`）
    public static func nativeDisplayName(forLocalization code: String) -> String {
        let canonical = canonicalCode(code)
        if let dict = stringsDictionary(forLocalization: canonical),
            let custom = dict["language.native_name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty
        {
            return custom
        }
        let locale = Locale(identifier: canonical)
        if let localized = locale.localizedString(forIdentifier: canonical), !localized.isEmpty {
            return localized.prefix(1).uppercased() + localized.dropFirst()
        }
        return canonical
    }

    /// 供设置页语言选择器展示的所有具体语种选项（不含「跟随系统」）
    public static var bundledLanguageOptions: [LanguageOption] {
        cachedBundledLanguageOptions
    }

    /// 系统自动解析出的语言代码（忽略用户手动覆盖）
    public static var systemResolvedLanguageCode: String {
        resolveLocalizationCode(
            preferredLanguages: Locale.preferredLanguages,
            normalizedMap: resourceCatalog.normalizedAvailable
        )
    }

    /// 规范化存储的语言选项（无效或未安装的语言代码自动回退为 `"system"`）
    public static func normalizedAppLanguageSetting(
        _ raw: String?,
        availableLocalizations: [String] = L10n.availableLocalizations
    ) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            trimmed.caseInsensitiveCompare(systemLanguageOption) != .orderedSame
        else {
            return systemLanguageOption
        }
        let canonical = canonicalCode(trimmed)
        if let installed = availableLocalizations.first(where: { $0.caseInsensitiveCompare(canonical) == .orderedSame })
        {
            return installed
        }
        return systemLanguageOption
    }

    /// 当前生效的目标语言代码
    public static var currentLanguageCode: String {
        let (forced, manual) = stateLock.withLock {
            ($0.overrideLanguageCodeForTesting, $0.preferredLanguageOverride)
        }

        if let forced {
            return forced
        }
        if let manual, let matched = resourceCatalog.canonicalByLowerCode[manual.lowercased()] {
            return matched
        }
        return resolveLocalizationCode(
            preferredLanguages: Locale.preferredLanguages,
            normalizedMap: resourceCatalog.normalizedAvailable
        )
    }

    /// 根据系统首选语言列表与已安装的 `.lproj` 列表解析目标语言
    public static func resolveLocalizationCode(
        preferredLanguages: [String] = Locale.preferredLanguages,
        availableLocalizations: [String]
    ) -> String {
        let normalizedMap: [(lower: String, original: String)] = availableLocalizations.map {
            ($0.lowercased().replacingOccurrences(of: "_", with: "-"), $0)
        }
        return resolveLocalizationCode(preferredLanguages: preferredLanguages, normalizedMap: normalizedMap)
    }

    private static func resolveLocalizationCode(
        preferredLanguages: [String],
        normalizedMap: [(lower: String, original: String)]
    ) -> String {
        for language in preferredLanguages {
            let primary = normalizedLookupKey(language)
            if let matched = matchLanguage(primary, in: normalizedMap) {
                return matched
            }
        }
        return fallbackEnglishCode(in: normalizedMap)
    }

    private static func matchLanguage(
        _ primary: String,
        in normalizedMap: [(lower: String, original: String)]
    ) -> String? {
        if let exact = normalizedMap.first(where: { $0.lower == primary }) {
            return exact.original
        }

        let components = primary.split(separator: "-").map(String.init)
        if components.count >= 2 {
            let langScript = "\(components[0])-\(components[1])"
            if let match = normalizedMap.first(where: { $0.lower == langScript }) {
                return match.original
            }
        }
        if let baseLang = components.first {
            if baseLang == "zh" {
                let prefersTraditional =
                    components.contains("hant")
                    || components.contains("tw")
                    || components.contains("hk")
                    || components.contains("mo")
                if prefersTraditional, let trad = normalizedMap.first(where: { $0.lower == "zh-hant" }) {
                    return trad.original
                }
                if let hans = normalizedMap.first(where: { $0.lower == "zh-hans" || $0.lower == "zh" }) {
                    return hans.original
                }
            }
            if let baseMatch = normalizedMap.first(where: { $0.lower == baseLang }) {
                return baseMatch.original
            }
        }

        return nil
    }

    /// 读取指定 Key 的本地化字符串（若目标语言缺失该 Key，自动回退英文 `en.lproj`）
    public static func string(_ key: String) -> String {
        string(key, languageCode: currentLanguageCode)
    }

    /// 读取带格式化占位符的本地化字符串
    public static func format(_ key: String, _ args: CVarArg...) -> String {
        let lang = currentLanguageCode
        let template = string(key, languageCode: lang)
        return String(format: template, locale: Locale(identifier: lang), arguments: args)
    }

    private static func string(_ key: String, languageCode lang: String) -> String {
        let missingSentinel = "__DOCKFLIP_L10N_MISSING__"

        if let langBundle = bundle(forLocalization: lang) {
            let value = langBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if value != missingSentinel {
                return value
            }
        }

        if lang != defaultLanguageCode, let enBundle = bundle(forLocalization: defaultLanguageCode) {
            let fallback = enBundle.localizedString(forKey: key, value: missingSentinel, table: "Localizable")
            if fallback != missingSentinel {
                return fallback
            }
        }

        return Bundle.module.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// 读取指定语言 `Localizable.strings` 的完整字典
    public static func stringsDictionary(forLocalization code: String) -> [String: String]? {
        if let lprojURL = lprojURL(forLocalization: code) {
            let stringsURL = lprojURL.appendingPathComponent("Localizable.strings")
            if let dict = NSDictionary(contentsOf: stringsURL) as? [String: String] {
                return dict
            }
        }
        guard
            let url = Bundle.module.url(
                forResource: "Localizable",
                withExtension: "strings",
                subdirectory: nil,
                localization: code
            )
        else {
            return nil
        }
        return NSDictionary(contentsOf: url) as? [String: String]
    }

    private static func fallbackEnglishCode(in normalizedMap: [(lower: String, original: String)]) -> String {
        normalizedMap.first(where: { $0.lower == defaultLanguageCode })?.original ?? defaultLanguageCode
    }

    private static func discoveredLprojURLs() -> [URL] {
        let fm = FileManager.default
        var candidateRoots: [URL] = []
        if let resourceURL = Bundle.module.resourceURL {
            candidateRoots.append(resourceURL)
        }
        let bundleURL = Bundle.module.bundleURL
        if !candidateRoots.contains(bundleURL) {
            candidateRoots.append(bundleURL)
        }

        var urls: [URL] = []
        var seenPaths: Set<String> = []
        for root in candidateRoots {
            let items: [URL]
            do {
                items = try fm.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
            } catch {
                Log.l10n.warning(
                    "Failed to enumerate localization directory \(root.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                continue
            }
            for item in items where item.pathExtension.lowercased() == "lproj" {
                let path = item.standardizedFileURL.path
                if seenPaths.insert(path).inserted {
                    urls.append(item)
                }
            }
        }
        return urls
    }

    private static func normalizedLookupKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
    }

    private static func lprojURL(forLocalization code: String) -> URL? {
        let normalizedTarget = normalizedLookupKey(code)
        if let match = resourceCatalog.lprojURLByLowerCode[normalizedTarget] {
            return match
        }
        return Bundle.module.url(forResource: code, withExtension: "lproj")
    }

    private static func bundle(forLocalization code: String) -> Bundle? {
        let cacheKey = code.lowercased()
        if let cached = stateLock.withLock({ $0.cachedBundles[cacheKey] }) {
            return cached
        }

        guard let url = lprojURL(forLocalization: code),
            let lprojBundle = Bundle(url: url)
        else {
            return nil
        }

        stateLock.withLock { $0.cachedBundles[cacheKey] = lprojBundle }
        return lprojBundle
    }
}
