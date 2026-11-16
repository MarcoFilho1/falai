import Foundation

/// Onde ficam os modelos e como baixá-los (única chamada de rede do app).
public struct ModelStore {
    public static let vadFileName = "ggml-silero-v5.1.2.bin"
    private static let whisperBase = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/")!
    private static let vadRemote = URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin")!
    private static let minModelBytes: Int64 = 100_000_000
    private static let minVADBytes: Int64 = 500_000

    public let directory: URL

    public init(directory: URL = Paths.models) {
        self.directory = directory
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
        try await fetch(Self.whisperBase.appendingPathComponent(model.rawValue), to: url(for: model), progress: progress)
    }

    public func downloadVAD() async throws {
        try await fetch(Self.vadRemote, to: vadURL, progress: { _ in })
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
        let delegate = DownloadDelegate(partial: partial, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.continuation = continuation
                session.downloadTask(with: remote).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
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
