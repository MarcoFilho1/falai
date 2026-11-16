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

    public init() {}

    public static let defaults = FalaiSettings()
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
            return decoded
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }
}
