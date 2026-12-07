import Carbon.HIToolbox
import Combine
import Foundation

/// A system-wide call-action shortcut handled by macOS, so SIPL can answer an
/// incoming call or end an active call while it is in the background without
/// requiring Accessibility permissions.
final class GlobalCallActionHotKey: ObservableObject {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init() {}

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }

    func register() {
        guard hotKeyRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            globalCallActionHotKeyHandler,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        guard handlerStatus == noErr else { return }

        let identifier = EventHotKeyID(signature: OSType(0x5349504C), id: 1) // "SIPL"
        let hotKeyStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_K),
            UInt32(cmdKey | optionKey),
            identifier,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if hotKeyStatus != noErr, let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }
}

private func globalCallActionHotKeyHandler(
    _: EventHandlerCallRef?,
    _: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    NotificationCenter.default.post(name: .siplGlobalCallActionRequested, object: nil)
    return noErr
}

extension Notification.Name {
    static let siplGlobalCallActionRequested = Notification.Name("ru.sipl.mac.global-call-action")
}
