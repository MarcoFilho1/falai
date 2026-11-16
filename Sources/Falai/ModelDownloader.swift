import FalaiCore
import Foundation

/// Baixa modelos com uma barra de progresso única (usada nos Ajustes e na primeira execução).
@MainActor
final class ModelDownloader: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// 0…1 do total.
        case running(Double)
        case failed(String)
    }

    /// Tamanhos aproximados, para pesar o progresso e mostrar ao usuário.
    static func approximateGB(_ model: WhisperModel) -> Double {
        switch model {
        case .turbo: 1.6
        case .large: 3.1
        }
    }

    @Published private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// Baixa o VAD (se faltar) e os modelos pedidos, um de cada vez.
    func start(_ wanted: [WhisperModel], store: ModelStore, onDone: @escaping @MainActor () -> Void) {
        guard !isRunning else { return }
        let models = wanted.filter { !store.isInstalled($0) }
        let needsVAD = !store.isVADInstalled
        let total = max(models.map(Self.approximateGB).reduce(0, +), 0.001)
        phase = .running(0)
        let sink = ProgressSink(self)
        task = Task { [weak self] in
            do {
                if needsVAD { try await store.downloadVAD() }
                var done = 0.0
                for model in models {
                    let weight = Self.approximateGB(model) / total
                    let base = done
                    try await store.download(model) { fraction in sink.send(base + fraction * weight) }
                    done += weight
                }
                guard !Task.isCancelled else { return }
                self?.phase = .idle
                onDone()
            } catch is CancellationError {
                // `cancel()` já voltou a fase para `.idle`.
            } catch {
                self?.phase = .failed(Self.describe(error))
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    fileprivate func advance(to value: Double) {
        guard case .running(let current) = phase, value > current else { return }
        phase = .running(min(value, 1))
    }

    private static func describe(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost:
                return "Sem conexão com a internet. Confira e tente de novo."
            default:
                return "O download falhou. Tente de novo."
            }
        }
        if let store = error as? ModelStoreError, case .badStatus(let code) = store {
            return "O servidor recusou o download (\(code)). Tente mais tarde."
        }
        if (error as NSError).code == NSFileWriteOutOfSpaceError {
            return "Falta espaço em disco para o modelo."
        }
        return "O download falhou. Tente de novo."
    }
}

/// Leva o progresso da thread do URLSession ao main actor sem segurar o downloader.
private struct ProgressSink: @unchecked Sendable {
    weak var target: ModelDownloader?

    init(_ target: ModelDownloader) { self.target = target }

    func send(_ value: Double) {
        Task { @MainActor [target] in target?.advance(to: value) }
    }
}

/// "40%" sem casas decimais, para a barra.
func percent(_ value: Double) -> String {
    "\(Int((value * 100).rounded(.down)))%"
}
