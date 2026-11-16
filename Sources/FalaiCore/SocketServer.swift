import Darwin
import Foundation

/// Apoio a sockets Unix (servidor, `falai-ouvir` e testes).
public enum UnixSocket {
    public enum Failure: Error, Equatable, LocalizedError {
        case pathTooLong(String)
        case system(String, Int32)

        public var errorDescription: String? {
            switch self {
            case .pathTooLong(let path): "caminho do socket longo demais: \(path)"
            case .system(let call, let code): "\(call): \(String(cString: strerror(code)))"
            }
        }
    }

    /// `sockaddr_un` do caminho (limite de 103 bytes + nulo).
    public static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw Failure.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    /// Conecta (bloqueante; num socket Unix responde na hora). Devolve o descritor.
    public static func connect(path: String) throws -> Int32 {
        var address = try address(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.system("socket", errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw Failure.system("connect", code)
        }
        return fd
    }
}

/// Serviço de voz para outros apps do Mac: socket Unix local (0600, pasta 0700), uma
/// mensagem JSON por linha (`ServiceProtocol.swift`, docs/protocolo.md).
///
/// - Vários clientes podem estar conectados; só um por vez tem sessão (começando ou
///   ouvindo). `start` de outro, ou com o ditado do próprio app ativo, → `error("ocupado")`.
/// - Cliente que desconecta, manda linha longa demais ou some no meio do `start`:
///   a sessão é cancelada (ou nunca começa) e o microfone fica livre.
/// - Tudo roda no main actor; a leitura e a escrita usam `DispatchSource` na fila
///   principal, com sockets não bloqueantes (um cliente lento nunca trava o app).
@MainActor
public final class SocketServer {
    public enum StartError: Error, Equatable, LocalizedError {
        /// Outro Falaí já atende nesse socket.
        case alreadyRunning
        /// Já existe algo nesse caminho que não é um socket (não apagamos).
        case notASocket
        case failed(UnixSocket.Failure)

        public var errorDescription: String? {
            switch self {
            case .alreadyRunning: "outro Falaí já está atendendo no socket"
            case .notASocket: "o caminho do socket já existe e não é um socket"
            case .failed(let failure): failure.errorDescription
            }
        }
    }

    /// Maior linha aceita de um cliente; acima disso → `error` e a conexão fecha.
    public static let maxLineBytes = 64 * 1024
    /// Cliente que não lê: acima disso de saída pendente a conexão fecha.
    static let maxPendingOutput = 1 << 20

    private let path: URL
    private let makeSession: @MainActor (DictationMode?) async throws -> DictationSession
    private let isAppBusy: @MainActor () -> Bool
    private let stallTimeout: TimeInterval

    /// Uma sessão de cliente começou (`true`) ou acabou (`false`).
    public var onBusyChanged: ((Bool) -> Void)?
    /// Diagnóstico (QA).
    public var log: ((String) -> Void)?

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var acceptSuspended = false
    /// `flock` exclusivo em `<socket>.lock` enquanto o servidor vive: dois Falaís abertos
    /// no mesmo instante não chegam os dois ao `bind`.
    private var lockFD: Int32 = -1
    private var clients: [ServiceClient] = []
    /// Cliente com o microfone (começando ou com sessão).
    private var owner: ServiceClient?
    private var nextClientID = 1

    /// Um cliente está começando ou com sessão (o atalho do app recusa enquanto isso).
    public var isBusy: Bool { owner != nil }

    /// `makeSession` devolve uma sessão ainda não começada (o servidor chama `start`).
    /// Lance `ServiceError` com um texto de `ServiceErrorText` para recusar.
    /// `stallTimeout`: microfone sem áudio por esse tempo → para de ouvir (o final vem);
    /// antes do primeiro áudio a folga é de pelo menos 5 s.
    ///
    /// Chame `stop()` antes de soltar o servidor: as fontes de despacho e uma sessão de
    /// cliente em andamento não param sozinhas.
    public init(path: URL,
                makeSession: @escaping @MainActor (DictationMode?) async throws -> DictationSession,
                isAppBusy: @escaping @MainActor () -> Bool,
                stallTimeout: TimeInterval = 3) {
        self.path = path
        self.makeSession = makeSession
        self.isAppBusy = isAppBusy
        self.stallTimeout = stallTimeout
    }

    // MARK: - Ciclo de vida

