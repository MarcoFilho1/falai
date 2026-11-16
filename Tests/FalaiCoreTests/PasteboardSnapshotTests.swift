import AppKit
import Testing
@testable import FalaiCore

struct PasteboardSnapshotTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
    }

    private static let pngBytes = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    @Test func snapshotRestoresImageAndText() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        let item = NSPasteboardItem()
        let text = Data("antes".utf8)
        item.setData(text, forType: NSPasteboard.PasteboardType("public.utf8-plain-text"))
        item.setData(Self.pngBytes, forType: NSPasteboard.PasteboardType("public.png"))
        pb.clearContents()
        pb.writeObjects([item])

        let snap = PasteboardSnapshot.capture(pb)
        pb.clearContents()
        pb.setString("novo", forType: .string)
        snap.restore(to: pb)

        let restored = pb.pasteboardItems?.first
        #expect(pb.pasteboardItems?.count == 1)
        #expect(restored?.data(forType: NSPasteboard.PasteboardType("public.utf8-plain-text")) == text)
        #expect(restored?.data(forType: NSPasteboard.PasteboardType("public.png")) == Self.pngBytes)
    }

    @Test func snapshotRestoresEmptyPasteboard() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let snap = PasteboardSnapshot.capture(pb)
        pb.clearContents()
        pb.setString("novo", forType: .string)
        snap.restore(to: pb)
        #expect(pb.pasteboardItems?.isEmpty ?? true)
    }

    @Test func restoreSkippedWhenUserCopiedMeanwhile() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("antes", forType: .string)
        let snap = PasteboardSnapshot.capture(pb)
        pb.clearContents()
        pb.setString("ditado", forType: .string)
        let ours = pb.changeCount
        pb.clearContents()
        pb.setString("copiado pelo usuário", forType: .string)

        #expect(snap.restore(to: pb, ifUnchangedSince: ours) == false)
        #expect(pb.string(forType: .string) == "copiado pelo usuário")
    }

    @Test func restoreHappensWhenUntouched() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("antes", forType: .string)
        let snap = PasteboardSnapshot.capture(pb)
        pb.clearContents()
        pb.setString("ditado", forType: .string)
        let ours = pb.changeCount

        #expect(snap.restore(to: pb, ifUnchangedSince: ours) == true)
        #expect(pb.string(forType: .string) == "antes")
    }

    // MARK: - Nossa escrita: só neste Mac e marcada como passageira

    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    @Test func dictationWriteIsMarkedTransient() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        let ours = DictationPasteboard.write("ditado", to: pb, concealed: false)
        #expect(ours == pb.changeCount)
        #expect(pb.string(forType: .string) == "ditado")
        let types = pb.pasteboardItems?.first?.types ?? []
        #expect(types.contains(Self.transient))
        #expect(!types.contains(Self.concealed))
    }

    @Test func secureFieldCopyIsAlsoConcealed() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        DictationPasteboard.write("ditado", to: pb, concealed: true)
        let types = pb.pasteboardItems?.first?.types ?? []
        #expect(types.contains(Self.transient))
        #expect(types.contains(Self.concealed))
        #expect(pb.string(forType: .string) == "ditado") // continua dando para colar
    }

    @Test func restoredUserContentHasNoMarkers() {
        let pb = makePasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("do usuário", forType: .string)
        let snap = PasteboardSnapshot.capture(pb)
        let ours = DictationPasteboard.write("ditado", to: pb, concealed: false)
        #expect(snap.restore(to: pb, ifUnchangedSince: ours))
        let types = pb.pasteboardItems?.first?.types ?? []
        #expect(pb.string(forType: .string) == "do usuário")
        #expect(!types.contains(Self.transient))
        #expect(!types.contains(Self.concealed))
    }
}
