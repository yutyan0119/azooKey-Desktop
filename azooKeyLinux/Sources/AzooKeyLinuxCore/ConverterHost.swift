import Core
import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// プロセス全体で共有する変換器と、その周辺の処理。
///
/// azooKeyMac の `AppDelegate` が持つ役割に相当する。辞書とモデルは共有し、
/// 変換中の状態は `SegmentsManager` が入力セッションごとに分ける。
@MainActor
public final class ConverterHost {
    public let kanaKanjiConverter: KanaKanjiConverter
    public let memoryDirectoryURL: URL
    public let dataDirectoryURL: URL
    public let resourcesDirectoryURL: URL

    /// 最後に選ばれた入力モード。IBus は入力先ごとにエンジンを作ることがあるので、
    /// 別のウィンドウに移っても同じモードで始められるように、プロセス全体で持つ
    public var inputLanguage: InputLanguage = .japanese

    /// 小文字で打った英単語を見分ける。辞書の読み込みに時間がかかるので、プロセス全体で共有する
    public let englishWordDetector: EnglishWordDetector

    private let learningDataCommitScheduler = DebouncedActionScheduler()

    /// 変換器に読み込ませたユーザー辞書の、設定に保存されている値
    private var loadedUserDictionaryData: Data?
    /// 最後に応じた、学習データのリセットの依頼。エンジンを起動し直しても覚えているように、ファイルにも書く
    private var handledLearningResetRequest: String?
    private var handledLearningResetRequestURL: URL {
        self.dataDirectoryURL.appendingPathComponent("learning-reset-handled", isDirectory: false)
    }
    private static let learningDataCommitDelay: TimeInterval = 2

    /// Core が読む Zenzai のモデルのファイル名。macOS 版はアプリのリソースに同梱している
    public static let zenzaiWeightFileName = "ggml-model-Q5_K_M.gguf"

    /// - Parameters:
    ///   - resourcesDirectoryURL: Zenzai のモデルを置いたディレクトリ。nil のときは `LinuxPaths` の順で探す
    ///   - englishWordDetector: nil のときはシステムの英単語辞書を読み込む
    public init(
        kanaKanjiConverter: KanaKanjiConverter = .withDefaultDictionary(),
        dataDirectoryURL: URL = LinuxPaths.dataDirectoryURL(),
        resourcesDirectoryURL: URL? = nil,
        englishWordDetector: EnglishWordDetector? = nil
    ) {
        self.englishWordDetector = englishWordDetector ?? EnglishWordDetector(dataDirectoryURL: dataDirectoryURL)
        self.kanaKanjiConverter = kanaKanjiConverter
        self.dataDirectoryURL = dataDirectoryURL
        self.memoryDirectoryURL = dataDirectoryURL.appendingPathComponent("memory", isDirectory: true)
        self.resourcesDirectoryURL = resourcesDirectoryURL ?? LinuxPaths.resourcesDirectoryURL(
            containing: Self.zenzaiWeightFileName,
            dataDirectoryURL: dataDirectoryURL
        )
        try? FileManager.default.createDirectory(at: self.memoryDirectoryURL, withIntermediateDirectories: true)
        self.handledLearningResetRequest = try? String(contentsOf: self.handledLearningResetRequestURL, encoding: .utf8)
    }

    /// Zenzai のモデルが置かれているか
    public var zenzaiWeightExists: Bool {
        FileManager.default.fileExists(
            atPath: self.resourcesDirectoryURL.appendingPathComponent(Self.zenzaiWeightFileName, isDirectory: false).path
        )
    }

    public func makeSegmentsManager() -> SegmentsManager {
        SegmentsManager(
            kanaKanjiConverter: self.kanaKanjiConverter,
            applicationDirectoryURL: self.memoryDirectoryURL,
            containerURL: self.dataDirectoryURL,
            context: .init(
                // macOS 版では常に有効。Linux ではモデルを置いたときだけ使う
                useZenzai: self.zenzaiWeightExists,
                resourcesDirectoryURL: self.resourcesDirectoryURL
            )
        )
    }

    public func scheduleLearningDataCommit() {
        self.learningDataCommitScheduler.schedule(after: Self.learningDataCommitDelay) { [weak self] in
            self?.kanaKanjiConverter.commitUpdateLearningData()
        }
    }

    public func postponeLearningDataCommit() {
        self.learningDataCommitScheduler.postponeIfScheduled(after: Self.learningDataCommitDelay)
    }

    /// 設定に保存されたユーザー辞書を変換器が読める形式に書き出し、読み込ませる
    public func exportUserDictionaryAndReload(force: Bool) {
        let memoryDirectoryURL = self.memoryDirectoryURL
        self.loadedUserDictionaryData = SettingsStore.userDictionaryData
        do {
            if force || !CompiledUserDictionaryStore.hasExportedDictionary(memoryDirectoryURL: memoryDirectoryURL) {
                try CompiledUserDictionaryStore.exportCurrentDictionaries(memoryDirectoryURL: memoryDirectoryURL)
            }
            self.kanaKanjiConverter.updateUserDictionaryURL(
                CompiledUserDictionaryStore.directoryURL(memoryDirectoryURL: memoryDirectoryURL),
                forceReload: true
            )
        } catch {
            FileHandle.standardError.write(Data("azooKey: ユーザー辞書を書き出せません: \(error)\n".utf8))
        }
    }

    // MARK: - 設定ツールによる変更

    /// 設定ツールが書き換えた設定を読み直す。入力先にフォーカスが移るたびに呼ぶ。
    ///
    /// 設定ツールは別のプロセスなので、変更を知らせる代わりに、ここで保存先を読み直す。
    /// 設定ツールから入力先に戻るときには必ずフォーカスが移るので、変更は入力を始める前に反映される。
    public func reloadSettings() {
        SettingsStore.reloadFromDisk()
        if SettingsStore.userDictionaryData != self.loadedUserDictionaryData {
            self.exportUserDictionaryAndReload(force: true)
        }
        if let request = SettingsStore.learningResetRequest, request != self.handledLearningResetRequest {
            self.resetLearningData()
            self.handledLearningResetRequest = request
            try? request.write(to: self.handledLearningResetRequestURL, atomically: true, encoding: .utf8)
        }
    }

    /// 学習データを、メモリーにあるものも保存したものも消す
    public func resetLearningData() {
        self.kanaKanjiConverter.resetMemory()
        // 変換器は、起動してから一度も変換していないと保存先を知らず、ファイルを消さない。
        // その場合のために、変換器が消すのと同じファイルをここでも消す
        let suffixes = [".loudstxt3", ".loudschars2", ".memorymetadata", ".louds", ".pause", "learningMemory.txt"]
        let fileManager = FileManager.default
        let fileURLs = (try? fileManager.contentsOfDirectory(at: self.memoryDirectoryURL, includingPropertiesForKeys: nil)) ?? []
        for fileURL in fileURLs where suffixes.contains(where: { fileURL.path.hasSuffix($0) || fileURL.path.hasSuffix($0 + ".2") }) {
            try? fileManager.removeItem(at: fileURL)
        }
    }
}
