import Foundation

/// O app que estava na frente quando o texto foi colado.
public struct AppIdentity: Equatable, Sendable {
    public var pid: Int32
    public var bundleID: String?
    public init(pid: Int32, bundleID: String?) {
        self.pid = pid
        self.bundleID = bundleID
    }
}

/// Decide, sem tocar no sistema, se o próximo texto colado leva um espaço na frente
/// (dois ditados seguidos no mesmo campo não ficam colados: "frase um.Frase dois.").
public struct SpacingPolicy: Equatable, Sendable {
    public static let window: TimeInterval = 120

    private struct Last: Equatable, Sendable {
        var app: AppIdentity
        var time: Date
        /// Terminou em espaço/quebra de linha, ou foi enviado com Enter (a "mensagem" saiu).
        var endsOpen: Bool
    }
    private var last: Last?

    public init() {}

    private static let attaching: Set<Character> = [
        ".", ",", ";", ":", "!", "?", ")", "…", "»", "”", "’", "]", "}",
    ]

    /// "" ou " " para colocar antes de `text`.
    public func prefix(for text: String, app: AppIdentity?, now: Date) -> String {
        guard let app, let last, !last.endsOpen, last.app == app else { return "" }
        let age = now.timeIntervalSince(last.time)
        guard age >= 0, age < Self.window else { return "" }
        guard let first = text.first,
              !first.isWhitespace, !first.isNewline,
              !Self.attaching.contains(first) else { return "" }
        return " "
    }

    /// Chamar só depois de uma colagem (`.pasted`); `text` é o ditado, sem o espaço.
    public mutating func record(text: String, app: AppIdentity?, now: Date, pressedEnter: Bool) {
        // Sem app em foco não há o que comparar: esquece a anterior e não grava nada.
        guard let app else { last = nil; return }
        let tail = text.last
        let ends = tail.map { $0.isWhitespace || $0.isNewline } ?? true
        last = Last(app: app, time: now, endsOpen: ends || pressedEnter)
    }

    /// Esc/cancelamento, ou qualquer inserção que não colou: esquece a anterior.
    public mutating func reset() { last = nil }
}
