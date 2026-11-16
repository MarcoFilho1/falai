import Darwin
import Foundation

/// "Abrir no login": o LaunchAgent do Falaí em `~/Library/LaunchAgents`.
///
/// O estado real é o arquivo existir: o launchd lê a pasta a cada login. O app só grava ou
/// apaga o plist, sem `launchctl`: `bootstrap` com `RunAtLoad` abriria um segundo Falaí
/// agora, e `bootout` mataria este (o próprio job). Quem carrega na hora é `instalar.sh`.
///
/// O conteúdo vem do mesmo modelo que `instalar.sh` usa (`scripts/dev.falai.plist.template`,
/// copiado para `Falai.app/Contents/Resources` pelo `build-app.sh`).
public struct LoginItem {
    public static let label = "dev.marcofilho.falai"

    public enum Failure: LocalizedError {
        case noTemplate
        case invalidPlist

        public var errorDescription: String? {
            switch self {
            case .noTemplate: "Este Falaí não tem o modelo do item de login (rode scripts/instalar.sh)"
            case .invalidPlist: "O item de login gerado não é um plist válido"
            }
        }
    }

    public let plistURL: URL
    public let installedApp: URL
    public let logURL: URL
    /// Conteúdo de `dev.falai.plist.template` (nil num build de desenvolvimento sem ele).
    public let template: String?

    public init(plistURL: URL, installedApp: URL, logURL: URL, template: String?) {
        self.plistURL = plistURL
        self.installedApp = installedApp
        self.logURL = logURL
        self.template = template
    }

    /// Caminhos padrão; `FALAI_HOME` (`~/Library/Falai`) e `FALAI_LAUNCHAGENTS`
    /// (`~/Library/LaunchAgents`) sobrescrevem, como nos scripts.
    public static func standard(bundle: Bundle = .main,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> LoginItem {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        func dir(_ key: String, _ fallback: String) -> URL {
            if let value = environment[key], !value.isEmpty { return URL(fileURLWithPath: value, isDirectory: true) }
            return home.appendingPathComponent(fallback, isDirectory: true)
        }
        let falaiHome = dir("FALAI_HOME", "Library/Falai")
        let agents = dir("FALAI_LAUNCHAGENTS", "Library/LaunchAgents")
        let template = bundle.url(forResource: "dev.falai.plist", withExtension: "template")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return LoginItem(plistURL: agents.appendingPathComponent("\(label).plist"),
                         installedApp: falaiHome.appendingPathComponent("Falai.app", isDirectory: true),
                         logURL: falaiHome.appendingPathComponent("falai.log"),
                         template: template)
    }

    public var executable: URL { installedApp.appendingPathComponent("Contents/MacOS/Falai") }

    public var isEnabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Só o app instalado (`~/Library/Falai/Falai.app`) liga o login: um build de
    /// desenvolvimento apontaria o login para um app que não é ele.
    public func isAvailable(runningBundle: URL) -> Bool {
        template != nil && Self.canonical(runningBundle) == Self.canonical(installedApp)
    }

    public func plistContents() throws -> Data {
        guard let template else { throw Failure.noTemplate }
        let data = Data(Self.render(template: template, executable: executable.path, log: logURL.path).utf8)
        guard (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
            throw Failure.invalidPlist
        }
        return data
    }

    public func setEnabled(_ enabled: Bool) throws {
        let fm = FileManager.default
        if enabled {
            let data = try plistContents()
            try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: plistURL, options: .atomic)
        } else if fm.fileExists(atPath: plistURL.path) {
            try fm.removeItem(at: plistURL)
        }
    }

    /// Troca `__EXECUTAVEL__` e `__LOG__` (com escape de XML), como o `instalar.sh`.
    public static func render(template: String, executable: String, log: String) -> String {
        template
            .replacingOccurrences(of: "__EXECUTAVEL__", with: xmlEscaped(executable))
            .replacingOccurrences(of: "__LOG__", with: xmlEscaped(log))
    }

    private static func xmlEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func canonical(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// Quando a primeira execução abre sozinha na abertura do app.
public enum FirstRunPolicy {
    /// Sem modelo o Falaí não dita: abre sempre. Sem permissões, abre até o usuário
    /// escolher "Fazer depois" (ou fechar a janela); o menu continua oferecendo a janela.
    public static func shouldOpen(modelsReady: Bool, permissionsReady: Bool, postponed: Bool) -> Bool {
        !modelsReady || (!permissionsReady && !postponed)
    }
}

/// "Fazer depois" da primeira execução, guardado entre aberturas.
public final class FirstRunPreference {
    private static let key = "falai.primeiraExecucaoAdiada"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var postponed: Bool {
        get { defaults.bool(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// Arquivo `ocupado` em Application Support enquanto há ditado ou cliente do socket.
/// Contém o PID do app; `atualizar.sh`/`instalar.sh` se recusam a reiniciar o Falaí se o
/// arquivo existe e o processo está vivo (um arquivo velho de um app que caiu não trava).
/// Fica fora do protocolo do socket de propósito: perguntar com `start` ligaria o microfone.
public final class BusyFlag {
    public let url: URL
    private let pid: Int32
    public private(set) var isSet = false

    public init(url: URL = Paths.busyFlag, pid: Int32 = getpid()) {
        self.url = url
        self.pid = pid
    }

    /// Abertura do app: começa livre (apaga o que sobrou de uma execução que caiu).
    public func reset() {
        try? FileManager.default.removeItem(at: url)
        isSet = false
    }

    public func set(_ busy: Bool) {
        guard busy != isSet else { return }
        isSet = busy
        if busy {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("\(pid)\n".utf8).write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// A mesma regra dos scripts: arquivo com um PID vivo.
    public static func isActive(at url: URL = Paths.busyFlag,
                                isAlive: (Int32) -> Bool = { kill($0, 0) == 0 }) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return false }
        return isAlive(pid)
    }
}
