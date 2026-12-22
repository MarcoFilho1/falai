import Foundation

public enum Paths {
    /// `~/Library/Application Support/Falai/`; `FALAI_SUPPORT_DIR` sobrescreve (testes).
    public static var support: URL {
        if let override = ProcessInfo.processInfo.environment["FALAI_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Falai", isDirectory: true)
    }
    public static var models: URL { support.appendingPathComponent("models", isDirectory: true) }
    public static var socket: URL { support.appendingPathComponent("falai.sock") }
    public static var history: URL { support.appendingPathComponent("history.json") }
    /// Existe enquanto há ditado ou cliente do socket (`BusyFlag`; lido pelo `atualizar.sh`).
    public static var busyFlag: URL { support.appendingPathComponent("ocupado") }
}
