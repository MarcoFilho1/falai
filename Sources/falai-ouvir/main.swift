// falai-ouvir: cliente de linha de comando do serviço de voz do Falaí (teste manual e
// referência do protocolo, docs/protocolo.md).
//
//   swift run falai-ouvir              # modo dos Ajustes do Falaí
//   swift run falai-ouvir --segurar    # só para com Enter (o silêncio não encerra)
//   swift run falai-ouvir --socket /caminho/falai.sock
//
// Prévia ao vivo na mesma linha, texto final numa linha nova (stdout). Enter = parar e
// transcrever; Ctrl+C = cancelar. Avisos e erros vão para o stderr.
// Saída: 0 com final, 1 com erro/recusa, 130 cancelado.
import Darwin
import FalaiCore
import Foundation

struct Arguments {
    var mode: DictationMode?
    var socket = Paths.socket.path

    init(_ args: [String]) {
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--segurar": mode = .holdToTalk
            case "--silencio": mode = .toggleUntilSilence
            case "--socket" where i + 1 < args.count:
                socket = (args[i + 1] as NSString).expandingTildeInPath
                i += 1
            case "-h", "--help":
                print("uso: falai-ouvir [--segurar | --silencio] [--socket caminho]")
                exit(0)
            default:
                FileHandle.standardError.write(Data("falai-ouvir: opção desconhecida \(args[i])\n".utf8))
                exit(2)
            }
            i += 1
        }
    }
}

final class Listener {
    private let fd: Int32
    private let isTTY = isatty(STDOUT_FILENO) == 1
    private var inbox = Data()
    private var listening = false
    private var showingPartial = false
    private var stopSent = false
    private var cancelling = false
    private var sources: [DispatchSourceProtocol] = []

    init(fd: Int32) { self.fd = fd }

    func run(mode: DictationMode?) {
        let socketSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        socketSource.setEventHandler { [unowned self] in self.readSocket() }
        socketSource.resume()

        // Enter → stop. Sem terminal (stdin fechado/EOF) a fonte some e só o silêncio encerra.
        let stdinSource = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        stdinSource.setEventHandler { [unowned self] in
            var buffer = [UInt8](repeating: 0, count: 256)
            let n = read(STDIN_FILENO, &buffer, buffer.count)
            if n <= 0 {
                stdinSource.cancel()
            } else if buffer[0..<n].contains(0x0A), !self.stopSent {
                self.stopSent = true
                self.send(.stop)
            }
        }
        stdinSource.resume()

        // Ctrl+C → cancel (o segundo Ctrl+C sai na hora).
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { [unowned self] in
            if self.cancelling { exit(130) }
            self.cancelling = true
            self.send(.cancel)
            self.endPartialLine()
            self.note("cancelado")
            // Dá tempo do cancel sair antes de fechar.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { exit(130) }
        }
        sigint.resume()
        sources = [socketSource, stdinSource, sigint]

        send(.start(mode: mode))
        dispatchMain()
    }

    private func send(_ message: ClientMessage) {
        let data = message.lineData
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    private func readSocket() {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        let n = read(fd, &buffer, buffer.count)
        guard n > 0 else {
            endPartialLine()
            note("o Falaí fechou a conexão")
            exit(1)
        }
        inbox.append(contentsOf: buffer[0..<n])
        while let newline = inbox.firstIndex(of: 0x0A) {
            let line = Data(inbox[inbox.startIndex..<newline])
            inbox.removeSubrange(inbox.startIndex...newline)
            guard let message = try? ServiceMessage(line: line) else {
                note("linha não entendida: \(String(decoding: line, as: UTF8.self))")
                continue
            }
            handle(message)
        }
    }

    private func handle(_ message: ServiceMessage) {
        guard !cancelling else { return }
        switch message {
        case .listening:
            listening = true
            note("ouvindo… (Enter termina, Ctrl+C cancela)")
        case .level:
            break
        case .partial(let text):
            out((isTTY ? "\r\u{1B}[2K" : "\r") + text)
            showingPartial = true
        case .final(let text):
            out((showingPartial && isTTY ? "\r\u{1B}[2K" : (showingPartial ? "\n" : "")) + text + "\n")
            showingPartial = false
            if text.isEmpty { note("(nada dito)") }
            exit(0)
        case .error(let reason):
            endPartialLine()
            note("erro: \(reason)")
            if !listening { exit(1) } // recusado antes de começar
        }
    }

    private func endPartialLine() {
        if showingPartial { out("\n") }
        showingPartial = false
    }

    private func out(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    private func note(_ text: String) {
        FileHandle.standardError.write(Data("falai-ouvir: \(text)\n".utf8))
    }
}

let arguments = Arguments(CommandLine.arguments)
let fd: Int32
do {
    fd = try UnixSocket.connect(path: arguments.socket)
} catch {
    FileHandle.standardError.write(Data("falai-ouvir: o Falaí não está aberto (\(arguments.socket): \(error.localizedDescription))\n".utf8))
    exit(1)
}
Listener(fd: fd).run(mode: arguments.mode)
