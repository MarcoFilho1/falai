import AVFoundation
import Foundation

/// Fonte de áudio: entrega amostras 16 kHz mono Float (-1…1) em blocos, numa
/// thread qualquer. `onError` encerra a fonte (nada mais chega depois dele).
public protocol AudioSource: AnyObject {
    func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (Error) -> Void) throws
    func stop()
}

public enum AudioSourceError: LocalizedError, Equatable {
    case noInputDevice
    case deviceChanged
    case conversionFailed

    public var errorDescription: String? {
        switch self {
        case .noInputDevice: "Nenhum microfone disponível"
        case .deviceChanged: "O microfone mudou ou foi desconectado"
        case .conversionFailed: "Não foi possível converter o áudio"
        }
    }
}

/// Formato que o resto do app usa: 16 kHz, mono, Float32.
enum Audio16k {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// Conversor para 16 kHz mono; mistura os canais em vez de pegar só o primeiro.
    static func converter(from input: AVAudioFormat) -> AVAudioConverter? {
        let converter = AVAudioConverter(from: input, to: format)
        converter?.downmix = true
        return converter
    }

    /// Converte um buffer. `endOfStream` esvazia o resampler (arquivo inteiro); em
    /// fluxo (microfone) o conversor guarda o estado para o próximo buffer.
    static func convert(_ input: AVAudioPCMBuffer, with converter: AVAudioConverter, endOfStream: Bool) throws -> [Float] {
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw AudioSourceError.conversionFailed
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = endOfStream ? .endOfStream : .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, let data = output.floatChannelData else { throw AudioSourceError.conversionFailed }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }
}

/// Microfone padrão do sistema: tap no `inputNode` no formato do hardware,
/// convertido para 16 kHz mono. Se o motor parar por troca de dispositivo
/// (`AVAudioEngineConfigurationChange`), para e chama `onError`.
///
/// `start`/`stop` devem ser chamados na main thread; o aviso de troca também chega nela.
public final class MicrophoneSource: AudioSource {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var running = false

    public init() {}

    deinit {
        stop()
    }

    public func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (Error) -> Void) throws {
        guard !running else { return }
        let input = engine.inputNode
        let hardware = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw AudioSourceError.noInputDevice }
        guard let converter = Audio16k.converter(from: hardware) else { throw AudioSourceError.conversionFailed }
        let box = ConverterBox(converter)
        input.installTap(onBus: 0, bufferSize: 4_096, format: hardware) { [weak self] buffer, _ in
            guard !box.failures.hasFailed else { return }
            let samples = try? Audio16k.convert(buffer, with: box.converter, endOfStream: false)
            if box.failures.record(failed: samples == nil) {
                // 5 buffers seguidos sem converter: o microfone não está entregando áudio útil.
                DispatchQueue.main.async { self?.stop() }
                onError(AudioSourceError.conversionFailed)
                return
            }
            guard let samples, !samples.isEmpty else { return }
            onSamples(samples)
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, self.running else { return }
            self.stop()
            onError(AudioSourceError.deviceChanged)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            teardown()
            throw error
        }
        running = true
    }

    public func stop() {
        guard running else { return }
        running = false
        engine.stop()
        teardown()
    }

    private func teardown() {
        engine.inputNode.removeTap(onBus: 0)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// O conversor e o contador só são usados pela thread do tap (uma de cada vez).
private final class ConverterBox: @unchecked Sendable {
    let converter: AVAudioConverter
    var failures = ConversionFailureCounter(limit: 5)
    init(_ converter: AVAudioConverter) { self.converter = converter }
}

/// Um arquivo de áudio (qualquer formato que o AVAudioFile leia), convertido para
/// 16 kHz mono e entregue em blocos de 0,1 s sem esperar tempo real. Para testes e
/// para `falai-ouvir --arquivo`. `onEnd` é chamado depois do último bloco
/// (não é chamado se `stop()` veio antes).
public final class FileAudioSource: AudioSource, @unchecked Sendable {
    public static let blockSamples = 1_600

    private let url: URL
    private let lock = NSLock()
    private var stopped = false
    private var _onEnd: (@Sendable () -> Void)?

    public init(url: URL, onEnd: (@Sendable () -> Void)? = nil) {
        self.url = url
        _onEnd = onEnd
    }

    public var onEnd: (@Sendable () -> Void)? {
        get { lock.withLock { _onEnd } }
        set { lock.withLock { _onEnd = newValue } }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    public func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (Error) -> Void) throws {
        let samples = try Self.read16kMono(url)
        lock.withLock { stopped = false }
        let onEnd = self.onEnd
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var i = 0
            while i < samples.count {
                if isStopped { return }
                let end = min(i + Self.blockSamples, samples.count)
                onSamples(Array(samples[i..<end]))
                i = end
            }
            if !isStopped { onEnd?() }
        }
    }

    public func stop() {
        lock.withLock { stopped = true }
    }

    static func read16kMono(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw AudioSourceError.conversionFailed
        }
        try file.read(into: buffer)
        if format.sampleRate == 16_000, format.channelCount == 1, format.commonFormat == .pcmFormatFloat32,
           let data = buffer.floatChannelData {
            return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        }
        guard let converter = Audio16k.converter(from: format) else { throw AudioSourceError.conversionFailed }
        return try Audio16k.convert(buffer, with: converter, endOfStream: true)
    }
}

/// Conta falhas seguidas de conversão do microfone; avisa uma vez ao chegar no limite.
struct ConversionFailureCounter {
    let limit: Int
    private var consecutive = 0
    private(set) var hasFailed = false

    init(limit: Int) {
        self.limit = limit
    }

    /// Devolve true só na vez em que deve avisar o erro.
    mutating func record(failed: Bool) -> Bool {
        guard !hasFailed else { return false }
        consecutive = failed ? consecutive + 1 : 0
        if consecutive >= limit {
            hasFailed = true
            return true
        }
        return false
    }
}
