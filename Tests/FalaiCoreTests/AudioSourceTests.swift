import AVFoundation
import Foundation
import Testing
@testable import FalaiCore

struct FileAudioSourceTests {
    /// Junta tudo o que a fonte entrega até `onEnd`.
    private func collect(_ url: URL) async throws -> (samples: [Float], blocks: [Int]) {
        let collected = Collected()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let source = FileAudioSource(url: url, onEnd: { done.resume() })
            do {
                try source.start(onSamples: { collected.add($0) }, onError: { done.resume(throwing: $0) })
            } catch {
                done.resume(throwing: error)
            }
        }
        return collected.value
    }

    @Test func deliversWholeFileInTenthSecondBlocks() async throws {
        let url = fixtureURL("ifood.wav")
        let expected = try loadWav16k(url)
        let (samples, blocks) = try await collect(url)
        #expect(samples == expected)
        #expect(blocks.dropLast().allSatisfy { $0 == 1_600 })
        #expect((blocks.last ?? 0) <= 1_600)
    }

    @Test func convertsOtherFormatsTo16kMono() async throws {
        // 1 s de tom a 48 kHz estéreo → ~16 000 amostras mono.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("falai-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for ch in 0..<2 {
            for i in 0..<48_000 { buffer.floatChannelData![ch][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / 48_000) }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let (samples, _) = try await collect(url)
        #expect(abs(samples.count - 16_000) <= 64)
        let peak = samples.map(abs).max() ?? 0
        #expect(peak > 0.4 && peak < 0.6)
    }

    @Test func missingFileThrowsOnStart() {
        let source = FileAudioSource(url: URL(fileURLWithPath: "/nao/existe.wav"))
        #expect(throws: (any Error).self) {
            try source.start(onSamples: { _ in }, onError: { _ in })
        }
    }
}

struct ConversionFailureCounterTests {
    @Test func reportsOnceAfterFiveConsecutiveFailures() {
        var counter = ConversionFailureCounter(limit: 5)
        for _ in 0..<4 { #expect(counter.record(failed: true) == false) }
        #expect(counter.record(failed: false) == false) // um sucesso zera
        for _ in 0..<4 { #expect(counter.record(failed: true) == false) }
        #expect(counter.record(failed: true) == true)
        #expect(counter.record(failed: true) == false) // avisa uma vez só
        #expect(counter.hasFailed)
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var blocks: [Int] = []

    func add(_ block: [Float]) {
        lock.withLock {
            samples += block
            blocks.append(block.count)
        }
    }

    var value: (samples: [Float], blocks: [Int]) { lock.withLock { (samples, blocks) } }
}
