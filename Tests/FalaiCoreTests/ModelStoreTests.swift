import Foundation
import Testing
@testable import FalaiCore

struct ModelStoreTests {
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("falai-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Arquivo esparso do tamanho pedido (não ocupa disco de verdade).
    private func makeFile(_ url: URL, size: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: size)
        try handle.close()
    }

    @Test func missingFileIsNotInstalled() {
        let store = ModelStore(directory: dir)
        #expect(store.isInstalled(.turbo) == false)
        #expect(store.isVADInstalled == false)
    }

    @Test func tinyFileIsNotInstalled() throws {
        let store = ModelStore(directory: dir)
        try Data(repeating: 1, count: 10).write(to: store.url(for: .turbo))
        try Data(repeating: 1, count: 10).write(to: store.vadURL)
        #expect(store.isInstalled(.turbo) == false)
        #expect(store.isVADInstalled == false)
    }

    @Test func partialFileDoesNotCount() throws {
        let store = ModelStore(directory: dir)
        try makeFile(store.url(for: .large).appendingPathExtension("partial"), size: 200_000_000)
        #expect(store.isInstalled(.large) == false)
    }

    @Test func bigFileIsInstalled() throws {
        let store = ModelStore(directory: dir)
        try makeFile(store.url(for: .turbo), size: 101_000_000)
        try makeFile(store.vadURL, size: 600_000)
        #expect(store.isInstalled(.turbo))
        #expect(store.isInstalled(.large) == false)
        #expect(store.isVADInstalled)
    }

    @Test func symlinkCountsByTargetSize() throws {
        let store = ModelStore(directory: dir)
        let target = dir.appendingPathComponent("ggml-silero-vad.bin")
        try makeFile(target, size: 885_098)
        try FileManager.default.createSymbolicLink(at: store.vadURL, withDestinationURL: target)
        #expect(store.isVADInstalled)
    }

    @Test func urlsUseCanonicalNames() {
        let store = ModelStore(directory: dir)
        #expect(store.url(for: .turbo).lastPathComponent == "ggml-large-v3-turbo.bin")
        #expect(store.url(for: .large).lastPathComponent == "ggml-large-v3.bin")
        #expect(store.vadURL.lastPathComponent == "ggml-silero-v5.1.2.bin")
        #expect(store.vadURL.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
    }
}
