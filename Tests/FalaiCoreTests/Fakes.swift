import Foundation
@testable import FalaiCore

/// Detector com roteiro por tempo: fala = 0.9, silêncio = 0.0. Depois do fim do
/// roteiro é silêncio. Como o Silero, guarda a sobra (< 512 amostras) para a próxima.
final class ScriptedDetector: SpeechDetector {
    private let script: [(speech: Bool, seconds: Double)]
    private var leftover = 0
    private var frame = 0
    private(set) var resetCount = 0

    init(_ script: [(speech: Bool, seconds: Double)]) {
        self.script = script
    }

    func probabilities(_ samples: [Float]) throws -> [Float] {
        leftover += samples.count
        var out: [Float] = []
        while leftover >= 512 {
            leftover -= 512
            out.append(isSpeech(at: Double(frame) * 0.032) ? 0.9 : 0.0)
            frame += 1
        }
        return out
    }

    func reset() {
        leftover = 0
        frame = 0
        resetCount += 1
    }

    private func isSpeech(at time: Double) -> Bool {
        var t = 0.0
        for part in script {
            if time < t + part.seconds { return part.speech }
            t += part.seconds
        }
        return false
    }
}

/// Devolve "trecho N" (N = número da chamada), registra o tamanho de cada chamada
/// e quantas rodaram ao mesmo tempo. Atraso e chamadas que falham são configuráveis.
actor RecordingTranscriber: Transcribing {
    private(set) var calls: [Int] = []
    private(set) var maxConcurrent = 0
    private var inFlight = 0
    private let delay: Duration
    private let failingCalls: Set<Int>

    init(delay: Duration = .zero, failingCalls: Set<Int> = []) {
        self.delay = delay
        self.failingCalls = failingCalls
    }

    func transcribe(_ samples: [Float], prompt: String) async throws -> String {
        calls.append(samples.count)
        let n = calls.count
        inFlight += 1
        maxConcurrent = max(maxConcurrent, inFlight)
        defer { inFlight -= 1 }
        if delay > .zero { try await Task.sleep(for: delay) }
        if failingCalls.contains(n) { throw TranscriberError.decodeFailed }
        return "trecho \(n)"
    }

    func unload() {}
}

struct FakeUnplugged: LocalizedError {
    var errorDescription: String? { "microfone desconectado" }
}

/// Fonte de áudio falsa: entrega blocos de amplitude constante numa fila de fundo.
/// `failAfterBlocks` chama `onError` depois de N blocos; `realTime` dorme a duração
/// de cada bloco entre um e outro.
class BlockSource: AudioSource, @unchecked Sendable {
    let seconds: Double
    let blockSeconds: Double
    let amplitude: Float
    let failAfterBlocks: Int?
    let realTime: Bool

    private let lock = NSLock()
    private var stopped = false
    private var _startCount = 0
    private var _stopCount = 0

    init(seconds: Double, blockSeconds: Double = 0.1, amplitude: Float = 0.1, failAfterBlocks: Int? = nil, realTime: Bool = false) {
        self.seconds = seconds
        self.blockSeconds = blockSeconds
        self.amplitude = amplitude
        self.failAfterBlocks = failAfterBlocks
        self.realTime = realTime
    }

    var startCount: Int { lock.withLock { _startCount } }
    var stopCount: Int { lock.withLock { _stopCount } }
    private var isStopped: Bool { lock.withLock { stopped } }

    func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (Error) -> Void) throws {
        lock.withLock {
            stopped = false
            _startCount += 1
        }
        let blockSize = Int(blockSeconds * 16_000)
        let blocks = Int((seconds / blockSeconds).rounded())
        let block = [Float](repeating: amplitude, count: blockSize)
        DispatchQueue.global().async { [self] in
            for i in 0..<blocks {
                if isStopped { return }
                if let fail = failAfterBlocks, i == fail {
                    onError(FakeUnplugged())
                    return
                }
                onSamples(block)
                if realTime { Thread.sleep(forTimeInterval: blockSeconds) }
            }
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            _stopCount += 1
        }
    }
}

/// Entrega `seconds` de áudio sem esperar tempo real.
final class QuickSource: BlockSource, @unchecked Sendable {}

/// Entrega `blocks` blocos de 0,1 s e então falha (fone desconectado).
final class FailingSource: BlockSource, @unchecked Sendable {
    init(blocks: Int) {
        super.init(seconds: 3_600, failAfterBlocks: blocks)
    }
}

/// Entrega blocos de 0,1 s no ritmo do relógio, como um microfone.
final class RealTimeSource: BlockSource, @unchecked Sendable {
    init(seconds: Double) {
        super.init(seconds: seconds, realTime: true)
    }
}
