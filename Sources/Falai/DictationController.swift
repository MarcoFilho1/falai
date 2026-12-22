import AppKit
import AVFoundation
import FalaiCore

/// Liga atalho → sessão de ditado → bolinha → histórico → inserção.
///
/// Uma sessão por vez. A ilha do notch ("bolinha" no plano) mostra um conteúdo "de base" (ouvindo / transcrevendo)
/// e, por cima, avisos temporários em fila (texto final 1 s, problema 3 s, motivo de
/// só ter copiado 2 s). Quando não há base nem aviso, ela some.
@MainActor
final class DictationController {
    struct Options {
        /// `false` com `--sem-inserir` ou `--simular-arquivo`: nada vai para a área de
        /// transferência nem vira tecla; o texto só entra no histórico.
        var insertText = true
        /// `false` no `--simular-arquivo`: não registra o Esc global (QA não prende teclas).
        var grabEscape = true
        /// Mede cada chamada ao Whisper e escreve no `log` (QA).
        var timeTranscriptions = false
        /// QA: ilha sempre na tela com notch (`--tela-notch`).
        var preferNotchScreen = false
        /// Linhas para o stderr (QA com `--simular-arquivo`).
        var log: ((String) -> Void)?
        /// Só QA (`--servico-arquivo <wav>`): sessões de clientes do socket tocam este
        /// arquivo em vez de abrir o microfone (nem pedem permissão).
        var clientAudioFile: URL?
    }

    private enum Durations {
        static let final: TimeInterval = 1
        static let problem: TimeInterval = 3
        static let notice: TimeInterval = 2
    }

    private static let micDeniedMessage = "Libere o microfone em Ajustes do Sistema → Privacidade → Microfone"
    private static let micStalledMessage = "O microfone parou de mandar áudio"
    private static let missingModelMessage = "Baixe o modelo em Ajustes"
    private static let micInUseMessage = "Microfone em uso por outro app"
    private static let escapeKey = HotKeySpec(keyCode: 53, carbonModifiers: 0) // kVK_Escape

    private let settings: SettingsStore
    /// Troca quando o modelo muda nos Ajustes (`switchModel`).
    private var transcriber: WhisperTranscriber
    private let models: ModelStore
    private let history: History
    private let options: Options
    private let island = NotchIsland()
    private let inserter = TextInserter()

    /// Modelo ausente: a Tarefa 8 abre a primeira execução aqui.
    var onNeedsModels: (() -> Void)?
    /// Para o ícone da barra (`waveform.circle.fill` enquanto ouve).
    var onListeningChanged: ((Bool) -> Void)?
    /// `isBusy` mudou (arquivo `ocupado` que o `atualizar.sh` lê). Só avisa mudanças.
    var onBusyChanged: ((Bool) -> Void)?
    private var reportedBusy = false

    private var session: DictationSession?
    private var sessionMode: DictationMode = .toggleUntilSilence
    /// "Apertar Enter" lido no começo do ditado (mudar nos Ajustes vale no próximo).
    private var sessionPressEnter = false
    private var detector: SileroDetector?
    private var starting = false
    private var releasedWhileStarting = false
    private var inserting = 0
    private var escape: GlobalHotKey?

    private var lastPartial: String?
    /// `.failed` da sessão em andamento: não cobre a prévia ao vivo; aparece com o final.
    private var sessionFailures: [String] = []
    private var shownFinishing = false
    private var smoothedLevel: CGFloat = 0
    private var watchdog: AudioWatchdog?
    private var ticker: Timer?

    /// Último ditado (começo ou fim) ou carga do modelo: base do `IdleUnloader`.
    private(set) var lastUse = Date()
    /// Mudanças de ajustes que esperam o ditado em andamento acabar.
    private var idleWork: [() -> Void] = []
    /// Saindo: nada de troca de modelo ou carga depois disso (correria com o `atexit`).
    private var shuttingDown = false

    private var base: IslandContent?
    private var notices: [(content: IslandContent, seconds: TimeInterval)] = []
    private var noticeTimer: Timer?

    // Medidas do `--simular-arquivo`.
    private var fileAudioEndedAt: TimeInterval?
    private var finishingAt: TimeInterval?

