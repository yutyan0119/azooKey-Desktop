import Core
import Foundation

/// 設定ツール (`azookey-setup`) とやり取りする設定。JSON にして受け渡す。
///
/// 書き込むときは、変えたい項目だけを入れる。nil の項目には触らない。
public struct LinuxSettings: Codable, Equatable, Sendable {
    public struct UserDictionaryEntry: Codable, Equatable, Sendable {
        public var word: String
        public var reading: String
        public var hint: String?

        public init(word: String, reading: String, hint: String? = nil) {
            self.word = word
            self.reading = reading
            self.hint = hint
        }
    }

    public var liveConversion: Bool?
    public var typeBackSlash: Bool?
    public var typeHalfSpace: Bool?
    public var punctuationStyle: Config.PunctuationStyle.Value?
    public var inputStyle: Config.InputStyle.Value?
    public var learning: Config.Learning.Value?
    public var zenzaiProfile: String?
    public var zenzaiInferenceLimit: Int?
    public var debugWindow: Bool?
    public var debugPredictiveTyping: Bool?
    public var debugTypoCorrection: Bool?
    public var userDictionary: [UserDictionaryEntry]?

    public init() {}
}

/// 設定の読み書き。保存先は macOS 版と同じ `Core` の `Config` (`UserDefaults`) にする。
///
/// 設定ツールは、エンジンと同じ実行ファイルを `--print-settings` などを付けて呼び出す。
/// Linux の `UserDefaults.standard` は実行ファイルの名前でファイルを分けるので、
/// 同じ実行ファイルを使えば、エンジンと同じファイルを読み書きできる。
public enum SettingsStore {
    /// 学習データのリセットを頼むときに書き換える値のキー。Linux 版だけが使う
    public static let learningResetRequestKey = "dev.ensan.inputmethod.azooKeyLinux.preference.learning_reset_request"

    /// Zenzai が一度に推論する回数の範囲。macOS 版の設定画面と同じ
    public static let zenzaiInferenceLimitRange = 1...50

    public static func current() -> LinuxSettings {
        var settings = LinuxSettings()
        settings.liveConversion = Config.LiveConversion().value
        settings.typeBackSlash = Config.TypeBackSlash().value
        settings.typeHalfSpace = Config.TypeHalfSpace().value
        settings.punctuationStyle = Config.PunctuationStyle().value
        settings.inputStyle = Config.InputStyle().value
        settings.learning = Config.Learning().value
        settings.zenzaiProfile = Config.ZenzaiProfile().value
        settings.zenzaiInferenceLimit = Config.ZenzaiInferenceLimit().value
        settings.debugWindow = Config.DebugWindow().value
        settings.debugPredictiveTyping = Config.DebugPredictiveTyping().value
        settings.debugTypoCorrection = Config.DebugTypoCorrection().value
        settings.userDictionary = Config.UserDictionary().value.items.map {
            .init(word: $0.word, reading: $0.reading, hint: $0.nonNullHint.isEmpty ? nil : $0.nonNullHint)
        }
        return settings
    }

    /// nil でない項目を保存する。
    ///
    /// ユーザー辞書を変えたときは、変換器が読む形式への書き出しも行う。
    /// エンジンが動いていないあいだに変えた辞書も、次に起動したときに使えるようにするため。
    public static func apply(_ settings: LinuxSettings, memoryDirectoryURL: URL = LinuxPaths.memoryDirectoryURL()) throws {
        if let value = settings.liveConversion {
            Config.LiveConversion().value = value
        }
        if let value = settings.typeBackSlash {
            Config.TypeBackSlash().value = value
        }
        if let value = settings.typeHalfSpace {
            Config.TypeHalfSpace().value = value
        }
        if let value = settings.punctuationStyle {
            Config.PunctuationStyle().value = value
        }
        if let value = settings.inputStyle {
            Config.InputStyle().value = value
        }
        if let value = settings.learning {
            Config.Learning().value = value
        }
        if let value = settings.zenzaiProfile {
            Config.ZenzaiProfile().value = value
        }
        if let value = settings.zenzaiInferenceLimit {
            let range = Self.zenzaiInferenceLimitRange
            Config.ZenzaiInferenceLimit().value = min(max(value, range.lowerBound), range.upperBound)
        }
        if let value = settings.debugWindow {
            Config.DebugWindow().value = value
        }
        if let value = settings.debugPredictiveTyping {
            Config.DebugPredictiveTyping().value = value
        }
        if let value = settings.debugTypoCorrection {
            Config.DebugTypoCorrection().value = value
        }
        if let entries = settings.userDictionary {
            var value = Config.UserDictionary.default
            value.items = entries.map { .init(word: $0.word, reading: $0.reading, hint: $0.hint) }
            Config.UserDictionary().value = value
        }
        Config.userDefaults.synchronize()
        if settings.userDictionary != nil {
            try CompiledUserDictionaryStore.exportCurrentDictionaries(memoryDirectoryURL: memoryDirectoryURL)
        }
    }

    /// 学習データのリセットをエンジンに頼む。
    ///
    /// 学習データは動作中のエンジンがメモリーにも持っているので、ファイルを消すだけでは足りない。
    /// ここでは印を書き換えるだけにして、エンジンが次に設定を読み直すときに消す。
    public static func requestLearningReset() {
        Config.set(UUID().uuidString, forKey: Self.learningResetRequestKey)
        Config.userDefaults.synchronize()
    }

    static var learningResetRequest: String? {
        Config.string(forKey: Self.learningResetRequestKey)
    }

    /// ユーザー辞書の保存されている値。変わったかどうかを見分けるのに使う
    static var userDictionaryData: Data? {
        Config.data(forKey: Config.UserDictionary.key)
    }

    /// 別のプロセスが書き換えた設定を読み直す。Linux の `UserDefaults` は、これを呼ぶまで古い値を返す
    static func reloadFromDisk() {
        Config.userDefaults.synchronize()
    }
}
