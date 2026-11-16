import Foundation

/// Percebe uma fonte de áudio que parou de mandar amostras sem avisar erro.
/// Tempos em segundos de um relógio monotônico qualquer (o mesmo em todas as chamadas).
public struct AudioWatchdog {
    public let timeout: TimeInterval
    private var lastAudio: TimeInterval

    public init(timeout: TimeInterval = 3, startedAt: TimeInterval) {
        self.timeout = timeout
        lastAudio = startedAt
    }

    public mutating func audioArrived(at time: TimeInterval) {
        lastAudio = max(lastAudio, time)
    }

    /// Verdadeiro se já passou `timeout` desde o início ou desde o último áudio.
    public func isStalled(at now: TimeInterval) -> Bool {
        now - lastAudio >= timeout
    }
}
