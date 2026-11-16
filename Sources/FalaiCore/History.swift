import Foundation

public struct HistoryEntry: Codable, Equatable {
    public let text: String
    public let date: Date

    public init(text: String, date: Date) {
        self.text = text
        self.date = date
    }
}

/// Últimas transcrições (só texto), a mais nova primeiro, gravadas em JSON.
/// Arquivo ausente ou ilegível = histórico vazio.
public final class History {
    private let file: URL
    private let limit: Int
    public private(set) var entries: [HistoryEntry]

    public init(file: URL, limit: Int) {
        self.file = file
        self.limit = max(limit, 0)
        let loaded = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? []
        entries = Array(loaded.prefix(self.limit))
    }

    public func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        entries.insert(HistoryEntry(text: trimmed, date: Date()), at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: [.atomic])
            // Só o usuário lê o que ele ditou.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            // Histórico é conveniência: falha ao gravar não interrompe o ditado.
        }
    }
}
