import Foundation

/// Quando descarregar o modelo parado: depois de `unloadAfterMinutes` sem uso, nunca no
/// meio de um ditado. `nil` (ou um valor ≤ 0) = sempre carregado.
public struct IdlePolicy: Equatable {
    public let unloadAfterMinutes: Int?

    public init(unloadAfterMinutes: Int?) {
        self.unloadAfterMinutes = unloadAfterMinutes
    }

    public func shouldUnload(lastUse: Date, now: Date, isBusy: Bool) -> Bool {
        guard !isBusy, let minutes = unloadAfterMinutes, minutes > 0 else { return false }
        return now.timeIntervalSince(lastUse) >= TimeInterval(minutes) * 60
    }
}
