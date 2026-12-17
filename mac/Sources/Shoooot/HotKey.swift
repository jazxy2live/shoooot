import AppKit
import Carbon.HIToolbox
import Observation

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier bits.
    var modifiers: UInt32

    static let showEverything = Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: UInt32(optionKey))
    static let sendCopied = Shortcut(keyCode: UInt32(kVK_ANSI_8), modifiers: UInt32(optionKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Nil unless the keys make a sensible global shortcut: a function key, or anything with ⌃, ⌥ or ⌘.
    init?(_ event: NSEvent) {
        var bits = 0
        if event.modifierFlags.contains(.command) { bits |= cmdKey }
        if event.modifierFlags.contains(.option) { bits |= optionKey }
        if event.modifierFlags.contains(.control) { bits |= controlKey }
        let isFunctionKey = Self.functionKeys.contains(Int(event.keyCode))
        guard bits != 0 || isFunctionKey else { return nil }
        if event.modifierFlags.contains(.shift) { bits |= shiftKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(bits))
    }

    var label: String {
        let bits = Int(modifiers)
        return (bits & controlKey != 0 ? "⌃" : "") + (bits & optionKey != 0 ? "⌥" : "")
            + (bits & shiftKey != 0 ? "⇧" : "") + (bits & cmdKey != 0 ? "⌘" : "") + keyName
    }

    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19,
    ]

    private var keyName: String {
        if let index = Self.functionKeys.firstIndex(of: Int(keyCode)) { return "F\(index + 1)" }
        let named = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        ]
        if let name = named[Int(keyCode)] { return name }

        // What the key types on the current keyboard layout.
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let layout = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        layout.withUnsafeBytes { bytes in
            _ = UCKeyTranslate(
                bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), UInt16(keyCode),
                UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &dead, characters.count, &length, &characters)
        }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

/// A system-wide shortcut. Needs no accessibility permission.
@MainActor @Observable
final class HotKey {
    private(set) var shortcut: Shortcut
    /// False when another app already owns the shortcut.
    private(set) var isWorking = false

    @ObservationIgnored private let name: String
    @ObservationIgnored private let id: UInt32
    @ObservationIgnored private let action: () -> Void
    @ObservationIgnored private var registration: EventHotKeyRef?
    private static var count: UInt32 = 0

    /// `name` is where a changed shortcut is remembered.
    init(_ name: String, standard: Shortcut, action: @escaping () -> Void) {
        self.name = name
        self.action = action
        Self.count += 1
        id = Self.count
        let saved = UserDefaults.standard.data(forKey: name)
        shortcut = saved.flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? standard

        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                var pressed = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                let hotKey = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
                let number = pressed.id
                return MainActor.assumeIsolated {
                    // Every shortcut's handler hears about every shortcut.
                    guard number == hotKey.id else { return OSStatus(eventNotHandledErr) }
                    hotKey.action()
                    return noErr
                }
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), nil)
        resume()
    }

    func change(to shortcut: Shortcut) {
        pause()
        self.shortcut = shortcut
        UserDefaults.standard.set(try? JSONEncoder().encode(shortcut), forKey: name)
        resume()
    }

    /// Lets go of the shortcut, so it can be typed into the recorder.
    func pause() {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
    }

    func resume() {
        guard registration == nil else { return }
        let id = EventHotKeyID(signature: OSType(0x5348_5454), id: id)
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &registration)
        isWorking = status == noErr
    }
}
