import Foundation

public enum DictationEvent: Equatable {
    case listening
    /// RMS do bloco (0…1), no máximo 20 por segundo de áudio.
    case level(Float)
    /// Segmentos fechados + prévia do segmento aberto.
    case partial(String)
    /// Uma vez por ditado (vazio se nada foi dito); sempre vem, a menos que `cancel()`.
    case final(String)
    /// Motivo legível em pt-BR. Não encerra o ditado: pode vir mais de uma vez (um
    /// trecho que não transcreveu, o microfone que sumiu) e o `.final` ainda vem depois
    /// com o que deu para salvar, a menos que `cancel()`.
    case failed(String)
}

public enum DictationState: Equatable {
    case idle, listening, finishing
}

/// Um ditado: áudio → detector → segmentador → transcritor, emitindo eventos.
///
/// - Todo o áudio desde o início fica num buffer; cada segmento fechado é transcrito
///   uma vez só (fila serial) e o texto fica fixo.
/// - A cada `previewInterval`, se o transcritor estiver livre e houver um segmento
///   aberto com ≥ 0,5 s, transcreve os últimos 8 s dele como prévia. Com o transcritor
///   ocupado a rodada é pulada, e uma prévia em andamento é abortada assim que um
///   segmento fecha ou a fala termina: prévia nunca atrasa um segmento fechado.
/// - Fim da fala, `stop()` ou erro da fonte → `.finishing`; o áudio já recebido é
///   processado, os segmentos pendentes terminam e sai um único `.final`.
///
/// - O modo vem de `start(mode:)` ou, sem ele, de `settings.mode`. Em `.holdToTalk` o
///   silêncio nunca encerra: só `stop()` (soltar a tecla). Nos dois modos, o teto
///   `maxListening` (5 min) para de ouvir e o `finishTimeout` (15 s) solta um `.finishing` travado.
///
/// O áudio chega numa thread qualquer e entra num `AsyncStream` (ordem garantida); o
/// resto roda no main actor. O detector (Silero em quadros de 512 amostras) é barato.
///
/// Sempre chame `cancel()` (ou `stop()` e espere o `.final`) antes de soltar uma sessão
/// no meio de um ditado: senão a tarefa que lê o áudio fica esperando para sempre.
@MainActor
public final class DictationSession {
    public private(set) var state: DictationState = .idle

    private static let minPreviewSamples = 8_000 // 0,5 s
    private static let maxPreviewSamples = 128_000 // 8 s
    private static let levelEverySamples = 800   // 0,05 s → ≤ 20 por segundo
    /// Silêncio no fim do segmento a partir do qual não vale mais prévia.
    private static let previewSilenceCutoff = 0.3

    private let source: AudioSource
    private let detector: SpeechDetector
    private let transcriber: any Transcribing
    private let settings: FalaiSettings
    /// Intervalo padrão da prévia na ilha: 1,5 s (equilíbrio entre texto ao vivo e uso da placa de vídeo).
    nonisolated public static let defaultPreviewInterval: Duration = .milliseconds(1500)
    private let previewInterval: Duration
    /// Teto de escuta nos dois modos: uma tecla solta que se perdeu (segurar) ou uma TV
    /// ao fundo que o VAD nunca ouve como silêncio (apertar e parar) não deixam o
    /// microfone ligado para sempre. Passou disso, para como `stop()` (o final ainda sai).
    private let maxListening: Duration
    /// Teto do `.finishing`: um transcritor travado não prende o app. Passou disso, sai
    /// como final o que já estava pronto (trechos fechados), com um `.failed` antes.
    private let finishTimeout: Duration
    private let prompt: String
    private var current: Utterance?

    public init(source: AudioSource, detector: SpeechDetector, transcriber: any Transcribing,
                settings: FalaiSettings, previewInterval: Duration = DictationSession.defaultPreviewInterval,
                maxListening: Duration = .seconds(300), finishTimeout: Duration = .seconds(15)) {
        self.source = source
        self.detector = detector
        self.transcriber = transcriber
        self.settings = settings
        self.previewInterval = previewInterval
        self.maxListening = maxListening
        self.finishTimeout = finishTimeout
        prompt = WhisperTranscriber.vocabularyPrompt(settings.vocabulary)
    }

