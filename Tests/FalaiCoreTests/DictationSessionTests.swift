import Foundation
import Testing
@testable import FalaiCore

/// Guarda os eventos de uma sessão (tudo no main actor).
@MainActor
final class EventLog {
    private(set) var events: [DictationEvent] = []

    func record(_ event: DictationEvent) { events.append(event) }

    var finals: [String] {
        events.compactMap { if case .final(let text) = $0 { return text } else { return nil } }
    }
    var partials: [String] {
        events.compactMap { if case .partial(let text) = $0 { return text } else { return nil } }
    }
    var levels: [Float] {
        events.compactMap { if case .level(let value) = $0 { return value } else { return nil } }
    }
    var failures: [String] {
        events.compactMap { if case .failed(let reason) = $0 { return reason } else { return nil } }
    }
    var listeningCount: Int { events.filter { $0 == .listening }.count }
    func index(where match: (DictationEvent) -> Bool) -> Int? { events.firstIndex(where: match) }
}

/// Espera a condição ficar verdadeira (verificando a cada 10 ms) ou o prazo acabar.
@MainActor
@discardableResult
func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

private func isFinal(_ e: DictationEvent) -> Bool { if case .final = e { true } else { false } }
private func isFailed(_ e: DictationEvent) -> Bool { if case .failed = e { true } else { false } }
private func isPartial(_ e: DictationEvent) -> Bool { if case .partial = e { true } else { false } }

/// Prévia "nunca": testes que contam chamadas do transcritor não querem prévias.
private let noPreview: Duration = .seconds(3_600)

@MainActor
struct DictationSessionTests {
    private func makeSession(_ source: AudioSource, _ detector: SpeechDetector, _ transcriber: any Transcribing,
                             preview: Duration = noPreview) -> DictationSession {
        DictationSession(source: source, detector: detector, transcriber: transcriber,
                         settings: .defaults, previewInterval: preview)
    }

    @Test func emptyUtteranceGivesEmptyFinal() async throws {
        let transcriber = RecordingTranscriber()
        let session = makeSession(QuickSource(seconds: 6.1), ScriptedDetector([]), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.events.first == .listening)
        #expect(log.events.last == .final(""))
        #expect(log.finals == [""])
        #expect(await transcriber.calls.isEmpty)
        #expect(session.state == .idle)
    }

