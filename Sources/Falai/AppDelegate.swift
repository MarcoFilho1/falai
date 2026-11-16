import AppKit
import FalaiCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let historyTitleLimit = 60

    private var statusItem: NSStatusItem?
    private let historyMenu = NSMenu()
    private var hotKey: GlobalHotKey?
    private var controller: DictationController?
    private var server: SocketServer?
    private var history: History?
    private var settingsStore: SettingsStore?
    private var models: ModelStore?
    private var idleUnloader: IdleUnloader?
    private var settingsModel: SettingsModel?
    private var settingsWindow: HostedWindow?
    private var firstRunWindow: HostedWindow?
    private var firstRunModel: FirstRunModel?
    /// Um instalador de modelos para o app todo (Ajustes e primeira execução).
    private var installer: ModelInstaller?
    private var log: ((String) -> Void)?
    /// Arquivo `ocupado` (só o Falaí que tem o socket escreve; `atualizar.sh` lê).
    private var busyFlag: BusyFlag?
    private var terminationSignal: DispatchSourceSignal?
    private var didShutDown = false
    private let firstRunPreference = FirstRunPreference()
    private let loginItem = LoginItem.standard()

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { setUp() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { shutDown() }
    }

    /// Saída do app pelo menu (`applicationWillTerminate`) ou SIGTERM do launchd: uma vez só.
    @MainActor
    private func shutDown() {
        guard !didShutDown else { return }
        didShutDown = true
        controller?.prepareForShutdown() // o "cliente terminou" do stop() não dispara trabalho pendente
        server?.stop() // cancela a sessão de um cliente, solta a trava e apaga o socket
        controller?.shutdown() // cancela o ditado e descarrega o modelo
        busyFlag?.set(false)
    }

    /// `launchctl bootout`/`kickstart -k` param o app com SIGTERM, que não passa pelo
    /// `applicationWillTerminate`: o sinal roda o mesmo desligamento e sai.
    @MainActor
    private func handleTerminationSignal() {
        signal(SIGTERM, SIG_IGN) // quem trata é a fonte abaixo, no main
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.log?("SIGTERM: desligando")
                self?.shutDown()
            }
            exit(0)
        }
        source.resume()
        terminationSignal = source
    }

    @MainActor
    private func setUp() {
        handleTerminationSignal()
        let launch = LaunchOptions(arguments: CommandLine.arguments)
        let settingsStore = SettingsStore()
        let settings = settingsStore.settings
        let models = ModelStore()
        let history = History(file: Paths.history, limit: settings.historySize)
        let transcriber = WhisperTranscriber(modelURL: models.url(for: settings.model), vadModelURL: models.vadURL)
        var options = DictationController.Options()
        let qaFile = launch.simulatedFile ?? launch.serviceFile
        options.insertText = !launch.noInsert && qaFile == nil
        options.preferNotchScreen = launch.preferNotchScreen
        options.clientAudioFile = launch.serviceFile
        if qaFile != nil {
            options.grabEscape = false // QA nunca prende teclas
            options.timeTranscriptions = true
        }
        if qaFile != nil || launch.noInsert || launch.verbose {
            options.log = { line in FileHandle.standardError.write(Data("falai: \(line)\n".utf8)) }
        }
        log = options.log
        let controller = DictationController(settings: settingsStore, transcriber: transcriber, models: models,
                                             history: history, options: options)
        self.history = history
        self.controller = controller
        self.settingsStore = settingsStore
        self.models = models
        let installer = ModelInstaller(store: models)
        installer.onInstalled = { [weak self] model in self?.modelInstalled(model) }
        self.installer = installer

        setUpStatusItem()
        controller.onListeningChanged = { [weak self] listening in self?.setListening(listening) }
        controller.onNeedsModels = { [weak self] in self?.openFirstRun() }

        let unloader = IdleUnloader(controller: controller, settings: settingsStore, log: options.log)
        unloader.start()
        idleUnloader = unloader

        if launch.serviceFile != nil {
            // QA do serviço: só o socket, com clientes ouvindo o arquivo; sem atalho,
            // sem microfone, sem janelas.
            startServer(controller: controller, log: options.log)
            startBusyFlag(controller: controller)
            Task { await controller.warmUp() }
            return
        }

        if let file = launch.simulatedFile {
            // QA: um ditado do arquivo, sem atalho, sem microfone, sem inserir.
            controller.simulate(file: file)
            if let delay = launch.repeatAfter {
                // QA do descarregamento: um segundo ditado depois de `delay` s parado.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak controller] in
                    guard let controller, !controller.isBusy else { return }
                    controller.simulate(file: file)
                }
            }
            return
        }
        startServer(controller: controller, log: options.log)
        startBusyFlag(controller: controller)
        Task { await controller.warmUp() }
        if !registerHotKey(settings.hotKey) {
            controller.showProblem("O atalho já é usado por outro app — troque em Ajustes")
        }
        if launch.openSettings { openSettings() }
        let permissionsReady = FirstRunModel.permissionsGranted()
        if permissionsReady { firstRunPreference.postponed = false } // revogou depois: volta a abrir
        let modelsReady = models.isInstalled(settings.model) && models.isVADInstalled
        if launch.openFirstRun || FirstRunPolicy.shouldOpen(modelsReady: modelsReady, permissionsReady: permissionsReady,
                                                            postponed: firstRunPreference.postponed) {
            openFirstRun()
        }
    }

    /// Serviço de voz para outros apps do Mac (socket em Application Support). Se outro
    /// Falaí já atende, este segue sem o serviço (o atalho continua funcionando).
    @MainActor
    private func startServer(controller: DictationController, log: ((String) -> Void)?) {
        let server = SocketServer(path: Paths.socket, makeSession: { [weak controller] mode in
            guard let controller else { throw ServiceError(ServiceErrorText.busy) }
            return try await controller.makeClientSession(mode: mode)
        }, isAppBusy: { [weak controller] in
            controller?.isDictating ?? false
        })
        server.log = log
        server.onBusyChanged = { [weak controller] active in controller?.clientSessionChanged(active: active) }
        controller.isClientBusy = { [weak server] in server?.isBusy ?? false }
        do {
            try server.start()
            self.server = server
        } catch {
            controller.isClientBusy = { false }
            FileHandle.standardError.write(Data("falai: serviço de voz não iniciado: \(error.localizedDescription)\n".utf8))
        }
    }

    /// Arquivo `ocupado` para o `atualizar.sh`. Só o Falaí que atende o socket (tem a
    /// trava) escreve: um segundo Falaí aberto não apaga a marca do primeiro.
    @MainActor
    private func startBusyFlag(controller: DictationController) {
        guard server != nil else { return }
        let flag = BusyFlag()
        flag.reset()
        controller.onBusyChanged = { [weak self, weak flag] busy in
            flag?.set(busy)
            self?.log?(busy ? "ocupado" : "livre")
        }
        busyFlag = flag
    }

    /// (Re)registra o atalho global. Falha se outro app já usa a combinação.
    @MainActor
    @discardableResult
    private func registerHotKey(_ spec: HotKeySpec) -> Bool {
        hotKey = nil // solta o antigo antes (a mesma combinação não registra duas vezes)
        guard let controller else { return false }
        hotKey = GlobalHotKey(id: 1, spec: spec, onPress: { [weak controller] in
            MainActor.assumeIsolated { controller?.hotKeyPressed() }
        }, onRelease: { [weak controller] in
            MainActor.assumeIsolated { controller?.hotKeyReleased() }
        })
        return hotKey != nil
    }

    // MARK: - Ajustes e primeira execução

    @MainActor
    @objc private func openSettings() {
        guard let settingsStore, let installer else { return }
        if settingsModel == nil {
            let model = SettingsModel(store: settingsStore, installer: installer,
                                      reusableFolder: FirstRunModel.benchmarkFolder,
                                      loginItem: loginItem, runningBundle: Bundle.main.bundleURL)
            model.onChange = { [weak self] old, new in self?.apply(old: old, new: new) }
            model.onRecordingHotKey = { [weak self] recording in self?.setHotKeySuspended(recording) }
            settingsModel = model
            settingsWindow = HostedWindow(title: "Ajustes do Falaí") { AnyView(SettingsView(model: model)) }
        }
        settingsModel?.reload()
        settingsWindow?.show()
    }

    /// Ajustes mudaram: aplica sem reiniciar, mas nunca no meio de um ditado.
    @MainActor
    private func apply(old: FalaiSettings, new: FalaiSettings) {
        guard let controller else { return }
        if old.hotKey != new.hotKey {
            controller.whenIdle { [weak self] in
                guard let self else { return }
                if self.registerHotKey(new.hotKey) {
                    self.log?("atalho: \(HotKeyFormat.string(new.hotKey))")
                } else {
                    // Outro app já tem essa combinação: volta para a anterior.
                    self.settingsModel?.hotKeyProblem = "\(HotKeyFormat.string(new.hotKey)): outro app já usa esse atalho"
                    self.settingsModel?.settings.hotKey = old.hotKey
                }
            }
        }
        if old.model != new.model {
            controller.whenIdle { [weak controller] in controller?.switchModel(to: new.model) }
        }
        // Modo, silêncio, Enter e vocabulário: o próximo ditado já lê do SettingsStore.
    }

    /// Enquanto o gravador de atalho escuta, o atalho atual não pode estar registrado
    /// (o sistema o entregaria ao Falaí, não à janela).
    @MainActor
    private func setHotKeySuspended(_ suspended: Bool) {
        guard let controller, let settingsStore else { return }
        controller.whenIdle { [weak self] in
            guard let self else { return }
            if suspended {
                self.hotKey = nil
            } else if self.hotKey == nil {
                self.registerHotKey(settingsStore.settings.hotKey)
            }
        }
    }

    @MainActor
    private func openFirstRun() {
        guard let installer, let settingsStore else { return }
        // Reaproveita a janela (e o download em andamento que ela mostra).
        if let firstRunModel, let firstRunWindow {
            firstRunModel.startWatching()
            firstRunWindow.show()
            return
        }
        let model = FirstRunModel(installer: installer, settings: settingsStore,
                                  reusableFolder: FirstRunModel.benchmarkFolder)
        let window = HostedWindow(title: "Bem-vindo ao Falaí") { [weak self] in
            AnyView(FirstRunView(model: model, onClose: { self?.firstRunWindow?.close() }))
        }
        window.onClose = { [weak self] in self?.firstRunClosed() }
        firstRunModel = model
        firstRunWindow = window
        window.show()
    }

    /// "Fazer depois", fechar a janela ou "Começar": sem as permissões, não abre mais
    /// sozinha a cada login (o menu "Permissões e modelo…" continua abrindo).
    @MainActor
    private func firstRunClosed() {
        firstRunModel?.stopWatching() // a janela fica guardada; o onDisappear nem sempre vem
        firstRunPreference.postponed = !FirstRunModel.permissionsGranted()
    }

    @MainActor
    @objc private func openFirstRunFromMenu() {
        openFirstRun()
    }

    /// Um download terminou (com ou sem janela aberta): carrega o modelo e avisa.
    @MainActor
    private func modelInstalled(_ model: WhisperModel) {
        log?("modelo instalado: \(model.rawValue)")
        firstRunModel?.refresh()
        settingsModel?.modelInstalled(model)
        Task { await controller?.warmUp() }
        controller?.showInfo("\(model.displayName) pronto — já dá para ditar")
    }

    // MARK: - Barra de menu

    @MainActor
    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Falaí")
        let menu = NSMenu()
        let recent = NSMenuItem(title: "Últimas transcrições", action: nil, keyEquivalent: "")
        recent.submenu = historyMenu
        historyMenu.delegate = self
        menu.addItem(recent)
        menu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Ajustes…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        let setupItem = NSMenuItem(title: "Permissões e modelo…", action: #selector(openFirstRunFromMenu), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Sair do Falaí", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    @MainActor
    private func setListening(_ listening: Bool) {
        statusItem?.button?.image = NSImage(systemSymbolName: listening ? "waveform.circle.fill" : "waveform",
                                            accessibilityDescription: listening ? "Falaí — ouvindo" : "Falaí")
    }

    /// Monta o submenu na hora de abrir, a partir do histórico atual.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === historyMenu else { return }
        MainActor.assumeIsolated {
            menu.removeAllItems()
            let entries = history?.entries ?? []
            guard !entries.isEmpty else {
                let empty = NSMenuItem(title: "Nada por aqui ainda", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
                return
            }
            for entry in entries {
                let item = NSMenuItem(title: Self.menuTitle(entry.text), action: #selector(copyEntry(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.text
                item.toolTip = entry.text
                menu.addItem(item)
            }
        }
    }

    @objc private func copyEntry(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        // Só neste Mac: o histórico não vai para o iPhone pela Área de Transferência Universal.
        NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func menuTitle(_ text: String) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
        guard oneLine.count > historyTitleLimit else { return oneLine }
        return String(oneLine.prefix(historyTitleLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Argumentos de linha de comando (só para desenvolvimento e QA).
struct LaunchOptions {
    /// `--simular-arquivo <wav>`: um ditado a partir do arquivo, sem nunca inserir.
    var simulatedFile: URL?
    /// `--sem-inserir`: o atalho funciona, mas o texto só vai para o histórico.
    var noInsert = false
    /// `--tela-notch`: a ilha aparece na tela com notch (QA), não na da janela em foco.
    var preferNotchScreen = false
    /// `--abrir-ajustes`: abre a janela de Ajustes na abertura (QA).
    var openSettings = false
    /// `--primeira-execucao`: abre a primeira execução mesmo com tudo pronto (QA).
    var openFirstRun = false
    /// `--repetir-apos <s>` (com `--simular-arquivo`): segundo ditado depois de s segundos (QA do descarregamento).
    var repeatAfter: TimeInterval?
    /// `--log`: linhas de diagnóstico no stderr (ex.: descarregamento do modelo).
    var verbose = false
    /// `--servico-arquivo <wav>`: só QA. Liga só o serviço do socket; cada cliente ouve o
    /// arquivo (no ritmo de um microfone) em vez do microfone. Sem atalho, sem inserir.
    var serviceFile: URL?

    init(arguments: [String]) {
        var i = 1
        while i < arguments.count {
            switch arguments[i] {
            case "--simular-arquivo" where i + 1 < arguments.count:
                simulatedFile = URL(fileURLWithPath: (arguments[i + 1] as NSString).expandingTildeInPath)
                i += 1
            case "--servico-arquivo" where i + 1 < arguments.count:
                serviceFile = URL(fileURLWithPath: (arguments[i + 1] as NSString).expandingTildeInPath)
                i += 1
            case "--tela-notch":
                preferNotchScreen = true
            case "--sem-inserir":
                noInsert = true
            case "--abrir-ajustes":
                openSettings = true
            case "--primeira-execucao":
                openFirstRun = true
            case "--log":
                verbose = true
            case "--repetir-apos" where i + 1 < arguments.count:
                repeatAfter = TimeInterval(arguments[i + 1])
                i += 1
            default:
                break
            }
            i += 1
        }
    }
}
