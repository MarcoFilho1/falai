import AppKit
import Carbon
import FalaiCore

@MainActor
final class TextInserter {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func insert(_ text: String, pressEnter: Bool) async -> InsertOutcome {
        let outcome = InsertPlan.decide(
            text: text,
            secureInput: IsSecureEventInputEnabled(),
            accessibilityTrusted: AXIsProcessTrusted())

        switch outcome {
        case .skippedEmpty:
            return outcome
        case .copiedOnly:
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return outcome
        case .pasted:
            let snapshot = PasteboardSnapshot.capture(pasteboard)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            post(key: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
            try? await Task.sleep(nanoseconds: 150_000_000)
            if pressEnter { post(key: CGKeyCode(kVK_Return), flags: []) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            snapshot.restore(to: pasteboard)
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