    @Test func closedSegmentsTranscribedOnce() async throws {
        let transcriber = RecordingTranscriber()
        let script: [(speech: Bool, seconds: Double)] = [(true, 2), (false, 0.6), (true, 2), (false, 1.6)]
        let session = makeSession(QuickSource(seconds: 6.2), ScriptedDetector(script), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1 trecho 2"])
        let calls = await transcriber.calls
        #expect(calls.count == 2)
        // Segmentos fechados têm a fala inteira (≥ 2 s); uma prévia seria menor.
        #expect(calls.allSatisfy { $0 >= 32_000 })
        #expect(await transcriber.maxConcurrent == 1)
    }

    @Test func partialsArrive() async throws {
        let transcriber = RecordingTranscriber()
        let source = RealTimeSource(seconds: 5)
        let session = makeSession(source, ScriptedDetector([(true, 3)]), transcriber, preview: .milliseconds(100))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.partials.isEmpty })
        session.stop()
        #expect(await waitUntil { !log.finals.isEmpty })
        let partial = try #require(log.index(where: isPartial))
        let final = try #require(log.index(where: isFinal))
        #expect(partial < final)
        #expect(log.finals.count == 1)
        #expect(await transcriber.maxConcurrent == 1)
    }

    @Test func finalOnlyOnce() async throws {
        // Silêncio encerra, depois stop() duas vezes durante .finishing.
        let transcriber = RecordingTranscriber(delay: .milliseconds(300))
        let session = makeSession(QuickSource(seconds: 4), ScriptedDetector([(true, 1)]), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { session.state == .finishing })
        session.stop()
        session.stop()
        #expect(await waitUntil { !log.finals.isEmpty })
        try await Task.sleep(for: .milliseconds(400))
        #expect(log.finals == ["trecho 1"])

        // stop() duas vezes logo no começo, com o silêncio do roteiro ainda chegando.
        let log2 = EventLog()
        try session.start(onEvent: log2.record)
        session.stop()
        session.stop()
        #expect(await waitUntil { !log2.finals.isEmpty })
        try await Task.sleep(for: .milliseconds(400))
        #expect(log2.finals.count == 1)
        #expect(session.state == .idle)
    }

    @Test func startWhileFinishingIgnored() async throws {
        let transcriber = RecordingTranscriber(delay: .milliseconds(500))
        let source = QuickSource(seconds: 4)
        let session = makeSession(source, ScriptedDetector([(true, 1)]), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        try session.start(onEvent: log.record) // duas vezes rápido
        #expect(log.listeningCount == 1)
        #expect(await waitUntil { session.state == .finishing })

        let other = EventLog()
        try session.start(onEvent: other.record)
        #expect(session.state == .finishing)
        #expect(other.events.isEmpty)
        #expect(source.startCount == 1)

        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1"])
        #expect(log.listeningCount == 1)
        #expect(other.events.isEmpty)
        #expect(session.state == .idle)
    }

    @Test func cancelEmitsNothing() async throws {
        let transcriber = RecordingTranscriber(delay: .milliseconds(200))
        let source = RealTimeSource(seconds: 3)
        let session = makeSession(source, ScriptedDetector([(true, 3)]), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { log.levels.count >= 3 })
        session.cancel()
        #expect(session.state == .idle)
        #expect(source.stopCount >= 1)
        let count = log.events.count
        try await Task.sleep(for: .milliseconds(500))
        #expect(log.events.count == count)
        #expect(log.finals.isEmpty)

        // Depois de cancelar, dá para começar de novo.
        let log2 = EventLog()
        try session.start(onEvent: log2.record)
        #expect(session.state == .listening)
        #expect(log2.events.first == .listening)
        session.cancel()
    }

    @Test func sourceFailureKeepsSpokenText() async throws {
        let transcriber = RecordingTranscriber()
        let session = makeSession(FailingSource(blocks: 20), ScriptedDetector([(true, 10)]), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        let failed = try #require(log.index(where: isFailed))
        let final = try #require(log.index(where: isFinal))
        #expect(failed < final)
        #expect(log.failures == ["microfone desconectado"])
        #expect(log.events.last == .final("trecho 1"))
        #expect(session.state == .idle)
    }

    @Test func transcriptionFailureKeepsOtherSegments() async throws {
        let transcriber = RecordingTranscriber(failingCalls: [1])
        let script: [(speech: Bool, seconds: Double)] = [(true, 2), (false, 0.6), (true, 2), (false, 1.6)]
        let session = makeSession(QuickSource(seconds: 6.2), ScriptedDetector(script), transcriber)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        let failed = try #require(log.index(where: isFailed))
        let final = try #require(log.index(where: isFinal))
        #expect(failed < final)
        #expect(log.finals == ["trecho 2"])
    }

    @Test func detectorResetAtEachUtterance() async throws {
        let detector = ScriptedDetector([(true, 1)])
        let transcriber = RecordingTranscriber()
        let session = makeSession(QuickSource(seconds: 3), detector, transcriber)
        for expected in ["trecho 1", "trecho 2"] {
            let log = EventLog()
            try session.start(onEvent: log.record)
            #expect(await waitUntil { !log.finals.isEmpty })
            #expect(log.finals == [expected])
        }
        #expect(detector.resetCount == 2)
    }

    @Test func levelIsRMSAndThrottled() async throws {
        // 2 s em blocos de 10 ms (200 blocos): no máximo 20 níveis por segundo de áudio.
        let source = BlockSource(seconds: 2, blockSeconds: 0.01, amplitude: 0.25)
        let session = makeSession(source, ScriptedDetector([]), RecordingTranscriber())
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { log.levels.count >= 30 })
        try await Task.sleep(for: .milliseconds(100))
        session.cancel()
        #expect(log.levels.count <= 40)
        #expect(log.levels.allSatisfy { abs($0 - 0.25) < 0.001 })
    }
}

// MARK: - Integração com modelos reais

private let realModels: ModelStore? = {
    guard let dir = testModelsDirectory else { return nil }
    let store = ModelStore(directory: dir)
    return store.isInstalled(.turbo) && store.isVADInstalled ? store : nil
}()

@Suite(.enabled(if: realModels != nil, "FALAI_TEST_MODELS sem turbo + VAD"))
@MainActor
struct DictationSessionIntegrationTests {
    @Test func longAudioKeepsEverything() async throws {
        let store = try #require(realModels)
        let source = FileAudioSource(url: fixtureURL("longo.wav"))
        let session = DictationSession(
            source: source,
            detector: try SileroDetector(modelURL: store.vadURL),
            transcriber: WhisperTranscriber(modelURL: store.url(for: .turbo), vadModelURL: store.vadURL),
            settings: .defaults
        )
        // O arquivo termina com só 0,8 s de silêncio: no fim dele, encerra como o atalho faria.
        source.onEnd = { Task { @MainActor in session.stop() } }
        let log = EventLog()
        let clock = ContinuousClock()
        let started = clock.now
        try session.start(onEvent: log.record)
        #expect(await waitUntil(.seconds(180)) { !log.finals.isEmpty })
        let final = try #require(log.finals.first)
        print("longAudioKeepsEverything (\(clock.now - started)): \"\(final)\"")
        #expect(log.failures.isEmpty)
        let text = normalized(final)
        let keywords = try String(contentsOf: fixtureURL("longo.txt"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map { normalized(String($0)) }
        #expect(keywords.count == 12)
        for word in keywords {
            #expect(text.contains(word), "faltou \"\(word)\"")
        }
    }
}