    /// Começa a ouvir. `mode` (o do atalho) tem prioridade sobre `settings.mode`.
    /// Se já houver um ditado (ouvindo ou finalizando), ignora.
    public func start(mode: DictationMode? = nil, onEvent: @escaping (DictationEvent) -> Void) throws {
        guard state == .idle else { return }
        detector.reset()
        let (stream, continuation) = AsyncStream.makeStream(of: AudioInput.self)
        let config = SegmenterConfig(settings: settings, mode: mode)
        let u = Utterance(onEvent: onEvent, segmenter: Segmenter(config: config),
                          continuation: continuation)
        do {
            try source.start(
                onSamples: { continuation.yield(.samples($0)) },
                onError: { continuation.yield(.failure(Self.describe($0))) }
            )
        } catch {
            continuation.finish()
            throw error
        }
        current = u
        state = .listening
        onEvent(.listening)
        u.consumer = Task { [weak self] in
            for await input in stream {
                self?.handle(input, in: u)
            }
            self?.audioDidEnd(u)
        }
        let interval = previewInterval
        u.previewLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.preview(u)
            }
        }
        let limit = maxListening
        u.listenCap = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, self.current === u, self.state == .listening else { return }
            self.beginFinishing(u)
        }
    }

    /// Termina o ditado: o que já foi falado ainda vira `.final`.
    public func stop() {
        guard state == .listening, let u = current else { return }
        beginFinishing(u)
    }

    /// Para o áudio e descarta tudo, sem `.final`.
    public func cancel() {
        guard let u = current else { return }
        current = nil
        state = .idle
        u.previewAbort?.abort()
        endAudio(u)
        u.consumer?.cancel()
        u.finishDeadline?.cancel()
    }

    // MARK: - Áudio

    private func handle(_ input: AudioInput, in u: Utterance) {
        guard current === u else { return }
        switch input {
        case .failure(let reason):
            u.onEvent(.failed(reason))
            beginFinishing(u)
        case .samples(let block):
            u.audio += block
            if state == .listening { emitLevel(block, u) }
            guard !u.segmenterEnded, !u.detectorFailed else { return }
            do {
                let probabilities = try detector.probabilities(block)
                for event in u.segmenter.feed(probabilities: probabilities) { apply(event, u) }
            } catch {
                u.detectorFailed = true // um .failed só; o detector não é mais chamado
                u.onEvent(.failed(Self.describe(error)))
                beginFinishing(u)
            }
        }
    }

    private func emitLevel(_ block: [Float], _ u: Utterance) {
        u.samplesSinceLevel += block.count
        guard u.samplesSinceLevel >= Self.levelEverySamples, !block.isEmpty else { return }
        u.samplesSinceLevel = 0
        let rms = (block.reduce(0) { $0 + $1 * $1 } / Float(block.count)).squareRoot()
        u.onEvent(.level(min(max(rms, 0), 1)))
    }

    private func apply(_ event: SegmenterEvent, _ u: Utterance) {
        switch event {
        case .speechStarted:
            break
        case .segmentClosed(let start, let end):
            u.previewAbort?.abort()
            let index = u.closedTexts.count
            let lo = min(max(start, 0), u.audio.count)
            let hi = min(max(end, lo), u.audio.count)
            if hi > lo {
                u.closedTexts.append(nil)
                u.queue.append(Job(index: index, samples: Array(u.audio[lo..<hi])))
                pump(u)
            } else {
                u.closedTexts.append("")
            }
        case .utteranceEnded:
            u.segmenterEnded = true
            beginFinishing(u)
        }
    }

    /// Para a fonte e fecha o fluxo; o consumidor ainda processa o que já chegou.
    private func beginFinishing(_ u: Utterance) {
        if state == .listening { state = .finishing }
        u.previewAbort?.abort()
        endAudio(u)
        armFinishTimeout(u)
    }

    private static let finishTimeoutMessage = "O texto final demorou demais; saiu o que já estava pronto."

    private func armFinishTimeout(_ u: Utterance) {
        guard u.finishDeadline == nil, current === u else { return }
        let limit = finishTimeout
        u.finishDeadline = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, self.current === u, self.state == .finishing else { return }
            // Trechos ainda na fila ou no transcritor ficam de fora; o resultado deles,
            // se vier, é ignorado (`current` já não é esta fala).
            self.current = nil
            self.state = .idle
            u.previewAbort?.abort()
            u.consumer?.cancel()
            u.onEvent(.failed(Self.finishTimeoutMessage))
            u.onEvent(.final(Self.dictationText(u.closedTexts.compactMap { $0 }, speechSeconds: u.segmenter.speechSeconds)))
        }
    }

    private func endAudio(_ u: Utterance) {
        guard !u.audioStopped else { return }
        u.audioStopped = true
        source.stop()
        u.continuation.finish()
        u.previewLoop?.cancel()
        u.listenCap?.cancel()
    }

    /// Todo o áudio recebido foi processado: fecha o segmento aberto e finaliza.
    private func audioDidEnd(_ u: Utterance) {
        guard current === u else { return }
        if !u.segmenterEnded {
            for event in u.segmenter.finish() {
                // Parou no meio da fala: o segmento vai até a última amostra recebida,
                // inclusive a sobra (< 512) que o detector ainda não classificou.
                if case .segmentClosed(let start, _) = event {
                    apply(.segmentClosed(start: start, end: u.audio.count), u)
                } else {
                    apply(event, u)
                }
            }
        }
        u.audioDrained = true
        beginFinishing(u)
        finishIfDone(u)
    }

    // MARK: - Transcrição

    /// Fila serial: um pedido por vez ao transcritor; segmentos fechados primeiro.
    private func pump(_ u: Utterance) {
        guard current === u, !u.busy else { return }
        guard !u.queue.isEmpty else {
            finishIfDone(u)
            return
        }
        let job = u.queue.removeFirst()
        u.busy = true
        let transcriber = transcriber
        let prompt = prompt
        Task { [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try await transcriber.transcribe(job.samples, prompt: prompt))
            } catch {
                result = .failure(error)
            }
            self?.closedSegmentDone(job.index, result, u)
        }
    }

    private func closedSegmentDone(_ index: Int, _ result: Result<String, Error>, _ u: Utterance) {
        u.busy = false
        guard current === u else { return }
        switch result {
        case .success(let text):
            u.closedTexts[index] = text
        case .failure(let error):
            u.closedTexts[index] = ""
            u.onEvent(.failed(Self.describe(error)))
        }
        pump(u)
    }

    /// Prévia só quando há fala nova: no silêncio do fim (≥ 0,3 s) ou sem fala depois da
    /// última prévia o texto não mudaria, e uma prévia em andamento quando o segmento
    /// fecha atrasa o texto final (no Metal o encoder não para no meio).
    private func preview(_ u: Utterance) {
        guard current === u, state == .listening, !u.busy, u.queue.isEmpty,
              let start = u.segmenter.openSegmentStart, start < u.audio.count,
              u.audio.count - start >= Self.minPreviewSamples,
              u.segmenter.trailingSilenceSeconds < Self.previewSilenceCutoff,
              u.segmenter.lastSpeechEnd > u.previewCoveredUpTo else { return }
        u.busy = true
        u.previewCoveredUpTo = u.audio.count
        let signal = AbortSignal()
        u.previewAbort = signal
        let samples = Array(u.audio[max(start, u.audio.count - Self.maxPreviewSamples)...])
        let transcriber = transcriber
        let prompt = prompt
        Task { [weak self] in
            // Erro ou abort numa prévia não é .failed: o segmento fechado ainda vai ser transcrito.
            let text = try? await transcriber.transcribe(samples, prompt: prompt, abort: signal)
            self?.previewDone(text, start: start, signal: signal, u)
        }
    }

    private func previewDone(_ text: String?, start: Int, signal: AbortSignal, _ u: Utterance) {
        u.busy = false
        u.previewAbort = nil
        guard current === u else { return }
        // Só vale se não foi abortada e o mesmo segmento continua aberto.
        if state == .listening, !signal.isAborted, let text, u.segmenter.openSegmentStart == start {
            u.onEvent(.partial(Self.dictationText(u.closedTexts.compactMap { $0 } + [text], speechSeconds: u.segmenter.speechSeconds)))
        }
        pump(u)
    }

    private func finishIfDone(_ u: Utterance) {
        guard current === u, state == .finishing, u.audioDrained, !u.busy, u.queue.isEmpty else { return }
        current = nil
        state = .idle
        u.finishDeadline?.cancel()
        u.onEvent(.final(Self.dictationText(u.closedTexts.compactMap { $0 }, speechSeconds: u.segmenter.speechSeconds)))
    }

    // MARK: - Apoio

    /// Abaixo disso de fala (quadros do VAD), "Obrigado." sozinho é alucinação do Whisper.
    static let fillerSpeechThreshold = 0.5

    /// Junta os trechos com espaço simples. "Obrigado."/"Tchau." sozinho no ditado inteiro
    /// vira "" só se o VAD ouviu menos de 0,5 s de fala: quem falou mesmo, fica.
    private static func dictationText(_ texts: [String], speechSeconds: Double) -> String {
        let joined = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard speechSeconds < fillerSpeechThreshold else { return joined }
        return HallucinationFilter.dropLoneFiller(joined)
    }

    private nonisolated static func describe(_ error: Error) -> String {
        error.localizedDescription
    }
}