    public func start() throws {
        guard listenFD < 0 else { return }
        let dir = path.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw StartError.failed(.system("mkdir", Int32((error as NSError).code)))
        }
        chmod(dir.path, 0o700)
        var address: sockaddr_un
        do { address = try UnixSocket.address(path.path) } catch let failure as UnixSocket.Failure {
            throw StartError.failed(failure)
        }

        let lock = try acquireLock()
        var started = false
        defer { if !started { close(lock) } }

        var info = stat()
        if lstat(path.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else { throw StartError.notASocket }
            do {
                close(try UnixSocket.connect(path: path.path))
                throw StartError.alreadyRunning
            } catch UnixSocket.Failure.system("connect", let code) where code == ECONNREFUSED || code == ENOENT {
                unlink(path.path) // sobra de um Falaí que morreu: ninguém escuta
            } catch let failure as UnixSocket.Failure {
                throw StartError.failed(failure) // outro erro (ex.: sem permissão): não apaga nada
            }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.failed(.system("socket", errno)) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let oldMask = umask(0o177) // o arquivo nasce 0600
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        let bindError = errno
        umask(oldMask)
        guard bound == 0 else {
            close(fd)
            throw StartError.failed(.system("bind", bindError))
        }
        chmod(path.path, 0o600)
        guard listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            unlink(path.path)
            throw StartError.failed(.system("listen", code))
        }
        listenFD = fd
        lockFD = lock
        started = true
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptClients() } }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
        log?("serviço ouvindo em \(path.path)")
    }

    /// Abre (0600) e trava `<socket sem extensão>.lock`. O arquivo fica; só a trava some
    /// quando o descritor fecha (inclusive se o processo morrer).
    private func acquireLock() throws -> Int32 {
        let lockPath = path.deletingPathExtension().appendingPathExtension("lock").path
        let fd = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StartError.failed(.system("open", errno)) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK { throw StartError.alreadyRunning }
            throw StartError.failed(.system("flock", code))
        }
        return fd
    }

    /// Cancela a sessão de cliente, fecha as conexões e apaga o arquivo do socket.
    public func stop() {
        guard listenFD >= 0 else { return }
        if acceptSuspended { acceptSource?.resume() } // suspensa não cancela
        acceptSuspended = false
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        unlink(path.path)
        close(lockFD)
        lockFD = -1
        for client in clients { disconnect(client, reason: "serviço parado") }
        clients.removeAll()
        release(owner)
    }

    // MARK: - Conexões

    private func acceptClients() {
        while listenFD >= 0 {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else {
                // Sem descritores livres: a fonte dispararia sem parar; espera 1 s.
                if errno == EMFILE || errno == ENFILE { pauseAccepting() }
                return // EAGAIN, EINTR, ECONNABORTED: a fonte avisa de novo se houver alguém
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let client = ServiceClient(fd: fd, id: nextClientID)
            nextClientID += 1
            let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            read.setEventHandler { [weak self, weak client] in
                MainActor.assumeIsolated {
                    guard let self, let client else { return }
                    self.readable(client)
                }
            }
            let write = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
            write.setEventHandler { [weak self, weak client] in
                MainActor.assumeIsolated {
                    guard let self, let client else { return }
                    self.flush(client)
                }
            }
            // O descritor só fecha depois que as duas fontes foram canceladas.
            let closer = FDCloser(fd: fd, sources: 2)
            read.setCancelHandler { closer.sourceCancelled() }
            write.setCancelHandler { closer.sourceCancelled() }
            client.readSource = read
            client.writeSource = write
            clients.append(client)
            read.resume()
            log?("cliente \(client.id) conectou")
        }
    }

    private func pauseAccepting() {
        guard let source = acceptSource, !acceptSuspended else { return }
        log?("sem descritores livres; aceitando de novo em 1 s")
        source.suspend()
        acceptSuspended = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.acceptSuspended, self.acceptSource === source else { return }
                self.acceptSuspended = false
                source.resume()
            }
        }
    }

    private func readable(_ client: ServiceClient) {
        guard !client.closed else { return }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = read(client.fd, &buffer, buffer.count)
            if n > 0 {
                client.inbox.append(contentsOf: buffer[0..<n])
                if processLines(client) == false { return }
            } else if n == 0 {
                disconnect(client, reason: "desconectou")
                return
            } else {
                if errno == EINTR { continue }
                if errno != EAGAIN { disconnect(client, reason: "erro de leitura") }
                return
            }
        }
    }

    /// Trata cada linha completa. `false` se a conexão foi fechada.
    private func processLines(_ client: ServiceClient) -> Bool {
        while !client.closed, let newline = client.inbox.firstIndex(of: 0x0A) {
            var line = client.inbox[client.inbox.startIndex..<newline]
            client.inbox.removeSubrange(client.inbox.startIndex...newline)
            if line.count > Self.maxLineBytes { return rejectOverlong(client) }
            if line.last == 0x0D { line = line.dropLast() } // \r\n
            guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else { continue }
            handle(line: Data(line), from: client)
        }
        if client.closed { return false }
        if client.inbox.count > Self.maxLineBytes { return rejectOverlong(client) }
        return true
    }

    /// Linha longa demais: a sessão do cliente é cancelada já (o microfone não espera o
    /// cliente ler o aviso), avisa e fecha. Se o aviso não sair em 1 s, fecha assim mesmo.
    private func rejectOverlong(_ client: ServiceClient) -> Bool {
        client.inbox.removeAll()
        if client.starting {
            client.cancelledWhileStarting = true
        } else if let session = client.session {
            session.cancel()
            endSession(client)
        }
        send(.error(ServiceErrorText.lineTooLong), to: client)
        closeAfterFlush(client)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak client] in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                self.disconnect(client, reason: "não leu o aviso de linha longa")
            }
        }
        return false
    }

    private func handle(line: Data, from client: ServiceClient) {
        let message: ClientMessage
        do {
            message = try ClientMessage(line: line)
        } catch {
            send(.error(ServiceErrorText.invalidMessage), to: client)
            return
        }
        switch message {
        case .start(let mode):
            guard owner == nil, !isAppBusy() else {
                send(.error(ServiceErrorText.busy), to: client)
                return
            }
            owner = client
            client.starting = true
            client.stopWhileStarting = false
            onBusyChanged?(true)
            log?("cliente \(client.id): start")
            Task { await self.begin(client, mode: mode) }
        case .stop:
            if client.starting {
                client.stopWhileStarting = true
            } else {
                client.session?.stop()
            }
        case .cancel:
            if client.starting {
                client.cancelledWhileStarting = true
            } else if let session = client.session {
                session.cancel()
                endSession(client)
            }
        }
    }

    private func begin(_ client: ServiceClient, mode: DictationMode?) async {
        let session: DictationSession
        do {
            session = try await makeSession(mode)
        } catch {
            client.starting = false
            release(client)
            send(.error(Self.message(for: error)), to: client)
            return
        }
        client.starting = false
        // Desconectou, cancelou ou o servidor parou enquanto esperava: a sessão nunca começa.
        guard !client.closed, !client.cancelledWhileStarting, owner === client else {
            client.cancelledWhileStarting = false
            release(client)
            log?("cliente \(client.id): sessão descartada antes de começar")
            return
        }
        client.session = session
        do {
            try session.start(mode: mode) { [weak self, weak client, weak session] event in
                guard let self, let client, let session, client.session === session else { return }
                self.forward(event, from: client)
            }
        } catch {
            client.session = nil
            release(client)
            send(.error(Self.message(for: error)), to: client)
            return
        }
        startWatchdog(client)
        if client.stopWhileStarting { session.stop() }
    }

    private func forward(_ event: DictationEvent, from client: ServiceClient) {
        switch event {
        case .listening:
            send(.listening, to: client)
        case .level(let value):
            client.watchdog?.audioArrived(at: ProcessInfo.processInfo.systemUptime)
            send(.level(value), to: client)
        case .partial(let text):
            send(.partial(text), to: client)
        case .failed(let reason):
            send(.error(reason), to: client)
        case .final(let text):
            endSession(client)
            send(.final(text), to: client)
            log?("cliente \(client.id): final")
        }
    }

    private func endSession(_ client: ServiceClient) {
        client.session = nil
        client.ticker?.cancel()
        client.ticker = nil
        client.watchdog = nil
        release(client)
    }

    private func release(_ client: ServiceClient?) {
        guard let client, owner === client else { return }
        owner = nil
        onBusyChanged?(false)
    }

    /// Microfone que parou sem avisar: para de ouvir (o que foi dito ainda vira `final`).
    private func startWatchdog(_ client: ServiceClient) {
        client.watchdog = AudioWatchdog(timeout: stallTimeout, firstAudioTimeout: max(stallTimeout, 5),
                                        startedAt: ProcessInfo.processInfo.systemUptime)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self, weak client] in
            MainActor.assumeIsolated {
                guard let self, let client, let session = client.session, session.state == .listening,
                      let watchdog = client.watchdog,
                      watchdog.isStalled(at: ProcessInfo.processInfo.systemUptime) else { return }
                client.watchdog = nil // uma vez só
                self.send(.error(ServiceErrorText.microphoneStalled), to: client)
                session.stop()
            }
        }
        client.ticker = timer
        timer.resume()
    }

    private static func message(for error: Error) -> String {
        if let service = error as? ServiceError { return service.message }
        if let audio = error as? AudioSourceError, let text = audio.errorDescription { return text }
        return error.localizedDescription
    }

    // MARK: - Escrita

    private func send(_ message: ServiceMessage, to client: ServiceClient) {
        guard !client.closed else { return }
        client.outbox.append(message.lineData)
        if client.outbox.count > Self.maxPendingOutput {
            disconnect(client, reason: "não lê as mensagens")
            return
        }
        flush(client)
    }

    private func flush(_ client: ServiceClient) {
        guard !client.closed else { return }
        while !client.outbox.isEmpty {
            let n = client.outbox.withUnsafeBytes { write(client.fd, $0.baseAddress, $0.count) }
            if n > 0 {
                client.outbox.removeSubrange(client.outbox.startIndex..<(client.outbox.startIndex + n))
            } else if n < 0, errno == EINTR {
                continue
            } else if n < 0, errno == EAGAIN {
                client.setWriteWaiting(true) // termina quando o socket aceitar mais
                return
            } else {
                disconnect(client, reason: "erro de escrita")
                return
            }
        }
        client.setWriteWaiting(false)
        if client.closeWhenFlushed { disconnect(client, reason: "fechado pelo serviço") }
    }

    private func closeAfterFlush(_ client: ServiceClient) {
        client.closeWhenFlushed = true
        client.readSource?.suspend() // não lê mais nada dele
        client.readSuspended = true
        flush(client)
    }

    /// Fecha a conexão; uma sessão do cliente é cancelada (sem `final`).
    private func disconnect(_ client: ServiceClient, reason: String) {
        guard !client.closed else { return }
        client.closed = true
        log?("cliente \(client.id): \(reason)")
        if let session = client.session {
            session.cancel()
            endSession(client)
        }
        // Se estava começando, `begin` vê `closed` e solta o microfone sem começar.
        client.closeSources()
        clients.removeAll { $0 === client }
    }
}

