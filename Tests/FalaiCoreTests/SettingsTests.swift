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
        #expect(s.unloadAfterMinutes == 15)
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
}
