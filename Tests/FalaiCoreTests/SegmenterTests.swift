import Testing
@testable import FalaiCore

private func frames(_ seconds: Double, _ p: Float) -> [Float] {
    Array(repeating: p, count: Int((seconds / 0.032).rounded()))
}

private func run(_ parts: [[Float]], config: SegmenterConfig = SegmenterConfig(settings: FalaiSettings())) -> [SegmenterEvent] {
    var s = Segmenter(config: config)
    return parts.flatMap { s.feed(probabilities: $0) }
}

private func closed(_ events: [SegmenterEvent]) -> [(start: Int, end: Int)] {
    events.compactMap { if case let .segmentClosed(s, e) = $0 { return (s, e) } else { return nil } }
}

private let frameSamples = 512

@Test func noSpeechEndsAfterSixSeconds() {
    let events = run([frames(6.1, 0)])
    #expect(events.last == .utteranceEnded(heardSpeech: false))
    #expect(closed(events).isEmpty)
}

@Test func shortPhraseThenSilence() {
    let events = run([frames(0.3, 0), frames(2, 1), frames(1.6, 0)])
    #expect(events.count == 3)
    #expect(events[0] == .speechStarted)
    guard case let .segmentClosed(start, end) = events[1] else { Issue.record("sem segmento"); return }
    #expect(abs(start - Int((0.3 - 0.2) * 16000)) <= frameSamples)
    #expect(end > start)
    #expect(events[2] == .utteranceEnded(heardSpeech: true))
}

@Test func pauseClosesSegmentButContinues() {
    let events = run([frames(2, 1), frames(0.6, 0), frames(2, 1), frames(1.6, 0)])
    #expect(closed(events).count == 2)
    #expect(events.filter { if case .utteranceEnded = $0 { return true } else { return false } }.count == 1)
}

@Test func breathDoesNotClose() {
    let events = run([frames(1, 1), frames(0.3, 0), frames(1, 1), frames(1.6, 0)])
    #expect(closed(events).count == 1)
}

@Test func longSpeechForcedAt25s() {
    let segs = closed(run([frames(40, 1), frames(1.6, 0)]))
    #expect(segs.count == 2)
    #expect(abs((segs[0].end - segs[0].start) - 25 * 16000) <= frameSamples)
    #expect(segs[1].start == segs[0].end)
}

@Test func finishClosesOpenSegment() {
    var s = Segmenter(config: SegmenterConfig(settings: FalaiSettings()))
    _ = s.feed(probabilities: frames(1, 1))
    #expect(s.openSegmentStart == 0)
    let events = s.finish()
    #expect(events.count == 2)
    #expect(closed(events).count == 1)
    #expect(events.last == .utteranceEnded(heardSpeech: true))
}

@Test func customSilenceToStop() {
    var settings = FalaiSettings()
    settings.silenceToStop = 3
    let config = SegmenterConfig(settings: settings)
    let early = run([frames(1, 1), frames(1.6, 0)], config: config)
    #expect(!early.contains(.utteranceEnded(heardSpeech: true)))
    let late = run([frames(1, 1), frames(3.1, 0)], config: config)
    #expect(late.last == .utteranceEnded(heardSpeech: true))
}

@Test func holdToTalkNeverEndsOnSilence() {
    var settings = FalaiSettings()
    settings.mode = .holdToTalk
    let config = SegmenterConfig(settings: settings)
    #expect(config.silenceToStop == nil)
    #expect(config.silenceBeforeSpeech == nil)
    // 10 s de silêncio antes e depois da fala: nunca termina sozinho.
    var s = Segmenter(config: config)
    var events = s.feed(probabilities: frames(10, 0))
    events += s.feed(probabilities: frames(2, 1) + frames(0.6, 0) + frames(2, 1) + frames(10, 0))
    #expect(!events.contains { if case .utteranceEnded = $0 { true } else { false } })
    #expect(closed(events).count == 2) // pausas ainda fecham segmentos
    let end = s.finish()
    #expect(end.last == .utteranceEnded(heardSpeech: true))
}

@Test func modeOverrideWinsOverSettings() {
    let hold = SegmenterConfig(settings: FalaiSettings(), mode: .holdToTalk)
    #expect(hold.silenceToStop == nil)
    var settings = FalaiSettings()
    settings.mode = .holdToTalk
    let toggle = SegmenterConfig(settings: settings, mode: .toggleUntilSilence)
    #expect(toggle.silenceToStop == 1.5)
    #expect(toggle.silenceBeforeSpeech == 6)
}

@Test func nonFiniteLimitDoesNotTrap() {
    var config = SegmenterConfig(settings: FalaiSettings())
    config.silenceToStop = .infinity
    config.silenceBeforeSpeech = .nan
    let events = run([frames(7, 0), frames(1, 1), frames(5, 0)], config: config)
    #expect(!events.contains { if case .utteranceEnded = $0 { true } else { false } })
    #expect(closed(events).count == 1)
}
