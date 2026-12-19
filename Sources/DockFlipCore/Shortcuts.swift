import CoreGraphics
import Darwin
import Foundation

/// 修饰键组合位掩码（纯值类型，线程安全）
public struct ModifierKeyMask: OptionSet, Equatable, Hashable, Codable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue & Self.supportedRawMask
    }

    public static let control = ModifierKeyMask(rawValue: 1 << 0)
    public static let option = ModifierKeyMask(rawValue: 1 << 1)
    public static let shift = ModifierKeyMask(rawValue: 1 << 2)
    public static let command = ModifierKeyMask(rawValue: 1 << 3)

    private static let supportedRawMask: UInt32 = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3)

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
        if contains(.control) { value |= 4096 } // controlKey
        if contains(.option) { value |= 2048 }  // optionKey
        if contains(.shift) { value |= 512 }    // shiftKey
        if contains(.command) { value |= 256 }  // cmdKey
        return value
    }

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

    public var compactSymbols: String {
        isEmpty ? L10n.string("shortcuts.modifier.none_compact") : keycapSymbols.joined()
    }

    public var displayName: String {
        guard !isEmpty else { return L10n.string("shortcuts.modifier.none_display") }
        var parts: [String] = []
        if contains(.control) { parts.append("⌃ Control") }
        if contains(.option) { parts.append("⌥ Option") }
        if contains(.shift) { parts.append("⇧ Shift") }
        if contains(.command) { parts.append("⌘ Command") }
        return parts.joined(separator: " + ")
    }
}

/// 组合快捷键定义（主键 Virtual KeyCode + 修饰键掩码）
public struct KeyCombo: Equatable, Hashable, Codable, Sendable {
    public let keyCode: UInt32
    public let modifiers: ModifierKeyMask

    public init(keyCode: UInt32, modifiers: ModifierKeyMask) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 默认全局打开设置窗口快捷键：⌃⌥⌘. （与同系列 TopSwitch 默认的 ⌃⌥⌘, 相邻且不冲突）
    public static let defaultSettingsHotKey = KeyCombo(
        keyCode: 47, // kVK_ANSI_Period
        modifiers: [.control, .option, .command]
    )

    public var keycapSymbols: [String] {
        modifiers.keycapSymbols + [KeyCodeFormatter.displaySymbol(for: keyCode)]
    }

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
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
        50: "`", 51: "⌫", 53: "Esc",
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

    public static let modifierOnlyKeyCodes: Set<UInt32> = [
        0x36, 0x37,
        0x38, 0x3C,
        0x39,
        0x3A, 0x3D,
        0x3B, 0x3E,
        0x3F
    ]

    public static func isModifierKey(_ keyCode: UInt32) -> Bool {
        modifierOnlyKeyCodes.contains(keyCode)
    }

    public static func displaySymbol(for keyCode: UInt32) -> String {
        table[keyCode] ?? functionKeys[keyCode] ?? "Key \(keyCode)"
    }

    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        functionKeys[keyCode] != nil
    }
}

public enum ShortcutConflictSeverity: Equatable, Sendable {
    case none
    case warning
    case blocking
}

public struct ShortcutConflictResult: Equatable, Sendable {
    public let severity: ShortcutConflictSeverity
    public let message: String?

    public init(severity: ShortcutConflictSeverity, message: String? = nil) {
        self.severity = severity
        self.message = message
    }

    public static let ok = ShortcutConflictResult(severity: .none, message: nil)
}

public struct SystemHotKeyEntry: Equatable, Sendable {
    public let name: String
    public let combo: KeyCombo

    public init(name: String, combo: KeyCombo) {
        self.name = name
        self.combo = combo
    }
}

/// 全局快捷键冲突检测器
public enum ShortcutConflictDetector {
    private static let reservedSystemCombos: [KeyCombo: String] = [
        KeyCombo(keyCode: 48, modifiers: [.command]): "syskey.app_switcher",
        KeyCombo(keyCode: 48, modifiers: [.command, .shift]): "syskey.app_switcher_rev",
        KeyCombo(keyCode: 49, modifiers: [.command]): "syskey.spotlight",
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
        KeyCombo(keyCode: 53, modifiers: [.command, .option]): "syskey.force_quit",
        KeyCombo(keyCode: 12, modifiers: [.control, .command]): "syskey.lock_screen",
        KeyCombo(keyCode: 20, modifiers: [.command, .shift]): "syskey.screenshot_full",
        KeyCombo(keyCode: 21, modifiers: [.command, .shift]): "syskey.screenshot_area",
        KeyCombo(keyCode: 23, modifiers: [.command, .shift]): "syskey.screenshot_ui",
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

    public static func validateGlobalSettingsHotKey(
        _ candidate: KeyCombo,
        systemHotKeys: [SystemHotKeyEntry]? = nil
    ) -> ShortcutConflictResult {
        guard candidate.keyCode < 128 else {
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

        let hasPrimaryModifier = candidate.modifiers.contains(.command)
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

    private typealias GetSymbolicHotKeyFn = @convention(c) (
        Int32,
        UnsafeMutablePointer<UInt16>?,
        UnsafeMutablePointer<UInt16>?,
        UnsafeMutablePointer<UInt32>?
    ) -> Int32
    private typealias IsSymbolicHotKeyEnabledFn = @convention(c) (Int32) -> Bool

    private static let symbolicHotKeySymbols: (get: GetSymbolicHotKeyFn, isEnabled: IsSymbolicHotKeyEnabledFn)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let getSym = dlsym(handle, "CGSGetSymbolicHotKeyValue"),
              let enabledSym = dlsym(handle, "CGSIsSymbolicHotKeyEnabled") else {
            return nil
        }
        return (
            get: unsafeBitCast(getSym, to: GetSymbolicHotKeyFn.self),
            isEnabled: unsafeBitCast(enabledSym, to: IsSymbolicHotKeyEnabledFn.self)
        )
    }()

    public static func currentEnabledSystemHotKeys() -> [SystemHotKeyEntry] {
        guard let symbols = symbolicHotKeySymbols else {
            return []
        }

        var entries: [SystemHotKeyEntry] = []
        for (hotKeyID, name) in symbolicHotKeyCatalog {
            guard symbols.isEnabled(hotKeyID) else { continue }
            var keyEquivalent: UInt16 = 0
            var virtualKeyCode: UInt16 = 0
            var modifierFlags: UInt32 = 0
            let status = symbols.get(hotKeyID, &keyEquivalent, &virtualKeyCode, &modifierFlags)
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
