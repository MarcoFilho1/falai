import Foundation
import Testing
@testable import FalaiCore

/// O modelo do LaunchAgent que vai no repositório (o mesmo que `instalar.sh` usa).
private let repoTemplateURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("scripts/dev.falai.plist.template")

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("falai-install-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func plist(_ data: Data) throws -> [String: Any] {
    try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
}

struct LoginItemTests {
    private func item(in dir: URL, template: String?) -> LoginItem {
        LoginItem(plistURL: dir.appendingPathComponent("LaunchAgents/dev.marcofilho.falai.plist"),
                  installedApp: dir.appendingPathComponent("Falai/Falai.app"),
                  logURL: dir.appendingPathComponent("Falai/falai.log"),
                  template: template)
    }

    @Test func repoTemplateRendersTheAgent() throws {
        let template = try String(contentsOf: repoTemplateURL, encoding: .utf8)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let login = item(in: dir, template: template)
        let dict = try plist(try login.plistContents())
        #expect(dict["Label"] as? String == "dev.marcofilho.falai")
        #expect(dict["Label"] as? String == LoginItem.label)
        #expect(dict["ProgramArguments"] as? [String] == [dir.path + "/Falai/Falai.app/Contents/MacOS/Falai"])
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect(dict["KeepAlive"] as? [String: Bool] == ["SuccessfulExit": false])
        #expect(dict["StandardErrorPath"] as? String == dir.path + "/Falai/falai.log")
        #expect(dict["StandardOutPath"] as? String == dir.path + "/Falai/falai.log")
        let text = String(decoding: try login.plistContents(), as: UTF8.self)
        #expect(!text.contains("__"))
    }

    @Test func renderEscapesXML() {
        let out = LoginItem.render(template: "<string>__EXECUTAVEL__</string><string>__LOG__</string>",
                                   executable: "/a & b/<x>", log: "/l")
        #expect(out == "<string>/a &amp; b/&lt;x&gt;</string><string>/l</string>")
    }

    @Test func enableWritesAndDisableRemoves() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let login = item(in: dir, template: try String(contentsOf: repoTemplateURL, encoding: .utf8))
        #expect(!login.isEnabled)
        try login.setEnabled(false) // sem plist: não quebra
        try login.setEnabled(true)  // cria a pasta LaunchAgents
        #expect(login.isEnabled)
        _ = try plist(try Data(contentsOf: login.plistURL))
        try login.setEnabled(true)  // de novo: idempotente
        #expect(login.isEnabled)
        try login.setEnabled(false)
        #expect(!login.isEnabled)
        #expect(!FileManager.default.fileExists(atPath: login.plistURL.path))
    }

    @Test func availableOnlyInTheInstalledAppWithTemplate() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let login = item(in: dir, template: "x")
        #expect(login.isAvailable(runningBundle: dir.appendingPathComponent("Falai/Falai.app")))
        #expect(login.isAvailable(runningBundle: dir.appendingPathComponent("Falai/./Falai.app/")))
        #expect(!login.isAvailable(runningBundle: dir.appendingPathComponent("build/Falai.app")))
        #expect(!item(in: dir, template: nil).isAvailable(runningBundle: dir.appendingPathComponent("Falai/Falai.app")))
    }

    @Test func enableWithoutTemplateThrows() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let login = item(in: dir, template: nil)
        #expect(throws: LoginItem.Failure.self) { try login.setEnabled(true) }
        #expect(!login.isEnabled)
    }

    @Test func standardPathsFollowOverrides() {
        let login = LoginItem.standard(bundle: .main, environment: ["FALAI_HOME": "/tmp/fh", "FALAI_LAUNCHAGENTS": "/tmp/la"])
        #expect(login.installedApp.path == "/tmp/fh/Falai.app")
        #expect(login.logURL.path == "/tmp/fh/falai.log")
        #expect(login.plistURL.path == "/tmp/la/dev.marcofilho.falai.plist")
        let real = LoginItem.standard(bundle: .main, environment: [:])
        #expect(real.installedApp.path.hasSuffix("/Library/Falai/Falai.app"))
        #expect(real.plistURL.path.hasSuffix("/Library/LaunchAgents/dev.marcofilho.falai.plist"))
    }
}

struct FirstRunPolicyTests {
    @Test func opensWhenModelMissingEvenIfPostponed() {
        #expect(FirstRunPolicy.shouldOpen(modelsReady: false, permissionsReady: true, postponed: true))
        #expect(FirstRunPolicy.shouldOpen(modelsReady: false, permissionsReady: false, postponed: true))
    }

    @Test func missingPermissionsRespectFazerDepois() {
        #expect(FirstRunPolicy.shouldOpen(modelsReady: true, permissionsReady: false, postponed: false))
        #expect(!FirstRunPolicy.shouldOpen(modelsReady: true, permissionsReady: false, postponed: true))
    }

    @Test func allReadyStaysClosed() {
        #expect(!FirstRunPolicy.shouldOpen(modelsReady: true, permissionsReady: true, postponed: false))
        #expect(!FirstRunPolicy.shouldOpen(modelsReady: true, permissionsReady: true, postponed: true))
    }

    @Test func postponedPersists() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pref = FirstRunPreference(defaults: defaults)
        #expect(!pref.postponed)
        pref.postponed = true
        #expect(FirstRunPreference(defaults: UserDefaults(suiteName: suite)!).postponed)
        pref.postponed = false
        #expect(!FirstRunPreference(defaults: UserDefaults(suiteName: suite)!).postponed)
    }
}

struct BusyFlagTests {
    @Test func setWritesPidAndClearRemoves() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sub/ocupado")
        let flag = BusyFlag(url: url, pid: 4242)
        flag.set(false) // sem arquivo: nada
        #expect(!FileManager.default.fileExists(atPath: url.path))
        flag.set(true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "4242\n")
        flag.set(true)
        flag.set(false)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// Roda `falai_ocupado` de `scripts/comum.sh` (a regra que o atualizar.sh usa) com o
    /// arquivo escrito pelo `BusyFlag`.
    private func scriptSaysBusy(supportDir: URL) throws -> Bool {
        let comum = repoTemplateURL.deletingLastPathComponent().appendingPathComponent("comum.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", "source \"$1\"; falai_ocupado", "zsh", comum.path]
        var env = ProcessInfo.processInfo.environment
        env["FALAI_SUPPORT_DIR"] = supportDir.path
        process.environment = env
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    @Test func scriptSeesFlagOnlyWithLivePid() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ocupado")
        #expect(try !scriptSaysBusy(supportDir: dir)) // sem arquivo
        let flag = BusyFlag(url: url, pid: getpid())
        flag.set(true)
        #expect(try scriptSaysBusy(supportDir: dir)) // PID vivo (este processo de teste)
        flag.set(false)
        #expect(try !scriptSaysBusy(supportDir: dir))
        try "999999\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(try !scriptSaysBusy(supportDir: dir)) // app caiu: arquivo velho não trava
        try "lixo".write(to: url, atomically: true, encoding: .utf8)
        #expect(try !scriptSaysBusy(supportDir: dir))
    }

    @Test func clearsStaleFlagFromCrashedRun() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ocupado")
        try "999999\n".write(to: url, atomically: true, encoding: .utf8)
        let flag = BusyFlag(url: url, pid: 1)
        flag.reset() // abertura do app: começa livre
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func pathIsInSupport() {
        #expect(Paths.busyFlag.lastPathComponent == "ocupado")
        #expect(Paths.busyFlag.deletingLastPathComponent() == Paths.support)
    }
}
