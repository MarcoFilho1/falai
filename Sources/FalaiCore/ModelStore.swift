import Foundation

/// Onde ficam os modelos e como baixá-los (única chamada de rede do app).
public struct ModelStore {
    public static let vadFileName = "ggml-silero-v5.1.2.bin"
    private static let defaultWhisperBase = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/")!
    private static let defaultVADRemote = URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin")!
    private static let minModelBytes: Int64 = 100_000_000
    private static let minVADBytes: Int64 = 500_000

    public let directory: URL
    private let whisperBase: URL
    private let vadRemote: URL

    public init(directory: URL = Paths.models) {
        self.init(directory: directory, whisperBase: Self.defaultWhisperBase, vadRemote: Self.defaultVADRemote)
    }

    /// Testes: baixa de outro lugar (ex.: `file://`, sem rede).
    init(directory: URL, whisperBase: URL, vadRemote: URL) {
        self.directory = directory
        self.whisperBase = whisperBase
        self.vadRemote = vadRemote
    }

    public var vadURL: URL { directory.appendingPathComponent(Self.vadFileName) }

    public func url(for model: WhisperModel) -> URL {
        directory.appendingPathComponent(model.rawValue)
    }

    public func isInstalled(_ model: WhisperModel) -> Bool {
        size(of: url(for: model)) > Self.minModelBytes
    }

    public var isVADInstalled: Bool { size(of: vadURL) > Self.minVADBytes }

    public func download(_ model: WhisperModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await fetch(whisperBase.appendingPathComponent(model.rawValue), to: url(for: model), progress: progress)
    }

    public func downloadVAD() async throws {
        try await fetch(vadRemote, to: vadURL, progress: { _ in })
    }

    /// Modelos que já existem em outra pasta (ex.: o benchmark): cria links simbólicos
    /// em `directory` em vez de copiar 1,6–3 GB. Liga o turbo, o large (se houver) e o
    /// VAD (`ggml-silero-v5.1.2.bin` ou `ggml-silero-vad.bin`). Não mexe no que já está
    /// instalado. Devolve quantos links criou.
    @discardableResult
    public func linkExisting(from source: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var pairs: [(URL, URL, Bool)] = WhisperModel.allCases.map {
            (source.appendingPathComponent($0.rawValue), url(for: $0), isInstalled($0))
        }
        if let vad = Self.reusableVAD(in: source) {
            pairs.append((vad, vadURL, isVADInstalled))
        }
        var linked = 0
        for (from, to, installed) in pairs where !installed && size(of: from) > 0 {
            // Um link quebrado ou um arquivo pequeno demais no lugar: troca pelo link.
            if (try? fm.destinationOfSymbolicLink(atPath: to.path)) != nil || fm.fileExists(atPath: to.path) {
                try fm.removeItem(at: to)
            }
            try fm.createSymbolicLink(at: to, withDestinationURL: from.resolvingSymlinksInPath())
            linked += 1
        }
        return linked
    }

    /// O VAD de uma pasta de modelos (nome do whisper.cpp ou o do benchmark).
    static func reusableVAD(in source: URL) -> URL? {
        let probe = ModelStore(directory: source)
        return [Self.vadFileName, "ggml-silero-vad.bin"].map { source.appendingPathComponent($0) }
            .first { probe.size(of: $0) > Self.minVADBytes }
    }

    /// `linkExisting(from:)` deixaria `model` pronto para usar? (o modelo está lá, e o VAD
    /// está lá ou já instalado aqui).
    public func canReuse(_ model: WhisperModel, from source: URL) -> Bool {
        ModelStore(directory: source).isInstalled(model) && (isVADInstalled || Self.reusableVAD(in: source) != nil)
    }

    /// Pasta com modelos que podem ser reaproveitados, se tiver pelo menos o turbo.
    public static func reusableFolder(_ candidate: URL) -> URL? {
        let store = ModelStore(directory: candidate)
        return store.isInstalled(.turbo) ? candidate : nil
    }

    /// Tamanho do arquivo final (segue links simbólicos).
    private func size(of url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Baixa para `<arquivo>.partial` e só renomeia para o nome final no fim.
    private func fetch(_ remote: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("partial")
        try Task.checkCancellation()
        let delegate = DownloadDelegate(partial: partial, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        // A tarefa existe antes do handler de cancelamento: cancelar nunca invalida a sessão
        // antes de `downloadTask(with:)` (isso lançava NSException). Uma tarefa cancelada
        // antes do `resume()` só termina com `URLError(.cancelled)`.
        let task = session.downloadTask(with: remote)
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    delegate.continuation = continuation
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
            // Cancelado depois do fim do download: não deixa 1,6–3 GB de `.partial` para trás.
            try Task.checkCancellation()
        } catch {
            try? fm.removeItem(at: partial)
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw error
        }
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: partial, to: destination)
        progress(1)
    }
}

public enum ModelStoreError: Error, Equatable {
    case badStatus(Int)
}

/// Ponte entre o delegate do URLSession e async/await, com progresso.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let partial: URL
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var finished = false
    var continuation: CheckedContinuation<Void, Error>?

    init(partial: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.partial = partial
        self.progress = progress
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let continuation else { return }
        finished = true
        continuation.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(min(0.999, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(.failure(ModelStoreError.badStatus(http.statusCode)))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
            try fm.moveItem(at: location, to: partial) // o arquivo temporário some quando este método volta
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(error.map { .failure($0) } ?? .failure(URLError(.unknown)))
    }
}
