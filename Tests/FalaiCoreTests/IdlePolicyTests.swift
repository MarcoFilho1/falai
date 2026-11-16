import Foundation
import Testing
@testable import FalaiCore

struct IdlePolicyTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func nilNeverUnloads() {
        let policy = IdlePolicy(unloadAfterMinutes: nil)
        #expect(policy.shouldUnload(lastUse: start, now: start.addingTimeInterval(24 * 3600), isBusy: false) == false)
    }

    @Test func unloadsAfter15Minutes() {
        let policy = IdlePolicy(unloadAfterMinutes: 15)
        #expect(policy.shouldUnload(lastUse: start, now: start.addingTimeInterval(14 * 60), isBusy: false) == false)
        #expect(policy.shouldUnload(lastUse: start, now: start.addingTimeInterval(15 * 60), isBusy: false) == true)
    }

    @Test func neverWhileBusy() {
        let policy = IdlePolicy(unloadAfterMinutes: 15)
        #expect(policy.shouldUnload(lastUse: start, now: start.addingTimeInterval(60 * 60), isBusy: true) == false)
    }

    @Test func zeroOrNegativeMinutesNeverUnload() {
        // Um valor inválido nunca descarrega a cada minuto: vale como "sempre carregado".
        for minutes in [0, -5] {
            let policy = IdlePolicy(unloadAfterMinutes: minutes)
            #expect(policy.shouldUnload(lastUse: start, now: start.addingTimeInterval(3600), isBusy: false) == false)
        }
    }
}
