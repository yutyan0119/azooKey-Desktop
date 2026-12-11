import AzooKeyLinuxCore
import Foundation

/// 設定ツール (`azookey-setup`) から呼ばれるコマンド。設定を JSON で受け渡す
enum SettingsCommand {
    /// 引数が設定のコマンドなら実行して、終了コードを返す。そうでなければ nil
    static func run(arguments: [String]) -> Int32? {
        guard let command = arguments.first(where: { ["--print-settings", "--apply-settings", "--reset-learning"].contains($0) }) else {
            return nil
        }
        // Core は設定を読むときに標準出力へログを書くことがある。JSON に混ざらないように、
        // 標準出力は標準エラーに向け、結果は元の標準出力に書く
        let output = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        do {
            switch command {
            case "--print-settings":
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                output.write(try encoder.encode(SettingsStore.current()))
                output.write(Data("\n".utf8))
            case "--apply-settings":
                let input = FileHandle.standardInput.readDataToEndOfFile()
                try SettingsStore.apply(try JSONDecoder().decode(LinuxSettings.self, from: input))
            default:
                SettingsStore.requestLearningReset()
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("azooKey: \(error)\n".utf8))
            return 1
        }
    }
}

/// 設定ツールを起動する。トップバーのメニューで「設定」が選ばれたときに使う
enum SetupLauncher {
    /// 環境変数 `AZOOKEY_SETUP` (開発用)、実行ファイルと同じディレクトリの順で探す
    static var executableURL: URL? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["AZOOKEY_SETUP"], override.hasPrefix("/") {
            candidates.append(URL(fileURLWithPath: override, isDirectory: false))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("azookey-setup", isDirectory: false))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func launch() {
        guard let executableURL = Self.executableURL else {
            FileHandle.standardError.write(Data("azooKey: 設定ツール (azookey-setup) が見つかりません\n".utf8))
            return
        }
        let process = Process()
        process.executableURL = executableURL
        do {
            try process.run()
        } catch {
            FileHandle.standardError.write(Data("azooKey: 設定ツールを起動できません: \(error)\n".utf8))
        }
    }
}
