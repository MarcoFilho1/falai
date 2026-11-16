/// Configuração do segmentador (tudo em segundos, exceto o limiar de probabilidade).
public struct SegmenterConfig {
    public var frameSeconds = 0.032
    public var speechThreshold: Float = 0.5
    public var pauseToClose = 0.5
    public var silenceToStop: Double
    public var silenceBeforeSpeech: Double
    public var maxSegment = 25.0

    public init(settings: FalaiSettings) {
        silenceToStop = settings.silenceToStop
        silenceBeforeSpeech = settings.silenceBeforeSpeech
    }
}

public enum SegmenterEvent: Equatable {
    case speechStarted
    /// Posições em amostras de 16 kHz.
    case segmentClosed(start: Int, end: Int)
    case utteranceEnded(heardSpeech: Bool)
}

/// Lógica pura: recebe a probabilidade de fala de cada quadro (512 amostras) e
/// decide quando abrir/fechar segmentos e quando a fala terminou.
public struct Segmenter {
    private static let sampleRate = 16_000
    private static let frameSamples = 512
    private static let marginSamples = 3_200 // 0,2 s

    private let config: SegmenterConfig
    private var frameCount = 0
    private var segmentStart: Int?
    private var lastSpeechFrame = 0
    private var silenceRun = 0
    private var heardSpeech = false
    private var ended = false

    public init(config: SegmenterConfig) {
        self.config = config
    }

    public var openSegmentStart: Int? { segmentStart }

    public mutating func feed(probabilities: [Float]) -> [SegmenterEvent] {
        var events: [SegmenterEvent] = []
        for p in probabilities where !ended {
            step(isSpeech: p >= config.speechThreshold, into: &events)
        }
        return events
    }

    public mutating func finish() -> [SegmenterEvent] {
        guard !ended else { return [] }
        var events: [SegmenterEvent] = []
        closeSegment(into: &events)
        ended = true
        events.append(.utteranceEnded(heardSpeech: heardSpeech))
        return events
    }

    private func frames(_ seconds: Double) -> Int {
        Int((seconds / config.frameSeconds - 1e-9).rounded(.up))
    }

    private mutating func step(isSpeech: Bool, into events: inout [SegmenterEvent]) {
        let n = frameCount
        frameCount += 1
        if isSpeech {
            if !heardSpeech {
                heardSpeech = true
                events.append(.speechStarted)
            }
            if segmentStart == nil {
                segmentStart = max(0, n * Self.frameSamples - Self.marginSamples)
            }
            lastSpeechFrame = n
            silenceRun = 0
            forceCloseIfTooLong(into: &events)
            return
        }
        silenceRun += 1
        if segmentStart != nil, silenceRun >= frames(config.pauseToClose) {
            closeSegment(into: &events)
        }
        let limit = heardSpeech ? config.silenceToStop : config.silenceBeforeSpeech
        let elapsed = heardSpeech ? silenceRun : frameCount
        if elapsed >= frames(limit) {
            closeSegment(into: &events)
            ended = true
            events.append(.utteranceEnded(heardSpeech: heardSpeech))
        }
    }

    /// No limite, fecha e abre outro no mesmo ponto, sem buraco.
    private mutating func forceCloseIfTooLong(into events: inout [SegmenterEvent]) {
        guard let start = segmentStart else { return }
        let maxSamples = Int(config.maxSegment * Double(Self.sampleRate))
        if frameCount * Self.frameSamples - start >= maxSamples {
            events.append(.segmentClosed(start: start, end: start + maxSamples))
            segmentStart = start + maxSamples
        }
    }

    private mutating func closeSegment(into events: inout [SegmenterEvent]) {
        guard let start = segmentStart else { return }
        let maxEnd = start + Int(config.maxSegment * Double(Self.sampleRate))
        let end = min((lastSpeechFrame + 1) * Self.frameSamples + Self.marginSamples,
                      frameCount * Self.frameSamples, maxEnd)
        events.append(.segmentClosed(start: start, end: max(end, start)))
        segmentStart = nil
    }
}
