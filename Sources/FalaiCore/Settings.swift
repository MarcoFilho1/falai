import Foundation

public enum DictationMode: String, Codable {
    case toggleUntilSilence, holdToTalk
}

public enum WhisperModel: String, Codable, CaseIterable {
    case turbo = "ggml-large-v3-turbo.bin"
    case large = "ggml-large-v3.bin"
}

/// Atalho global: código de tecla virtual + modificadores do Carbon.
public struct HotKeySpec: Codable, Equatable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// ⌃⌥D (kVK_ANSI_D = 2, controlKey = 0x1000, optionKey = 0x0800).
    public static let `default` = HotKeySpec(keyCode: 2, carbonModifiers: 0x1000 | 0x0800)

    /// Modificadores do Carbon.
    public static let command: UInt32 = 0x0100
    public static let shift: UInt32 = 0x0200
    public static let option: UInt32 = 0x0800
    public static let control: UInt32 = 0x1000

    /// Atalhos do PoupAI: ⌃⌥Espaço e ⌃⌥V.
    public static let reservedByPoupAI = [
        HotKeySpec(keyCode: 49, carbonModifiers: control | option),
        HotKeySpec(keyCode: 9, carbonModifiers: control | option),
    ]

    /// Por que esta combinação não serve de atalho (`nil` = serve). Só ⇧ não basta:
    /// tomaria uma letra maiúscula de todos os apps.
    public var problem: HotKeyProblem? {
        if carbonModifiers & (Self.command | Self.option | Self.control) == 0 { return .needsModifier }
        // Só ⌘ (ou ⌘⇧): ⌘W, ⌘Q, ⌘V, ⌘⇧Z… viraria atalho global e sumiria de todos os apps.
        if carbonModifiers & (Self.option | Self.control) == 0 { return .commandOnly }
        if Self.reservedByPoupAI.contains(self) { return .usedByPoupAI }
        return nil
    }
}

public enum HotKeyProblem: Equatable {
    case needsModifier, commandOnly, usedByPoupAI

    public var message: String {
        switch self {
        case .needsModifier: "Inclua ⌘, ⌥ ou ⌃ na combinação"
        case .commandOnly: "Só ⌘ é dos atalhos dos apps — inclua ⌥ ou ⌃"
        case .usedByPoupAI: "Atalho já usado pelo PoupAI — escolha outro"
        }
    }
}

public struct FalaiSettings: Codable, Equatable {
    public var hotKey: HotKeySpec = .default
    public var mode: DictationMode = .toggleUntilSilence
    public var silenceToStop: Double = 1.5
    public var silenceBeforeSpeech: Double = 6
    public var pressEnter = false
    public var model: WhisperModel = .turbo
    public var vocabulary: [String] = ["PoupAI", "PR", "merge", "branch", "develop", "commit", "pull request", "overlay", "iFood", "caixinha"]
    /// `nil` = modelo sempre carregado.
    public var unloadAfterMinutes: Int? = 15
    public var historySize = 20

    /// Faixa aceita para o silêncio que encerra o ditado depois de ter falado.
    public static let silenceToStopRange: ClosedRange<Double> = 0.8...4

    public init() {}

    public static let defaults = FalaiSettings()

    /// Valores fora do lugar voltam ao padrão (≤ 0, NaN) ou ficam dentro da faixa:
    /// um limite 0 encerraria o ditado na hora. Vocabulário sem vazios nem repetidos.
    public func validated() -> FalaiSettings {
        let d = Self.defaults
        var v = self
        v.silenceToStop = silenceToStop.isFinite && silenceToStop > 0
            ? min(max(silenceToStop, Self.silenceToStopRange.lowerBound), Self.silenceToStopRange.upperBound)
            : d.silenceToStop
        if !(silenceBeforeSpeech.isFinite && silenceBeforeSpeech > 0) { v.silenceBeforeSpeech = d.silenceBeforeSpeech }
        if historySize <= 0 { v.historySize = d.historySize }
        if let minutes = unloadAfterMinutes, minutes <= 0 { v.unloadAfterMinutes = d.unloadAfterMinutes }
        var seen = Set<String>()
        v.vocabulary = vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return v
    }

    // Decodificação tolerante: campo ausente ou com valor desconhecido fica no padrão, sem
    // perder o resto (o vocabulário do usuário sobrevive a versões novas e antigas).
    private enum CodingKeys: String, CodingKey {
        case hotKey, mode, silenceToStop, silenceBeforeSpeech, pressEnter, model, vocabulary, unloadAfterMinutes, historySize
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.defaults
        hotKey = (try? c.decodeIfPresent(HotKeySpec.self, forKey: .hotKey)) ?? d.hotKey
        mode = (try? c.decodeIfPresent(DictationMode.self, forKey: .mode)) ?? d.mode
        silenceToStop = (try? c.decodeIfPresent(Double.self, forKey: .silenceToStop)) ?? d.silenceToStop
        silenceBeforeSpeech = (try? c.decodeIfPresent(Double.self, forKey: .silenceBeforeSpeech)) ?? d.silenceBeforeSpeech
        pressEnter = (try? c.decodeIfPresent(Bool.self, forKey: .pressEnter)) ?? d.pressEnter
        model = (try? c.decodeIfPresent(WhisperModel.self, forKey: .model)) ?? d.model
        vocabulary = (try? c.decodeIfPresent([String].self, forKey: .vocabulary)) ?? d.vocabulary
        // Ausente = padrão (15); `null` explícito = sempre carregado.
        if c.contains(.unloadAfterMinutes) {
            unloadAfterMinutes = (try? c.decodeNil(forKey: .unloadAfterMinutes)) == true
                ? nil
                : (try? c.decode(Int.self, forKey: .unloadAfterMinutes)) ?? d.unloadAfterMinutes
        } else {
            unloadAfterMinutes = d.unloadAfterMinutes
        }
        historySize = (try? c.decodeIfPresent(Int.self, forKey: .historySize)) ?? d.historySize
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hotKey, forKey: .hotKey)
        try c.encode(mode, forKey: .mode)
        try c.encode(silenceToStop, forKey: .silenceToStop)
        try c.encode(silenceBeforeSpeech, forKey: .silenceBeforeSpeech)
        try c.encode(pressEnter, forKey: .pressEnter)
        try c.encode(model, forKey: .model)
        try c.encode(vocabulary, forKey: .vocabulary)
        try c.encode(unloadAfterMinutes, forKey: .unloadAfterMinutes) // grava `null` (sempre carregado)
        try c.encode(historySize, forKey: .historySize)
    }
}

public final class SettingsStore {
    private static let key = "falai.settings"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var settings: FalaiSettings {
        get {
            guard let data = defaults.data(forKey: Self.key),
                  let decoded = try? JSONDecoder().decode(FalaiSettings.self, from: data) else {
                return .defaults
            }
            return decoded.validated()
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue.validated()) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }
}
