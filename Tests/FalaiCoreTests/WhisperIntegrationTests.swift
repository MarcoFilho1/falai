import Foundation
import Testing
@testable import FalaiCore

extension RealModelTests {
    @Suite struct WhisperIntegrationTests {
        @Test func transcribesIfood() async throws {
            let transcriber = try #require(sharedTestTranscriber)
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
            let transcriber = try #require(sharedTestTranscriber)
            let samples = try loadWav16k(fixtureURL(name))
            let text = try await transcriber.transcribe(samples, prompt: WhisperTranscriber.vocabularyPrompt(FalaiSettings.defaults.vocabulary))
            #expect(text == "")
        }

        @Test func detectorFindsSpeech() throws {
            let store = try #require(testModels)
            let speech = try SileroDetector(modelURL: store.vadURL).probabilities(loadWav16k(fixtureURL("ifood.wav")))
            #expect(!speech.isEmpty)
            #expect(speech.contains { $0 >= 0.5 })
            let silence = try SileroDetector(modelURL: store.vadURL).probabilities(loadWav16k(fixtureURL("silencio.wav")))
            #expect(!silence.isEmpty)
            #expect(!silence.contains { $0 >= 0.5 })
        }

        @Test func detectorGivesOneProbabilityPerFrameAcrossChunks() throws {
            let store = try #require(testModels)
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

        /// Medido no M5 (Metal, carga ~8–13): o encoder leva ~0,5–0,9 s e não para no
        /// meio; o abort pula o decoder (e o encoder, se chega antes dele). Uma prévia de 8 s
        /// abortada no pior momento voltou em ≤ 0,98 s. Limite: 3 s (3× o pior medido) ou,
        /// com a GPU disputada por outros processos, 2× uma transcrição inteira medida na
        /// mesma hora: o abort nunca custa mais que uma transcrição completa.
        @Test func abortedPreviewReturnsBoundedAndTranscriberRecovers() async throws {
            let transcriber = try #require(sharedTestTranscriber)
            let preview = Array(try loadWav16k(fixtureURL("longo.wav")).prefix(8 * 16_000)) // janela da prévia
            let ifood = try loadWav16k(fixtureURL("ifood.wav"))
            _ = try await transcriber.transcribe(ifood, prompt: "") // carrega o modelo
            let clock = ContinuousClock()
            let full = try await clock.measure { _ = try await transcriber.transcribe(preview, prompt: "") }

            // Já abortado antes de começar: nem VAD nem encoder.
            let early = AbortSignal()
            early.abort()
            var earlyError: Error?
            let earlyTime = await clock.measure {
                do { _ = try await transcriber.transcribe(preview, prompt: "", abort: early) } catch { earlyError = error }
            }
            #expect(earlyError as? TranscriberError == .aborted)
            #expect(earlyTime < .milliseconds(100))

            // Abortado 200 ms depois de começar: no meio do encoder, o pior momento.
            let late = AbortSignal()
            Task {
                try await Task.sleep(for: .milliseconds(200))
                late.abort()
            }
            var lateError: Error?
            let lateTime = await clock.measure {
                do { _ = try await transcriber.transcribe(preview, prompt: "", abort: late) } catch { lateError = error }
            }
            #expect(lateError as? TranscriberError == .aborted)
            #expect(lateTime < max(.seconds(3), full * 2), "prévia de 8 s abortada voltou em \(lateTime); inteira em \(full)")

            // O mesmo contexto continua transcrevendo.
            #expect(normalized(try await transcriber.transcribe(ifood, prompt: "")).contains("ifood"))
        }

        @Test func unloadFreesAndReloads() async throws {
            let transcriber = try #require(sharedTestTranscriber)
            let samples = try loadWav16k(fixtureURL("ifood.wav"))
            _ = try await transcriber.transcribe(samples, prompt: "")
            #expect(await transcriber.isLoaded)
            await transcriber.unload()
            #expect(await transcriber.isLoaded == false)
            let text = try await transcriber.transcribe(samples, prompt: "")
            #expect(normalized(text).contains("outubro"))
        }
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

    @Test func errorsReadInPortuguese() {
        #expect(TranscriberError.decodeFailed.localizedDescription == "Não consegui transcrever um trecho.")
        #expect(TranscriberError.modelMissing("/x/y/ggml-large-v3-turbo.bin").localizedDescription
            == "Modelo não encontrado: ggml-large-v3-turbo.bin")
        #expect(SpeechDetectorError.detectionFailed.localizedDescription == "O detector de voz falhou.")
    }

    @Test func missingVADThrows() {
        #expect(throws: TranscriberError.self) {
            _ = try SileroDetector(modelURL: URL(fileURLWithPath: "/nao/existe/vad.bin"))
        }
    }
}
