import AppKit
import Carbon.HIToolbox
import Foundation
import PhoneLinkKit

extension Notification.Name {
    /// The Clipboard Shelf shortcut preference changed; register the new one.
    static let clipboardShelfShortcutChanged = Notification.Name("clipboardShelfShortcutChanged")
}

/// A global keyboard shortcut: a virtual key code and Carbon modifier flags, with the key's label
/// for display and persisted as `keyCode:modifiers:label`.
struct GlobalShortcut: Equatable, Hashable, Identifiable, Sendable {
    let keyCode: UInt32
    let modifiers: UInt32
    let key: String

    /// The stored value that turns the shortcut off.
    static let disabledRawValue = "none"

    /// Option + Shift + V.
    static let clipboardShelfDefault = GlobalShortcut(
        keyCode: UInt32(kVK_ANSI_V),
        modifiers: UInt32(optionKey | shiftKey),
        key: "V"
    )

    /// The shortcuts the Clipboard Shelf setting offers.
    static let clipboardShelfChoices: [GlobalShortcut] = [
        .clipboardShelfDefault,
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey), key: "V"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), key: "V"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey), key: "V"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey), key: "V"),
    ]

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3,
              let keyCode = UInt32(parts[0]),
              let modifiers = UInt32(parts[1]),
              !parts[2].isEmpty
        else {
            return nil
        }
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = parts[2]
    }

    var rawValue: String {
        "\(keyCode):\(modifiers):\(key)"
    }

    var id: String { rawValue }

    var display: String {
        var symbols = ""
        if modifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
        return symbols + key
    }

    /// The stored selection for a shortcut preference; absent means the default.
    static func selection(forKey key: String) -> String {
        guard let raw = UserDefaults.standard.string(forKey: key) else {
            return clipboardShelfDefault.rawValue
        }
        if raw == disabledRawValue || GlobalShortcut(rawValue: raw) != nil {
            return raw
        }
        return clipboardShelfDefault.rawValue
    }

    /// The registered shortcut, or `nil` once the user turned it off.
    static func saved(forKey key: String) -> GlobalShortcut? {
        let raw = selection(forKey: key)
        guard raw != disabledRawValue else { return nil }
        return GlobalShortcut(rawValue: raw) ?? clipboardShelfDefault
    }
}

/// A Carbon global hotkey (`RegisterEventHotKey`), which works without Accessibility permission and
/// while the app is in the background. One hotkey is registered at a time.
@MainActor
final class GlobalHotKeyManager {
    private static let signature: OSType = 0x504C5348 // 'PLSH'
    private static let identifier: UInt32 = 1
    private let log = AppLog(category: "hotkey")

    // Carbon references are only touched on the main actor; the deinit cleanup is nonisolated.
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?
    private var handler: (() -> Void)?

    init() {}

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    /// Replaces the registered shortcut; `nil` unregisters it.
    func register(_ shortcut: GlobalShortcut?, handler: @escaping () -> Void) {
        unregister()
        self.handler = handler
        guard let shortcut else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            clipboardHotKeyCallback,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        guard installStatus == noErr else {
            log.error("hotkey handler not installed: \(installStatus)")
            handlerRef = nil
            return
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.identifier)
        let registerStatus = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr else {
            log.error("shortcut \(shortcut.display, privacy: .public) not registered: \(registerStatus)")
            hotKeyRef = nil
            if let handlerRef {
                RemoveEventHandler(handlerRef)
                self.handlerRef = nil
            }
            return
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        handler = nil
    }

    fileprivate func fire(id: EventHotKeyID) {
        guard id.signature == Self.signature, id.id == Self.identifier else { return }
        handler?()
    }
}

private let clipboardHotKeyCallback: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else {
        return OSStatus(eventNotHandledErr)
    }
    let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    MainActor.assumeIsolated {
        manager.fire(id: hotKeyID)
    }
    return noErr
}
