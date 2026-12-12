import Carbon.HIToolbox
import Foundation

struct HotKeyPreset {
    let label: String
    let keyCode: UInt32
    let modifiers: UInt32
    let note: String?
}

enum HotKeyPresets {
    static let all: [HotKeyPreset] = [
        HotKeyPreset(label: "⌥ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), note: nil),
        HotKeyPreset(label: "⌃⌥ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), note: nil),
        HotKeyPreset(label: "⇧⌘ Space", keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey), note: nil),
        HotKeyPreset(label: "⇧⌘ /", keyCode: UInt32(kVK_ANSI_Slash), modifiers: UInt32(cmdKey | shiftKey), note: "replaces the Help menu search"),
        HotKeyPreset(label: "⌥⌘ M", keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(cmdKey | optionKey), note: nil),
    ]

    /// Optional shortcut that opens straight into clipboard history. Index 0 = none.
    static let clipboard: [HotKeyPreset?] = [
        nil,
        HotKeyPreset(label: "⌃⌥ V", keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), note: nil),
        HotKeyPreset(label: "⌥⌘ V", keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | optionKey), note: "Finder uses it to move files"),
    ]
}

/// Global hotkeys via Carbon: they need no extra permission. Each instance owns one
/// registration; one shared handler routes presses by id.
final class HotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var handlerInstalled = false
    private static var nextID: UInt32 = 1

    private let id: UInt32
    private var ref: EventHotKeyRef?

    init(onPress: @escaping () -> Void) {
        id = Self.nextID
        Self.nextID += 1
        Self.handlers[id] = onPress
    }

    @discardableResult
    func register(_ preset: HotKeyPreset?) -> Bool {
        unregister()
        guard let preset else { return true }
        Self.installHandler()
        let hkID = EventHotKeyID(signature: OSType(0x4A4D_4B59), id: id) // 'JMKY'
        return RegisterEventHotKey(preset.keyCode, preset.modifiers, hkID, GetApplicationEventTarget(), 0, &ref) == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let pressed = hkID.id
            DispatchQueue.main.async { HotKey.handlers[pressed]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
