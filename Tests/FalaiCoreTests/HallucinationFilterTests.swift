import Testing
@testable import FalaiCore

struct HallucinationFilterTests {
    @Test func dropsKnownPhrases() {
        #expect(HallucinationFilter.clean("Legendas pela comunidade Amara.org") == "")
        #expect(HallucinationFilter.clean(" Obrigado.") == "")
        #expect(HallucinationFilter.clean("Obrigado por assistir!") == "")
        #expect(HallucinationFilter.clean("[Música]") == "")
        #expect(HallucinationFilter.clean("(risos)") == "")
    }

    @Test func dropsCombinationsOfKnownPhrases() {
        #expect(HallucinationFilter.clean("Obrigado. Legendas pela comunidade Amara.org") == "")
        #expect(HallucinationFilter.clean("[MÚSICA] Obrigado por assistir!") == "")
        #expect(HallucinationFilter.clean("Thank you.") == "") // visto em silencio.wav sem o VAD
    }

    @Test func keepsRealSentences() {
        #expect(HallucinationFilter.clean("Obrigado, pode seguir com o plano.") == "Obrigado, pode seguir com o plano.")
        #expect(HallucinationFilter.clean("Pode seguir com o plano. Obrigado.") == "Pode seguir com o plano. Obrigado.")
    }

    @Test func dropsSubtitleCreditAfterRealSpeech() {
        #expect(HallucinationFilter.clean("Abre o PR. Legendas pela comunidade Amara.org") == "Abre o PR.")
    }

    @Test func collapsesRepeats() {
        #expect(HallucinationFilter.clean("Faz o merge. Faz o merge. Faz o merge. Faz o merge.") == "Faz o merge.")
        #expect(HallucinationFilter.clean("Abre o PR. Sim. Sim. Sim. E depois o merge.") == "Abre o PR. Sim. E depois o merge.")
    }

    @Test func keepsTwoRepeats() {
        #expect(HallucinationFilter.clean("Sim. Sim.") == "Sim. Sim.")
    }

    @Test func trimsWhitespace() {
        #expect(HallucinationFilter.clean("   Abre o PR no develop.  \n") == "Abre o PR no develop.")
        #expect(HallucinationFilter.clean("Abre   o PR.") == "Abre o PR.")
        #expect(HallucinationFilter.clean("   ") == "")
    }
}

@Test func segmentCleanKeepsLoneFillerForTheWholeDictationToDecide() {
    #expect(HallucinationFilter.cleanSegment("Obrigado.") == "Obrigado.")
    #expect(HallucinationFilter.cleanSegment("Pode mandar. Legendas pela comunidade Amara.org") == "Pode mandar.")
    #expect(HallucinationFilter.dropLoneFiller("Pode mandar. Obrigado.") == "Pode mandar. Obrigado.")
    #expect(HallucinationFilter.dropLoneFiller("Obrigado. Tchau.") == "")
}
