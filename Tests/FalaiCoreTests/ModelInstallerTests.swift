import Foundation
import Testing
@testable import FalaiCore

/// Downloads sempre de `file://` (sem rede).
@MainActor
struct ModelInstallerTests {
    private let dir: URL
    private let remote: URL
    private let store: ModelStore

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("falai-installer-\(UUID().uuidString)", isDirectory: true)
        remote = dir.appendingPathComponent("remoto", isDirectory: true)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 3_000_000).write(to: remote.appendingPathComponent(WhisperModel.turbo.rawValue))
        try Data(repeating: 2, count: 2_000_000).write(to: remote.appendingPathComponent(WhisperModel.large.rawValue))
        try Data(repeating: 3, count: 600_000).write(to: remote.appendingPathComponent("vad.bin"))
        store = ModelStore(directory: dir.appendingPathComponent("models", isDirectory: true),
                           whisperBase: remote, vadRemote: remote.appendingPathComponent("vad.bin"))
    }

    @Test func secondInstallOfSameModelJoinsTheFirst() async throws {
        let installer = ModelInstaller(store: store)
        var installed: [WhisperModel] = []
        installer.onInstalled = { installed.append($0) }
        let first = installer.install(.turbo)
        let second = installer.install(.turbo) // outra janela clicou "Baixar" de novo
        #expect(first == second)
        #expect(installer.isRunning(.turbo))
        await first.value
        #expect(installed == [.turbo]) // um só escritor, um só aviso
        #expect(try Data(contentsOf: store.url(for: .turbo)) == Data(repeating: 1, count: 3_000_000))
        #expect(try Data(contentsOf: store.vadURL) == Data(repeating: 3, count: 600_000))
        #expect(installer.phase(.turbo) == .idle)
        #expect(FileManager.default.fileExists(atPath: store.url(for: .turbo).appendingPathExtension("partial").path) == false)
    }

    @Test func twoModelsShareOneVADDownload() async throws {
        let installer = ModelInstaller(store: store)
        var installed: Set<WhisperModel> = []
        installer.onInstalled = { installed.insert($0) }
        let turbo = installer.install(.turbo)
        let large = installer.install(.large)
        #expect(turbo != large)
        await turbo.value
        await large.value
        #expect(installed == [.turbo, .large])
        #expect(try Data(contentsOf: store.vadURL) == Data(repeating: 3, count: 600_000))
        #expect(try Data(contentsOf: store.url(for: .large)) == Data(repeating: 2, count: 2_000_000))
    }

    @Test func cancelLeavesNoPartialAndAllowsRetry() async throws {
        let installer = ModelInstaller(store: store)
        let task = installer.install(.turbo)
        installer.cancel(.turbo)
        #expect(installer.phase(.turbo) == .idle)
        #expect(installer.isRunning(.turbo) == false)
        await task.value
        #expect(FileManager.default.fileExists(atPath: store.url(for: .turbo).appendingPathExtension("partial").path) == false)
        let retry = installer.install(.turbo)
        #expect(retry != task)
        await retry.value
        #expect(FileManager.default.fileExists(atPath: store.url(for: .turbo).path))
    }

    @Test func failureIsReportedPerModel() async throws {
        try FileManager.default.removeItem(at: remote.appendingPathComponent(WhisperModel.large.rawValue))
        let installer = ModelInstaller(store: store)
        await installer.install(.large).value
        guard case .failed(let message) = installer.phase(.large) else {
            Issue.record("esperava falha, veio \(installer.phase(.large))")
            return
        }
        #expect(!message.isEmpty)
        #expect(installer.phase(.turbo) == .idle)
    }

    @Test func diskFullMessagesInPortuguese() {
        let full = "Falta espaço em disco para o modelo."
        #expect(ModelInstaller.describe(URLError(.cannotWriteToFile)) == full)
        #expect(ModelInstaller.describe(URLError(.cannotCreateFile)) == full)
        #expect(ModelInstaller.describe(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == full)
        #expect(ModelInstaller.describe(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)) == full)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(ModelInstaller.describe(wrapped) == full)
        #expect(ModelInstaller.describe(URLError(.notConnectedToInternet)).contains("internet"))
        // Outro código com o mesmo número em outro domínio não é "disco cheio".
        #expect(ModelInstaller.describe(NSError(domain: "x", code: NSFileWriteOutOfSpaceError)) != full)
    }

    @Test func reuseChecksTheSelectedModelAndVAD() throws {
        let bench = dir.appendingPathComponent("bench", isDirectory: true)
        try FileManager.default.createDirectory(at: bench, withIntermediateDirectories: true)
        let sparse = { (url: URL, size: UInt64) in
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let h = try FileHandle(forWritingTo: url)
            try h.truncate(atOffset: size)
            try h.close()
        }
        try sparse(bench.appendingPathComponent(WhisperModel.turbo.rawValue), 101_000_000)
        #expect(store.canReuse(.turbo, from: bench) == false) // sem VAD na pasta nem instalado
        try sparse(bench.appendingPathComponent("ggml-silero-vad.bin"), 885_098)
        #expect(store.canReuse(.turbo, from: bench))
        #expect(store.canReuse(.large, from: bench) == false) // o large não está lá
    }

    @Test func installFromFolderCopiesAndJoins() async throws {
        let bench = dir.appendingPathComponent("bench2", isDirectory: true)
        try FileManager.default.createDirectory(at: bench, withIntermediateDirectories: true)
        for (name, size) in [(WhisperModel.turbo.rawValue, UInt64(101_000_000)), ("ggml-silero-vad.bin", 885_098)] {
            let url = bench.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let h = try FileHandle(forWritingTo: url)
            try h.truncate(atOffset: size)
            try h.close()
        }
        let installer = ModelInstaller(store: store)
        var installed: [WhisperModel] = []
        installer.onInstalled = { installed.append($0) }
        let first = installer.install(.turbo, from: bench)
        #expect(installer.phase(.turbo) == .copying)
        #expect(installer.install(.turbo) == first) // um "Baixar" no meio junta-se à cópia
        await first.value
        #expect(installed == [.turbo])
        #expect(store.isInstalled(.turbo) && store.isVADInstalled)
        #expect(installer.phase(.turbo) == .idle)
    }
}
