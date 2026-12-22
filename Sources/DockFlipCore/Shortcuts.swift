import CoreGraphics
import Foundation

/// Centralized virtual keycode and Carbon modifier bit constants.
public enum KeyCodeConstants {
    /// Virtual keycode for `.` (ANSI Period).
    public static let period: UInt32 = 47
    /// Virtual keycode for Tab (`⇥`).
    public static let tab: UInt32 = 48
    /// Virtual keycode for Space.
    public static let space: UInt32 = 49
    /// Virtual keycode for Delete / Backspace (`⌫`).
    public static let delete: UInt32 = 51
    /// Virtual keycode for Escape (`⎋`).
    public static let escape: UInt32 = 53
    /// Virtual keycode for Forward Delete (`⌦`).
    public static let forwardDelete: UInt32 = 117
    /// Exclusive upper bound for valid macOS virtual keycodes.
    public static let maxValidKeyCode: UInt32 = 128

    package enum CarbonModifier {
        static let command: UInt32 = 256
        static let shift: UInt32 = 512
        static let option: UInt32 = 2048
        static let control: UInt32 = 4096
    }
}

/// 修饰键组合位掩码（纯值类型，线程安全）
public struct ModifierKeyMask: OptionSet, Equatable, Hashable, Codable, Sendable {
    /// Bitmask backing the modifier set (masked to supported modifier bits).
    public let rawValue: UInt32

    /// Creates a modifier mask, masking out unsupported bits.
    public init(rawValue: UInt32) {
        self.rawValue = rawValue & Self.supportedRawMask
    }

    /// Control (`⌃`) modifier bit.
    public static let control = ModifierKeyMask(rawValue: 1 << 0)
    /// Option (`⌥`) modifier bit.
    public static let option = ModifierKeyMask(rawValue: 1 << 1)
    /// Shift (`⇧`) modifier bit.
    public static let shift = ModifierKeyMask(rawValue: 1 << 2)
    /// Command (`⌘`) modifier bit.
    public static let command = ModifierKeyMask(rawValue: 1 << 3)

    private static let supportedRawMask: UInt32 = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3)

    /// Equivalent CoreGraphics event modifier flags.
    public var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.control) { flags.insert(.maskControl) }
        if contains(.option) { flags.insert(.maskAlternate) }
        if contains(.shift) { flags.insert(.maskShift) }
        if contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    /// Carbon `RegisterEventHotKey` 所需的修饰键掩码
    public var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if contains(.control) { value |= KeyCodeConstants.CarbonModifier.control }
        if contains(.option) { value |= KeyCodeConstants.CarbonModifier.option }
        if contains(.shift) { value |= KeyCodeConstants.CarbonModifier.shift }
        if contains(.command) { value |= KeyCodeConstants.CarbonModifier.command }
        return value
    }

    /// Extracts supported modifier flags from CoreGraphics `CGEventFlags`.
    public static func from(cgEventFlags flags: CGEventFlags) -> ModifierKeyMask {
        var mask: ModifierKeyMask = []
        if flags.contains(.maskControl) { mask.insert(.control) }
        if flags.contains(.maskAlternate) { mask.insert(.option) }
        if flags.contains(.maskShift) { mask.insert(.shift) }
        if flags.contains(.maskCommand) { mask.insert(.command) }
        return mask
    }

    /// 键帽符号数组（按 Apple HIG 顺序：⌃ ⌥ ⇧ ⌘）
    public var keycapSymbols: [String] {
        var result: [String] = []
        if contains(.control) { result.append("⌃") }
        if contains(.option) { result.append("⌥") }
        if contains(.shift) { result.append("⇧") }
        if contains(.command) { result.append("⌘") }
        return result
    }

    /// Compact joined modifier symbols, or a localized "none" string when empty.
    public var compactSymbols: String {
        isEmpty ? L10n.string("shortcuts.modifier.none_compact") : keycapSymbols.joined()
    }

    /// Localized human-readable modifier names joined with the locale separator.
    public var displayName: String {
        guard !isEmpty else { return L10n.string("shortcuts.modifier.none_display") }
        var parts: [String] = []
        if contains(.control) { parts.append(L10n.string("shortcuts.modifier.control")) }
        if contains(.option) { parts.append(L10n.string("shortcuts.modifier.option")) }
        if contains(.shift) { parts.append(L10n.string("shortcuts.modifier.shift")) }
        if contains(.command) { parts.append(L10n.string("shortcuts.modifier.command")) }
        return parts.joined(separator: L10n.string("shortcuts.modifier.separator"))
    }
}

/// 组合快捷键定义（主键 Virtual KeyCode + 修饰键掩码）
public struct KeyCombo: Equatable, Hashable, Codable, Sendable {
    /// macOS virtual keycode of the primary key.
    public let keyCode: UInt32
    /// Required keyboard modifier mask.
    public let modifiers: ModifierKeyMask

