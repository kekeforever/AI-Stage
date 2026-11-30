#if os(macOS)
import Carbon
import Foundation

/// Global shortcuts:
/// - `⌥0` toggles Overview
/// - `⌥1…⌥9` switch to the first 9 managed apps
/// - `⌥`` (Option + Grave/Backtick) toggles between the last two active AI apps
final class HotkeyCenter {
    static let quickSwapIdentifier = 10
    static var handler: ((Int) -> Void)?

    private var hotKeys: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x41495347

    func register() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            stageHotKeyHandler,
            1,
            &spec,
            nil,
            &eventHandler
        )
        let pairs: [(UInt32, UInt32)] = [
            (0x1D, 0),   // 0
            (0x12, 1),   // 1
            (0x13, 2),   // 2
            (0x14, 3),   // 3
            (0x15, 4),   // 4
            (0x17, 5),   // 5
            (0x16, 6),   // 6
            (0x1A, 7),   // 7
            (0x1C, 8),   // 8
            (0x19, 9),   // 9
            (0x32, UInt32(HotkeyCenter.quickSwapIdentifier)) // ` (backtick)
        ]
        for (keyCode, identifier) in pairs {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: signature, id: identifier)
            let status = RegisterEventHotKey(
                keyCode,
                UInt32(optionKey),
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeys.append(ref)
            }
        }
    }

    func unregister() {
        for ref in hotKeys {
            UnregisterEventHotKey(ref)
        }
        hotKeys.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }
}

private func stageHotKeyHandler(
    _ next: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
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
    guard status == noErr else { return status }
    let number = Int(hotKeyID.id)
    DispatchQueue.main.async {
        HotkeyCenter.handler?(number)
    }
    return noErr
}
#endif
