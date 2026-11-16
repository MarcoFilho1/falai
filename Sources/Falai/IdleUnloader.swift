import FalaiCore
import Foundation

/// A cada 60 s consulta o `IdlePolicy` e descarrega o modelo parado (libera ~1,6–3 GB).
/// O próximo ditado carrega de novo (1–2 s a mais só nesse).
@MainActor
final class IdleUnloader {
    private let controller: DictationController
    private let settings: SettingsStore
    private let interval: TimeInterval
    private let log: ((String) -> Void)?
    private var timer: Timer?
    private var checking = false

    init(controller: DictationController, settings: SettingsStore, interval: TimeInterval = 60,
         log: ((String) -> Void)? = nil) {
        self.controller = controller
        self.settings = settings
        self.interval = interval
        self.log = log
    }

    func start() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        guard !checking else { return }
        checking = true
        let policy = IdlePolicy(unloadAfterMinutes: settings.settings.unloadAfterMinutes)
        Task {
            if await controller.unloadModelIfIdle(policy: policy) {
                log?("modelo descarregado depois de \(policy.unloadAfterMinutes ?? 0) min sem uso")
            }
            checking = false
        }
    }
}
