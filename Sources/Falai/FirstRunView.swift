import AppKit
import ApplicationServices
import AVFoundation
import FalaiCore
import SwiftUI

/// Primeira execução: microfone, acessibilidade e modelos. Abre sozinha se faltar algo.
@MainActor
final class FirstRunModel: ObservableObject {
    /// Pasta do benchmark com os modelos já baixados (só existe no Mac de desenvolvimento).
    static let benchmarkFolder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Desktop/things/voz-benchmark/modelos", isDirectory: true)

    @Published private(set) var microphone: AVAuthorizationStatus = .notDetermined
    @Published private(set) var accessibility = false
    @Published private(set) var modelsReady = false
    @Published var linkFailure: String?
    /// Já clicou em "Abrir Ajustes" da Acessibilidade (muda a explicação para "esperando").
    @Published private(set) var askedAccessibility = false
    /// O modelo e o atalho dos ajustes atuais (relidos em `refresh`, a janela é reaproveitada).
    @Published private(set) var model: WhisperModel
    @Published private(set) var hotKey: HotKeySpec
    /// O instalador do app (o mesmo dos Ajustes: um download por modelo).
    let installer: ModelInstaller
    var models: ModelStore { installer.store }
    private let reusableFolder: URL?
    private let settings: SettingsStore

    /// Tudo pronto e o usuário clicou em "Começar".
    var onFinished: (() -> Void)?
    /// "Usar o que já está no Mac" deixou o modelo pronto (o app carrega o modelo).
    var onModelsReady: (() -> Void)?

    private var timer: Timer?

    init(installer: ModelInstaller, settings: SettingsStore, reusableFolder: URL?) {
        self.installer = installer
        self.settings = settings
        self.reusableFolder = reusableFolder
        let current = settings.settings
        model = current.model
        hotKey = current.hotKey
        refresh()
    }

    /// A pasta do Mac tem o modelo escolhido (e um VAD, se faltar aqui).
    var canReuse: Bool {
        guard let reusableFolder else { return false }
        return models.canReuse(model, from: reusableFolder)
    }

    var isDownloading: Bool { installer.isRunning(model) }

    /// Algo falta? (decide se a janela abre na abertura do app). Não pede nada ao sistema.
    static func isNeeded(models: ModelStore, model: WhisperModel) -> Bool {
        !models.isInstalled(model) || !models.isVADInstalled
            || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
            || !AXIsProcessTrusted()
    }

    var allReady: Bool { microphone == .authorized && accessibility && modelsReady }

    /// Rechecagem a cada 1 s enquanto a janela está aberta (o usuário volta dos Ajustes do Sistema).
    func startWatching() {
        refresh()
        timer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let current = settings.settings
        if current.model != model { model = current.model }
        if current.hotKey != hotKey { hotKey = current.hotKey }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let ax = AXIsProcessTrusted()
        if ax != accessibility { accessibility = ax }
        let ready = models.isInstalled(model) && models.isVADInstalled
        if ready != modelsReady { modelsReady = ready }
    }

    // MARK: Ações (cada uma só quando o usuário clica)

    func requestMicrophone() {
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        } else {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        }
    }

    func requestAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        askedAccessibility = true
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func reuseExisting() {
        guard let reusableFolder else { return }
        linkFailure = nil
        _ = try? models.linkExisting(from: reusableFolder)
        refresh()
        if modelsReady {
            onModelsReady?()
        } else {
            linkFailure = "Não deu para usar os arquivos do Mac. Tente baixar."
        }
    }

    /// Junta-se ao download do modelo se ele já estiver baixando (ex.: pelos Ajustes).
    func download() {
        linkFailure = nil
        installer.install(model)
    }

    func cancelDownload() {
        installer.cancel(model)
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
}

struct FirstRunView: View {
    @ObservedObject var model: FirstRunModel
    @ObservedObject private var installer: ModelInstaller
    var onClose: () -> Void