    init(settings: SettingsStore, transcriber: WhisperTranscriber, models: ModelStore, history: History,
         options: Options = Options()) {
        self.settings = settings
        self.transcriber = transcriber
        self.models = models
        self.history = history
        self.options = options
        island.preferNotchScreen = options.preferNotchScreen
    }

    /// Um cliente do socket está começando ou ouvindo (`SocketServer.isBusy`).
    var isClientBusy: () -> Bool = { false }

    /// Ditado do atalho: ouvindo, transcrevendo, começando ou colando. O serviço recusa
    /// clientes enquanto isso.
    var isDictating: Bool { session != nil || starting || inserting > 0 }

    /// Ditado do atalho ou sessão de cliente: o modelo não descarrega e os ajustes esperam.
    var isBusy: Bool { isDictating || isClientBusy() }

    /// Chamado em toda mudança de estado (começo, fim, colagem, cliente): avisa se `isBusy` virou.
    private func reportBusy() {
        let busy = isBusy
        guard busy != reportedBusy else { return }
        reportedBusy = busy
        onBusyChanged?(busy)
    }

    // MARK: - Ajustes ao vivo

    /// Roda já se não houver ditado; senão, assim que ele acabar. Ajustes nunca mudam
    /// debaixo de uma sessão (atalho, modelo); modo e vocabulário a sessão já lê no começo.
    func whenIdle(_ work: @escaping () -> Void) {
        idleWork.append(work)
        runIdleWorkIfIdle()
    }

    private func runIdleWorkIfIdle() {
        reportBusy()
        guard !shuttingDown, !isBusy, !idleWork.isEmpty else { return }
        let pending = idleWork
        idleWork.removeAll()
        pending.forEach { $0() }
    }

    /// Descarrega o modelo atual e passa a usar outro (carrega já, para o próximo ditado
    /// não esperar). Chame via `whenIdle`.
    func switchModel(to model: WhisperModel) {
        let old = transcriber
        transcriber = WhisperTranscriber(modelURL: models.url(for: model), vadModelURL: models.vadURL)
        options.log?("modelo trocado para \(model.rawValue)")
        Task {
            await old.unload()
            await warmUp()
        }
    }

    /// `IdleUnloader`: descarrega se a política mandar e o modelo estiver na memória.
    func unloadModelIfIdle(policy: IdlePolicy, now: Date = Date()) async -> Bool {
        guard policy.shouldUnload(lastUse: lastUse, now: now, isBusy: isBusy) else { return false }
        let transcriber = transcriber
        guard await transcriber.isLoaded else { return false }
        // Um ditado pode ter começado enquanto esperava o actor.
        guard policy.shouldUnload(lastUse: lastUse, now: Date(), isBusy: isBusy) else { return false }
        await transcriber.unload()
        return true
    }

    // MARK: - Atalho

    func hotKeyPressed() {
        guard !starting else { return }
        if session == nil, isClientBusy() {
            // Um app cliente está com o microfone: o atalho não começa por cima.
            showNotice(.notice(Self.micInUseMessage), seconds: Durations.notice)
            return
        }
        if let session {
            // Apertar de novo ouvindo = terminar (só no modo apertar-e-parar);
            // em `.finishing` ignora: nunca começa outra gravação por cima.
            if sessionMode == .toggleUntilSilence, session.state == .listening { stopListening() }
            return
        }
        prepareStart(mode: settings.settings.mode)
        Task { await begin(source: nil) }
    }

    /// Marca "começando" já aqui, antes da tarefa rodar: dois apertos rápidos nunca
    /// abrem duas sessões, e soltar a tecla antes da sessão existir não se perde.
    private func prepareStart(mode: DictationMode) {
        starting = true
        releasedWhileStarting = false
        sessionMode = mode
        reportBusy()
    }

    func hotKeyReleased() {
        guard sessionMode == .holdToTalk else { return }
        if starting {
            releasedWhileStarting = true
        } else if session?.state == .listening {
            stopListening()
        }
    }

    /// Esc ou cancelamento externo: para tudo e não insere nada.
    func cancel() {
        inserter.resetSpacing()
        guard let session else { return }
        session.cancel()
        endSession()
        clearNotices()
        base = nil
        render()
    }

    /// `applicationWillTerminate`: cancela o ditado e espera o Whisper terminar a conta
    /// em andamento antes do `atexit` liberar o modelo da GPU (senão: uso após liberar).
    func shutdown() {
        prepareForShutdown()
        session?.cancel()
        endSession()
        let transcriber = transcriber
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await transcriber.unload() // o actor só roda isto depois do `transcribe` atual
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
    }

