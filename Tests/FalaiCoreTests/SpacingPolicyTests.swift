import Foundation
import Testing
@testable import FalaiCore

struct SpacingPolicyTests {
    let app = AppIdentity(pid: 10, bundleID: "com.apple.Notes")
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func policy(after text: String = "frase um.", enter: Bool = false) -> SpacingPolicy {
        var p = SpacingPolicy()
        p.record(text: text, app: app, now: t0, pressedEnter: enter)
        return p
    }

    @Test func nothingBeforeFirstInsert() {
        #expect(SpacingPolicy().prefix(for: "oi", app: app, now: t0) == "")
    }
    @Test func sameAppWithinWindowAddsSpace() {
        #expect(policy().prefix(for: "Frase dois.", app: app, now: t0 + 5) == " ")
        #expect(policy().prefix(for: "Frase dois.", app: app, now: t0 + 119) == " ")
    }
    @Test func afterWindowNoSpace() {
        #expect(policy().prefix(for: "Frase dois.", app: app, now: t0 + 121) == "")
    }
    @Test func differentAppNoSpace() {
        let other = AppIdentity(pid: 11, bundleID: "com.apple.Notes")
        let otherBundle = AppIdentity(pid: 10, bundleID: "com.apple.TextEdit")
        #expect(policy().prefix(for: "oi", app: other, now: t0 + 1) == "")
        #expect(policy().prefix(for: "oi", app: otherBundle, now: t0 + 1) == "")
    }
    @Test func previousEndedWithSpaceOrNewline() {
        #expect(policy(after: "oi ").prefix(for: "dois", app: app, now: t0 + 1) == "")
        #expect(policy(after: "oi\n").prefix(for: "dois", app: app, now: t0 + 1) == "")
    }
    @Test func attachingPunctuationOrWhitespaceNoSpace() {
        for s in [",", ".", "?", "!", ";", ":", ")", "…", "»", "”", "]", " x", "\nx"] {
            #expect(policy().prefix(for: s + "a", app: app, now: t0 + 1) == "")
        }
    }
    @Test func afterCopiedOnlyNoSpace() {
        var p = policy()
        p.reset() // o inserter reseta quando a colagem não acontece
        #expect(p.prefix(for: "oi", app: app, now: t0 + 1) == "")
    }
    @Test func afterPressEnterNoSpace() {
        #expect(policy(enter: true).prefix(for: "oi", app: app, now: t0 + 1) == "")
    }
    @Test func resetClears() {
        var p = policy()
        p.reset()
        #expect(p.prefix(for: "oi", app: app, now: t0 + 1) == "")
    }
    @Test func noFrontmostAppNoSpaceAndNothingRecorded() {
        #expect(policy().prefix(for: "oi", app: nil, now: t0 + 1) == "")
        var p = policy()
        p.record(text: "x.", app: nil, now: t0 + 2, pressedEnter: false)
        #expect(p.prefix(for: "oi", app: app, now: t0 + 3) == "")
    }
}
