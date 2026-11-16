import AVFoundation
import Foundation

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
