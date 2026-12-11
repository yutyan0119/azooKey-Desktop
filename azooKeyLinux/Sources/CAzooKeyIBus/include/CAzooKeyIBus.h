#ifndef C_AZOOKEY_IBUS_H
#define C_AZOOKEY_IBUS_H

// Swift 側に GLib / IBus の型を見せないため、エンジンは不透明ポインタで扱う。

#ifdef __cplusplus
extern "C" {
#endif

typedef void *AzkEngineRef;

/// IBus から呼ばれるコールバック。すべて GLib のメインループを回すスレッドで呼ばれる。
typedef struct {
    /// エンジン生成時に呼ばれる。戻り値は以降のコールバックに渡される。
    void *(*create)(AzkEngineRef engine);
    void (*destroy)(void *context);
    /// 戻り値が 0 以外ならキーを消費する。
    int (*process_key_event)(void *context, unsigned int keyval, unsigned int keycode, unsigned int state);
    void (*focus_in)(void *context);
    void (*focus_out)(void *context);
    void (*reset)(void *context);
    void (*enable)(void *context);
    void (*disable)(void *context);
    void (*page_up)(void *context);
    void (*page_down)(void *context);
    void (*cursor_up)(void *context);
    void (*cursor_down)(void *context);
    void (*candidate_clicked)(void *context, unsigned int index, unsigned int button, unsigned int state);
    /// name は "InputMode" (入力モードの切り替え) か "Setup" (設定を開く)。
    void (*property_activate)(void *context, const char *name, unsigned int state);
    /// text は UTF-8。cursor と anchor は文字数 (Unicode スカラー) での位置。
    void (*set_surrounding_text)(void *context, const char *text, unsigned int cursor, unsigned int anchor);
} AzkEngineCallbacks;

typedef enum {
    AZK_PREEDIT_STYLE_PLAIN = 0,
    AZK_PREEDIT_STYLE_UNFOCUSED = 1,
    AZK_PREEDIT_STYLE_FOCUSED = 2,
} AzkPreeditStyle;

/// start, end は文字数 (Unicode スカラー) での位置。end は含まない。
typedef struct {
    unsigned int start;
    unsigned int end;
    AzkPreeditStyle style;
} AzkPreeditSpan;

void azk_set_callbacks(const AzkEngineCallbacks *callbacks);

/// IBus に接続してメインループを回す。切断されるまで戻らない。
/// exec_by_ibus が 0 のときは、コンポーネントを自分で登録する (インストールせずに試す用)。
/// 戻り値は 0 で正常終了、1 で接続失敗。
int azk_ibus_run(int exec_by_ibus, const char *version);
void azk_ibus_quit(void);

void azk_engine_commit_text(AzkEngineRef engine, const char *text);
void azk_engine_update_preedit(
    AzkEngineRef engine,
    const char *text,
    const AzkPreeditSpan *spans,
    int span_count,
    unsigned int cursor,
    int visible
);
/// labels が NULL のときは番号を出さない。cursor が負のときは選択を表示しない。
void azk_engine_update_lookup_table(
    AzkEngineRef engine,
    const char *const *candidates,
    const char *const *labels,
    int count,
    int cursor
);
void azk_engine_hide_lookup_table(AzkEngineRef engine);
/// text が NULL のときは隠す。
void azk_engine_update_auxiliary_text(AzkEngineRef engine, const char *text);
/// トップバーなどに出す入力モードの表示を更新する。メニューには「設定…」も並べる。
void azk_engine_update_input_mode(AzkEngineRef engine, int is_japanese);
/// 入力先アプリが前後の文字列を渡せるか。
int azk_engine_supports_surrounding_text(AzkEngineRef engine);

#ifdef __cplusplus
}
#endif

#endif
