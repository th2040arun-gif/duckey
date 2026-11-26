import Carbon.HIToolbox
import Foundation

/// A system-wide keyboard shortcut, registered with the Carbon hot-key API.
/// This needs no special permission (unlike watching all key presses).
final class HotKey {
    enum Failure: Error { case alreadyTaken, other(OSStatus) }

    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false

    private var ref: EventHotKeyRef?
    private let id: UInt32

    /// `keyCode` is a `kVK_…` virtual key; `modifiers` combines Carbon's
    /// `optionKey`, `controlKey`, `cmdKey`, `shiftKey`.
    init(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) throws {
        Self.installHandlerIfNeeded()
        id = Self.nextID
        Self.nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4455_434B), id: id) // 'DUCK'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            throw status == OSStatus(eventHotKeyExistsErr) ? Failure.alreadyTaken : Failure.other(status)
        }
        self.ref = ref
        Self.handlers[id] = handler
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.handlers[id] = nil
    }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            if let handler = HotKey.handlers[hotKeyID.id] {
                DispatchQueue.main.async(execute: handler)
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// The shortcuts offered in Settings.
enum AskShortcut: String, CaseIterable, Identifiable {
    case optionSpace, controlOptionSpace, commandShiftD
    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionSpace: "⌥ Space"
        case .controlOptionSpace: "⌃⌥ Space"
        case .commandShiftD: "⌘⇧ D"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .optionSpace, .controlOptionSpace: UInt32(kVK_Space)
        case .commandShiftD: UInt32(kVK_ANSI_D)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .controlOptionSpace: UInt32(controlKey | optionKey)
        case .commandShiftD: UInt32(cmdKey | shiftKey)
        }
    }
}