    /// Creates a keyboard shortcut combination.
    public init(keyCode: UInt32, modifiers: ModifierKeyMask) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 默认全局打开设置窗口快捷键：⌃⌥⌘.
    public static let defaultSettingsHotKey = KeyCombo(
        keyCode: KeyCodeConstants.period,
        modifiers: [.control, .option, .command]
    )

    /// Ordered modifier glyphs followed by the formatted primary key symbol.
    public var keycapSymbols: [String] {
        modifiers.keycapSymbols + [KeyCodeFormatter.displaySymbol(for: keyCode)]
    }

    /// Joined display string suitable for UI labels and conflict messages.
    public var displayString: String {
        keycapSymbols.joined()
    }
}

/// 虚拟键码到可读符号的映射表
public enum KeyCodeFormatter {
    private static let table: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥",
        50: "`", 51: "⌫",
        65: ".", 67: "*", 69: "+", 71: "⌧", 75: "/", 76: "⌤", 78: "-", 81: "=",
        82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
        115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    // macOS 功能键的虚拟键码并不连续。显示和无修饰键校验共用此表。
    private static let functionKeys: [UInt32: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
        97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"
    ]

    /// Virtual keycodes representing standalone modifier keys (Command, Shift, Option, Control, Caps Lock, Fn).
    public static let modifierOnlyKeyCodes: Set<UInt32> = [
        0x36, 0x37,
        0x38, 0x3C,
        0x39,
        0x3A, 0x3D,
        0x3B, 0x3E,
        0x3F
    ]

    /// Returns whether `keyCode` is a standalone modifier key.
    public static func isModifierKey(_ keyCode: UInt32) -> Bool {
        modifierOnlyKeyCodes.contains(keyCode)
    }

    /// Returns the localized human-readable glyph or label for `keyCode`.
    public static func displaySymbol(for keyCode: UInt32) -> String {
        if keyCode == KeyCodeConstants.space {
            return L10n.string("shortcuts.key.space")
        }
        if keyCode == KeyCodeConstants.escape {
            return L10n.string("shortcuts.key.escape")
        }
        return table[keyCode]
            ?? functionKeys[keyCode]
            ?? L10n.format("shortcuts.key.unknown", Int(keyCode))
    }

    /// Returns whether `keyCode` maps to an F1–F20 function key.
    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        functionKeys[keyCode] != nil
    }
}

/// Validation severity returned when checking a candidate global shortcut.
public enum ShortcutConflictSeverity: Equatable, Sendable {
    case none
    case warning
    case blocking
}

/// Result of validating a candidate global shortcut against reserved and active system shortcuts.
public struct ShortcutConflictResult: Equatable, Sendable {
    /// Severity of the detected conflict.
    public let severity: ShortcutConflictSeverity
    /// Optional localized user-facing explanation of the conflict.
    public let message: String?

    /// Creates a shortcut validation result.
    public init(severity: ShortcutConflictSeverity, message: String? = nil) {
        self.severity = severity
        self.message = message
    }

    /// Validation result representing no conflict.
    public static let ok = ShortcutConflictResult(severity: .none, message: nil)
}

/// Enabled macOS symbolic hot-key entry queried via SkyLight.
public struct SystemHotKeyEntry: Equatable, Sendable {
    /// Localized system shortcut name.
    public let name: String
    /// Registered keyboard combination.
    public let combo: KeyCombo

    /// Creates a system shortcut descriptor.
    public init(name: String, combo: KeyCombo) {
        self.name = name
        self.combo = combo
    }
}

/// 全局快捷键冲突检测器
public enum ShortcutConflictDetector {
    private static let reservedSystemCombos: [KeyCombo: String] = [
        KeyCombo(keyCode: KeyCodeConstants.tab, modifiers: [.command]): "syskey.app_switcher",
        KeyCombo(keyCode: KeyCodeConstants.tab, modifiers: [.command, .shift]): "syskey.app_switcher_rev",
        KeyCombo(keyCode: KeyCodeConstants.space, modifiers: [.command]): "syskey.spotlight",
        KeyCombo(keyCode: 12, modifiers: [.command]): "syskey.quit",
        KeyCombo(keyCode: 13, modifiers: [.command]): "syskey.close",
        KeyCombo(keyCode: 4, modifiers: [.command]): "syskey.hide",
        KeyCombo(keyCode: 46, modifiers: [.command]): "syskey.minimize",
        KeyCombo(keyCode: 43, modifiers: [.command]): "syskey.settings",
        KeyCombo(keyCode: 8, modifiers: [.command]): "syskey.copy",
        KeyCombo(keyCode: 9, modifiers: [.command]): "syskey.paste",
        KeyCombo(keyCode: 7, modifiers: [.command]): "syskey.cut",
        KeyCombo(keyCode: 6, modifiers: [.command]): "syskey.undo",
        KeyCombo(keyCode: 0, modifiers: [.command]): "syskey.select_all",
        KeyCombo(keyCode: 1, modifiers: [.command]): "syskey.save",
        KeyCombo(keyCode: KeyCodeConstants.escape, modifiers: [.command, .option]): "syskey.force_quit",
        KeyCombo(keyCode: 12, modifiers: [.control, .command]): "syskey.lock_screen",
        KeyCombo(keyCode: 20, modifiers: [.command, .shift]): "syskey.screenshot_full",
        KeyCombo(keyCode: 21, modifiers: [.command, .shift]): "syskey.screenshot_area",
        KeyCombo(keyCode: 23, modifiers: [.command, .shift]): "syskey.screenshot_ui"
    ]

