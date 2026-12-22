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

    // MARK: - Reaproveitar modelos que já estão no Mac (cópia; no APFS, clone)

    private func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func benchmark() throws -> URL {
        let source = dir.appendingPathComponent("benchmark", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try makeFile(source.appendingPathComponent(WhisperModel.turbo.rawValue), size: 101_000_000)
        try makeFile(source.appendingPathComponent(WhisperModel.large.rawValue), size: 102_000_000)
        // Como no benchmark: o VAD com o nome do whisper.cpp é um link para outro nome.
        try makeFile(source.appendingPathComponent("ggml-silero-vad.bin"), size: 885_098)
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent(ModelStore.vadFileName),
                                                   withDestinationURL: source.appendingPathComponent("ggml-silero-vad.bin"))
        return source
    }

    @Test func copyExistingCopiesRealFilesNotLinks() async throws {
        let source = try benchmark()
        let store = ModelStore(directory: dir.appendingPathComponent("models", isDirectory: true))
        #expect(try await store.copyExisting(.turbo, from: source) == 2)
        #expect(store.isInstalled(.turbo))
        #expect(store.isVADInstalled)
        #expect(!isSymlink(store.url(for: .turbo)))
        #expect(!isSymlink(store.vadURL)) // origem era link: copia o alvo, não o link
        #expect(store.isInstalled(.large) == false) // só o modelo pedido
        #expect(FileManager.default.fileExists(atPath: store.url(for: .turbo).appendingPathExtension("partial").path) == false)
        // De novo: o que já é arquivo de verdade fica como está.
        #expect(try await store.copyExisting(.turbo, from: source) == 0)
    }

    @Test func copyExistingReplacesSymlinkAtDestination() async throws {
        let source = try benchmark()
        let models = dir.appendingPathComponent("models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let store = ModelStore(directory: models)
        // Instalação antiga por link (funciona) e um link quebrado no lugar do VAD.
        try FileManager.default.createSymbolicLink(at: store.url(for: .turbo),
                                                   withDestinationURL: source.appendingPathComponent(WhisperModel.turbo.rawValue))
        try FileManager.default.createSymbolicLink(at: store.vadURL, withDestinationURL: dir.appendingPathComponent("sumiu.bin"))
        #expect(try await store.copyExisting(.turbo, from: source) == 2)
        #expect(!isSymlink(store.url(for: .turbo)))
        #expect(!isSymlink(store.vadURL))
        #expect(store.isInstalled(.turbo) && store.isVADInstalled)
        // A origem continua lá (só copiou).
        #expect(FileManager.default.fileExists(atPath: source.appendingPathComponent(WhisperModel.turbo.rawValue).path))
    }

    @Test func copyExistingFailsWhenModelMissingInSource() async throws {
        let source = dir.appendingPathComponent("vazio", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let store = ModelStore(directory: dir.appendingPathComponent("models", isDirectory: true))
        await #expect(throws: ModelStoreError.self) { try await store.copyExisting(.large, from: source) }
    }

    @Test func folderWithoutTurboIsNotReusable() {
        #expect(ModelStore.reusableFolder(dir) == nil)
    }

    // MARK: - Download (sem rede: URLs file://)

    private func storeWithLocalRemote(payload: Data) throws -> (ModelStore, URL) {
        let remoteDir = dir.appendingPathComponent("remoto", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        try payload.write(to: remoteDir.appendingPathComponent(WhisperModel.turbo.rawValue))
        let store = ModelStore(directory: dir.appendingPathComponent("models", isDirectory: true),
                               whisperBase: remoteDir, vadRemote: remoteDir.appendingPathComponent("vad.bin"))
        return (store, remoteDir)
    }

    @Test func downloadFromLocalURLWritesFileAndReportsDone() async throws {
        let payload = Data(repeating: 7, count: 300_000)
        let (store, _) = try storeWithLocalRemote(payload: payload)
        let last = LockedBox<Double>(0)
        try await store.download(.turbo) { last.value = $0 }
        #expect(try Data(contentsOf: store.url(for: .turbo)) == payload)
        #expect(last.value == 1)
        #expect(FileManager.default.fileExists(atPath: store.url(for: .turbo).appendingPathExtension("partial").path) == false)
    }

    @Test func cancelledBeforeStartThrowsCancellationWithoutCrashing() async throws {
        let (store, _) = try storeWithLocalRemote(payload: Data(repeating: 1, count: 1_000))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() } // cancelado antes de chamar o download
            try await store.download(.turbo) { _ in }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(store.isInstalled(.turbo) == false)
        #expect(FileManager.default.fileExists(atPath: store.url(for: .turbo).path) == false)
    }

    @Test func cancelRacingTheStartNeverCrashes() async throws {
        let (store, _) = try storeWithLocalRemote(payload: Data(repeating: 1, count: 2_000_000))
        for _ in 0..<30 {
            let task = Task { try await store.download(.turbo) { _ in } }
            task.cancel()
            do {
                try await task.value
            } catch is CancellationError {
                // esperado na maioria das vezes
            }
        }
    }
}

/// Valor protegido por trava para callbacks @Sendable nos testes.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
