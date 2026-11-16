import AppKit
import Carbon
import FalaiCore

@MainActor
final class TextInserter {
    private let pasteboard: NSPasteboard
    /// A inserção anterior; a próxima espera ela acabar (uma por vez, nunca duas
    /// colagens trocando a área de transferência ao mesmo tempo).
    private var last: Task<InsertOutcome, Never>?
    /// Lembra a última colagem para separar dois ditados seguidos no mesmo campo.
    private var spacing = SpacingPolicy()

    /// Esc/cancelamento: o próximo ditado não ganha espaço na frente.
    func resetSpacing() { spacing.reset() }

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func insert(_ text: String, pressEnter: Bool) async -> InsertOutcome {
        let previous = last
        let task = Task { @MainActor [weak self] () -> InsertOutcome in
            _ = await previous?.value
            guard let self else { return .skippedEmpty }
            return await self.perform(text, pressEnter: pressEnter)
        }
        last = task
        return await task.value
    }

    private func perform(_ text: String, pressEnter: Bool) async -> InsertOutcome {
        let secureInput = IsSecureEventInputEnabled()
        let outcome = InsertPlan.decide(
            text: text,
            secureInput: secureInput,
            accessibilityTrusted: AXIsProcessTrusted())

        switch outcome {
        case .skippedEmpty:
            return outcome
        case .copiedOnly:
            spacing.reset()
            // Fica para a pessoa colar; em campo protegido, marcado também como senha.
            DictationPasteboard.write(text, to: pasteboard, concealed: secureInput)
            return outcome
        case .pasted:
            let front = NSWorkspace.shared.frontmostApplication
            let app = front.map { AppIdentity(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier) }
            let now = Date()
            let prefix = spacing.prefix(for: text, app: app, now: now)
            spacing.record(text: text, app: app, now: now, pressedEnter: pressEnter)
            let snapshot = PasteboardSnapshot.capture(pasteboard)
            let ours = DictationPasteboard.write(prefix + text, to: pasteboard, concealed: false)
            post(key: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
            try? await Task.sleep(nanoseconds: 150_000_000)
            if pressEnter { post(key: CGKeyCode(kVK_Return), flags: []) }
            // ~1 s depois do ⌘V: um app lento ainda lê a área de transferência e colaria o
            // conteúdo antigo (talvez uma senha) se a restauração viesse antes.
            try? await Task.sleep(nanoseconds: 850_000_000)
            // Se a pessoa copiou algo nesse meio-tempo, a cópia dela vale mais que a antiga.
            snapshot.restore(to: pasteboard, ifUnchangedSince: ours)
            return outcome
        }
    }

    private func post(key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}
