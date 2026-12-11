# azooKey for Linux (IBus)

azooKey を Linux の IBus で動かすためのフロントエンドです。入力の状態遷移と変換は macOS 版と同じ `Core` をそのまま使い、ここでは IBus とのつなぎ込みだけを実装しています。

Ubuntu 24.04 (GNOME、IBus 1.5.29) で動作を確認しています。

## 構成

| ディレクトリ | 役割 |
| --- | --- |
| `Sources/AzooKeyLinuxCore` | キー入力を `Core` に渡し、返ってきた指示を表示と確定に反映します。`azooKeyMac` の入力コントローラーに相当します。IBus には依存しません。 |
| `Sources/CAzooKeyIBus` | `IBusEngine` のサブクラスと、Swift から呼ぶ C の関数です。 |
| `Sources/ibus-engine-azookey` | 実行ファイルです。IBus のコールバックを `AzooKeyLinuxCore` につなぎます。 |
| `setup/azookey-setup` | 設定ウィンドウです。GTK 4 と libadwaita を使う Python のスクリプトで、設定の読み書きは `ibus-engine-azookey` に任せます。 |

## ビルド

Swift 6.1 以上、IBus の開発用パッケージ、CMake、C++ コンパイラーが必要です。

```bash
sudo apt install libibus-1.0-dev cmake g++
Tools/build.sh
```

`Tools/build.sh` は、Zenzai のために次の 2 つも行います。

- llama.cpp を macOS 版と同じ版でソースからビルドします (`Tools/build-llama.sh`)。CPU で推論します。
- モデル zenz-v3.2-small (約 74 MB、CC BY-SA 4.0) を Hugging Face から取得します (`Tools/fetch-model.sh`)。macOS 版が同梱しているのと同じファイルです。

Zenzai を使わないときは `AZK_LINUX_ZENZAI=0 Tools/build.sh` とします。この 2 つを省いてビルドできます。

設定ウィンドウはビルド不要ですが、動かすには GTK 4 と libadwaita 1.4 以上の Python バインディングが必要です。

```bash
sudo apt install python3-gi gir1.2-gtk-4.0 gir1.2-adw-1
```

## インストール

```bash
sudo Tools/install.sh
ibus restart
```

「設定 → キーボード → 入力ソース」で「日本語 (azooKey)」を追加します。外すときは `sudo Tools/install.sh --uninstall` を実行します。

インストールせずに試す場合は、引数なしで起動して、動いている `ibus-daemon` にエンジンを登録します。

```bash
.build/release/ibus-engine-azookey &
ibus engine azookey
```

## キー操作

macOS 版と同じです。Linux のキーボードに合わせて、次のキーを読み替えています。

| キー | 動作 |
| --- | --- |
| 半角/全角、Ctrl+Space | 日本語と英数を切り替えます。 |
| 無変換 | 英数にします (Mac の「英数」キーに相当)。 |
| 変換、ひらがな/カタカナ | 日本語にします (Mac の「かな」キーに相当)。 |
| Alt、Super を押しながらのキー | アプリに渡します。 |

英数モードで未確定文字列がないときは、文字をアプリに直接入力させます。入力モードは、別のウィンドウに移っても引き継ぎます。

## 設定

設定ウィンドウは次のどれかで開きます。

- トップバーの入力メニューで「設定…」を選ぶ
- GNOME の「設定 → キーボード → 入力ソース」で、「日本語 (azooKey)」のメニューから「設定」を選ぶ
- アプリの一覧から「azooKey の設定」を起動する

次の項目を変えられます。

| ページ | 項目 |
| --- | --- |
| 一般 | ライブ変換、入力方式、句読点の種類、バックスラッシュの入力、半角スペースの入力、履歴学習とそのリセット |
| ユーザー辞書 | 単語と読みの登録 |
| 詳細 | Zenzai の変換プロフィールと推論上限、開発中の機能 (予測入力、入力訂正、デバッグウィンドウ) |