    init(model: FirstRunModel, onClose: @escaping () -> Void) {
        self.model = model
        installer = model.installer
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section {
                    microphoneRow
                    accessibilityRow
                    modelsRow
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            footer
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.startWatching() }
        .onDisappear { model.stopWatching() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "waveform")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.gradient))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Deixe o Falaí pronto")
                    .font(.title2.weight(.semibold))
                Text("Três passos, uma vez só. A sua voz vira texto aqui no Mac e nada sai dele.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 4)
    }

    // MARK: Passos

    private var microphoneRow: some View {
        StepRow(done: model.microphone == .authorized, symbol: "mic.fill", title: "Microfone",
                detail: microphoneDetail) {
            if model.microphone != .authorized {
                Button(model.microphone == .notDetermined ? "Permitir" : "Abrir Ajustes") {
                    model.requestMicrophone()
                }
            }
        }
    }

    private var microphoneDetail: String {
        switch model.microphone {
        case .authorized: "Liberado."
        case .notDetermined: "Para ouvir enquanto você segura ou aperta o atalho. Nada é gravado."
        default: "Negado. Ligue o Falaí em Privacidade → Microfone."
        }
    }

    private var accessibilityRow: some View {
        StepRow(done: model.accessibility, symbol: "keyboard", title: "Acessibilidade",
                detail: model.accessibility
                    ? "Liberada."
                    : model.askedAccessibility
                        ? "Ligue o Falaí na lista dos Ajustes do Sistema. Esta janela atualiza sozinha."
                        : "Para colar o texto no app em que você está.") {
            if !model.accessibility {
                Button("Abrir Ajustes") { model.requestAccessibility() }
            }
        }
    }

    private var modelsRow: some View {
        StepRow(done: model.modelsReady, symbol: "cpu", title: "Modelo de voz", detail: modelsDetail) {
            if !model.modelsReady {
                switch installer.phase(model.model) {
                case .running(let progress):
                    HStack(spacing: 8) {
                        ProgressView(value: progress).frame(width: 90)
                        Text(percent(progress)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                        Button("Cancelar") { model.cancelDownload() }
                    }
                case .idle, .failed:
                    if model.canReuse {
                        Button("Usar o que já está no Mac") { model.reuseExisting() }
                    } else {
                        Button("Baixar") { model.download() }
                    }
                }
            }
        }
    }

    private var modelsDetail: String {
        if model.modelsReady { return "\(model.model.displayName) instalado." }
        if case .failed(let message) = installer.phase(model.model) { return message }
        if let failure = model.linkFailure { return failure }
        let size = gigabytes(model.model)
        if model.isDownloading { return "Baixando o \(model.model.displayName) (\(size)). Pode levar alguns minutos." }
        if model.canReuse { return "O \(model.model.displayName) já está neste Mac. O Falaí usa o arquivo, sem copiar." }
        return "Download único de \(size); depois tudo funciona sem internet."
    }

    // MARK: Rodapé

    private var footer: some View {
        HStack {
            if model.allReady {
                HStack(spacing: 6) {
                    Text("Aperte")
                    KeyCaps(keys: HotKeyFormat.keys(model.hotKey))
                    Text("em qualquer app para ditar.")
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            } else if model.isDownloading {
                Text("O download continua com a janela fechada; avisamos quando terminar.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.canReuse, !model.modelsReady {
                Button("Prefiro baixar (\(gigabytes(model.model)))") { model.download() }
                    .buttonStyle(.link)
            }
            Spacer()
            if !model.allReady {
                Button("Fazer depois", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            Button("Começar") {
                model.onFinished?()
                onClose()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.allReady)
        }
        .padding(.horizontal, 24)
        .padding(.top, 4)
        .padding(.bottom, 20)
    }
}

/// Um passo: ícone de estado, título e explicação de uma linha, ação à direita.
private struct StepRow<Action: View>: View {
    let done: Bool
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green.opacity(0.18) : Color.secondary.opacity(0.12))
                Image(systemName: done ? "checkmark" : symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(done ? Color.green : Color.secondary)
            }
            .frame(width: 30, height: 30)
            .animation(.easeOut(duration: 0.2), value: done)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            action
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title): \(done ? "pronto" : "pendente"). \(detail)")
    }
}
