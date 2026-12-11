import AzooKeyLinuxCore
import CAzooKeyIBus
import Foundation

let version = "0.1.0"
let arguments = CommandLine.arguments.dropFirst()

if arguments.contains("--version") {
    print("ibus-engine-azookey \(version)")
    exit(0)
}
if arguments.contains("--help") {
    print("""
    使い方: ibus-engine-azookey [--ibus]

      --ibus      ibus-daemon から起動されたときに付ける
      --version   バージョンを表示する

    設定ツール (azookey-setup) が使うコマンド:

      --print-settings   設定を JSON で標準出力に書く
      --apply-settings   標準入力の JSON にある項目を保存する
      --reset-learning   学習データのリセットをエンジンに頼む

    引数なしで起動すると、動いている ibus-daemon にエンジンを登録する。
    インストールせずに試すときに使う (`ibus engine azookey` で切り替える)。
    """)
    exit(0)
}
if let status = SettingsCommand.run(arguments: Array(arguments)) {
    exit(status)
}

// 変換器の準備は時間がかかるので、最初のキー入力より前に済ませる
let host = MainActor.assumeIsolated {
    let host = ConverterHost()
    host.exportUserDictionaryAndReload(force: false)
    return host
}
IBusBridge.host = host

var callbacks = IBusBridge.makeCallbacks()
azk_set_callbacks(&callbacks)

// GLib のメインループは別スレッドで回す。メインスレッドは Core が使う
// メインキュー (@MainActor、DispatchQueue.main) の処理に充てる。
let execByIBus: Int32 = arguments.contains("--ibus") ? 1 : 0
let ibusThread = Thread {
    let status = azk_ibus_run(execByIBus, version)
    exit(status)
}
ibusThread.name = "ibus-main-loop"
ibusThread.start()

RunLoop.main.run()
