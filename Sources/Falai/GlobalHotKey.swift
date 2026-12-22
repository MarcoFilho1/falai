import Carbon.HIToolbox
import FalaiCore
import Foundation

/// Atalho global pela API de hotkeys do Carbon (funciona com qualquer app na frente e
/// não pede Acessibilidade). Avisa quando aperta e, se `onRelease` vier, quando solta.
/// Base: `PoupAI-macos/.../Overlay/GlobalHotKey.swift`, com `kEventHotKeyReleased`.
///
/// Enquanto existir, o sistema entrega essa combinação só a este app; soltar a
/// instância (deinit) desregistra e devolve a tecla aos outros apps.
final class GlobalHotKey {
    private static let signature = OSType(0x46414C41) // "FALA"

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let id: UInt32
    private let onPress: () -> Void
    private let onRelease: (() -> Void)?

    /// Falha (nil) se outro app já registrou a mesma combinação.
    init?(id: UInt32, spec: HotKeySpec, onPress: @escaping () -> Void, onRelease: (() -> Void)?) {
        self.id = id
        self.onPress = onPress
        self.onRelease = onRelease
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(data).takeUnretainedValue()
            var hit = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hit)
            guard status == noErr, hit.signature == GlobalHotKey.signature, hit.id == hotKey.id else {
                return OSStatus(eventNotHandledErr)
            }
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            // O handler do Carbon já roda na main thread; chamar direto mantém a ordem aperta → solta.
            if released {
                hotKey.onRelease?()
            } else {
                hotKey.onPress()
            }
            return noErr
        }, specs.count, &specs, me, &handler)
        guard installed == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let registered = RegisterEventHotKey(spec.keyCode, spec.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard registered == noErr else {
            if let handler { RemoveEventHandler(handler) }
            handler = nil
            return nil
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
