#!/usr/bin/env python3
"""IBus 越しにエンジンへキーを送り、表示と確定の結果を確かめる。

run.sh が用意した専用の ibus-daemon に接続する (IBUS_ADDRESS)。
"""

import json
import os
import subprocess
import sys
import time

import gi

gi.require_version("IBus", "1.0")
from gi.repository import GLib, IBus  # noqa: E402

RETURN = 0xFF0D
SPACE = 0x20
BACKSPACE = 0xFF08
ESCAPE = 0xFF1B
MUHENKAN = 0xFF22
HENKAN = 0xFF23
F7 = 0xFFC4
DOWN = 0xFF54


class Client:
    def __init__(self) -> None:
        IBus.init()
        self.bus = IBus.Bus()
        if not self.bus.is_connected():
            sys.exit("ibus-daemon に接続できません")
        self.context = self.bus.create_input_context("azookey-e2e")
        self.context.set_capabilities(
            IBus.Capabilite.PREEDIT_TEXT
            | IBus.Capabilite.FOCUS
            | IBus.Capabilite.LOOKUP_TABLE
            | IBus.Capabilite.AUXILIARY_TEXT
            | IBus.Capabilite.PROPERTY
            | IBus.Capabilite.SURROUNDING_TEXT
        )
        self.committed: list[str] = []
        self.preedit = ""
        self.preedit_cursor = 0
        self.candidates: list[str] | None = None
        self.candidate_cursor: int | None = None
        self.mode_symbol: str | None = None
        self.property_keys: list[str] = []
        self.context.connect("commit-text", self._on_commit)
        self.context.connect("update-preedit-text", self._on_preedit)
        self.context.connect("hide-preedit-text", self._on_hide_preedit)
        self.context.connect("update-lookup-table", self._on_lookup_table)
        self.context.connect("hide-lookup-table", self._on_hide_lookup_table)
        self.context.connect("register-properties", self._on_properties)
        self.context.focus_in()

    def _on_commit(self, _context, text) -> None:
        # IBus では、確定しても入力先の未確定文字列は消えない。エンジンが消すまで残る
        self.committed.append(text.get_text())

    def _on_preedit(self, _context, text, cursor, visible) -> None:
        self.preedit = text.get_text() if visible else ""
        self.preedit_cursor = cursor

    def _on_hide_preedit(self, _context) -> None:
        self.preedit = ""

    def _on_lookup_table(self, _context, table, visible) -> None:
        if not visible:
            self.candidates = None
            self.candidate_cursor = None
            return
        count = table.get_number_of_candidates()
        self.candidates = [table.get_candidate(i).get_text() for i in range(count)]
        self.candidate_cursor = table.get_cursor_pos() if table.is_cursor_visible() else None

    def _on_hide_lookup_table(self, _context) -> None:
        self.candidates = None
        self.candidate_cursor = None

    def _on_properties(self, _context, props) -> None:
        self.property_keys = []
        while (item := props.get(len(self.property_keys))) is not None:
            self.property_keys.append(item.get_key())
        prop = props.get(0)
        if prop is not None and prop.get_symbol() is not None:
            self.mode_symbol = prop.get_symbol().get_text()

    def pump(self, seconds: float = 0.15) -> None:
        """届いているシグナルを処理する"""
        context = GLib.MainContext.default()
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            while context.pending():
                context.iteration(False)
            time.sleep(0.005)

    def set_engine(self, name: str) -> None:
        self.context.set_engine(name)
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            self.pump(0.2)
            engine = self.context.get_engine()
            if engine is not None and engine.get_name() == name:
                return
        sys.exit(f"エンジン {name} に切り替えられません")

    def press(self, keyval: int, state: int = 0) -> bool:
        handled = self.context.process_key_event(keyval, 0, state)
        self.context.process_key_event(keyval, 0, state | IBus.ModifierType.RELEASE_MASK)
        self.pump()
        return handled

    def type(self, text: str) -> None:
        for char in text:
            if not self.press(ord(char)):
                fail(f"{char!r} がエンジンに消費されませんでした")

    def refocus(self) -> None:
        """入力先を離れて戻る。設定ツールから入力先に戻ったときと同じ通知がエンジンに届く"""
        self.context.focus_out()
        self.pump(0.2)
        self.context.focus_in()
        self.pump(0.3)


