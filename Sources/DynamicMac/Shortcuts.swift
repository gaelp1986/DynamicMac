import AppKit
import Carbon.HIToolbox

/// A key with its modifiers, such as ⌃⌥⌘P.
struct Shortcut: Equatable {
    let keyCode: Int
    let modifiers: NSEvent.ModifierFlags

    static let usable: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                                       kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    /// Nil for keys that must stay free for typing: anything without ⌘ or ⌃, except the function keys.
    init?(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        let modifiers = modifiers.intersection(Self.usable)
        guard (0...127).contains(keyCode),
              !modifiers.isDisjoint(with: [.command, .control]) || Self.functionKeys.contains(keyCode) else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    // Saved as two numbers.
    init?(saved: [Int]) {
        guard saved.count == 2, saved[1] >= 0 else { return nil }
        self.init(keyCode: saved[0], modifiers: NSEvent.ModifierFlags(rawValue: UInt(saved[1])))
    }
    var saved: [Int] { [keyCode, Int(modifiers.rawValue)] }

    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        return UInt32(flags)
    }

    /// In the order macOS writes them in menus.
    var label: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    private static let names: [Int: String] = [
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Space: "Space", kVK_Return: "↩",
        kVK_ANSI_KeypadEnter: "⌅", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    /// What the key is called on the current keyboard layout.
    private static func keyName(_ code: Int) -> String {
        if let name = names[code] { return name }
        if let i = functionKeys.firstIndex(of: code) { return "F\(i + 1)" }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress.map {
                UCKeyTranslate($0, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
            } ?? OSStatus(paramErr)
        }
        let name = status == noErr ? String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return name.isEmpty ? "Key \(code)" : name.uppercased()
    }
}

enum ShortcutAction: String, CaseIterable {
    case island, playPause, next, previous, timer

    var title: String {
        switch self {
        case .island: "Open or close the island"
        case .playPause: "Play or pause"
        case .next: "Next track"
        case .previous: "Previous track"
        case .timer: "Start or pause the timer"
        }
    }

    /// Three modifiers, which few apps use.
    static let suggested: [String: [Int]] = {
        let keys: [(ShortcutAction, Int)] = [(.island, kVK_ANSI_I), (.playPause, kVK_ANSI_P), (.next, kVK_RightArrow),
                                             (.previous, kVK_LeftArrow), (.timer, kVK_ANSI_T)]
        return Dictionary(uniqueKeysWithValues: keys.compactMap { action, key in
            Shortcut(keyCode: key, modifiers: [.control, .option, .command]).map { (action.rawValue, $0.saved) }
        })
    }()

    /// Saved settings may have been edited by hand. No two actions keep the same keys.
    static func sanitized(_ raw: [String: Any]?) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for action in allCases {
            guard let saved = raw?[action.rawValue] as? [Int], let shortcut = Shortcut(saved: saved),
                  !result.values.contains(shortcut.saved) else { continue }
            result[action.rawValue] = shortcut.saved
        }
        return result
    }
}

/// Shortcuts that work in every app. macOS watches for exactly these keys and says when one is pressed,
/// so this needs no permission, sees no other typing and does nothing in between.
final class ShortcutService: ObservableObject {
    static let shared = ShortcutService()

    /// Actions whose keys macOS wouldn't give us. For the settings window.
    @Published private(set) var failed: Set<ShortcutAction> = []
    var onPress: ((ShortcutAction) -> Void)?

    private static let signature: OSType = 0x444D_6163 // 'DMac'
    private var registered: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var wanted: [String: [Int]] = [:]
    /// While the user records new keys, the old ones must reach the settings window instead of firing.
    var isPaused = false { didSet { if isPaused != oldValue { register() } } }

    func update(_ shortcuts: [String: [Int]]) {
        wanted = shortcuts
        register()
    }

    private func register() {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
        var failed: Set<ShortcutAction> = []
        if !isPaused {
            for (i, action) in ShortcutAction.allCases.enumerated() {
                guard let shortcut = wanted[action.rawValue].flatMap(Shortcut.init(saved:)) else { continue }
                installHandler()
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.carbonModifiers,
                                                 EventHotKeyID(signature: Self.signature, id: UInt32(i)), GetApplicationEventTarget(), 0, &ref)
                if status == noErr, let ref { registered.append(ref) } else {
                    NSLog("DynamicMac: shortcut for %@ not available (%d)", action.rawValue, status)
                    failed.insert(action)
                }
            }
        }
        if failed != self.failed { self.failed = failed }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, info in
            var id = EventHotKeyID()
            guard let info, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                              MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == ShortcutService.signature, ShortcutAction.allCases.indices.contains(Int(id.id)) else {
                return OSStatus(eventNotHandledErr)
            }
            Unmanaged<ShortcutService>.fromOpaque(info).takeUnretainedValue().onPress?(ShortcutAction.allCases[Int(id.id)])
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler) // This object lives as long as the app.
    }
}
