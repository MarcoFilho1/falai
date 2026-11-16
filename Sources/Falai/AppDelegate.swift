import AppKit
import FalaiCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let historyTitleLimit = 60

    private var statusItem: NSStatusItem?
    private let historyMenu = NSMenu()
    private var hotKey: GlobalHotKey?
    private var controller: DictationController?
    private var history: History?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { setUp() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { controller?.shutdown() }
    }

    @MainActor
    private func setUp() {
        let launch = LaunchOptions(arguments: CommandLine.arguments)
        let settingsStore = SettingsStore()
        let settings = settingsStore.settings
        let models = ModelStore()
        let history = History(file: Paths.history, limit: settings.historySize)
        let transcriber = WhisperTranscriber(modelURL: models.url(for: settings.model), vadModelURL: models.vadURL)
        var options = DictationController.Options()
        options.insertText = !launch.noInsert && launch.simulatedFile == nil
        options.preferNotchScreen = launch.preferNotchScreen
        if launch.simulatedFile != nil {
            options.grabEscape = false // QA nunca prende teclas
            options.timeTranscriptions = true
        }
        if launch.simulatedFile != nil || launch.noInsert {
            options.log = { line in FileHandle.standardError.write(Data("falai: \(line)\n".utf8)) }
        }
        let controller = DictationController(settings: settingsStore, transcriber: transcriber, models: models,
                                             history: history, options: options)
        self.history = history
        self.controller = controller

        setUpStatusItem()
        controller.onListeningChanged = { [weak self] listening in self?.setListening(listening) }

        if let file = launch.simulatedFile {
            // QA: um ditado do arquivo, sem atalho, sem microfone, sem inserir.
            controller.simulate(file: file)
            return
        }
        Task { await controller.warmUp() }
        hotKey = GlobalHotKey(id: 1, spec: settings.hotKey, onPress: { [weak controller] in
            MainActor.assumeIsolated { controller?.hotKeyPressed() }
        }, onRelease: { [weak controller] in
            MainActor.assumeIsolated { controller?.hotKeyReleased() }
        })
        if hotKey == nil {
            controller.showProblem("O atalho já é usado por outro app — troque em Ajustes")
        }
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
        // A janela de ajustes chega na Tarefa 8; até lá o item aparece desativado.
        let settingsItem = NSMenuItem(title: "Ajustes…", action: nil, keyEquivalent: ",")
        settingsItem.isEnabled = false
        menu.addItem(settingsItem)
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
        NSPasteboard.general.clearContents()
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

    init(arguments: [String]) {
        var i = 1
        while i < arguments.count {
            switch arguments[i] {
            case "--simular-arquivo" where i + 1 < arguments.count:
                simulatedFile = URL(fileURLWithPath: (arguments[i + 1] as NSString).expandingTildeInPath)
                i += 1
            case "--tela-notch":
                preferNotchScreen = true
            case "--sem-inserir":
                noInsert = true
            default:
                break
            }
            i += 1
        }
    }
}