    private static var symbolicHotKeyCatalog: [(Int32, String)] {
        [
            (60, L10n.string("syskey.sym.prev_input")),
            (61, L10n.string("syskey.sym.next_input")),
            (64, L10n.string("syskey.sym.spotlight")),
            (65, L10n.string("syskey.sym.finder_search")),
            (79, L10n.string("syskey.sym.space_left")),
            (81, L10n.string("syskey.sym.space_right")),
            (28, L10n.string("syskey.sym.screen_file")),
            (29, L10n.string("syskey.sym.area_file")),
            (30, L10n.string("syskey.sym.screen_clip")),
            (31, L10n.string("syskey.sym.area_clip")),
            (184, L10n.string("syskey.sym.screenshot_options"))
        ]
    }

    /// Validates `candidate` against invalid keys, missing modifiers, reserved shortcuts, and enabled system hotkeys.
    public static func validateGlobalSettingsHotKey(
        _ candidate: KeyCombo,
        systemHotKeys: [SystemHotKeyEntry]? = nil
    ) -> ShortcutConflictResult {
        guard candidate.keyCode < KeyCodeConstants.maxValidKeyCode else {
            return ShortcutConflictResult(
                severity: .blocking,
                message: L10n.string("conflict.global_unknown_key")
            )
        }
        if KeyCodeFormatter.isModifierKey(candidate.keyCode) {
            return ShortcutConflictResult(
                severity: .blocking,
                message: L10n.string("conflict.global_modifier_only")
            )
        }

        let hasPrimaryModifier =
            candidate.modifiers.contains(.command)
            || candidate.modifiers.contains(.option)
            || candidate.modifiers.contains(.control)
        if !hasPrimaryModifier && !KeyCodeFormatter.isFunctionKey(candidate.keyCode) {
            return ShortcutConflictResult(
                severity: .blocking,
                message: L10n.string("conflict.global_need_modifier")
            )
        }

        if let descriptionKey = reservedSystemCombos[candidate] {
            return ShortcutConflictResult(
                severity: .blocking,
                message: L10n.format("conflict.global_reserved", L10n.string(descriptionKey))
            )
        }

        let activeSystemHotKeys = systemHotKeys ?? currentEnabledSystemHotKeys()
        if let matched = activeSystemHotKeys.first(where: { $0.combo == candidate }) {
            return ShortcutConflictResult(
                severity: .blocking,
                message: L10n.format("conflict.global_system", matched.name)
            )
        }

        return .ok
    }

    /// Queries currently enabled macOS symbolic shortcuts via SkyLight.
    public static func currentEnabledSystemHotKeys() -> [SystemHotKeyEntry] {
        let bridge = SkyLightBridge.shared
        guard let getHotKey = bridge.getSymbolicHotKey,
            let isEnabled = bridge.isSymbolicHotKeyEnabled
        else {
            return []
        }

        var entries: [SystemHotKeyEntry] = []
        for (hotKeyID, name) in symbolicHotKeyCatalog {
            guard isEnabled(hotKeyID) else { continue }
            var keyEquivalent: UInt16 = 0
            var virtualKeyCode: UInt16 = 0
            var modifierFlags: UInt32 = 0
            let status = getHotKey(hotKeyID, &keyEquivalent, &virtualKeyCode, &modifierFlags)
            guard status == 0, virtualKeyCode != 0xFFFF else { continue }

            let cgFlags = CGEventFlags(rawValue: UInt64(modifierFlags))
            let modifiers = ModifierKeyMask.from(cgEventFlags: cgFlags)
            entries.append(
                SystemHotKeyEntry(
                    name: name,
                    combo: KeyCombo(keyCode: UInt32(virtualKeyCode), modifiers: modifiers)
                )
            )
        }
        return entries
    }
}
