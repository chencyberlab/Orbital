import Carbon
import Foundation

public enum HotkeyModifier: String, Codable, CaseIterable, Hashable, Sendable {
    case command
    case option
    case control
    case shift

    public var carbonFlag: UInt32 {
        switch self {
        case .command: return UInt32(cmdKey)
        case .option: return UInt32(optionKey)
        case .control: return UInt32(controlKey)
        case .shift: return UInt32(shiftKey)
        }
    }

    public var symbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .control: return 0
        case .option: return 1
        case .shift: return 2
        case .command: return 3
        }
    }
}

public struct HotkeyConfiguration: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: [HotkeyModifier]

    public static let defaultHotkey = HotkeyConfiguration(
        keyCode: UInt32(kVK_Space),
        modifiers: [.control, .option]
    )

    public init(keyCode: UInt32, modifiers: [HotkeyModifier]) {
        self.keyCode = keyCode
        self.modifiers = Self.normalizedModifiers(modifiers)
    }

    public static func normalizedModifiers(_ modifiers: [HotkeyModifier]) -> [HotkeyModifier] {
        Array(Set(modifiers)).sorted { $0.sortOrder < $1.sortOrder }
    }

    public var carbonModifiers: UInt32 {
        modifiers.reduce(0) { $0 | $1.carbonFlag }
    }

    public var isValid: Bool {
        validationFailureReason == nil
    }

    /// Human-readable reason this shortcut cannot be used as a global hotkey, or `nil` when it is valid.
    public var validationFailureReason: String? {
        if keyCode > 127 || Self.modifierOnlyKeyCodes.contains(keyCode) {
            return "Choose a non-modifier key"
        }
        if modifiers.isEmpty {
            return "Include at least one modifier key (⌃, ⌥, ⇧, or ⌘)"
        }
        // ⇧ alone only produces the shifted character, so a ⇧+letter/digit/space hotkey would swallow
        // that character system-wide (e.g. every capital "A"). Allow ⇧ alone only for function keys.
        let hasNonShiftModifier = modifiers.contains { $0 != .shift }
        if !hasNonShiftModifier && !Self.functionKeyCodes.contains(keyCode) {
            return "⇧ alone would block typing that character everywhere — add ⌃, ⌥, or ⌘"
        }
        return nil
    }

    /// True when the shortcut uses only ⌥ (optionally with ⇧) on a key that types a character, which can
    /// prevent typing special characters such as ø, ©, or é in other apps.
    public var mayBlockOptionCharacters: Bool {
        let hasCommandOrControl = modifiers.contains(.command) || modifiers.contains(.control)
        return modifiers.contains(.option) && !hasCommandOrControl && !Self.functionKeyCodes.contains(keyCode)
    }

    public static let functionKeyCodes: Set<UInt32> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ].reduce(into: Set<UInt32>()) { $0.insert(UInt32($1)) }

    public var displayString: String {
        let modString = Self.normalizedModifiers(modifiers).map(\.symbol).joined()
        return modString + Self.keyDisplayName(for: keyCode)
    }

    public static let modifierOnlyKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command),
        UInt32(kVK_RightCommand),
        UInt32(kVK_Shift),
        UInt32(kVK_RightShift),
        UInt32(kVK_Option),
        UInt32(kVK_RightOption),
        UInt32(kVK_Control),
        UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock),
        UInt32(kVK_Function)
    ]

    /// Display name for a key code. Character keys follow the active keyboard layout (so AZERTY / Dvorak users
    /// see the letter printed on their key), falling back to US ANSI names off the main thread or on failure.
    public static func keyDisplayName(for keyCode: UInt32) -> String {
        if let special = specialKeyName(for: keyCode) {
            return special
        }
        if let localized = layoutCharacter(for: keyCode) {
            return localized
        }
        return ansiKeyName(for: keyCode) ?? "Key(\(keyCode))"
    }

    static func specialKeyName(for keyCode: UInt32) -> String? {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return nil
        }
    }

    static func ansiKeyName(for keyCode: UInt32) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        default: return nil
        }
    }

    /// The character the current keyboard layout prints for `keyCode`, uppercased (e.g. "A", "Ö", "-").
    /// Text Input Sources APIs must run on the main thread, so other threads use the ANSI fallback.
    static func layoutCharacter(for keyCode: UInt32) -> String? {
        guard Thread.isMainThread,
              let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawLayoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayoutData).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }

        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return text.uppercased()
    }
}