    /// Primeiro passo da saída (antes de parar o servidor, que avisa "cliente terminou"):
    /// descarta os ajustes pendentes e não roda mais nenhum.
    func prepareForShutdown() {
        shuttingDown = true
        idleWork.removeAll()
    }

    /// Carrega o modelo já na abertura (fica carregado enquanto o app está aberto), para o
    /// primeiro ditado não esperar 1–2 s de carga. Sem modelo instalado, não faz nada.
    func warmUp() async {
        guard !shuttingDown else { return }
        let current = settings.settings
        guard models.isInstalled(current.model), models.isVADInstalled else { return }
        let started = ProcessInfo.processInfo.systemUptime
        _ = try? await transcriber.transcribe([Float](repeating: 0, count: 16_000), prompt: "")
        lastUse = Date()
        options.log?(String(format: "modelo carregado em %.2f s", ProcessInfo.processInfo.systemUptime - started))
    }

    /// QA: um ditado a partir de um WAV, sem microfone e sem inserir.
    func simulate(file: URL) {
        let source = PacedFileSource(url: file)
        source.onFileAudioEnd = { [weak self] in
            let now = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                self?.fileAudioEndedAt = now
                self?.options.log?("fim do áudio do arquivo")
            }
        }
        options.log?("simulando \(file.path)")
        prepareStart(mode: .toggleUntilSilence)
        Task {
            await warmUp()
            await begin(source: source)
        }
    }

    // MARK: - Clientes do socket

    /// Sessão para um cliente do serviço (`SocketServer`): mesmo transcritor (um modelo na
    /// memória) e mesmo detector do atalho — nunca rodam juntos. Sem ilha, sem inserir,
    /// sem histórico: os eventos vão só para o cliente.
    ///
    /// Permissão do microfone ainda não decidida: pede uma vez (o aviso do macOS aparece
    /// em nome do Falaí, como no primeiro ditado pelo atalho) e segue conforme a resposta.
    func makeClientSession(mode: DictationMode?) async throws -> DictationSession {
        let current = settings.settings
        guard models.isInstalled(current.model), models.isVADInstalled else {
            throw ServiceError(ServiceErrorText.noModel)
        }
        let source: AudioSource
        if let file = options.clientAudioFile {
            source = PacedFileSource(url: file)
        } else {
            guard await microphoneAllowed() else { throw ServiceError(ServiceErrorText.noMicrophone) }
            source = MicrophoneSource()
        }
        let detector = try self.detector ?? SileroDetector(modelURL: models.vadURL)
        self.detector = detector
        lastUse = Date()
        return DictationSession(source: source, detector: detector, transcriber: sessionTranscriber,
                                settings: current)
    }

    /// `SocketServer.onBusyChanged`: conta como uso (descarga do modelo) e, ao acabar,
    /// roda os ajustes que esperavam.
    func clientSessionChanged(active: Bool) {
        lastUse = Date()
        reportBusy()
        onListeningChanged?(active) // ícone da barra cheio enquanto um app usa o microfone
        options.log?(active ? "cliente do serviço começou" : "cliente do serviço terminou")
        if !active { runIdleWorkIfIdle() }
    }

    /// Aviso de problema vindo de fora (ex.: atalho já usado por outro app).
    func showProblem(_ message: String) {
        showNotice(.problem(message), seconds: Durations.problem)
    }

    /// Aviso neutro vindo de fora (ex.: modelo baixado). Não cobre um ditado em andamento.
    func showInfo(_ message: String) {
        guard !isBusy else { return }
        showNotice(.notice(message), seconds: Durations.problem)
    }

    // MARK: - Sessão

    private func begin(source override: AudioSource?) async {
        let mode = sessionMode
        lastUse = Date()
        defer {
            starting = false
            runIdleWorkIfIdle()
        }

        let current = settings.settings
        guard models.isInstalled(current.model), models.isVADInstalled else {
            showNotice(.problem(Self.missingModelMessage), seconds: Durations.problem)
            onNeedsModels?()
            return
        }
        if override == nil, !(await microphoneAllowed()) {
            showNotice(.problem(Self.micDeniedMessage), seconds: Durations.problem)
            return
        }
        let detector: SileroDetector
        do {
            detector = try self.detector ?? SileroDetector(modelURL: models.vadURL)
            self.detector = detector
        } catch {
            showNotice(.problem(error.localizedDescription), seconds: Durations.problem)
            return
        }

        sessionPressEnter = current.pressEnter
        let session = DictationSession(source: override ?? MicrophoneSource(), detector: detector,
                                       transcriber: sessionTranscriber, settings: current)
        self.session = session
        do {
            try session.start(mode: mode) { [weak self, weak session] event in
                guard let self, let session, session === self.session else { return }
                self.handle(event)
            }
        } catch {
            self.session = nil
            endSession()
            showNotice(.problem(Self.startFailureMessage(error, simulated: override != nil)), seconds: Durations.problem)
            return
        }
        if mode == .holdToTalk, releasedWhileStarting { stopListening() }
    }

    /// Erros do CoreAudio chegam em inglês com código; na ilha vai uma frase em pt-BR.
    private static func startFailureMessage(_ error: Error, simulated: Bool) -> String {
        if let known = error as? AudioSourceError, let text = known.errorDescription { return text }
        return simulated ? "Não foi possível abrir o arquivo de áudio" : "Não foi possível abrir o microfone"
    }

    /// Com `timeTranscriptions`, um invólucro que mede cada chamada (QA).
    private var sessionTranscriber: any Transcribing {
        guard options.timeTranscriptions, let log = options.log else { return transcriber }
        return TimedTranscriber(transcriber, log: log)
    }

    private func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func stopListening() {
        session?.stop()
        enterFinishingIfNeeded()
    }

    private func handle(_ event: DictationEvent) {
        switch event {
        case .listening:
            lastPartial = nil
            shownFinishing = false
            smoothedLevel = 0
            fileAudioEndedAt = nil
            finishingAt = nil
            sessionFailures = []
            clearNotices() // um aviso velho não cobre o "Ouvindo…" novo
            base = .listening(text: nil)
            render(reposition: true)
            registerEscape()
            startWatchdog()
            onListeningChanged?(true)
        case .level(let rms):
            watchdog?.audioArrived(at: ProcessInfo.processInfo.systemUptime)
            updateLevel(rms)
        case .partial(let text):
            lastPartial = text
            if session?.state == .listening {
                base = .listening(text: text)
                render()
            }
        case .failed(let reason):
            options.log?("falha: \(reason)")
            if !sessionFailures.contains(reason) { sessionFailures.append(reason) }
        case .final(let text):
            if let fileEnd = fileAudioEndedAt { logTimings(text: text, fileEnd: fileEnd) }
            endSession()
            base = nil
            clearNotices() // aviso velho na fila não atrasa nem cobre o final
            deliver(text)
        }
    }

    /// Chamado quando o ditado acaba (final ou cancelado).
    private func endSession() {
        lastUse = Date()
        session = nil
        escape = nil // devolve o Esc aos outros apps
        ticker?.invalidate()
        ticker = nil
        watchdog = nil
        onListeningChanged?(false)
        runIdleWorkIfIdle()
    }

    /// Final primeiro (1 s, se diferente da prévia), depois os problemas da sessão (3 s).
    private func deliver(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let failures = sessionFailures
        sessionFailures = []
        if !text.isEmpty, text != lastPartial?.trimmingCharacters(in: .whitespacesAndNewlines) {
            showNotice(.final(text), seconds: Durations.final)
        }
        for reason in failures { showNotice(.problem(reason), seconds: Durations.problem) }
        render() // nada dito e nenhum problema: a ilha some sem inserir
        guard !text.isEmpty else { return }
        history.add(text)
        guard options.insertText else { return }
        inserting += 1
        reportBusy()
        let pressEnter = sessionPressEnter
        Task {
            let outcome = await inserter.insert(text, pressEnter: pressEnter)
            inserting -= 1
            lastUse = Date()
            runIdleWorkIfIdle()
            if case .copiedOnly(let reason) = outcome {
                showNotice(.notice(reason), seconds: Durations.notice)
            }
        }
    }

    // MARK: - Esc, nível e vigia do microfone

    private func registerEscape() {
        guard options.grabEscape, escape == nil else { return }
        escape = GlobalHotKey(id: 2, spec: Self.escapeKey, onPress: { [weak self] in
            self?.cancel()
        }, onRelease: nil)
    }

    private func updateLevel(_ rms: Float) {
        // RMS da fala fica entre ~0,005 e 0,3: escala em dB (-55…-10 dB → 0…1),
        // sobe na hora e desce devagar, para as barras não tremerem.
        let db = 20 * log10(max(Double(rms), 1e-6))
        let target = CGFloat(min(max((db + 55) / 45, 0), 1))
        smoothedLevel = max(target, smoothedLevel * 0.72)
        island.level.value = smoothedLevel
    }

    private func startWatchdog() {
        watchdog = AudioWatchdog(timeout: 3, firstAudioTimeout: 5, startedAt: ProcessInfo.processInfo.systemUptime)
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard let session else { return }
        switch session.state {
        case .listening:
            if let watchdog, watchdog.isStalled(at: ProcessInfo.processInfo.systemUptime) {
                // O que já foi dito ainda vira texto: para de ouvir (não cancela) e o aviso
                // aparece depois do final, como as outras falhas da sessão.
                options.log?("vigia: microfone sem áudio, terminando com o que já foi dito")
                if !sessionFailures.contains(Self.micStalledMessage) { sessionFailures.append(Self.micStalledMessage) }
                self.watchdog = nil // uma vez só
                stopListening()
            }
        case .finishing:
            enterFinishingIfNeeded()
        case .idle:
            break
        }
    }

    /// Parou de ouvir (silêncio, segunda tecla, soltar): barras apagadas, ícone normal.
    private func enterFinishingIfNeeded() {
        guard let session, session.state == .finishing, !shownFinishing else { return }
        shownFinishing = true
        finishingAt = ProcessInfo.processInfo.systemUptime
        watchdog = nil
        escape = nil // parou de ouvir: o Esc volta aos outros apps e não descarta o texto
        onListeningChanged?(false)
        base = .finishing(text: lastPartial)
        render()
    }

    // MARK: - Bolinha

    private func clearNotices() {
        notices.removeAll()
        noticeTimer?.invalidate()
        noticeTimer = nil
    }

    private func showNotice(_ content: IslandContent, seconds: TimeInterval) {
        notices.append((content, seconds))
        switch content {
        case .problem(let text), .notice(let text): island.announce(text)
        default: break
        }
        render()
    }

    private func render(reposition: Bool = false) {
        if let head = notices.first, noticeTimer == nil {
            let timer = Timer(timeInterval: head.seconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.noticeTimer = nil
                    if !self.notices.isEmpty { self.notices.removeFirst() }
                    self.render()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            noticeTimer = timer
        }
        guard let content = notices.first?.content ?? base else {
            island.hide()
            if options.log != nil, !isBusy { options.log?("bolinha escondida") }
            return
        }
        island.show(content, reposition: reposition)
    }

    private func logTimings(text: String, fileEnd: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        options.log?("final: \(text)")
        options.log?(String(format: "tempo fim do áudio → final: %.2f s (inclui o silêncio até parar)", now - fileEnd))
        if let finishingAt {
            options.log?(String(format: "tempo fim do silêncio → final: %.2f s", now - finishingAt))
        } else {
            // O vigia olha o estado a cada 0,05 s; o final veio antes da próxima olhada.
            options.log?("tempo fim do silêncio → final: < 0.05 s")
        }
    }
}

/// Mede cada chamada ao Whisper (prévia ou trecho) e escreve o tempo no log (QA).
actor TimedTranscriber: Transcribing {
    private let inner: WhisperTranscriber
    private let log: @MainActor (String) -> Void

    init(_ inner: WhisperTranscriber, log: @escaping @MainActor (String) -> Void) {
        self.inner = inner
        self.log = log
    }

    func transcribe(_ samples: [Float], prompt: String, abort: AbortSignal?) async throws -> String {
        let started = ProcessInfo.processInfo.systemUptime
        let kind = abort == nil ? "trecho" : "prévia"
        defer {
            let line = String(format: "whisper %@ %.1f s de áudio: %.2f s%@", kind, Double(samples.count) / 16_000,
                              ProcessInfo.processInfo.systemUptime - started, abort?.isAborted == true ? " (abortada)" : "")
            Task { @MainActor [log] in log(line) }
        }
        return try await inner.transcribe(samples, prompt: prompt, abort: abort)
    }

    func unload() {
        let inner = inner
        Task { await inner.unload() }
    }
}
