import Combine
import Foundation

/// Instala modelos com progresso, um download por modelo no app inteiro.
///
/// Um só objeto (dono: o app) serve os Ajustes e a primeira execução: pedir um modelo que
/// já está baixando devolve a mesma tarefa, então nunca há dois escritores no mesmo
/// `<modelo>.partial`. O VAD também é baixado uma vez só, mesmo com dois modelos ao mesmo
/// tempo. O download continua com as janelas fechadas; `onInstalled` avisa no fim.
@MainActor
public final class ModelInstaller: ObservableObject {
    public enum Phase: Equatable {
        case idle
        /// 0…1.
        case running(Double)
        /// Copiando de uma pasta do Mac (no APFS é instantâneo; noutro disco demora).
        case copying
        case failed(String)
    }

    /// Tamanhos aproximados (para o texto e para o usuário decidir).
    nonisolated public static func approximateGB(_ model: WhisperModel) -> Double {
        switch model {
        case .turbo: 1.6
        case .large: 3.1
        }
    }

    public let store: ModelStore
    @Published public private(set) var phases: [WhisperModel: Phase] = [:]
    /// Um modelo terminou de instalar (o app carrega o modelo e avisa o usuário).
    public var onInstalled: ((WhisperModel) -> Void)?

    private var tasks: [WhisperModel: (id: UUID, task: Task<Void, Never>)] = [:]
    private var vadTask: Task<Void, Error>?

    public init(store: ModelStore) {
        self.store = store
    }

    public func phase(_ model: WhisperModel) -> Phase { phases[model] ?? .idle }

    public func isRunning(_ model: WhisperModel) -> Bool { tasks[model] != nil }

    /// Começa a instalar `model`, ou devolve o download que já está em andamento.
    @discardableResult
    public func install(_ model: WhisperModel) -> Task<Void, Never> {
        if let running = tasks[model] { return running.task }
        let id = UUID()
        phases[model] = .running(0)
        let sink = ProgressSink(installer: self, model: model, id: id)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ensureVAD()
                if !self.store.isInstalled(model) {
                    try await self.store.download(model) { sink.send($0) }
                }
                try Task.checkCancellation()
                guard self.finish(model, id: id, phase: .idle) else { return }
                self.onInstalled?(model)
            } catch is CancellationError {
                self.finish(model, id: id, phase: .idle)
            } catch {
                self.finish(model, id: id, phase: .failed(Self.describe(error)))
            }
        }
        tasks[model] = (id, task)
        return task
    }

    /// Instala `model` copiando de uma pasta do Mac, ou junta-se ao que já está em andamento
    /// (cópia ou download): nunca dois escritores no mesmo arquivo.
    @discardableResult
    public func install(_ model: WhisperModel, from folder: URL) -> Task<Void, Never> {
        if let running = tasks[model] { return running.task }
        let id = UUID()
        phases[model] = .copying
        let store = store
        let task = Task { [weak self] in
            do {
                try await store.copyExisting(model, from: folder)
                try Task.checkCancellation()
                guard let self, self.finish(model, id: id, phase: .idle) else { return }
                self.onInstalled?(model)
            } catch is CancellationError {
                self?.finish(model, id: id, phase: .idle)
            } catch {
                self?.finish(model, id: id, phase: .failed("Não deu para copiar o modelo do Mac. Tente baixar."))
            }
        }
        tasks[model] = (id, task)
        return task
    }

    public func cancel(_ model: WhisperModel) {
        tasks[model]?.task.cancel()
        tasks[model] = nil
        phases[model] = .idle
    }

    /// Fecha a rodada `id`; se ela já foi substituída (cancelada e pedida de novo), não mexe.
    @discardableResult
    private func finish(_ model: WhisperModel, id: UUID, phase: Phase) -> Bool {
        guard tasks[model]?.id == id else { return false }
        tasks[model] = nil
        phases[model] = phase
        return true
    }

    fileprivate func advance(_ model: WhisperModel, id: UUID, to value: Double) {
        guard tasks[model]?.id == id, case .running(let current) = phase(model), value > current else { return }
        phases[model] = .running(min(value, 1))
    }

    /// Um download do VAD para todos que precisarem dele ao mesmo tempo.
    private func ensureVAD() async throws {
        if store.isVADInstalled { return }
        if let vadTask { return try await vadTask.value }
        let store = store
        let task = Task { try await store.downloadVAD() }
        vadTask = task
        defer { vadTask = nil }
        try await task.value
    }

    /// Mensagem em pt-BR para a tela.
    nonisolated public static func describe(_ error: Error) -> String {
        let diskFull = "Falta espaço em disco para o modelo."
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
                return "Sem conexão com a internet. Confira e tente de novo."
            case .cannotWriteToFile, .cannotCreateFile:
                return diskFull
            default:
                return "O download falhou. Tente de novo."
            }
        }
        if let store = error as? ModelStoreError, case .badStatus(let code) = store {
            return "O servidor recusou o download (\(code)). Tente mais tarde."
        }
        if isOutOfSpace(error as NSError) { return diskFull }
        return "O download falhou. Tente de novo."
    }

    nonisolated private static func isOutOfSpace(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isOutOfSpace(underlying) }
        return false
    }
}

/// Leva o progresso da thread do URLSession ao main actor sem segurar o instalador.
private struct ProgressSink: @unchecked Sendable {
    weak var installer: ModelInstaller?
    let model: WhisperModel
    let id: UUID

    func send(_ value: Double) {
        Task { @MainActor [installer, model, id] in installer?.advance(model, id: id, to: value) }
    }
}
