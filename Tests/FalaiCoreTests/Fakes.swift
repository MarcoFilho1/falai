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

/// Detector que sempre falha.
final class FailingDetector: SpeechDetector {
    struct Broken: LocalizedError {
        var errorDescription: String? { "detector quebrado" }
    }

    func probabilities(_ samples: [Float]) throws -> [Float] { throw Broken() }
    func reset() {}
}

/// Transcritor falso. Chamadas com `abort` são prévias (a sessão só passa o sinal
/// nelas): devolvem "prévia" depois de `previewDelay`, ou lançam `.aborted` assim que
/// o sinal é acionado. Chamadas sem `abort` são segmentos fechados: devolvem
/// "trecho N" (N = número do segmento fechado) depois de `delay`.
/// Registra tamanho, tipo e hora de início de cada chamada, e quantas rodaram juntas.
actor RecordingTranscriber: Transcribing {
    struct Call {
        let samples: Int
        let preview: Bool
        let started: ContinuousClock.Instant
    }

    private(set) var log: [Call] = []
    private(set) var maxConcurrent = 0
    private(set) var abortedPreviews = 0
    private var inFlight = 0
    private var closedCount = 0
    private let delay: Duration
    private let previewDelay: Duration
    private let failingCalls: Set<Int>

    init(delay: Duration = .zero, previewDelay: Duration = .zero, failingCalls: Set<Int> = []) {
        self.delay = delay
        self.previewDelay = previewDelay
        self.failingCalls = failingCalls
    }

    var allCalls: [Int] { log.map(\.samples) }
    var closedCalls: [Int] { log.filter { !$0.preview }.map(\.samples) }
    var previewCalls: [Int] { log.filter(\.preview).map(\.samples) }

    func transcribe(_ samples: [Float], prompt: String, abort: AbortSignal?) async throws -> String {
        log.append(Call(samples: samples.count, preview: abort != nil, started: .now))
        inFlight += 1
        maxConcurrent = max(maxConcurrent, inFlight)
        defer { inFlight -= 1 }
        if let abort {
            let deadline = ContinuousClock.now + previewDelay
            repeat {
                if abort.isAborted {
                    abortedPreviews += 1
                    throw TranscriberError.aborted
                }
                if ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(5))
            } while true
            return "prévia"
        }
        closedCount += 1
        let n = closedCount
        if delay > .zero { try await Task.sleep(for: delay) }
        if failingCalls.contains(n) { throw TranscriberError.decodeFailed }
        return "trecho \(n)"
    }

    func unload() {}
}

/// Segmentos fechados devolvem os textos do roteiro, em ordem; prévias devolvem "".
actor ScriptedTranscriber: Transcribing {
    private var texts: [String]

    init(_ texts: [String]) {
        self.texts = texts
    }

    func transcribe(_ samples: [Float], prompt: String, abort: AbortSignal?) async throws -> String {
        if abort != nil { return "" }
        return texts.isEmpty ? "" : texts.removeFirst()
    }

    func unload() {}
}

struct FakeUnplugged: LocalizedError {
    var errorDescription: String? { "microfone desconectado" }
}

/// Fonte de áudio falsa: entrega blocos de amplitude constante numa fila de fundo.
/// `failAfterBlocks` chama `onError` depois de N blocos; `blockInterval` dorme entre
/// um bloco e outro (tempo real ou acelerado).
class BlockSource: AudioSource, @unchecked Sendable {
    let seconds: Double
    let blockSeconds: Double
    let amplitude: Float
    let failAfterBlocks: Int?
    /// Espera entre blocos (segundos de relógio); nil = sem esperar.
    let blockInterval: Double?

    private let lock = NSLock()
    private var stopped = false
    private var _startCount = 0
    private var _stopCount = 0

    init(seconds: Double, blockSeconds: Double = 0.1, amplitude: Float = 0.1, failAfterBlocks: Int? = nil, blockInterval: Double? = nil) {
        self.seconds = seconds
        self.blockSeconds = blockSeconds
        self.amplitude = amplitude
        self.failAfterBlocks = failAfterBlocks
        self.blockInterval = blockInterval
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
                if let blockInterval { Thread.sleep(forTimeInterval: blockInterval) }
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
        super.init(seconds: seconds, blockInterval: 0.1)
    }
}

/// Blocos de 0,1 s a cada `interval` segundos de relógio (tempo real acelerado), para
/// prévias e segmentos fechados se intercalarem sem o teste demorar.
final class PacedSource: BlockSource, @unchecked Sendable {
    init(seconds: Double, interval: Double) {
        super.init(seconds: seconds, blockInterval: interval)
    }
}

/// Primeiro trecho: "trecho 1" na hora. Do segundo em diante: trava (até a tarefa ser cancelada).
actor StuckSecondTranscriber: Transcribing {
    private var calls = 0

    func transcribe(_ samples: [Float], prompt: String, abort: AbortSignal?) async throws -> String {
        calls += 1
        if calls == 1 { return "trecho 1" }
        try await Task.sleep(for: .seconds(3_600))
        return "nunca"
    }

    func unload() {}
}
