import Foundation

// Protocolo do serviço de voz (socket Unix local). Uma mensagem JSON por linha (`\n`),
// UTF-8, campo `type` primeiro. Descrição completa em docs/protocolo.md.

/// Cliente → Falaí.
public enum ClientMessage: Codable, Equatable {
    /// Começa a ouvir. `mode` nil = o modo dos Ajustes do Falaí.
    case start(mode: DictationMode?)
    /// Para de ouvir; o que já foi dito ainda vira `final`.
    case stop
    /// Para e descarta tudo, sem `final`.
    case cancel

    private enum CodingKeys: String, CodingKey { case type, mode }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "start": self = .start(mode: try c.decodeIfPresent(DictationMode.self, forKey: .mode))
        case "stop": self = .stop
        case "cancel": self = .cancel
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "tipo desconhecido: \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .start(let mode):
            try c.encode("start", forKey: .type)
            try c.encodeIfPresent(mode, forKey: .mode)
        case .stop: try c.encode("stop", forKey: .type)
        case .cancel: try c.encode("cancel", forKey: .type)
        }
    }

    /// Decodifica uma linha (sem o `\n`). Lança erro em JSON inválido, UTF-8 inválido ou `type` desconhecido.
    public init(line: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: line)
    }

    /// JSON com `type` primeiro, sem `\n`.
    public var jsonLine: String {
        switch self {
        case .start(let mode?): JSONLine.object(type: "start", ("mode", JSONLine.string(mode.rawValue)))
        case .start(nil): JSONLine.object(type: "start")
        case .stop: JSONLine.object(type: "stop")
        case .cancel: JSONLine.object(type: "cancel")
        }
    }

    /// `jsonLine` + `\n`, pronto para escrever no socket.
    public var lineData: Data { Data((jsonLine + "\n").utf8) }
}

/// Falaí → cliente.
public enum ServiceMessage: Codable, Equatable {
    /// O microfone abriu.
    case listening
    /// Volume 0…1 (para animação), até 20 por segundo.
    case level(Float)
    /// Texto ao vivo (substitui o anterior inteiro).
    case partial(String)
    /// Texto final; encerra a sessão. Vazio se nada foi dito.
    case final(String)
    /// Motivo legível em pt-BR. Antes de `listening`: o `start` foi recusado. Depois:
    /// aviso; a sessão continua e o `final` ainda vem.
    case error(String)

    private enum CodingKeys: String, CodingKey { case type, value, text, message }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "listening": self = .listening
        case "level": self = .level(try c.decode(Float.self, forKey: .value))
        case "partial": self = .partial(try c.decode(String.self, forKey: .text))
        case "final": self = .final(try c.decode(String.self, forKey: .text))
        case "error": self = .error(try c.decode(String.self, forKey: .message))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "tipo desconhecido: \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .listening:
            try c.encode("listening", forKey: .type)
        case .level(let value):
            try c.encode("level", forKey: .type)
            try c.encode(value.isFinite ? value : 0, forKey: .value)
        case .partial(let text):
            try c.encode("partial", forKey: .type)
            try c.encode(text, forKey: .text)
        case .final(let text):
            try c.encode("final", forKey: .type)
            try c.encode(text, forKey: .text)
        case .error(let message):
            try c.encode("error", forKey: .type)
            try c.encode(message, forKey: .message)
        }
    }

    public init(line: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: line)
    }

    public var jsonLine: String {
        switch self {
        case .listening: JSONLine.object(type: "listening")
        case .level(let value): JSONLine.object(type: "level", ("value", JSONLine.number(value)))
        case .partial(let text): JSONLine.object(type: "partial", ("text", JSONLine.string(text)))
        case .final(let text): JSONLine.object(type: "final", ("text", JSONLine.string(text)))
        case .error(let message): JSONLine.object(type: "error", ("message", JSONLine.string(message)))
        }
    }

    public var lineData: Data { Data((jsonLine + "\n").utf8) }
}

/// Textos fixos de `ServiceMessage.error` (clientes podem comparar com eles).
public enum ServiceErrorText {
    /// Outro cliente, ou o ditado do próprio Falaí, está usando o microfone.
    public static let busy = "ocupado"
    public static let noMicrophone = "sem permissão de microfone"
    public static let noModel = "modelo não instalado"
    /// Linha que não é JSON, não é UTF-8 ou tem `type` desconhecido. A conexão continua.
    public static let invalidMessage = "mensagem inválida"
    /// Linha maior que `SocketServer.maxLineBytes`. A conexão é fechada.
    public static let lineTooLong = "mensagem muito longa"
    /// O microfone parou de mandar áudio no meio; o `final` vem com o que já foi dito.
    public static let microphoneStalled = "o microfone parou de mandar áudio"
}

/// Erro com o texto exato que vai para o cliente em `error`.
public struct ServiceError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// JSON de uma linha com ordem de campos fixa (`type` primeiro), para o texto no fio
/// ser previsível e igual ao da documentação.
private enum JSONLine {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }()

    static func object(type: String, _ fields: (String, String)...) -> String {
        let parts = [("type", string(type))] + fields
        return "{" + parts.map { "\(string($0.0)):\($0.1)" }.joined(separator: ",") + "}"
    }

    static func string(_ value: String) -> String {
        // Um String sempre codifica; `\n` e aspas viram escapes, então a linha fica uma só.
        (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    static func number(_ value: Float) -> String {
        let finite = value.isFinite ? value : 0
        return (try? encoder.encode(finite)).flatMap { String(data: $0, encoding: .utf8) } ?? "0"
    }
}
