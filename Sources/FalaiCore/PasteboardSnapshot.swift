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
        pb.clearContents()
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