def settings_command(option: str, changes: dict | None = None) -> None:
    """設定ツールと同じように、エンジンの実行ファイルを呼んで設定を書き換える"""
    subprocess.run(
        [os.environ["AZK_E2E_ENGINE"], option],
        input=None if changes is None else json.dumps(changes),
        text=True,
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


failures: list[str] = []


def fail(message: str) -> None:
    failures.append(message)
    print(f"  NG: {message}")


def expect(label: str, actual, expected) -> None:
    if actual == expected:
        print(f"  ok: {label} = {actual!r}")
    else:
        fail(f"{label}: 期待 {expected!r}、実際 {actual!r}")


def main() -> None:
    client = Client()
    client.set_engine("azookey")
    client.pump(0.5)
    expect("入力モードの表示", client.mode_symbol, "あ")

    print("ライブ変換して Enter で確定")
    client.type("nihongo")
    expect("未確定文字列", client.preedit, "日本語")
    expect("Enter を消費", client.press(RETURN), True)
    expect("確定した文字列", client.committed, ["日本語"])
    expect("確定後の未確定文字列", client.preedit, "")
    client.committed.clear()

    print("スペースで候補を出して 2 番目を確定")
    client.type("kanji")
    client.press(SPACE)
    if client.candidates is None or len(client.candidates) < 2:
        fail(f"候補が出ません: {client.candidates!r}")
    else:
        expect("選択行", client.candidate_cursor, 0)
        client.press(SPACE)
        expect("選択行 (スペース 2 回目)", client.candidate_cursor, 1)
        second = client.candidates[1]
        expect("未確定文字列は選択中の候補", client.preedit, second)
        client.press(RETURN)
        expect("確定した文字列", client.committed, [second])
        expect("候補ウィンドウ", client.candidates, None)
    client.committed.clear()

    print("F7 でカタカナ")
    client.type("azuki")
    client.press(F7)
    expect("確定した文字列", client.committed, ["アズキ"])
    client.committed.clear()

    print("Escape で取り消し")
    client.type("tesuto")
    client.press(ESCAPE)
    expect("未確定文字列", client.preedit, "")
    expect("確定した文字列", client.committed, [])

    print("確定したあとに未確定文字列を残さない")
    client.type("tenki")
    client.press(RETURN)
    expect("確定した文字列", client.committed, ["天気"])
    expect("確定後の未確定文字列", client.preedit, "")
    # 残っていると、アプリがカーソルを動かすたびに IBus が同じ文字列をもう一度確定する
    for _ in range(3):
        expect("確定後の下矢印を消費しない", client.press(DOWN), False)
        client.context.reset()
        client.pump(0.2)
        client.context.focus_out()
        client.pump(0.2)
        client.context.focus_in()
        client.pump(0.2)
    expect("リセットやフォーカスの移動で増えない", client.committed, ["天気"])
    client.committed.clear()

    print("英数モードでは素通し")
    client.press(MUHENKAN)
    expect("入力モードの表示", client.mode_symbol, "A")
    expect("a を消費しない", client.press(ord("a")), False)
    client.press(HENKAN)
    expect("入力モードの表示", client.mode_symbol, "あ")

    print("Ctrl+Space で日本語と英数を切り替える")
    expect("Ctrl+Space を消費", client.press(SPACE, IBus.ModifierType.CONTROL_MASK), True)
    expect("入力モードの表示", client.mode_symbol, "A")
    expect("a を消費しない", client.press(ord("a")), False)
    client.press(SPACE, IBus.ModifierType.CONTROL_MASK)
    expect("入力モードの表示", client.mode_symbol, "あ")

    print("大文字で打ち始めた語は英字のまま入る")
    client.press(ord("F"), IBus.ModifierType.SHIFT_MASK)
    client.type("able")
    expect("未確定文字列", client.preedit, "Fable")
    expect("入力モードの表示", client.mode_symbol, "あ")
    client.press(RETURN)
    expect("確定した文字列", client.committed, ["Fable"])
    client.committed.clear()
    client.type("ka")
    expect("確定後は日本語に戻る", client.preedit, "か")
    client.press(ESCAPE)

    if os.path.exists("/usr/share/dict/words"):
        print("小文字で打った英単語は英字のまま入る")
        client.type("meeting")
        expect("未確定文字列", client.preedit, "meeting")
        client.type("wo")
        expect("続けた日本語はかなになる", client.preedit, "meetingを")
        client.press(RETURN)
        expect("確定した文字列", client.committed, ["meetingを"])
        client.committed.clear()
        client.type("sake")
        expect("ローマ字として読める語は日本語のまま", client.preedit == "sake", False)
        client.press(ESCAPE)

    print("ショートカットは素通し")
    expect("Ctrl+C を消費しない", client.press(ord("c"), IBus.ModifierType.CONTROL_MASK), False)

    print("フォーカスが外れたら IBus が未確定文字列を確定する")
    client.type("nihongo")
    client.context.focus_out()
    client.pump(0.3)
    expect("確定した文字列", client.committed, ["日本語"])
    client.context.focus_in()
    client.pump(0.3)
    client.committed.clear()
    client.type("ka")
    expect("フォーカスを戻した後の未確定文字列", client.preedit, "か")
    client.press(ESCAPE)

    print("トップバーのメニューに設定を出す")
    expect("プロパティ", client.property_keys, ["InputMode", "Setup"])

    print("設定ツールが変えた設定は、入力先に戻ったときに反映される")
    client.type(",")
    expect("句読点 (変更前)", client.preedit, "、")
    client.press(ESCAPE)
    settings_command("--apply-settings", {"punctuationStyle": 4, "inputStyle": "defaultKanaJIS"})
    client.refocus()
    client.type("q")
    expect("かな入力 (JIS) の q", client.preedit, "た")
    client.press(ESCAPE)
    settings_command("--apply-settings", {"inputStyle": "default"})
    client.refocus()
    client.type(",")
    expect("句読点 (変更後)", client.preedit, "，")
    client.press(ESCAPE)
    settings_command("--apply-settings", {"punctuationStyle": 1})

    print("設定ツールで登録した単語が候補に出る")
    word = "設定ツール登録語"
    settings_command("--apply-settings", {"userDictionary": [{"word": word, "reading": "あずてすご"}]})
    client.refocus()
    client.type("azutesugo")
    client.press(SPACE)
    expect("候補に登録した単語がある", word in (client.candidates or []), True)
    client.press(ESCAPE)
    client.press(ESCAPE)

    print("設定ツールが頼んだ学習データのリセットに応じる")
    data_directory = os.path.join(os.environ["XDG_DATA_HOME"], "azooKey")
    memory_directory = os.path.join(data_directory, "memory")
    # 学習データは確定の 2 秒後に保存される
    client.pump(3)
    expect("リセット前は学習データがある", os.path.exists(os.path.join(memory_directory, "memory.louds")), True)
    settings_command("--reset-learning")
    client.refocus()
    expect("学習データのファイル", [name for name in os.listdir(memory_directory) if name.startswith("memory")], [])
    expect("応じた依頼を記録する", os.path.exists(os.path.join(data_directory, "learning-reset-handled")), True)

    if os.environ.get("AZK_E2E_ZENZAI") == "1":
        print("Zenzai: カーソルの左の文によって変換が変わる")
        for subject, expected in [("絵", "描き続けている"), ("小説", "書き続けている")]:
            left = f"彼の今回の{subject}はどうやら超大作のようだ。もう何日も"
            client.context.set_surrounding_text(IBus.Text.new_from_string(left), len(left), len(left))
            client.pump(0.3)
            client.type("kakituduketeiru")
            expect(f"未確定文字列 (左の文に「{subject}」)", client.preedit, expected)
            client.press(ESCAPE)
    else:
        print("Zenzai: モデルがないので確認を省きます")

    if failures:
        sys.exit(f"失敗 {len(failures)} 件")
    print("すべて成功")


if __name__ == "__main__":
    main()
