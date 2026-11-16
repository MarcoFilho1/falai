import AVFoundation
import Foundation
import Testing
@testable import FalaiCore

/// Pasta `Tests/Fixtures`, achada a partir deste arquivo (sem recursos do SwiftPM).
func fixtureURL(_ name: String, file: String = #filePath) -> URL {
    URL(fileURLWithPath: file)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
        .appendingPathComponent(name)
}

/// Lê um WAV 16 kHz mono e devolve as amostras em Float (-1…1).
func loadWav16k(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    precondition(format.sampleRate == 16_000 && format.channelCount == 1, "fixture deve ser 16 kHz mono")
    let frames = AVAudioFrameCount(file.length)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return [] }
    try file.read(into: buffer)
    guard let data = buffer.floatChannelData else { return [] }
    return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
}

/// Minúsculas, sem acento e sem pontuação, espaços simples ("iFood!" → "ifood").
func normalized(_ text: String) -> String {
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
    return String(kept).split(separator: " ").joined(separator: " ")
}

/// Pasta dos modelos reais para testes de integração (`FALAI_TEST_MODELS`), ou nil.
var testModelsDirectory: URL? {
    guard let path = ProcessInfo.processInfo.environment["FALAI_TEST_MODELS"], !path.isEmpty else { return nil }
    return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
}

/// Modelos reais em `FALAI_TEST_MODELS` (turbo + VAD), ou nil (testes pulados).
let testModels: ModelStore? = {
    guard let dir = testModelsDirectory else { return nil }
    let store = ModelStore(directory: dir)
    return store.isInstalled(.turbo) && store.isVADInstalled ? store : nil
}()

/// Um só transcritor para todos os testes com modelo: carregar o turbo leva segundos.
let sharedTestTranscriber: WhisperTranscriber? = testModels.map {
    WhisperTranscriber(modelURL: $0.url(for: .turbo), vadModelURL: $0.vadURL)
}

/// Pai de todas as suítes que usam modelos reais. `.serialized` vale para as suítes
/// filhas também: uma de cada vez na GPU, em vez de várias brigando por ela.
@Suite(.serialized, .enabled(if: testModels != nil, "FALAI_TEST_MODELS sem turbo + VAD"))
struct RealModelTests {}
