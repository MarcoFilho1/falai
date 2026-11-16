import AppKit

/// Guarda todos os tipos de todos os itens da área de transferência para devolvê-los depois.
public struct PasteboardSnapshot {
    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    public static func capture(_ pb: NSPasteboard) -> PasteboardSnapshot {
        let items = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type: type, data: $0) }
            }
        }
        return PasteboardSnapshot(items: items)
    }

    public func restore(to pb: NSPasteboard) {
        // Só neste Mac: devolver o conteúdo não o manda pela Área de Transferência Universal.
        pb.prepareForNewContents(with: .currentHostOnly)
        let restored = items.filter { !$0.isEmpty }.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        if !restored.isEmpty { pb.writeObjects(restored) }
    }

    /// Restaura só se ninguém mexeu na área de transferência depois da nossa escrita
    /// (`changeCount` ainda igual a `ourChangeCount`). Se a pessoa copiou outra coisa
    /// nesse meio-tempo, a cópia dela fica. Devolve se restaurou.
    @discardableResult
    public func restore(to pb: NSPasteboard, ifUnchangedSince ourChangeCount: Int) -> Bool {
        guard pb.changeCount == ourChangeCount else { return false }
        restore(to: pb)
        return true
    }
}

/// A escrita do ditado na área de transferência: fica só neste Mac (sem Área de
/// Transferência Universal) e vai marcada como passageira, para gerenciadores de
/// área de transferência não guardarem (convenção de nspasteboard.org).
public enum DictationPasteboard {
    public static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    public static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// `concealed`: campo protegido (o texto fica para colar, mas é tratado como senha).
    /// Devolve o `changeCount` da nossa escrita.
    @discardableResult
    public static func write(_ text: String, to pb: NSPasteboard, concealed: Bool) -> Int {
        pb.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transientType)
        if concealed { item.setData(Data(), forType: concealedType) }
        pb.writeObjects([item])
        return pb.changeCount
    }
}
