import Foundation
import whisper

public enum TranscriberError: LocalizedError, Equatable {
    case modelMissing(String)
    case modelLoadFailed(String)
    /// `whisper_full` falhou: diferente de "não havia fala" (que devolve "").
    case decodeFailed
    /// A decodificação foi interrompida por um `AbortSignal` (não é falha).
    case aborted

    public var errorDescription: String? {
        switch self {
        case .modelMissing(let path): "Modelo não encontrado: \((path as NSString).lastPathComponent)"
        case .modelLoadFailed(let path): "Não consegui carregar o modelo: \((path as NSString).lastPathComponent)"
        case .decodeFailed: "Não consegui transcrever um trecho."
        case .aborted: "Transcrição interrompida."
        }
    }
}

public protocol Transcribing: Actor {
    /// `abort` interrompe esta chamada mesmo com o actor ocupado (prévias).
    func transcribe(_ samples: [Float], prompt: String, abort: AbortSignal?) async throws -> String
    func unload()
}

extension Transcribing {
    public func transcribe(_ samples: [Float], prompt: String) async throws -> String {
        try await transcribe(samples, prompt: prompt, abort: nil)
    }
}

/// Sinal para interromper uma transcrição em andamento, de qualquer thread.
/// O whisper.cpp consulta `isAborted` durante o encoder/decoder (`abort_callback`).
public final class AbortSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var aborted = false

    public init() {}

    public func abort() { lock.withLock { aborted = true } }

    public var isAborted: Bool { lock.withLock { aborted } }
}

/// Whisper local. Carrega o modelo na primeira chamada; o actor garante que
/// `whisper_full` nunca roda duas vezes ao mesmo tempo no mesmo contexto.
///
/// O próprio whisper.cpp passa o Silero (`vadModelURL`) antes de decodificar e só
/// transcreve trechos com fala: silêncio e ruído não viram "Thank you." / "Piano.".
/// Por isso o VAD é obrigatório (sem valor padrão, sem opcional).
public actor WhisperTranscriber: Transcribing {
    private let modelURL: URL
    private let vadModelURL: URL
    private var ctx: OpaquePointer?

    public init(modelURL: URL, vadModelURL: URL) {
        self.modelURL = modelURL
        self.vadModelURL = vadModelURL
    }

    deinit {
        if let ctx { LiveContexts.free(ctx) }
    }

    public var isLoaded: Bool { ctx != nil }

    /// Vocabulário como prompt inicial: "PoupAI, PR, merge."
    public static func vocabularyPrompt(_ words: [String]) -> String {
        words.joined(separator: ", ") + "."
    }

    public func transcribe(_ samples: [Float], prompt: String, abort: AbortSignal?) async throws -> String {
        let ctx = try loadIfNeeded()
        if abort?.isAborted == true { throw TranscriberError.aborted }
        guard !samples.isEmpty else { return "" }
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.translate = false
        params.no_timestamps = true
        params.single_segment = false
        params.n_threads = 4
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        if let abort {
            // Medido no M5 (Metal): o encoder (~0,5–0,9 s, sempre a janela de 30 s) não para
            // no meio; o `abort_callback` só age depois dele, no decoder. Por isso também o
            // `encoder_begin_callback`: um abort que chega durante o VAD/mel pula o encoder.
            let user = Unmanaged.passUnretained(abort).toOpaque()
            params.abort_callback = { data in
                guard let data else { return false }
                return Unmanaged<AbortSignal>.fromOpaque(data).takeUnretainedValue().isAborted
            }
            params.abort_callback_user_data = user
            params.encoder_begin_callback = { _, _, data in
                guard let data else { return true }
                return !Unmanaged<AbortSignal>.fromOpaque(data).takeUnretainedValue().isAborted
            }
            params.encoder_begin_callback_user_data = user
        }
        let status: Int32 = "pt".withCString { language in
            prompt.withCString { promptPtr in
                vadModelURL.path.withCString { vadPtr in
                    params.language = language
                    params.initial_prompt = prompt.isEmpty ? nil : promptPtr
                    params.vad = true
                    params.vad_model_path = vadPtr
                    return samples.withUnsafeBufferPointer {
                        whisper_full(ctx, params, $0.baseAddress, Int32($0.count))
                    }
                }
            }
        }
        withExtendedLifetime(abort) {}
        if abort?.isAborted == true { throw TranscriberError.aborted }
        guard status == 0 else { throw TranscriberError.decodeFailed }
        var text = ""
        for i in 0..<whisper_full_n_segments(ctx) {
            if let segment = whisper_full_get_segment_text(ctx, i) {
                text += String(cString: segment)
            }
        }
        // Por trecho; "Obrigado." sozinho é decidido no texto do ditado inteiro (sessão).
        return HallucinationFilter.cleanSegment(text)
    }

    public func unload() {
        if let ctx { LiveContexts.free(ctx) }
        ctx = nil
    }

    private func loadIfNeeded() throws -> OpaquePointer {
        if let ctx { return ctx }
        WhisperLog.silence()
        for url in [modelURL, vadModelURL] where !FileManager.default.fileExists(atPath: url.path) {
            throw TranscriberError.modelMissing(url.path)
        }
        var params = whisper_context_default_params()
        params.use_gpu = true
        guard let loaded = whisper_init_from_file_with_params(modelURL.path, params) else {
            throw TranscriberError.modelLoadFailed(modelURL.path)
        }
        LiveContexts.add(loaded)
        ctx = loaded
        return loaded
    }
}

/// Cala os logs do whisper.cpp/ggml (inclusive Metal), que iriam para o stderr.
enum WhisperLog {
    private static let once: Void = {
        whisper_log_set({ _, _, _ in }, nil)
        ggml_log_set({ _, _, _ in }, nil)
    }()

    static func silence() { _ = once }
}

/// Contextos carregados. Ao sair do processo com um modelo na GPU, o destrutor
/// estático do Metal aborta (`GGML_ASSERT([rsets->data count] == 0)`); por isso um
/// `atexit`, registrado depois do primeiro carregamento (roda antes dele), libera tudo.
enum LiveContexts {
    private static let lock = NSLock()
    private static var contexts: Set<OpaquePointer> = []
    private static var exitHookInstalled = false

    static func add(_ ctx: OpaquePointer) {
        lock.lock()
        defer { lock.unlock() }
        contexts.insert(ctx)
        if !exitHookInstalled {
            exitHookInstalled = true
            atexit { LiveContexts.freeAll() }
        }
    }

    /// Libera uma vez só, mesmo se `freeAll` já passou por ele.
    static func free(_ ctx: OpaquePointer) {
        lock.lock()
        defer { lock.unlock() }
        if contexts.remove(ctx) != nil { whisper_free(ctx) }
    }

    private static func freeAll() {
        lock.lock()
        defer { lock.unlock() }
        contexts.forEach { whisper_free($0) }
        contexts.removeAll()
    }
}
