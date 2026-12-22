import Foundation
import Testing
@testable import FalaiCore

struct HistoryTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("falai-history-\(UUID().uuidString)")
            .appendingPathComponent("history.json")
    }

    @Test func addKeepsNewestFirst() {
        let history = History(file: tempFile(), limit: 20)
        history.add("primeiro")
        history.add("segundo")
        #expect(history.entries.map(\.text) == ["segundo", "primeiro"])
    }

    @Test func addIgnoresEmpty() {
        let history = History(file: tempFile(), limit: 20)
        history.add("")
        history.add("   \n ")
        #expect(history.entries.isEmpty)
    }

    @Test func limitIsRespected() {
        let history = History(file: tempFile(), limit: 20)
        for i in 1...25 { history.add("texto \(i)") }
        #expect(history.entries.count == 20)
        #expect(history.entries.first?.text == "texto 25")
        #expect(history.entries.last?.text == "texto 6")
    }

    @Test func persistsAcrossInstances() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = History(file: file, limit: 20)
        first.add("abre o PR")
        first.add("roda os testes")
        let second = History(file: file, limit: 20)
        #expect(second.entries.map(\.text) == ["roda os testes", "abre o PR"])
        #expect(second.entries == first.entries)
    }

    @Test func garbageFileStartsEmpty() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("não é json".utf8).write(to: file)
        let history = History(file: file, limit: 20)
        #expect(history.entries.isEmpty)
        history.add("novo")
        #expect(History(file: file, limit: 20).entries.map(\.text) == ["novo"])
    }
}

struct HistoryPermissionTests {
    @Test func historyFileIsPrivate() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("falai-history-\(UUID().uuidString)").appendingPathComponent("history.json")
        History(file: file, limit: 20).add("só meu")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}

struct AudioWatchdogTests {
    @Test func quietBeforeTimeout() {
        let dog = AudioWatchdog(timeout: 3, startedAt: 100)
        #expect(!dog.isStalled(at: 102.9))
    }

    @Test func stalledWhenNoAudioAtAll() {
        let dog = AudioWatchdog(timeout: 3, startedAt: 100)
        #expect(dog.isStalled(at: 103))
    }

    @Test func audioRestartsTheClock() {
        var dog = AudioWatchdog(timeout: 3, startedAt: 100)
        dog.audioArrived(at: 102)
        #expect(!dog.isStalled(at: 104.5))
        #expect(dog.isStalled(at: 105.1))
    }

    @Test func longerGraceBeforeFirstAudio() {
        // Microfone Bluetooth trocando de perfil demora para mandar o primeiro bloco.
        let dog = AudioWatchdog(timeout: 3, firstAudioTimeout: 5, startedAt: 100)
        #expect(!dog.isStalled(at: 104.9))
        #expect(dog.isStalled(at: 105))
    }

    @Test func shortTimeoutOnceAudioStarted() {
        var dog = AudioWatchdog(timeout: 3, firstAudioTimeout: 5, startedAt: 100)
        dog.audioArrived(at: 100.5)
        #expect(!dog.isStalled(at: 103.4))
        #expect(dog.isStalled(at: 103.5))
    }

    @Test func oldTimestampDoesNotRewind() {
        var dog = AudioWatchdog(timeout: 3, startedAt: 100)
        dog.audioArrived(at: 104)
        dog.audioArrived(at: 101)
        #expect(!dog.isStalled(at: 106.5))
    }
}
