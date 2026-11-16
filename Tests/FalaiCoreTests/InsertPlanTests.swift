import Testing
@testable import FalaiCore

struct InsertPlanTests {
    @Test func planSecureInputCopiesOnly() {
        #expect(InsertPlan.decide(text: "oi", secureInput: true, accessibilityTrusted: true)
            == .copiedOnly(reason: "Copiado — entrada protegida ativa"))
    }
    @Test func planEmptySkips() {
        #expect(InsertPlan.decide(text: "", secureInput: false, accessibilityTrusted: true) == .skippedEmpty)
        #expect(InsertPlan.decide(text: "  \n", secureInput: true, accessibilityTrusted: false) == .skippedEmpty)
    }
    @Test func planNoAccessibilityCopiesOnly() {
        #expect(InsertPlan.decide(text: "oi", secureInput: false, accessibilityTrusted: false)
            == .copiedOnly(reason: "Copiado — libere Acessibilidade para colar sozinho"))
    }
    @Test func planNormalPastes() {
        #expect(InsertPlan.decide(text: "oi", secureInput: false, accessibilityTrusted: true) == .pasted)
    }

    @Test func secureInputWinsOverMissingAccessibility() {
        #expect(InsertPlan.decide(text: "senha?", secureInput: true, accessibilityTrusted: false)
                == .copiedOnly(reason: "Copiado — entrada protegida ativa"))
    }
}