/// Uma conexão. Só tocada no main actor.
@MainActor
private final class ServiceClient {
    let fd: Int32
    let id: Int
    var readSource: DispatchSourceRead?
    var writeSource: DispatchSourceWrite?
    var readSuspended = false
    private var writeWaiting = false
    var inbox = Data()
    var outbox = Data()
    var closed = false
    var closeWhenFlushed = false

    var session: DictationSession?
    var starting = false
    var stopWhileStarting = false
    var cancelledWhileStarting = false
    var watchdog: AudioWatchdog?
    var ticker: DispatchSourceTimer?

    init(fd: Int32, id: Int) {
        self.fd = fd
        self.id = id
    }

    /// Liga a fonte de escrita só enquanto há saída esperando (senão ela dispara sem parar).
    func setWriteWaiting(_ waiting: Bool) {
        guard waiting != writeWaiting, let writeSource else { return }
        writeWaiting = waiting
        if waiting { writeSource.resume() } else { writeSource.suspend() }
    }

    func closeSources() {
        ticker?.cancel()
        ticker = nil
        // Uma fonte suspensa precisa voltar a rodar para o cancelamento acontecer.
        if let readSource {
            if readSuspended { readSource.resume() }
            readSource.cancel()
        }
        if let writeSource {
            // Nasce suspensa e só roda com saída esperando.
            if !writeWaiting { writeSource.resume() }
            writeSource.cancel()
        }
        readSource = nil
        writeSource = nil
    }
}

/// Fecha o descritor quando todas as fontes de despacho dele foram canceladas.
private final class FDCloser: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var remaining: Int

    init(fd: Int32, sources: Int) {
        self.fd = fd
        remaining = sources
    }

    func sourceCancelled() {
        let last = lock.withLock {
            remaining -= 1
            return remaining == 0
        }
        if last { close(fd) }
    }
}
