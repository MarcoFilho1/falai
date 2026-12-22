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
/// Prazo folgado: com a máquina carregada as fontes falsas atrasam.
@MainActor
@discardableResult
func waitUntil(_ timeout: Duration = .seconds(20), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while await !condition() {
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
        #expect(await transcriber.allCalls.isEmpty)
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
        let calls = await transcriber.allCalls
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
        // O segmento vai até a última amostra recebida (20 blocos de 1600), inclusive
        // a sobra < 512 que o detector ainda não tinha classificado.
        #expect(await transcriber.closedCalls == [32_000])
    }

    @Test func detectorFailureReportedOnce() async throws {
        let session = makeSession(QuickSource(seconds: 2), FailingDetector(), RecordingTranscriber())
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.failures == ["detector quebrado"])
        #expect(log.finals == [""])
    }

    @Test func segmentClosingAbortsPreview() async throws {
        // Áudio 5× mais rápido que o relógio; a prévia levaria 60 s se não fosse abortada.
        // Limites folgados (10 s) para não depender da carga da máquina: sem abort, nada
        // disso aconteceria antes de 60 s.
        let transcriber = RecordingTranscriber(previewDelay: .seconds(60))
        let script: [(speech: Bool, seconds: Double)] = [(true, 2), (false, 1.6)]
        let session = makeSession(PacedSource(seconds: 3.6, interval: 0.02), ScriptedDetector(script), transcriber,
                                  preview: .milliseconds(20))
        let log = EventLog()
        let started = ContinuousClock.now
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(ContinuousClock.now - started < .seconds(10))
        #expect(log.finals == ["trecho 1"])
        #expect(log.partials.isEmpty) // prévia abortada não vira .partial
        #expect(log.failures.isEmpty) // nem .failed
        let calls = await transcriber.log
        let preview = try #require(calls.first { $0.preview })
        let closed = try #require(calls.first { !$0.preview })
        #expect(closed.started - preview.started < .seconds(10))
        #expect(calls.filter { !$0.preview }.count == 1)
        #expect(await transcriber.abortedPreviews >= 1)
        #expect(await transcriber.maxConcurrent == 1)
    }

    @Test func stopAbortsPreview() async throws {
        let transcriber = RecordingTranscriber(previewDelay: .seconds(60))
        let session = makeSession(RealTimeSource(seconds: 10), ScriptedDetector([(true, 10)]), transcriber,
                                  preview: .milliseconds(50))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { await !transcriber.previewCalls.isEmpty })
        let stopped = ContinuousClock.now
        session.stop()
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(ContinuousClock.now - stopped < .seconds(10)) // sem abort: ≥ 60 s
        #expect(log.finals == ["trecho 1"])
        #expect(log.partials.isEmpty)
        #expect(log.failures.isEmpty)
        #expect(await transcriber.closedCalls.count == 1)
        #expect(await transcriber.abortedPreviews == 1)
    }

    @Test func previewsInterleavedWithClosedSegments() async throws {
        let transcriber = RecordingTranscriber(delay: .milliseconds(10), previewDelay: .milliseconds(30))
        let script: [(speech: Bool, seconds: Double)] = [(true, 1.5), (false, 0.6), (true, 1.5), (false, 1.6)]
        let session = makeSession(PacedSource(seconds: 5.2, interval: 0.03), ScriptedDetector(script), transcriber,
                                  preview: .milliseconds(20))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1 trecho 2"])
        // Segmentos fechados pelo tamanho: [0, 47·512 + 3200) e [66·512 − 3200, 113·512 + 3200).
        let closedSizes = [27_264, 30_464]
        #expect(await transcriber.closedCalls == closedSizes)
        let previews = await transcriber.previewCalls
        #expect(previews.count >= 2)
        #expect(!previews.contains { closedSizes.contains($0) })
        let calls = await transcriber.log
        let firstClosed = try #require(calls.firstIndex { !$0.preview })
        #expect(calls[firstClosed...].contains { $0.preview }) // prévia do 2º segmento depois do 1º fechado
        #expect(!log.partials.isEmpty)
        #expect(await transcriber.maxConcurrent == 1)
    }

    @Test func stopOnStalledSourceStillTranscribesWhatWasSaid() async throws {
        // O microfone manda 1 s de fala e para sem avisar erro (o vigia do app percebe e
        // chama stop()): o que foi dito ainda sai no final.
        let transcriber = RecordingTranscriber()
        let session = makeSession(QuickSource(seconds: 1.0), ScriptedDetector([(true, 1.0)]), transcriber)
        let log = EventLog()
        try session.start(mode: .holdToTalk, onEvent: log.record)
        try await Task.sleep(for: .milliseconds(300)) // a fonte já parou de mandar áudio
        session.stop()
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1"])
    }

    @Test func noPreviewDuringTrailingSilence() async throws {
        // Fala até 1,5 s (último quadro de fala termina na amostra 47·512 = 24 064), depois
        // silêncio. Uma prévia no silêncio do fim não muda o texto e só atrasa o segmento
        // final (o encoder não para no meio). A regra: prévia só até `previewSilenceCutoff`
        // (0,3 s = 4 800 amostras) de silêncio no fim do segmento, mais um bloco de folga
        // (0,1 s = 1 600) — o detector decide por bloco.
        let transcriber = RecordingTranscriber()
        let script: [(speech: Bool, seconds: Double)] = [(true, 1.5), (false, 1.6)]
        let session = makeSession(PacedSource(seconds: 3.1, interval: 0.05), ScriptedDetector(script), transcriber,
                                  preview: .milliseconds(10))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1"])
        let previews = await transcriber.previewCalls
        #expect(!previews.isEmpty) // houve prévia durante a fala
        #expect(previews.allSatisfy { $0 <= 24_064 + 4_800 + 1_600 }, "prévias: \(previews)")
    }

    @Test func previewUsesLastEightSeconds() async throws {
        let transcriber = RecordingTranscriber()
        let session = makeSession(PacedSource(seconds: 12, interval: 0.005), ScriptedDetector([(true, 12)]), transcriber,
                                  preview: .milliseconds(10))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { await transcriber.previewCalls.contains(128_000) })
        session.cancel()
        #expect(await transcriber.previewCalls.allSatisfy { $0 <= 128_000 })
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
        #expect(log.failures == ["Não consegui transcrever um trecho."])
        #expect(log.finals == ["trecho 2"])
    }

    @Test func holdToTalkIgnoresSilenceUntilStop() async throws {
        // Fala, 10 s de silêncio (passa dos 1,5 s e dos 6 s), fala de novo: só o stop() encerra.
        let transcriber = RecordingTranscriber()
        let script: [(speech: Bool, seconds: Double)] = [(false, 7), (true, 1), (false, 10), (true, 1), (false, 3)]
        var settings = FalaiSettings()
        settings.mode = .holdToTalk
        let source = QuickSource(seconds: 22)
        let session = DictationSession(source: source, detector: ScriptedDetector(script), transcriber: transcriber,
                                       settings: settings, previewInterval: noPreview)
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { await transcriber.closedCalls.count == 2 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .listening)
        #expect(log.finals.isEmpty)
        session.stop()
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1 trecho 2"])
    }

    @Test func holdToTalkCapStopsLostKeyUp() async throws {
        // A tecla "soltou" e o aviso se perdeu: passado o teto, a sessão para sozinha e entrega o final.
        let source = PacedSource(seconds: 600, interval: 0.02)
        let session = DictationSession(source: source, detector: ScriptedDetector([(true, 600)]),
                                       transcriber: RecordingTranscriber(), settings: .defaults,
                                       previewInterval: noPreview, maxListening: .milliseconds(300))
        let log = EventLog()
        try session.start(mode: .holdToTalk, onEvent: log.record)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .listening)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1"])
        #expect(source.stopCount >= 1)
        #expect(session.state == .idle)
    }

    @Test func toggleCapStopsEndlessSpeech() async throws {
        // TV ao fundo: o VAD nunca ouve silêncio. O teto vale também no apertar-e-parar e o texto sai.
        let source = PacedSource(seconds: 600, interval: 0.02)
        let session = DictationSession(source: source, detector: ScriptedDetector([(true, 600)]),
                                       transcriber: RecordingTranscriber(), settings: .defaults,
                                       previewInterval: noPreview, maxListening: .milliseconds(300))
        let log = EventLog()
        try session.start(mode: .toggleUntilSilence, onEvent: log.record)
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.state == .listening)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1"])
        #expect(source.stopCount >= 1)
    }

    @Test func capDoesNotLeakIntoNextDictation() async throws {
        // Soltou antes do teto: um final só, e o teto do primeiro não para o segundo.
        let held = DictationSession(source: PacedSource(seconds: 600, interval: 0.02), detector: ScriptedDetector([]),
                                    transcriber: RecordingTranscriber(), settings: .defaults,
                                    previewInterval: noPreview, maxListening: .milliseconds(200))
        let heldLog = EventLog()
        try held.start(mode: .holdToTalk, onEvent: heldLog.record)
        held.stop()
        #expect(await waitUntil { !heldLog.finals.isEmpty })
        try held.start(mode: .holdToTalk, onEvent: heldLog.record) // segundo ditado na mesma sessão
        try await Task.sleep(for: .milliseconds(100))
        #expect(held.state == .listening) // o teto do primeiro não parou o segundo
        held.cancel()
        #expect(heldLog.finals == [""])
    }

    @Test func stuckFinishingDeliversWhatIsReady() async throws {
        // Trecho 1 transcreve rápido; o 2 trava no transcritor. Passado o teto do finishing,
        // sai o trecho 1 como final (com um .failed antes) e a sessão fica livre.
        let transcriber = StuckSecondTranscriber()
        let script: [(speech: Bool, seconds: Double)] = [(true, 1), (false, 0.6), (true, 1), (false, 1.6)]
        let session = DictationSession(source: QuickSource(seconds: 4.4), detector: ScriptedDetector(script),
                                       transcriber: transcriber, settings: .defaults,
                                       previewInterval: noPreview, finishTimeout: .milliseconds(300))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["trecho 1"])
        #expect(log.failures.count == 1)
        let failed = try #require(log.index(where: isFailed))
        let final = try #require(log.index(where: isFinal))
        #expect(failed < final)
        #expect(session.state == .idle)
        try await Task.sleep(for: .milliseconds(400))
        #expect(log.finals.count == 1) // nada mais chega depois
    }

    @Test func startModeOverridesSettings() async throws {
        // Ajustes dizem "parar no silêncio", mas o atalho pediu segurar: 7 s de silêncio não encerram.
        let session = makeSession(QuickSource(seconds: 7), ScriptedDetector([]), RecordingTranscriber())
        let log = EventLog()
        try session.start(mode: .holdToTalk, onEvent: log.record)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.state == .listening)
        #expect(log.finals.isEmpty)
        session.stop()
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == [""])
    }

    @Test func fillerKeptAfterRealSpeechButDroppedAlone() async throws {
        let script: [(speech: Bool, seconds: Double)] = [(true, 2), (false, 0.6), (true, 1), (false, 1.6)]
        let session = makeSession(QuickSource(seconds: 5.2), ScriptedDetector(script),
                                  ScriptedTranscriber(["Pode mandar.", "Obrigado."]))
        let log = EventLog()
        try session.start(onEvent: log.record)
        #expect(await waitUntil { !log.finals.isEmpty })
        #expect(log.finals == ["Pode mandar. Obrigado."])

        // Quase nada de fala (< 0,5 s no VAD): "Obrigado." sozinho é alucinação e some.
        let alone = makeSession(QuickSource(seconds: 3), ScriptedDetector([(true, 0.3)]), ScriptedTranscriber(["Obrigado."]))
        let log2 = EventLog()
        try alone.start(onEvent: log2.record)
        #expect(await waitUntil { !log2.finals.isEmpty })
        #expect(log2.finals == [""])

        // Falou de verdade (1 s de fala) só "Obrigado.": fica.
        let spoken = makeSession(QuickSource(seconds: 3), ScriptedDetector([(true, 1)]), ScriptedTranscriber(["Obrigado."]))
        let log3 = EventLog()
        try spoken.start(onEvent: log3.record)
        #expect(await waitUntil { !log3.finals.isEmpty })
        #expect(log3.finals == ["Obrigado."])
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

extension RealModelTests {
    @Suite @MainActor
    struct DictationSessionIntegrationTests {
        @Test func longAudioKeepsEverything() async throws {
            let store = try #require(testModels)
            let source = FileAudioSource(url: fixtureURL("longo.wav"))
            let session = DictationSession(
                source: source,
                detector: try SileroDetector(modelURL: store.vadURL),
                transcriber: try #require(sharedTestTranscriber),
                settings: .defaults
            )
            // O arquivo termina com só 0,8 s de silêncio: no fim dele, encerra como o atalho faria.
            source.onEnd = { Task { @MainActor in session.stop() } }
            let log = EventLog()
            try session.start(onEvent: log.record)
            #expect(await waitUntil(.seconds(180)) { !log.finals.isEmpty })
            let final = try #require(log.finals.first)
            #expect(log.failures.isEmpty)
            let text = normalized(final)
            let keywords = try String(contentsOf: fixtureURL("longo.txt"), encoding: .utf8)
                .split(whereSeparator: \.isNewline).map { normalized(String($0)) }
            #expect(keywords.count == 12)
            for word in keywords {
                #expect(text.contains(word), "faltou \"\(word)\" em \"\(final)\"")
            }
        }
    }
}
