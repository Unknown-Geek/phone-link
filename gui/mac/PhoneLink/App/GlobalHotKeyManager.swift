import AppKit
import Carbon.HIToolbox
import Foundation
import PhoneLinkKit

extension Notification.Name {
    /// The Clipboard Shelf shortcut preference changed; register the new one.
    static let clipboardShelfShortcutChanged = Notification.Name("clipboardShelfShortcutChanged")
    /// The Link Ring shortcut preference changed; register the new one.
    static let linkRingShortcutChanged = Notification.Name("linkRingShortcutChanged")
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

    /// Option + Space.
    static let linkRingDefault = GlobalShortcut(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(optionKey),
        key: "Space"
    )

    /// The shortcuts the Clipboard Shelf setting offers.
    static let clipboardShelfChoices: [GlobalShortcut] = [
        .clipboardShelfDefault,
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey), key: "V"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), key: "V"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey), key: "V"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey), key: "V"),
    ]

    /// The shortcuts the Link Ring setting offers.
    static let linkRingChoices: [GlobalShortcut] = [
        .linkRingDefault,
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(controlKey | optionKey), key: "L"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(optionKey | shiftKey), key: "L"),
        GlobalShortcut(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(controlKey | optionKey), key: "R"),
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

    /// The stored selection for a shortcut preference; absent means `defaultValue`.
    static func selection(forKey key: String, default defaultValue: GlobalShortcut) -> String {
        guard let raw = UserDefaults.standard.string(forKey: key) else {
            return defaultValue.rawValue
        }
        if raw == disabledRawValue || GlobalShortcut(rawValue: raw) != nil {
            return raw
        }
        return defaultValue.rawValue
    }

    /// The registered shortcut, or `nil` once the user turned it off.
    static func saved(forKey key: String, default defaultValue: GlobalShortcut) -> GlobalShortcut? {
        let raw = selection(forKey: key, default: defaultValue)
        guard raw != disabledRawValue else { return nil }
        return GlobalShortcut(rawValue: raw) ?? defaultValue
    }
}

/// A Carbon global hotkey (`RegisterEventHotKey`), which works without Accessibility permission and
/// while the app is in the background. Any number of hotkeys are registered under one Carbon handler.
@MainActor
final class GlobalHotKeyManager {
    /// The hotkeys the app registers; the raw values are the Carbon hotkey IDs.
    enum HotKey: UInt32 {
        case clipboardShelf = 1
        case linkRing = 2
    }

    private struct Registration {
        let hotKeyRef: EventHotKeyRef
        let handler: () -> Void
    }

    private static let signature: OSType = 0x504C5348 // 'PLSH'
    private let log = AppLog(category: "hotkey")

    // Carbon references are only touched on the main actor; the deinit cleanup is nonisolated.
    nonisolated(unsafe) private var registrations: [UInt32: Registration] = [:]
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?

    init() {}

    deinit {
        for registration in registrations.values {
            UnregisterEventHotKey(registration.hotKeyRef)
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    /// Replaces the registered shortcut for `hotKey`; `nil` unregisters it.
    func register(_ shortcut: GlobalShortcut?, for hotKey: HotKey, handler: @escaping () -> Void) {
        unregister(hotKey)
        guard let shortcut else { return }

        if handlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let installStatus = InstallEventHandler(
                GetApplicationEventTarget(),
                globalHotKeyCallback,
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
        }

        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: hotKey.rawValue)
        let registerStatus = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr, let hotKeyRef else {
            log.error("shortcut \(shortcut.display, privacy: .public) not registered: \(registerStatus)")
            return
        }
        registrations[hotKey.rawValue] = Registration(hotKeyRef: hotKeyRef, handler: handler)
    }

    /// Unregisters `hotKey`, if it was registered.
    func unregister(_ hotKey: HotKey) {
        if let registration = registrations.removeValue(forKey: hotKey.rawValue) {
            UnregisterEventHotKey(registration.hotKeyRef)
        }
    }

    /// Unregisters every shortcut.
    func unregisterAll() {
        for registration in registrations.values {
            UnregisterEventHotKey(registration.hotKeyRef)
        }
        registrations.removeAll()
    }

    fileprivate func fire(id: EventHotKeyID) {
        guard id.signature == Self.signature, let registration = registrations[id.id] else { return }
        registration.handler()
    }
}

private let globalHotKeyCallback: EventHandlerUPP = { _, event, userData in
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