変更はすぐ保存されます。エンジンは入力先にフォーカスが移るたびに設定を読み直すので、設定ウィンドウから入力先に戻れば反映されています。

設定は macOS 版と同じ `Core` の `Config` が `UserDefaults` に保存します。Linux での保存先は `$XDG_CONFIG_HOME/ibus-engine-azookey.plist` (既定では `~/.config/ibus-engine-azookey.plist`) です。ファイル名が実行ファイルの名前で決まるので、設定ウィンドウは自分では書き込まず、`ibus-engine-azookey --print-settings` と `--apply-settings` で JSON を受け渡します。

## データの保存先

学習データとユーザー辞書は `$XDG_DATA_HOME/azooKey` (既定では `~/.local/share/azooKey`) に保存します。

## Zenzai

`Core` は Linux では Zenzai を切って変換エンジンに依存しています。このパッケージが変換エンジンの `Zenzai` trait を指定することで、`Core` を変えずに有効にしています。

モデル `ggml-model-Q5_K_M.gguf` は、次の順で探します。見つからなければ、従来の変換だけで動きます。

1. 環境変数 `AZOOKEY_RESOURCES_DIR` のディレクトリ
2. 実行ファイルと同じディレクトリ (`Tools/install.sh` はここに置きます)
3. `$XDG_DATA_HOME/azooKey/resources`

カーソルの前後の文を変換に使うので、入力先アプリが周辺の文字列を IBus に渡す場合は、文脈に合った変換になります。

## macOS 版との違い

- Zenzai の推論は CPU で行います。GPU は使いません。
- Zenzai の個人最適化 (入力履歴から作る言語モデル) は未対応です。
- 設定ウィンドウにあるのは、Linux 版で働く項目だけです。キーボード配列、カスタム入力テーブルの編集、システムのユーザー辞書の読み込みはありません。
- AI による変換 (いい感じ変換) は未対応です。
- 予測変換の候補は、候補ウィンドウの補助テキストに表示します。Tab で確定できます。
- フォーカスが外れると、表示中の未確定文字列は確定されます (IBus の標準の動作)。
- Shift を押した英字で打ち始めた語は、確定するまで英字のまま入ります (「Apple」「Claude Code」)。規則は Mozc と同じです。
  - 大文字が 2 文字以上続いたあとの小文字は、日本語に戻ります (「AIが」)。
  - 途中で Ctrl+Space を押すと、未確定文字列を保ったまま日本語に戻ります。
- 小文字で打ち始めた英単語も、英字のまま入ります (「meeting」「codex」)。続けて日本語を打てます (「meetingを追加」)。
  - 英単語の辞書 (`/usr/share/dict/words`、Ubuntu では `wamerican` パッケージ) に載っていて、ローマ字として読み切れない語が対象です。
  - 「sake」「token」のようにローマ字として読める語は、日本語のままです。F10 か Ctrl+' で英字に戻せます。
  - 辞書にない語は、一度 F10 か Ctrl+' で英字に戻すと覚えます。覚えた語は `$XDG_DATA_HOME/azooKey/english-words.txt` に 1 行 1 語で保存します。
  - 日本語の途中に混ぜた英単語 (「明日のmeeting」) は見分けません。

## テスト

```bash
swift test          # AzooKeyLinuxCore の単体テスト
Tools/e2e/run.sh    # 専用の ibus-daemon を立てて、IBus 越しにキーを送る
```

`Tools/e2e/run.sh` は、設定ウィンドウと同じコマンドで設定を書き換えて、動作中のエンジンに反映されることも確かめます。設定ウィンドウの画面は確かめません。インストールせずに画面を開くには、エンジンの場所を環境変数で渡します。

```bash
AZOOKEY_ENGINE="$PWD/.build/release/ibus-engine-azookey" setup/azookey-setup
```

`Tools/e2e/run.sh` は D-Bus のセッションとアドレスファイルを分けるので、使用中のデスクトップの IBus には影響しません。
