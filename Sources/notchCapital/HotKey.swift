import AppKit
import Carbon.HIToolbox

/// Atalho global ⌃⌥N pela API Carbon (RegisterEventHotKey): funciona com o
/// app em segundo plano e não pede permissão de Acessibilidade.
@MainActor
final class HotKey {
    static let shared = HotKey()
    var onPress: () -> Void = {}
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var error: String?

    func setEnabled(_ on: Bool) {
        if on { register() } else { unregister() }
    }

    private func register() {
        guard ref == nil else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.shared.onPress() } }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x6E43_6170), id: 1) // "nCap"
        let st = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), id,
                                     GetApplicationEventTarget(), 0, &ref)
        error = st == noErr ? nil : tr("Atalho ⌃⌥N já está em uso por outro app.", "Shortcut ⌃⌥N is taken by another app.")
    }

    private func unregister() {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
    }
}
