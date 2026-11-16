import AppKit
import Carbon.HIToolbox
import FalaiCore
import SwiftUI

/// Nome legível de um atalho: "⌃⌥D", "⌘⇧Espaço".
enum HotKeyFormat {
    private static let special: [UInt32: String] = [
        49: "Espaço", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
    ]

    /// Símbolos na ordem do macOS (⌃⌥⇧⌘), um por tecla.
    static func modifierSymbols(_ carbon: UInt32) -> [String] {
        var out: [String] = []
        if carbon & HotKeySpec.control != 0 { out.append("⌃") }
        if carbon & HotKeySpec.option != 0 { out.append("⌥") }
        if carbon & HotKeySpec.shift != 0 { out.append("⇧") }
        if carbon & HotKeySpec.command != 0 { out.append("⌘") }
        return out
    }

    static func keys(_ spec: HotKeySpec) -> [String] {
        modifierSymbols(spec.carbonModifiers) + [keyName(spec.keyCode)]
    }

    static func string(_ spec: HotKeySpec) -> String {
        keys(spec).joined()
    }

    /// "Control Option D" para o VoiceOver.
    static func spoken(_ spec: HotKeySpec) -> String {
        var words: [String] = []
        let m = spec.carbonModifiers
        if m & HotKeySpec.control != 0 { words.append("Control") }
        if m & HotKeySpec.option != 0 { words.append("Option") }
        if m & HotKeySpec.shift != 0 { words.append("Shift") }
        if m & HotKeySpec.command != 0 { words.append("Command") }
        words.append(keyName(spec.keyCode))
        return words.joined(separator: " ")
    }

    /// A letra que a tecla mostra no teclado atual (ABNT2, US…).
    static func keyName(_ code: UInt32) -> String {
        if let name = special[code] { return name }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "#\(code)"
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }

    /// Modificadores do Cocoa → Carbon.
    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var out: UInt32 = 0
        if flags.contains(.control) { out |= HotKeySpec.control }
        if flags.contains(.option) { out |= HotKeySpec.option }
        if flags.contains(.shift) { out |= HotKeySpec.shift }
        if flags.contains(.command) { out |= HotKeySpec.command }
        return out
    }
}

/// Teclas desenhadas como no teclado: uma tampinha por tecla.
struct KeyCaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 12, weight: .medium))
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, key.count > 1 ? 6 : 2)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.background))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.separator))
                    .shadow(color: .black.opacity(0.12), radius: 0.5, y: 1)
            }
        }
    }
}

/// Gravador de atalho: clique, aperte a combinação. Esc cancela.
///
/// Enquanto grava, `onRecordingChanged(true)` deixa o app soltar o atalho global (senão o
/// sistema entrega a combinação atual ao Falaí e ela nunca chega aqui).
struct HotKeyRecorder: View {
    @Binding var spec: HotKeySpec
    /// Recusas e falhas de registro, mostradas abaixo do campo.
    @Binding var problem: String?
    var onRecordingChanged: (Bool) -> Void = { _ in }

    @State private var recording = false
    @State private var monitor = MonitorBox()
    /// Onde o botão está na janela (origem no topo), para um clique fora parar a gravação.
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            HStack(spacing: 8) {
                if recording {
                    Text("Aperte a combinação…")
                        .foregroundStyle(.secondary)
                } else {
                    KeyCaps(keys: HotKeyFormat.keys(spec))
                }
            }
            .frame(minWidth: 150, minHeight: 24)
        }
        .buttonStyle(.bordered)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { frame = proxy.frame(in: .global) }
                .onChange(of: proxy.frame(in: .global)) { _, new in frame = new }
        })
        .help(recording ? "Esc cancela" : "Clique para trocar o atalho")
        .accessibilityLabel(recording ? "Gravando atalho. Aperte a combinação, ou Esc para cancelar."
                                      : "Atalho: \(HotKeyFormat.spoken(spec)). Clique para trocar.")
        .onDisappear { stop() }
    }

    private func start() {
        problem = nil
        recording = true
        onRecordingChanged(true)
        monitor.keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil // a tecla não vai para o resto da janela
        }
        // Clicar fora (no campo de vocabulário, em outra janela) para de gravar; o clique segue.
        monitor.clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            if !isOnRecorder(event) { stop() }
            return event
        }
        monitor.resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { stop() }
        }
    }

    private func isOnRecorder(_ event: NSEvent) -> Bool {
        guard let window = event.window, let content = window.contentView else { return false }
        let p = event.locationInWindow
        return frame.contains(CGPoint(x: p.x, y: content.bounds.height - p.y))
    }

    private func stop() {
        guard recording else { return }
        monitor.removeAll()
        recording = false
        onRecordingChanged(false)
    }

    private func handle(_ event: NSEvent) {
        let modifiers = HotKeyFormat.carbon(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        if event.keyCode == UInt16(kVK_Escape), modifiers == 0 {
            stop()
            return
        }
        let candidate = HotKeySpec(keyCode: UInt32(event.keyCode), carbonModifiers: modifiers)
        if let refusal = candidate.problem {
            problem = "\(HotKeyFormat.string(candidate)): \(refusal.message)"
            NSSound.beep()
            return // continua gravando até vir uma combinação válida (ou Esc)
        }
        spec = candidate
        stop()
    }
}

/// O token do monitor fica numa caixa: `@State` com classe sobrevive aos redesenhos.
final class MonitorBox {
    var keys: Any?
    var clicks: Any?
    var resign: NSObjectProtocol?

    func removeAll() {
        if let keys { NSEvent.removeMonitor(keys) }
        if let clicks { NSEvent.removeMonitor(clicks) }
        if let resign { NotificationCenter.default.removeObserver(resign) }
        keys = nil
        clicks = nil
        resign = nil
    }
}