private enum AudioInput: Sendable {
    case samples([Float])
    case failure(String)
}

private struct Job {
    let index: Int
    let samples: [Float]
}

/// Estado de um ditado; só tocado no main actor.
@MainActor
private final class Utterance {
    let onEvent: (DictationEvent) -> Void
    var segmenter: Segmenter
    let continuation: AsyncStream<AudioInput>.Continuation
    var consumer: Task<Void, Never>?
    var previewLoop: Task<Void, Never>?
    var listenCap: Task<Void, Never>?
    var finishDeadline: Task<Void, Never>?

    var audio: [Float] = []
    var samplesSinceLevel = Int.max / 2 // o primeiro bloco já mostra o nível
    var closedTexts: [String?] = []
    var queue: [Job] = []
    var busy = false
    /// Sinal da prévia em andamento (nil se não há prévia rodando).
    var previewAbort: AbortSignal?
    /// Até que amostra a última prévia ouviu (fala depois disso = vale outra prévia).
    var previewCoveredUpTo = 0
    var segmenterEnded = false
    var detectorFailed = false
    var audioStopped = false
    var audioDrained = false

    init(onEvent: @escaping (DictationEvent) -> Void, segmenter: Segmenter,
         continuation: AsyncStream<AudioInput>.Continuation) {
        self.onEvent = onEvent
        self.segmenter = segmenter
        self.continuation = continuation
    }
}
