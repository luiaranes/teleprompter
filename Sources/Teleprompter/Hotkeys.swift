import AppKit
import Carbon.HIToolbox

enum HotkeyAction: String, CaseIterable, Sendable {
    case startPause, reset, lineUp, lineDown, hideShow, clickThrough, fontUp, fontDown, voiceManual

    var title: String {
        switch self {
        case .startPause: "Start / pause listening"
        case .reset: "Reset to top"
        case .lineUp: "Previous line"
        case .lineDown: "Next line"
        case .hideShow: "Hide / show panel"
        case .clickThrough: "Click-through on / off"
        case .fontUp: "Larger text"
        case .fontDown: "Smaller text"
        case .voiceManual: "Voice / manual mode"
        }
    }
}

struct HotkeyBinding: Equatable {
    let action: HotkeyAction
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "\u{2303}" }
        if modifiers & UInt32(optionKey) != 0 { s += "\u{2325}" }
        if modifiers & UInt32(shiftKey) != 0 { s += "\u{21E7}" }
        if modifiers & UInt32(cmdKey) != 0 { s += "\u{2318}" }
        return s + keyLabel
    }

    static let ctrlOpt = UInt32(controlKey | optionKey)

    static let defaults: [HotkeyBinding] = [
        .init(action: .startPause, keyCode: UInt32(kVK_ANSI_P), modifiers: ctrlOpt, keyLabel: "P"),
        .init(action: .reset, keyCode: UInt32(kVK_ANSI_R), modifiers: ctrlOpt, keyLabel: "R"),
        .init(action: .lineUp, keyCode: UInt32(kVK_UpArrow), modifiers: ctrlOpt, keyLabel: "\u{2191}"),
        .init(action: .lineDown, keyCode: UInt32(kVK_DownArrow), modifiers: ctrlOpt, keyLabel: "\u{2193}"),
        .init(action: .hideShow, keyCode: UInt32(kVK_ANSI_H), modifiers: ctrlOpt, keyLabel: "H"),
        .init(action: .clickThrough, keyCode: UInt32(kVK_ANSI_C), modifiers: ctrlOpt, keyLabel: "C"),
        .init(action: .fontUp, keyCode: UInt32(kVK_ANSI_Equal), modifiers: ctrlOpt, keyLabel: "="),
        .init(action: .fontDown, keyCode: UInt32(kVK_ANSI_Minus), modifiers: ctrlOpt, keyLabel: "-"),
        .init(action: .voiceManual, keyCode: UInt32(kVK_ANSI_V), modifiers: ctrlOpt, keyLabel: "V"),
    ]

    /// Defaults, with optional overrides from UserDefaults key "hotkey.<action>" = "keyCode,modifiers".
    static func load() -> [HotkeyBinding] {
        defaults.map { b in
            guard let raw = UserDefaults.standard.string(forKey: "hotkey.\(b.action.rawValue)") else { return b }
            let parts = raw.split(separator: ",").compactMap { UInt32($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2 else { return b }
            return HotkeyBinding(action: b.action, keyCode: parts[0], modifiers: parts[1], keyLabel: "key \(parts[0])")
        }
    }
}

/// Carbon global hotkeys: no Accessibility permission needed, work while another app is focused.
@MainActor
final class HotkeyManager {
    nonisolated(unsafe) private static var current: HotkeyManager?
    private static let signature: OSType = 0x54504D54 // 'TPMT'

    private var refs: [EventHotKeyRef] = []
    private var actionsByID: [UInt32: HotkeyAction] = [:]
    private var handlerRef: EventHandlerRef?
    private let onAction: (HotkeyAction) -> Void

    /// Actions whose combo could not be registered (already taken).
    private(set) var unavailable: Set<HotkeyAction> = []

    init(onAction: @escaping (HotkeyAction) -> Void) {
        self.onAction = onAction
        HotkeyManager.current = self
    }

    func register(_ bindings: [HotkeyBinding]) {
        unregister()
        installHandlerIfNeeded()
        for (i, b) in bindings.enumerated() {
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(b.keyCode, b.modifiers,
                                             EventHotKeyID(signature: Self.signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                actionsByID[id] = b.action
            } else {
                unavailable.insert(b.action)
                NSLog("Teleprompter: hotkey \(b.display) for \(b.action.rawValue) unavailable (status \(status))")
            }
        }
    }

    func unregister() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        actionsByID.removeAll()
        unavailable.removeAll()
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let proc: EventHandlerUPP = { _, event, _ in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if status == noErr {
                let id = hk.id
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { HotkeyManager.current?.fire(id) }
                }
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), proc, 1, &spec, nil, &handlerRef)
    }

    fileprivate func fire(_ id: UInt32) {
        if let action = actionsByID[id] { onAction(action) }
    }
}
