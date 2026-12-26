import AppKit
import Carbon.HIToolbox
import Foundation

/// Shortcuts registered with the system. The sidebar never takes focus from
/// Claude, so its own menu shortcuts would never fire; a registered hotkey
/// reaches it anyway. They are held only while Claude or the sidebar is in
/// front, so other apps keep their own use of the same keys (⌘T, new tab).
@MainActor
final class HotKeys {
    struct Binding {
        let keyCode: Int
        let modifiers: Int
        let action: @MainActor () -> Void
    }

    private let list: [Binding]
    private var refs: [EventHotKeyRef] = []
    /// A group can be switched off as a whole (⌘1–⌘9 outside Activity).
    var isEnabled = true {
        didSet { if isEnabled != oldValue { follow(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) } }
    }
    /// Tells apart the groups' hotkey ids in the shared system handler.
    private let signature: OSType
    private var handler: EventHandlerRef?
    private var observer: NSObjectProtocol?

    init(signature: OSType, _ list: [Binding]) {
        self.list = list
        self.signature = signature
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let keys = Unmanaged<HotKeys>.fromOpaque(userData).takeUnretainedValue()
            // Every group's handler sees every hotkey: answer only our own.
            guard id.signature == keys.signature else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                let index = Int(id.id) - 1
                if keys.list.indices.contains(index) { keys.list[index].action() }
            }
            return noErr
        }, 1, &spec, me, &handler)

        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.follow(app?.bundleIdentifier) }
        }
        follow(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    /// Holds the keys while Claude or this app is frontmost, lets go otherwise.
    private func follow(_ frontmost: String?) {
        let ours = isEnabled && (frontmost == Dock.claudeBundleID || frontmost == Bundle.main.bundleIdentifier)
        if ours && refs.isEmpty {
            register()
        } else if !ours && !refs.isEmpty {
            refs.forEach { UnregisterEventHotKey($0) }
            refs.removeAll()
        }
    }

    private func register() {
        for (index, binding) in list.enumerated() {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(binding.keyCode), UInt32(binding.modifiers),
                                             EventHotKeyID(signature: signature, id: UInt32(index + 1)),
                                             GetApplicationEventTarget(), 0, &ref)
            // A combination another app already holds is skipped, not fatal.
            if status == noErr, let ref { refs.append(ref) }
        }
    }
}
