import Foundation

public enum InsertOutcome: Equatable {
    case pasted
    case copiedOnly(reason: String)
    case skippedEmpty
}

/// Decide, sem tocar no sistema, o que fazer com o texto final.
public enum InsertPlan {
    public static func decide(text: String, secureInput: Bool, accessibilityTrusted: Bool) -> InsertOutcome {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .skippedEmpty }
        if secureInput { return .copiedOnly(reason: "Copiado — entrada protegida ativa") }
        if !accessibilityTrusted {
            return .copiedOnly(reason: "Copiado — libere Acessibilidade para colar sozinho")
        }
        return .pasted
    }
}
