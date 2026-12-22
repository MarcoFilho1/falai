import Foundation
import whisper

/// Probabilidade de fala por quadro de 512 amostras (16 kHz, 0,032 s).
public protocol SpeechDetector {
    func probabilities(_ samples: [Float]) throws -> [Float]
    /// Começa uma fala nova (a sessão chama no início de cada ditado).
    func reset()
}

/// Silero (via whisper.cpp) em fluxo: o estado da rede segue de uma chamada para a
/// outra e as amostras que não fecham um quadro ficam guardadas para a próxima.
public final class SileroDetector: SpeechDetector {
    public static let frameSamples = 512

    private let ctx: OpaquePointer
    private var pending: [Float] = []

    public init(modelURL: URL) throws {
        WhisperLog.silence()
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw TranscriberError.modelMissing(modelURL.path)
        }
        var params = whisper_vad_default_context_params()
        params.n_threads = 2
        params.use_gpu = false // rede minúscula: CPU é mais rápido que ir à GPU a cada quadro
        guard let ctx = whisper_vad_init_from_file_with_params(modelURL.path, params) else {
            throw TranscriberError.modelLoadFailed(modelURL.path)
        }
        self.ctx = ctx
    }

    deinit {
        whisper_vad_free(ctx)
    }

    public func probabilities(_ samples: [Float]) throws -> [Float] {
        pending += samples
        let usable = pending.count / Self.frameSamples * Self.frameSamples
        guard usable > 0 else { return [] }
        let ok = pending.withUnsafeBufferPointer {
            whisper_vad_detect_speech_no_reset(ctx, $0.baseAddress, Int32(usable))
        }
        guard ok else { throw SpeechDetectorError.detectionFailed } // amostras ficam para a próxima
        pending.removeFirst(usable)
        let n = Int(whisper_vad_n_probs(ctx))
        guard n > 0, let probs = whisper_vad_probs(ctx) else { return [] }
        return Array(UnsafeBufferPointer(start: probs, count: n))
    }

    /// Começa uma fala nova: zera o estado da rede e descarta sobras.
    public func reset() {
        whisper_vad_reset_state(ctx)
        pending.removeAll()
    }
}

public enum SpeechDetectorError: LocalizedError {
    case detectionFailed

    public var errorDescription: String? {
        switch self {
        case .detectionFailed: "O detector de voz falhou."
        }
    }
}
