import Darwin
import Foundation
import Testing
@testable import FalaiCore

/// Cliente de teste: socket não bloqueante, lido aos poucos (nunca prende o main actor,
/// onde o servidor roda).
@MainActor
final class TestClient {
    let fd: Int32
    private var inbox = Data()
    private(set) var messages: [ServiceMessage] = []
    private(set) var closedByServer = false

    init(_ path: URL) throws {
        fd = try UnixSocket.connect(path: path.path)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    func send(_ message: ClientMessage) { sendRaw(message.lineData) }

    /// Escreve numa fila serial de fundo: o servidor (no main actor) precisa ler para um
    /// envio grande caber no socket.
    func sendRaw(_ data: Data) {
        let fd = fd
        writer.async {
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n > 0 { offset += n } else if errno == EAGAIN { usleep(1_000) } else { return }
                }
            }
        }
    }

    private let writer = DispatchQueue(label: "falai.test-client")

    func close() {
        guard !isClosed else { return }
        isClosed = true
        let fd = fd
        writer.sync { _ = Darwin.close(fd) } // depois do que já estava na fila
    }

    private var isClosed = false

    /// Lê o que já chegou (sem esperar).
    func pump() {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                inbox.append(contentsOf: buffer[0..<n])
            } else {
                if n == 0 || (errno != EAGAIN && errno != EINTR) { closedByServer = true }
                break
            }
        }
        while let newline = inbox.firstIndex(of: 0x0A) {
            let line = inbox[inbox.startIndex..<newline]
            inbox.removeSubrange(inbox.startIndex...newline)
            if let message = try? ServiceMessage(line: Data(line)) { messages.append(message) }
        }
    }

    func wait(_ timeout: Duration = .seconds(20), until condition: (TestClient) -> Bool) async -> Bool {
        await waitUntil(timeout) {
            pump()
            return condition(self)
        }
    }

    var errors: [String] { messages.compactMap { if case .error(let m) = $0 { m } else { nil } } }
    var finals: [String] { messages.compactMap { if case .final(let t) = $0 { t } else { nil } } }
    var hasListening: Bool { messages.contains(.listening) }
}

