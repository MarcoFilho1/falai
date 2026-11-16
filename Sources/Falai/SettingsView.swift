import AppKit
import FalaiCore
import SwiftUI

/// Estado da janela de Ajustes. Cada mudança é validada, salva e avisada ao app
/// (`onChange`), que aplica sem reiniciar.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var settings: FalaiSettings {
        didSet {
            guard settings != oldValue else { return }
            let valid = settings.validated()
            store.settings = valid
            onChange?(oldValue, valid)
        }
    }
    /// Recusa do gravador ou "outro app já usa esse atalho".
    @Published var hotKeyProblem: String?
    /// Modelo escolhido que ainda não está no Mac (mostra a linha de download).
    @Published var modelToInstall: WhisperModel?
    /// O instalador do app (o mesmo da primeira execução: um download por modelo).
    let installer: ModelInstaller
    var models: ModelStore { installer.store }
    /// Pasta com modelos que já existem no Mac (benchmark), se houver.
    let reusableFolder: URL?

    var onChange: ((_ old: FalaiSettings, _ new: FalaiSettings) -> Void)?
    var onRecordingHotKey: ((Bool) -> Void)?

    /// "Abrir no login": o plist do LaunchAgent existe (relido em `reload`).
    @Published private(set) var opensAtLogin = false
    @Published private(set) var loginProblem: String?
    /// Só o app instalado em `~/Library/Falai` liga o login (no build de desenvolvimento
    /// o interruptor fica desligado e explica por quê).
    let loginAvailable: Bool

    private let store: SettingsStore
    private let loginItem: LoginItem

    init(store: SettingsStore, installer: ModelInstaller, reusableFolder: URL?, loginItem: LoginItem, runningBundle: URL) {
        self.store = store
        self.installer = installer
        self.reusableFolder = reusableFolder
        self.loginItem = loginItem
        loginAvailable = loginItem.isAvailable(runningBundle: runningBundle)
        settings = store.settings
        opensAtLogin = loginItem.isEnabled
    }

    /// Lê de novo do disco (a janela reabre com o que está salvo).
    func reload() {
        let saved = store.settings
        if saved != settings { settings = saved }
        opensAtLogin = loginItem.isEnabled
    }

    var opensAtLoginBinding: Binding<Bool> {
        Binding(get: { self.opensAtLogin }, set: { self.setOpensAtLogin($0) })
    }

    /// Grava ou apaga o item de login; o interruptor mostra o que ficou no disco.
    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            try loginItem.setEnabled(enabled)
            loginProblem = nil
        } catch {
            loginProblem = error.localizedDescription
        }
        opensAtLogin = loginItem.isEnabled
    }

    // MARK: Modelo

    var modelSelection: Binding<WhisperModel> {
        Binding(
            get: { self.modelToInstall ?? self.settings.model },
            set: { self.choose($0) }
        )
    }

    private func choose(_ model: WhisperModel) {
        if models.isInstalled(model) {
            // Voltou para um modelo instalado: o download pedido aqui para (a linha some).
            if let pending = modelToInstall, installer.isRunning(pending) { installer.cancel(pending) }
            modelToInstall = nil
            settings.model = model
        } else {
            modelToInstall = model
        }
    }

    func canReuse(_ model: WhisperModel) -> Bool {
        guard let reusableFolder else { return false }
        return models.canReuse(model, from: reusableFolder)
    }

    /// Copia do Mac pelo instalador do app; o fim chega por `modelInstalled`, a falha pela fase.
    func reuse(_ model: WhisperModel) {
        guard let reusableFolder else { return }
        installer.install(model, from: reusableFolder)
    }

    func download(_ model: WhisperModel) {
        installer.install(model)
    }

    func cancelDownload(_ model: WhisperModel) {
        installer.cancel(model)
    }

    /// O instalador terminou `model` (de qualquer janela): passa a usá-lo se foi o pedido aqui.
    func modelInstalled(_ model: WhisperModel) {
        if modelToInstall == model { finishInstall(model) }
    }

    private func finishInstall(_ model: WhisperModel) {
        modelToInstall = nil
        settings.model = model
    }

    // MARK: Memória

    /// Opções do "Tirar da memória"; inclui o valor salvo se for outro (ex.: 1 min em teste).
    var unloadChoices: [Int?] {
        var choices: [Int?] = [5, 15, 30, 60, nil]
        if !choices.contains(settings.unloadAfterMinutes) {
            choices.insert(settings.unloadAfterMinutes, at: 0)
        }
        return choices
    }

    // MARK: Vocabulário

    @discardableResult
    func addWord(_ raw: String) -> Bool {
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !settings.vocabulary.contains(word) else { return false }
        settings.vocabulary.append(word)
        return true
    }

    func removeWord(_ word: String) {
        settings.vocabulary.removeAll { $0 == word }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var installer: ModelInstaller
    @State private var newWord = ""

    init(model: SettingsModel) {
        self.model = model
        installer = model.installer
    }

    var body: some View {
        Form {
            loginSection
            dictationSection
            modelSection
            vocabularySection
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 720)
    }

    // MARK: Ditado

    private var dictationSection: some View {
        Section {
            LabeledContent {
                HotKeyRecorder(spec: $model.settings.hotKey, problem: $model.hotKeyProblem,
                               onRecordingChanged: { model.onRecordingHotKey?($0) })
            } label: {
                Text("Atalho")
                if let problem = model.hotKeyProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .labelStyle(.titleAndIcon)
                }
            }

            Picker("Modo", selection: $model.settings.mode) {
                Text("Apertar e parar no silêncio").tag(DictationMode.toggleUntilSilence)
                Text("Segurar para falar").tag(DictationMode.holdToTalk)
            }
            .pickerStyle(.radioGroup)

            if model.settings.mode == .toggleUntilSilence {
                LabeledContent {
                    HStack(spacing: 10) {
                        Slider(value: silenceBinding, in: FalaiSettings.silenceToStopRange) {
                            EmptyView()
                        } minimumValueLabel: {
                            Text("0,8 s").font(.caption).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("4 s").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(seconds(model.settings.silenceToStop))
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                    .frame(width: 240)
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(seconds(model.settings.silenceToStop))
                } label: {
                    Text("Parar depois de")
                    Text("segundos de silêncio, depois de ter falado")
                }
            }

            Toggle(isOn: $model.settings.pressEnter) {
                Text("Apertar Enter depois de inserir")
                Text("Envia a mensagem sozinho em chats e terminais")
            }
        } header: {
            Text("Ditado")
        } footer: {
            Text(modeFooter)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// Slider contínuo (sem 33 marquinhas), gravado em passos de 0,1 s.
    private var silenceBinding: Binding<Double> {
        Binding(
            get: { model.settings.silenceToStop },
            set: { model.settings.silenceToStop = ($0 * 10).rounded() / 10 }
        )
    }

    private var modeFooter: String {
        let keys = HotKeyFormat.string(model.settings.hotKey)
        switch model.settings.mode {
        case .toggleUntilSilence:
            return "Aperte \(keys), fale e pare: o texto entra quando você fica em silêncio. Apertar de novo encerra na hora."
        case .holdToTalk:
            return "Segure \(keys) enquanto fala; o texto entra quando você solta."
        }
    }

    // MARK: Modelo

    private var modelSection: some View {
        Section("Modelo") {
            Picker(selection: model.modelSelection) {
                Text("Turbo").tag(WhisperModel.turbo)
                Text("Large").tag(WhisperModel.large)
            } label: {
                Text("Modelo")
                Text(modelCaption(model.modelSelection.wrappedValue))
            }

            if let missing = model.modelToInstall {
                installRow(missing)
            }

            Picker(selection: $model.settings.unloadAfterMinutes) {
                ForEach(model.unloadChoices, id: \.self) { minutes in
                    Text(unloadLabel(minutes)).tag(minutes)
                }
            } label: {
                Text("Tirar da memória")
                Text("Libera 1,6–3 GB. O ditado seguinte leva 1–2 s a mais para começar.")
            }
        }
    }

    @ViewBuilder
    private func installRow(_ missing: WhisperModel) -> some View {
        let size = gigabytes(missing)
        switch installer.phase(missing) {
        case .running(let progress):
            LabeledContent {
                HStack(spacing: 10) {
                    ProgressView(value: progress)
                        .frame(width: 160)
                    Text(percent(progress))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                    Button("Cancelar") { model.cancelDownload(missing) }
                }
            } label: {
                Text("Baixando o \(missing.displayName)")
                Text("\(size). Pode fechar esta janela; o \(model.settings.model.displayName) vale até terminar.")
            }
        case .copying:
            LabeledContent {
                ProgressView().controlSize(.small)
            } label: {
                Text("Copiando o \(missing.displayName)…")
                Text("No mesmo disco é instantâneo e não ocupa espaço extra.")
            }
        case .idle, .failed:
            LabeledContent {
                HStack {
                    if model.canReuse(missing) {
                        Button("Usar o que já está no Mac") { model.reuse(missing) }
                    }
                    Button("Baixar") { model.download(missing) }
                }
            } label: {
                Text("O \(missing.displayName) ainda não está neste Mac")
                if case .failed(let message) = installer.phase(missing) {
                    Text(message).foregroundStyle(.red)
                } else {
                    Text("Download de \(size). Até terminar, o \(model.settings.model.displayName) continua valendo.")
                }
            }
        }
    }

    private func modelCaption(_ m: WhisperModel) -> String {
        switch m {
        case .turbo: "Rápido e preciso. O recomendado."
        case .large: "Um pouco mais preciso em nomes e siglas, bem mais lento."
        }
    }

    private func unloadLabel(_ minutes: Int?) -> String {
        guard let minutes else { return "Nunca" }
        return minutes == 1 ? "Após 1 minuto parado" : "Após \(minutes) minutos parado"
    }

    // MARK: Vocabulário

    private var vocabularySection: some View {
        Section {
            if model.settings.vocabulary.isEmpty {
                Text("Nenhuma palavra ainda.")
                    .foregroundStyle(.secondary)
            }
            if !model.settings.vocabulary.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(model.settings.vocabulary, id: \.self) { word in
                        WordChip(word: word) { model.removeWord(word) }
                    }
                }
                .padding(.vertical, 2)
            }
            HStack {
                TextField("Nova palavra", text: $newWord, prompt: Text("Nova palavra, ex.: Pix"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Adicionar", action: add)
                    .disabled(!canAdd)
            }
            if isDuplicate {
                Text("“\(trimmedWord)” já está na lista.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Vocabulário")
        } footer: {
            Text("Nomes, siglas e termos que você usa. O Falaí passa a escrever do seu jeito no próximo ditado.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Abertura

    private var loginSection: some View {
        Section {
            Toggle(isOn: model.opensAtLoginBinding) {
                Text("Abrir no login")
                Text(model.loginAvailable
                     ? "O Falaí abre sozinho quando você entra no Mac."
                     : "Disponível no Falaí instalado com scripts/instalar.sh.")
                if let problem = model.loginProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .labelStyle(.titleAndIcon)
                }
            }
            .disabled(!model.loginAvailable)
        } header: {
            Text("Abertura")
        }
    }

    private var trimmedWord: String { newWord.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isDuplicate: Bool { model.settings.vocabulary.contains(trimmedWord) }
    private var canAdd: Bool { !trimmedWord.isEmpty && !isDuplicate }

    private func add() {
        if model.addWord(newWord) { newWord = "" }
    }

    private func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "pt_BR"))) + " s"
    }
}

/// Uma palavra do vocabulário: texto + botão de remover, como um token do Mail.
private struct WordChip: View {
    let word: String
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(word)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remover \(word)")
            .accessibilityLabel("Remover \(word)")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quaternary))
    }
}

/// Itens em linhas que quebram quando acabam a largura.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map { $0.height }.reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// "1,6 GB" / "3,1 GB".
func gigabytes(_ model: WhisperModel) -> String {
    ModelInstaller.approximateGB(model).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "pt_BR"))) + " GB"
}

/// "40%" sem casas decimais, para a barra.
func percent(_ value: Double) -> String {
    "\(Int((value * 100).rounded(.down)))%"
}

extension WhisperModel {
    var displayName: String {
        switch self {
        case .turbo: "Turbo"
        case .large: "Large"
        }
    }
}

/// Janela comum para Ajustes e primeira execução (app de barra de menu: traz para frente).
@MainActor
final class HostedWindow {
    private var window: NSWindow?
    private let title: String
    private let make: () -> AnyView
    private var closeObserver: NSObjectProtocol?
    /// A janela fechou (botão vermelho, ⌘W ou `close()`).
    var onClose: (() -> Void)?

    init(title: String, make: @escaping () -> AnyView) {
        self.title = title
        self.make = make
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: make())
            let window = NSWindow(contentViewController: host)
            window.title = title
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose?() }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}
