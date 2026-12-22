import Foundation
import Testing
@testable import FalaiCore

struct SettingsTests {
    @Test func defaultsMatchSpec() {
        let s = FalaiSettings.defaults
        #expect(s.mode == .toggleUntilSilence)
        #expect(s.silenceToStop == 1.5)
        #expect(s.silenceBeforeSpeech == 6)
        #expect(s.pressEnter == false)
        #expect(s.model == .turbo)
        #expect(s.unloadAfterMinutes == 5)
        #expect(s.historySize == 20)
        #expect(s.vocabulary.first == "PoupAI")
    }

    @Test func storeRoundTrip() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        #expect(store.settings == FalaiSettings.defaults)
        store.settings.pressEnter = true
        let other = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        #expect(other.settings.pressEnter == true)
    }

    @Test func storeSurvivesGarbage() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("isso não é json".utf8), forKey: "falai.settings")
        #expect(SettingsStore(defaults: defaults).settings == FalaiSettings.defaults)
        defaults.set("lixo", forKey: "falai.settings")
        #expect(SettingsStore(defaults: defaults).settings == FalaiSettings.defaults)
    }

    // MARK: - Limites

    @Test func silenceToStopIsClamped() {
        var s = FalaiSettings.defaults
        s.silenceToStop = 0.3
        #expect(s.validated().silenceToStop == 0.8)
        s.silenceToStop = 9
        #expect(s.validated().silenceToStop == 4)
        s.silenceToStop = 2.2
        #expect(s.validated().silenceToStop == 2.2)
    }

    @Test func nonPositiveOrNaNLimitsFallBackToDefaults() {
        var s = FalaiSettings.defaults
        s.silenceToStop = 0
        s.silenceBeforeSpeech = -1
        s.historySize = 0
        s.unloadAfterMinutes = 0
        let v = s.validated()
        #expect(v.silenceToStop == FalaiSettings.defaults.silenceToStop)
        #expect(v.silenceBeforeSpeech == FalaiSettings.defaults.silenceBeforeSpeech)
        #expect(v.historySize == FalaiSettings.defaults.historySize)
        #expect(v.unloadAfterMinutes == FalaiSettings.defaults.unloadAfterMinutes)
        s.silenceToStop = .nan
        #expect(s.validated().silenceToStop == FalaiSettings.defaults.silenceToStop)
    }

    @Test func vocabularyIsTrimmedAndDeduplicated() {
        var s = FalaiSettings.defaults
        s.vocabulary = ["  PoupAI ", "", "PoupAI", "Pix", "   "]
        #expect(s.validated().vocabulary == ["PoupAI", "Pix"])
    }

    @Test func storeValidatesWhenLoading() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var bad = FalaiSettings.defaults
        bad.silenceToStop = 0
        defaults.set(try JSONEncoder().encode(bad), forKey: "falai.settings")
        #expect(SettingsStore(defaults: defaults).settings.silenceToStop == 1.5)
    }

    // MARK: - Compatibilidade com ajustes salvos

    @Test func oldJSONMissingFieldsKeepsTheRest() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Só alguns campos (como um ajuste salvo por uma versão antiga ou futura).
        let json = #"{"vocabulary":["Falaí","Pix"],"pressEnter":true,"campoNovo":42}"#
        defaults.set(Data(json.utf8), forKey: "falai.settings")
        let s = SettingsStore(defaults: defaults).settings
        #expect(s.vocabulary == ["Falaí", "Pix"])
        #expect(s.pressEnter == true)
        #expect(s.model == .turbo)
        #expect(s.silenceToStop == 1.5)
        #expect(s.unloadAfterMinutes == 5) // ausente = padrão, não "sempre carregado"
    }

    @Test func alwaysLoadedSurvivesRoundTrip() throws {
        var s = FalaiSettings.defaults
        s.unloadAfterMinutes = nil
        let decoded = try JSONDecoder().decode(FalaiSettings.self, from: JSONEncoder().encode(s))
        #expect(decoded.unloadAfterMinutes == nil)
        #expect(decoded == s)
    }

    @Test func unknownEnumValueKeepsTheRest() throws {
        let json = #"{"vocabulary":["Pix"],"model":"ggml-tiny.bin","mode":"outro"}"#
        let s = try JSONDecoder().decode(FalaiSettings.self, from: Data(json.utf8))
        #expect(s.vocabulary == ["Pix"])
        #expect(s.model == .turbo)
        #expect(s.mode == .toggleUntilSilence)
    }
}

struct HotKeyRulesTests {
    private let control: UInt32 = 0x1000, option: UInt32 = 0x0800, command: UInt32 = 0x0100, shift: UInt32 = 0x0200

    @Test func defaultIsAccepted() {
        #expect(HotKeySpec.default.problem == nil)
    }

    @Test func poupAIShortcutsAreRefused() {
        #expect(HotKeySpec(keyCode: 49, carbonModifiers: control | option).problem == .usedByPoupAI) // ⌃⌥Espaço
        #expect(HotKeySpec(keyCode: 9, carbonModifiers: control | option).problem == .usedByPoupAI)  // ⌃⌥V
        // Com outro modificador a mais já é outra combinação.
        #expect(HotKeySpec(keyCode: 9, carbonModifiers: control | option | command).problem == nil)
    }

    @Test func needsCommandOptionOrControl() {
        #expect(HotKeySpec(keyCode: 2, carbonModifiers: 0).problem == .needsModifier)
        #expect(HotKeySpec(keyCode: 2, carbonModifiers: shift).problem == .needsModifier)
        #expect(HotKeySpec(keyCode: 2, carbonModifiers: command | option | shift).problem == nil)
    }

    @Test func messagesInPortuguese() {
        #expect(HotKeyProblem.usedByPoupAI.message.contains("já usado pelo PoupAI"))
    }
}

struct CommandOnlyHotKeyTests {
    @Test func plainCommandCombosAreRefused() {
        // ⌘W, ⌘Q, ⌘V, ⌘⇧Z… são dos apps e do sistema.
        for key: UInt32 in [13, 12, 9, 8, 7, 6, 0, 48, 49] {
            #expect(HotKeySpec(keyCode: key, carbonModifiers: HotKeySpec.command).problem == .commandOnly)
        }
        #expect(HotKeySpec(keyCode: 6, carbonModifiers: HotKeySpec.command | HotKeySpec.shift).problem == .commandOnly)
        #expect(HotKeySpec(keyCode: 2, carbonModifiers: HotKeySpec.command | HotKeySpec.option).problem == nil)
        #expect(HotKeySpec(keyCode: 2, carbonModifiers: HotKeySpec.command | HotKeySpec.control).problem == nil)
    }
}

@Suite struct EconomyDefaultsTests {
    @Test func previewEveryOneAndAHalfSeconds() {
        #expect(DictationSession.defaultPreviewInterval == .milliseconds(1500))
    }

    @Test func unloadAfterFiveMinutesByDefault() {
        #expect(FalaiSettings.defaults.unloadAfterMinutes == 5)
    }
}