/// Pasta curta em /tmp: o caminho de um socket Unix tem limite de 104 bytes.
private func shortTempDir() throws -> URL {
    let dir = URL(fileURLWithPath: "/tmp/falai-t-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private let noPreview: Duration = .seconds(3_600)

@MainActor
@Suite(.serialized)
final class SocketServerTests {
    private let dir: URL
    private var sessions: [DictationSession] = []
    private var servers: [SocketServer] = []
    private var clients: [TestClient] = []

    init() throws {
        dir = try shortTempDir()
    }

    private var socketURL: URL { dir.appendingPathComponent("f.sock") }

    /// Fala 2 s e silêncio 1,6 s em ritmo acelerado: prévias e um final em < 2 s de relógio.
    private func speakingSession() -> DictationSession {
        let script: [(speech: Bool, seconds: Double)] = [(true, 2), (false, 1.6)]
        return DictationSession(source: PacedSource(seconds: 6, interval: 0.03), detector: ScriptedDetector(script),
                                transcriber: RecordingTranscriber(), settings: .defaults,
                                previewInterval: .milliseconds(50))
    }

    /// Fala sem parar por 30 s de relógio: só termina com stop/cancel.
    private func endlessSession() -> DictationSession {
        DictationSession(source: RealTimeSource(seconds: 30), detector: ScriptedDetector([(true, 3_600)]),
                         transcriber: RecordingTranscriber(), settings: .defaults, previewInterval: noPreview)
    }

    private func makeServer(appBusy: @escaping @MainActor () -> Bool = { false },
                            session: @escaping @MainActor () throws -> DictationSession) throws -> SocketServer {
        let server = SocketServer(path: socketURL, makeSession: { [unowned self] _ in
            let s = try session()
            self.sessions.append(s)
            return s
        }, isAppBusy: appBusy)
        try server.start()
        servers.append(server)
        return server
    }

    private func client() throws -> TestClient {
        let c = try TestClient(socketURL)
        clients.append(c)
        return c
    }

    private func tearDown() {
        sessions.forEach { $0.cancel() }
        clients.forEach { $0.close() }
        servers.forEach { $0.stop() }
        // Aqui e não no deinit: as sessões guardadas nos servidores seguram a suíte.
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func startStreamsUntilFinal() async throws {
        defer { tearDown() }
        _ = try makeServer { self.speakingSession() }
        let c = try client()
        c.send(.start(mode: .toggleUntilSilence))
        #expect(await c.wait { !$0.finals.isEmpty })
        let kinds = c.messages.filter { if case .level = $0 { false } else { true } }
        #expect(kinds.first == .listening)
        let firstPartial = kinds.firstIndex { if case .partial = $0 { true } else { false } }
        let final = kinds.firstIndex { if case .final = $0 { true } else { false } }
        #expect(firstPartial != nil)
        if let firstPartial, let final { #expect(firstPartial < final) }
        #expect(kinds.last == .final("trecho 1"))
        #expect(c.messages.contains { if case .level = $0 { true } else { false } })
        #expect(sessions.first?.state == .idle)
    }

    @Test func secondClientGetsBusy() async throws {
        defer { tearDown() }
        let server = try makeServer { self.endlessSession() }
        let a = try client()
        a.send(.start(mode: nil))
        #expect(await a.wait { $0.hasListening })
        #expect(server.isBusy)
        let b = try client()
        b.send(.start(mode: nil))
        #expect(await b.wait { !$0.errors.isEmpty })
        #expect(b.errors == [ServiceErrorText.busy])
        #expect(sessions.count == 1)
        // A continua dono do microfone; o stop dele dá o final.
        a.send(.stop)
        #expect(await a.wait { !$0.finals.isEmpty })
        #expect(!server.isBusy)
    }

    @Test func appBusyRejects() async throws {
        defer { tearDown() }
        _ = try makeServer(appBusy: { true }) { self.endlessSession() }
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { !$0.errors.isEmpty })
        #expect(c.errors == [ServiceErrorText.busy])
        #expect(sessions.isEmpty)
    }

    @Test func disconnectCancels() async throws {
        defer { tearDown() }
        let server = try makeServer { self.endlessSession() }
        let a = try client()
        a.send(.start(mode: nil))
        #expect(await a.wait { $0.hasListening })
        let first = try #require(sessions.first)
        a.close()
        #expect(await waitUntil { first.state == .idle && !server.isBusy })
        let b = try client()
        b.send(.start(mode: nil))
        #expect(await b.wait { $0.hasListening })
        #expect(b.errors.isEmpty)
        b.send(.cancel)
        #expect(await waitUntil { !server.isBusy })
    }

    @Test func cancelEndsWithoutFinal() async throws {
        defer { tearDown() }
        let server = try makeServer { self.endlessSession() }
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { $0.hasListening })
        c.send(.cancel)
        #expect(await waitUntil { !server.isBusy })
        try await Task.sleep(for: .milliseconds(200))
        c.pump()
        #expect(c.finals.isEmpty)
        #expect(sessions.first?.state == .idle)
    }

    @Test func socketIsPrivate() throws {
        defer { tearDown() }
        _ = try makeServer { self.endlessSession() }
        let attributes = try FileManager.default.attributesOfItem(atPath: socketURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let dirAttributes = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect((dirAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    // MARK: - Robustez

    @Test func invalidLineKeepsConnection() async throws {
        defer { tearDown() }
        _ = try makeServer { self.speakingSession() }
        let c = try client()
        c.sendRaw(Data(#"{"type":"dance"}"#.utf8 + [0x0A]))
        c.sendRaw(Data([0xFF, 0xFE, 0x0A]))
        #expect(await c.wait { $0.errors.count == 2 })
        #expect(c.errors == [ServiceErrorText.invalidMessage, ServiceErrorText.invalidMessage])
        c.send(.start(mode: nil))
        #expect(await c.wait { !$0.finals.isEmpty })
    }

    @Test func messagesSplitAndJoinedAcrossReads() async throws {
        defer { tearDown() }
        let server = try makeServer { self.endlessSession() }
        let c = try client()
        // Meia mensagem, uma pausa e o resto junto com outra mensagem.
        let start = ClientMessage.start(mode: nil).lineData
        c.sendRaw(start.prefix(7))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!server.isBusy)
        c.sendRaw(start.dropFirst(7) + Data("\r\n".utf8)) // linha vazia e \r são ignorados
        #expect(await c.wait { $0.hasListening })
        c.sendRaw(ClientMessage.stop.lineData + Data(#"{"type":"cancel"}"#.utf8 + [0x0A]))
        #expect(await waitUntil { !server.isBusy })
        #expect(c.errors.isEmpty)
    }

    @Test func overlongLineClosesConnection() async throws {
        defer { tearDown() }
        let server = try makeServer { self.endlessSession() }
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { $0.hasListening })
        c.sendRaw(Data(repeating: 0x61, count: SocketServer.maxLineBytes + 10))
        #expect(await c.wait { $0.closedByServer })
        #expect(c.errors == [ServiceErrorText.lineTooLong])
        #expect(await waitUntil { !server.isBusy })
        #expect(sessions.first?.state == .idle)
    }

    @Test func overlongLineFromNonReaderCancelsPromptly() async throws {
        // Muitos `level` por segundo enchem o socket de um cliente que nunca lê: o aviso
        // de linha longa fica preso atrás deles, mas o microfone tem que fechar já.
        defer { tearDown() }
        let server = try makeServer {
            DictationSession(source: QuickSource(seconds: 3_000, blockSeconds: 0.05),
                             detector: ScriptedDetector([(true, 100_000)]), transcriber: RecordingTranscriber(),
                             settings: .defaults, previewInterval: noPreview)
        }
        let c = try client()
        c.send(.start(mode: .holdToTalk))
        #expect(await waitUntil { server.isBusy && self.sessions.first?.state == .listening })
        try await Task.sleep(for: .milliseconds(300)) // nunca chama pump(): não lê nada
        c.sendRaw(Data(repeating: 0x61, count: SocketServer.maxLineBytes + 10))
        #expect(await waitUntil(.milliseconds(800)) { !server.isBusy })
        #expect(sessions.first?.state == .idle)
    }

    @Test func silentClientDoesNotBlockOthers() async throws {
        defer { tearDown() }
        _ = try makeServer { self.speakingSession() }
        _ = try client() // conecta e não manda nada
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { !$0.finals.isEmpty })
    }

    @Test func failedSessionCreationReportsError() async throws {
        defer { tearDown() }
        let server = try makeServer { throw ServiceError(ServiceErrorText.noModel) }
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { !$0.errors.isEmpty })
        #expect(c.errors == [ServiceErrorText.noModel])
        #expect(!server.isBusy)
    }

    @Test func disconnectWhileStartingNeverStartsSession() async throws {
        defer { tearDown() }
        var release: CheckedContinuation<Void, Never>?
        var created: DictationSession?
        let server = SocketServer(path: socketURL, makeSession: { [unowned self] _ in
            // Como o pedido de permissão do microfone: demora, e o cliente some no meio.
            await withCheckedContinuation { release = $0 }
            let s = self.endlessSession()
            created = s
            return s
        }, isAppBusy: { false })
        try server.start()
        servers.append(server)
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await waitUntil { release != nil })
        #expect(server.isBusy) // começando já conta como ocupado
        let other = try client()
        other.send(.start(mode: nil))
        #expect(await other.wait { !$0.errors.isEmpty })
        #expect(other.errors == [ServiceErrorText.busy])
        c.close()
        try await Task.sleep(for: .milliseconds(100))
        release?.resume()
        #expect(await waitUntil { !server.isBusy })
        #expect(created?.state == .idle) // nunca começou: microfone nunca aberto
    }

    @Test func serverStopCancelsAndClosesClients() async throws {
        let server = try makeServer { self.endlessSession() }
        defer { tearDown() }
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { $0.hasListening })
        server.stop()
        #expect(await c.wait { $0.closedByServer })
        #expect(sessions.first?.state == .idle)
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        #expect(!server.isBusy)
    }

    @Test func staleSocketFileIsReplaced() async throws {
        defer { tearDown() }
        // Arquivo de socket de um Falaí que morreu: existe, mas ninguém escuta.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try UnixSocket.address(socketURL.path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0)
        Darwin.close(fd)
        #expect(FileManager.default.fileExists(atPath: socketURL.path))
        _ = try makeServer { self.speakingSession() }
        let c = try client()
        c.send(.start(mode: nil))
        #expect(await c.wait { !$0.finals.isEmpty })
    }

    @Test func secondServerRefusesLiveSocket() throws {
        defer { tearDown() }
        _ = try makeServer { self.endlessSession() }
        let other = SocketServer(path: socketURL, makeSession: { _ in self.endlessSession() }, isAppBusy: { false })
        #expect(throws: SocketServer.StartError.alreadyRunning) { try other.start() }
        // O primeiro continua atendendo.
        let probe = try UnixSocket.connect(path: socketURL.path)
        Darwin.close(probe)
    }

    @Test func lockHeldByAnotherInstanceRefuses() throws {
        defer { tearDown() }
        // Outro Falaí abrindo no mesmo instante: tem a trava, ainda sem socket.
        let lock = open(dir.appendingPathComponent("f.lock").path, O_RDWR | O_CREAT, 0o600)
        defer { Darwin.close(lock) }
        #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
        let server = SocketServer(path: socketURL, makeSession: { _ in self.endlessSession() }, isAppBusy: { false })
        #expect(throws: SocketServer.StartError.alreadyRunning) { try server.start() }
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    }

    @Test func lockIsReleasedOnStop() throws {
        defer { tearDown() }
        let first = try makeServer { self.endlessSession() }
        first.stop()
        _ = try makeServer { self.endlessSession() }
        let probe = try UnixSocket.connect(path: socketURL.path)
        Darwin.close(probe)
    }

    @Test func unreachableSocketIsNotDeleted() throws {
        defer { tearDown() }
        // Socket sem permissão para conectar (EACCES): não é sobra comprovada, não apaga.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try UnixSocket.address(socketURL.path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0)
        Darwin.close(fd)
        chmod(socketURL.path, 0)
        let server = SocketServer(path: socketURL, makeSession: { _ in self.endlessSession() }, isAppBusy: { false })
        #expect(throws: SocketServer.StartError.failed(.system("connect", EACCES))) { try server.start() }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))
        // A trava foi solta: depois de arrumar a permissão, a sobra é trocada.
        chmod(socketURL.path, 0o600)
        _ = try makeServer { self.endlessSession() }
    }

    @Test func holdToTalkStopGivesFinal() async throws {
        // Segurar para falar: o silêncio não encerra; o stop do cliente dá o final e libera o microfone.
        defer { tearDown() }
        let server = try makeServer { self.endlessSession() }
        let c = try client()
        c.send(.start(mode: .holdToTalk))
        #expect(await c.wait { $0.hasListening })
        c.send(.stop)
        #expect(await c.wait { !$0.finals.isEmpty })
        #expect(!server.isBusy)
    }
}
