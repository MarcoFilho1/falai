import FalaiCore
import Foundation

/// Só para QA (`--simular-arquivo`): toca um WAV no ritmo de um microfone de verdade
/// (0,1 s de áudio a cada 0,1 s) e, quando o arquivo acaba, continua mandando
/// silêncio, como o microfone faria, até a sessão parar sozinha no silêncio.
/// Não usa o microfone nem pede permissão nenhuma.
final class PacedFileSource: AudioSource, @unchecked Sendable {
    private static let block = FileAudioSource.blockSamples // 0,1 s a 16 kHz
    private static let maxTrailingSilence = 12.0 // segundos; depois disso para de mandar

    private let inner: FileAudioSource
    private let queue = DispatchQueue(label: "falai.paced-file")
    private let lock = NSLock()
    private var buffer: [Float] = []
    private var fileEnded = false
    private var reportedEnd = false
    private var trailingBlocks = 0
    private var timer: DispatchSourceTimer?

    /// Chamado (numa thread qualquer) quando o último bloco do arquivo saiu.
    var onFileAudioEnd: (@Sendable () -> Void)?

    init(url: URL) {
        inner = FileAudioSource(url: url)
    }

    func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (Error) -> Void) throws {
        inner.onEnd = { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.fileEnded = true }
        }
        try inner.start(onSamples: { [weak self] samples in
            guard let self else { return }
            self.lock.withLock { self.buffer += samples }
        }, onError: onError)

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick(onSamples) }
        self.timer = timer
        timer.resume()
    }

    private func tick(_ onSamples: @Sendable ([Float]) -> Void) {
        let (chunk, justEnded, done): ([Float], Bool, Bool) = lock.withLock {
            if !buffer.isEmpty {
                let n = min(Self.block, buffer.count)
                let chunk = Array(buffer.prefix(n))
                buffer.removeFirst(n)
                let ended = fileEnded && buffer.isEmpty && !reportedEnd
                if ended { reportedEnd = true }
                return (chunk, ended, false)
            }
            guard fileEnded else { return ([], false, false) } // ainda lendo o arquivo
            trailingBlocks += 1
            let done = Double(trailingBlocks) * 0.1 > Self.maxTrailingSilence
            return (done ? [] : [Float](repeating: 0, count: Self.block), false, done)
        }
        if done {
            timer?.cancel()
            return
        }
        if !chunk.isEmpty { onSamples(chunk) }
        if justEnded { onFileAudioEnd?() }
    }

    func stop() {
        inner.stop()
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }
}
