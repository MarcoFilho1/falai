import Foundation
import Testing
@testable import FalaiCore

/// Modelos reais em `FALAI_TEST_MODELS` (turbo + VAD); sem eles os testes são pulados.
private let realModels: ModelStore? = {
    guard let dir = testModelsDirectory else { return nil }
    let store = ModelStore(directory: dir)
    return store.isInstalled(.turbo) && store.isVADInstalled ? store : nil
}()

/// Um só transcritor para a suíte: carregar o turbo leva segundos.
private let sharedTranscriber: WhisperTranscriber? = realModels.map {
    WhisperTranscriber(modelURL: $0.url(for: .turbo), vadModelURL: $0.vadURL)
}

@Suite(.serialized, .enabled(if: realModels != nil, "FALAI_TEST_MODELS sem turbo + VAD"))
struct WhisperIntegrationTests {
    @Test func transcribesIfood() async throws {
        let transcriber = try #require(sharedTranscriber)
        let samples = try loadWav16k(fixtureURL("ifood.wav"))
        let prompt = WhisperTranscriber.vocabularyPrompt(FalaiSettings.defaults.vocabulary)
        if await !transcriber.isLoaded {
            _ = try await transcriber.transcribe(samples, prompt: prompt) // aquece: carrega o modelo
        }
        let clock = ContinuousClock()
        var text = ""
        let elapsed = try await clock.measure {
            text = try await transcriber.transcribe(samples, prompt: prompt)
        }
        print("transcribesIfood (modelo carregado): \(elapsed) → \"\(text)\"")
        let n = normalized(text)
        #expect(n.contains("ifood"))
        #expect(n.contains("outubro"))
    }

    @Test(arguments: ["silencio.wav", "ruido.wav"])
    func silenceGivesEmpty(_ name: String) async throws {
        let transcriber = try #require(sharedTranscriber)
        let samples = try loadWav16k(fixtureURL(name))
        let text = try await transcriber.transcribe(samples, prompt: WhisperTranscriber.vocabularyPrompt(FalaiSettings.defaults.vocabulary))
        #expect(text == "")
    }

    @Test func detectorFindsSpeech() throws {
        let store = try #require(realModels)
        let speech = try SileroDetector(modelURL: store.vadURL).probabilities(loadWav16k(fixtureURL("ifood.wav")))
        #expect(!speech.isEmpty)
        #expect(speech.contains { $0 >= 0.5 })
        let silence = try SileroDetector(modelURL: store.vadURL).probabilities(loadWav16k(fixtureURL("silencio.wav")))
        #expect(!silence.isEmpty)
        #expect(!silence.contains { $0 >= 0.5 })
    }

    @Test func detectorGivesOneProbabilityPerFrameAcrossChunks() throws {
        let store = try #require(realModels)
        let detector = try SileroDetector(modelURL: store.vadURL)
        let samples = try loadWav16k(fixtureURL("ifood.wav"))
        var probs: [Float] = []
        var i = 0
        while i < samples.count { // pedaços de 1000 amostras, como chegam do microfone
            let end = min(i + 1000, samples.count)
            probs += try detector.probabilities(Array(samples[i..<end]))
            i = end
        }
        #expect(probs.count == samples.count / 512)
        #expect(probs.contains { $0 >= 0.5 })
    }

    @Test func abortStopsDecodePromptly() async throws {
        let transcriber = try #require(sharedTranscriber)
        let samples = Array(try loadWav16k(fixtureURL("longo.wav")).prefix(25 * 16_000))
        let ifood = try loadWav16k(fixtureURL("ifood.wav"))
        _ = try await transcriber.transcribe(ifood, prompt: "") // aquece
        let clock = ContinuousClock()
        let full = try await clock.measure { _ = try await transcriber.transcribe(samples, prompt: "") }
        let signal = AbortSignal()
        Task {
            try await Task.sleep(for: .milliseconds(100))
            signal.abort()
        }
        var thrown: Error?
        let aborted = await clock.measure {
            do { _ = try await transcriber.transcribe(samples, prompt: "", abort: signal) } catch { thrown = error }
        }
        #expect(thrown as? TranscriberError == .aborted)
        #expect(aborted < full / 2, "abortado em \(aborted), inteiro em \(full)")
        // Depois de abortar, o mesmo contexto continua transcrevendo.
        #expect(normalized(try await transcriber.transcribe(ifood, prompt: "")).contains("ifood"))
    }

    @Test func unloadFreesAndReloads() async throws {
        let transcriber = try #require(sharedTranscriber)
        let samples = try loadWav16k(fixtureURL("ifood.wav"))
        _ = try await transcriber.transcribe(samples, prompt: "")
        #expect(await transcriber.isLoaded)
        await transcriber.unload()
        #expect(await transcriber.isLoaded == false)
        let text = try await transcriber.transcribe(samples, prompt: "")
        #expect(normalized(text).contains("outubro"))
    }
}

/// Não precisa de modelos: roda sempre.
struct WhisperTranscriberTests {
    @Test func vocabularyPromptJoinsWords() {
        #expect(WhisperTranscriber.vocabularyPrompt(["PoupAI", "PR", "iFood"]) == "PoupAI, PR, iFood.")
    }

    @Test func missingModelThrows() async {
        let path = "/nao/existe/ggml-large-v3-turbo.bin"
        let transcriber = WhisperTranscriber(modelURL: URL(fileURLWithPath: path),
                                             vadModelURL: URL(fileURLWithPath: "/nao/existe/ggml-silero-v5.1.2.bin"))
        await #expect(throws: TranscriberError.modelMissing(path)) {
            _ = try await transcriber.transcribe([Float](repeating: 0, count: 16_000), prompt: "")
        }
        #expect(await transcriber.isLoaded == false)
    }

    @Test func missingVADModelThrowsFromTranscriber() async throws {
        let model = FileManager.default.temporaryDirectory.appendingPathComponent("falai-\(UUID().uuidString).bin")
        try Data([1]).write(to: model)
        defer { try? FileManager.default.removeItem(at: model) }
        let vad = "/nao/existe/ggml-silero-v5.1.2.bin"
        let transcriber = WhisperTranscriber(modelURL: model, vadModelURL: URL(fileURLWithPath: vad))
        await #expect(throws: TranscriberError.modelMissing(vad)) {
            _ = try await transcriber.transcribe([Float](repeating: 0, count: 16_000), prompt: "")
        }
    }

    @Test func missingVADThrows() {
        #expect(throws: TranscriberError.self) {
            _ = try SileroDetector(modelURL: URL(fileURLWithPath: "/nao/existe/vad.bin"))
        }
    }
}
