import Foundation
import Testing
@testable import FalaiCore

struct ServiceProtocolTests {
    private func roundTrip<T: Codable & Equatable>(_ value: T, _ json: String, line: (T) -> String,
                                                   decode: (Data) throws -> T) throws {
        #expect(line(value) == json)
        #expect(try decode(Data(json.utf8)) == value)
        // O Codable comum (qualquer ordem de chaves) também volta igual.
        let encoded = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(T.self, from: encoded) == value)
    }

    @Test(arguments: [
        (ClientMessage.start(mode: .toggleUntilSilence), #"{"type":"start","mode":"toggleUntilSilence"}"#),
        (ClientMessage.start(mode: .holdToTalk), #"{"type":"start","mode":"holdToTalk"}"#),
        (ClientMessage.start(mode: nil), #"{"type":"start"}"#),
        (ClientMessage.stop, #"{"type":"stop"}"#),
        (ClientMessage.cancel, #"{"type":"cancel"}"#),
    ])
    func clientMessagesEncodeExactly(_ message: ClientMessage, _ json: String) throws {
        try roundTrip(message, json, line: \.jsonLine, decode: ClientMessage.init(line:))
    }

    @Test(arguments: [
        (ServiceMessage.listening, #"{"type":"listening"}"#),
        (ServiceMessage.level(0.4), #"{"type":"level","value":0.4}"#),
        (ServiceMessage.partial("quanto eu gastei"), #"{"type":"partial","text":"quanto eu gastei"}"#),
        (ServiceMessage.final("No iFood, 3/10 \"ok\"."), #"{"type":"final","text":"No iFood, 3/10 \"ok\"."}"#),
        (ServiceMessage.final(""), #"{"type":"final","text":""}"#),
        (ServiceMessage.error("ocupado"), #"{"type":"error","message":"ocupado"}"#),
    ])
    func serviceMessagesEncodeExactly(_ message: ServiceMessage, _ json: String) throws {
        try roundTrip(message, json, line: \.jsonLine, decode: ServiceMessage.init(line:))
    }

    @Test func lineDataEndsWithNewline() {
        #expect(ClientMessage.stop.lineData == Data(#"{"type":"stop"}"#.utf8 + [0x0A]))
        #expect(ServiceMessage.listening.lineData.last == 0x0A)
    }

    @Test func textWithNewlineStaysOnOneLine() throws {
        let message = ServiceMessage.final("linha 1\nlinha 2")
        #expect(!message.jsonLine.contains("\n"))
        #expect(try ServiceMessage(line: Data(message.jsonLine.utf8)) == message)
    }

    @Test func levelNeverEncodesNaN() {
        #expect(ServiceMessage.level(.nan).jsonLine == #"{"type":"level","value":0}"#)
    }

    @Test(arguments: [
        #"{"type":"dance"}"#,
        #"{"type":"start","mode":"forever"}"#,
        #"{"mode":"holdToTalk"}"#,
        #"not json"#,
        #"[]"#,
    ])
    func invalidClientLinesThrow(_ json: String) {
        #expect(throws: (any Error).self) { try ClientMessage(line: Data(json.utf8)) }
    }

    @Test func invalidUTF8Throws() {
        #expect(throws: (any Error).self) { try ClientMessage(line: Data([0x7B, 0xFF, 0xFE, 0x7D])) }
    }

    @Test func unknownExtraKeysAreIgnored() throws {
        // Espaço para opções futuras (idioma, por exemplo) sem quebrar clientes antigos.
        #expect(try ClientMessage(line: Data(#"{"type":"start","language":"pt"}"#.utf8)) == .start(mode: nil))
    }

    @Test func fixedErrorTexts() {
        #expect(ServiceErrorText.busy == "ocupado")
        #expect(ServiceErrorText.noMicrophone == "sem permissão de microfone")
        #expect(ServiceErrorText.noModel == "modelo não instalado")
        #expect(ServiceErrorText.invalidMessage == "mensagem inválida")
    }
}
