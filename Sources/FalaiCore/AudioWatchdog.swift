import Foundation

/// Percebe uma fonte de áudio que parou de mandar amostras sem avisar erro.
/// Tempos em segundos de um relógio monotônico qualquer (o mesmo em todas as chamadas).
///
/// Antes do primeiro bloco a espera é maior (`firstAudioTimeout`): um microfone Bluetooth
/// trocando de perfil leva alguns segundos para começar. Depois, `timeout`.
public struct AudioWatchdog {
    public let timeout: TimeInterval
    public let firstAudioTimeout: TimeInterval
    private var lastAudio: TimeInterval
    private var heardAudio = false

    public init(timeout: TimeInterval = 3, firstAudioTimeout: TimeInterval? = nil, startedAt: TimeInterval) {
        self.timeout = timeout
        self.firstAudioTimeout = firstAudioTimeout ?? timeout
        lastAudio = startedAt
    }

    public mutating func audioArrived(at time: TimeInterval) {
        heardAudio = true
        lastAudio = max(lastAudio, time)
    }

    /// Verdadeiro se já passou o limite desde o início (sem áudio ainda) ou desde o último áudio.
    public func isStalled(at now: TimeInterval) -> Bool {
        now - lastAudio >= (heardAudio ? timeout : firstAudioTimeout)
    }
}
