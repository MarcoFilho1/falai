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
}
