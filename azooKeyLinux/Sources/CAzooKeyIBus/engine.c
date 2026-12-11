#include <ibus.h>

#include "CAzooKeyIBus.h"

#define AZK_COMPONENT_NAME "dev.ensan.inputmethod.azooKey"
#define AZK_ENGINE_NAME "azookey"
#define AZK_INPUT_MODE_PROPERTY "InputMode"
#define AZK_SETUP_PROPERTY "Setup"

typedef struct {
    IBusEngine parent;
    void *context;
} AzkEngine;

typedef struct {
    IBusEngineClass parent;
} AzkEngineClass;

G_DEFINE_TYPE(AzkEngine, azk_engine, IBUS_TYPE_ENGINE)

static AzkEngineCallbacks azk_callbacks;

void azk_set_callbacks(const AzkEngineCallbacks *callbacks) {
    azk_callbacks = *callbacks;
}

// MARK: - IBus から呼ばれる関数

static void azk_engine_constructed(GObject *object) {
    G_OBJECT_CLASS(azk_engine_parent_class)->constructed(object);
    AzkEngine *engine = (AzkEngine *)object;
    if (azk_callbacks.create) {
        engine->context = azk_callbacks.create(engine);
    }
}

static void azk_engine_destroy(IBusObject *object) {
    AzkEngine *engine = (AzkEngine *)object;
    if (engine->context && azk_callbacks.destroy) {
        azk_callbacks.destroy(engine->context);
    }
    engine->context = NULL;
    IBUS_OBJECT_CLASS(azk_engine_parent_class)->destroy(object);
}

static gboolean azk_engine_process_key_event(IBusEngine *ibus_engine, guint keyval, guint keycode, guint state) {
    AzkEngine *engine = (AzkEngine *)ibus_engine;
    if (!engine->context || !azk_callbacks.process_key_event) {
        return FALSE;
    }
    return azk_callbacks.process_key_event(engine->context, keyval, keycode, state) ? TRUE : FALSE;
}

#define AZK_FORWARD(name) \
    static void azk_engine_##name(IBusEngine *ibus_engine) { \
        AzkEngine *engine = (AzkEngine *)ibus_engine; \
        IBusEngineClass *parent = IBUS_ENGINE_CLASS(azk_engine_parent_class); \
        if (parent->name) { \
            parent->name(ibus_engine); \
        } \
        if (engine->context && azk_callbacks.name) { \
            azk_callbacks.name(engine->context); \
        } \
    }

AZK_FORWARD(focus_in)
AZK_FORWARD(focus_out)
AZK_FORWARD(reset)
AZK_FORWARD(disable)
AZK_FORWARD(page_up)
AZK_FORWARD(page_down)
AZK_FORWARD(cursor_up)
AZK_FORWARD(cursor_down)

static void azk_engine_enable(IBusEngine *ibus_engine) {
    AzkEngine *engine = (AzkEngine *)ibus_engine;
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(azk_engine_parent_class);
    if (parent->enable) {
        parent->enable(ibus_engine);
    }
    // 前後の文字列を使うことを入力先アプリに伝える。enable の中で一度呼ぶ必要がある。
    ibus_engine_get_surrounding_text(ibus_engine, NULL, NULL, NULL);
    if (engine->context && azk_callbacks.enable) {
        azk_callbacks.enable(engine->context);
    }
}

static void azk_engine_candidate_clicked(IBusEngine *ibus_engine, guint index, guint button, guint state) {
    AzkEngine *engine = (AzkEngine *)ibus_engine;
    if (engine->context && azk_callbacks.candidate_clicked) {
        azk_callbacks.candidate_clicked(engine->context, index, button, state);
    }
}

static void azk_engine_property_activate(IBusEngine *ibus_engine, const gchar *name, guint state) {
    AzkEngine *engine = (AzkEngine *)ibus_engine;
    if (engine->context && azk_callbacks.property_activate) {
        azk_callbacks.property_activate(engine->context, name, state);
    }
}

static void azk_engine_set_surrounding_text(IBusEngine *ibus_engine, IBusText *text, guint cursor, guint anchor) {
    AzkEngine *engine = (AzkEngine *)ibus_engine;
    IBusEngineClass *parent = IBUS_ENGINE_CLASS(azk_engine_parent_class);
    if (parent->set_surrounding_text) {
        parent->set_surrounding_text(ibus_engine, text, cursor, anchor);
    }
    if (engine->context && azk_callbacks.set_surrounding_text) {
        const gchar *utf8 = text ? ibus_text_get_text(text) : "";
        azk_callbacks.set_surrounding_text(engine->context, utf8 ? utf8 : "", cursor, anchor);
    }
}

static void azk_engine_class_init(AzkEngineClass *klass) {
    GObjectClass *object_class = G_OBJECT_CLASS(klass);
    IBusObjectClass *ibus_object_class = IBUS_OBJECT_CLASS(klass);
    IBusEngineClass *engine_class = IBUS_ENGINE_CLASS(klass);

    object_class->constructed = azk_engine_constructed;
    ibus_object_class->destroy = azk_engine_destroy;

    engine_class->process_key_event = azk_engine_process_key_event;
    engine_class->focus_in = azk_engine_focus_in;
    engine_class->focus_out = azk_engine_focus_out;
    engine_class->reset = azk_engine_reset;
    engine_class->enable = azk_engine_enable;
    engine_class->disable = azk_engine_disable;
    engine_class->page_up = azk_engine_page_up;
    engine_class->page_down = azk_engine_page_down;
    engine_class->cursor_up = azk_engine_cursor_up;
    engine_class->cursor_down = azk_engine_cursor_down;
    engine_class->candidate_clicked = azk_engine_candidate_clicked;
    engine_class->property_activate = azk_engine_property_activate;
    engine_class->set_surrounding_text = azk_engine_set_surrounding_text;
}

static void azk_engine_init(AzkEngine *engine) {
    engine->context = NULL;
}

// MARK: - 起動と終了

static void azk_on_disconnected(IBusBus *bus, gpointer user_data) {
    (void)bus;
    (void)user_data;
    ibus_quit();
}

int azk_ibus_run(int exec_by_ibus, const char *version) {
    ibus_init();
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) {
        g_printerr("azooKey: ibus-daemon に接続できません\n");
        g_object_unref(bus);
        return 1;
    }
    g_signal_connect(bus, "disconnected", G_CALLBACK(azk_on_disconnected), NULL);

    IBusFactory *factory = ibus_factory_new(ibus_bus_get_connection(bus));
    g_object_ref_sink(factory);
    ibus_factory_add_engine(factory, AZK_ENGINE_NAME, azk_engine_get_type());

    if (exec_by_ibus) {
        ibus_bus_request_name(bus, AZK_COMPONENT_NAME, 0);
    } else {
        IBusComponent *component = ibus_component_new(
            AZK_COMPONENT_NAME,
            "azooKey",
            version ? version : "0.0.0",
            "MIT",
            "azooKey contributors",
            "https://github.com/azooKey/azooKey-Desktop",
            "",
            "azookey"
        );
        ibus_component_add_engine(
            component,
            ibus_engine_desc_new(
                AZK_ENGINE_NAME,
                "azooKey",
                "azooKey (Japanese Input Method)",
                "ja",
                "MIT",
                "azooKey contributors",
                "",
                "default"
            )
        );
        ibus_bus_register_component(bus, component);
    }

    ibus_main();

    g_object_unref(factory);
    g_object_unref(bus);
    return 0;
}

void azk_ibus_quit(void) {
    ibus_quit();
}

// MARK: - Swift から呼ぶ関数

void azk_engine_commit_text(AzkEngineRef engine, const char *text) {
    if (!engine || !text || text[0] == '\0') {
        return;
    }
    ibus_engine_commit_text(IBUS_ENGINE(engine), ibus_text_new_from_string(text));
}

void azk_engine_update_preedit(
    AzkEngineRef engine,
    const char *text,
    const AzkPreeditSpan *spans,
    int span_count,
    unsigned int cursor,
    int visible
) {
    if (!engine) {
        return;
    }
    IBusText *ibus_text = ibus_text_new_from_string(text ? text : "");
    for (int i = 0; i < span_count; i++) {
        const AzkPreeditSpan span = spans[i];
        if (span.end <= span.start) {
            continue;
        }
        switch (span.style) {
        case AZK_PREEDIT_STYLE_FOCUSED:
            // 変換対象の文節。背景色で示す
            ibus_text_append_attribute(ibus_text, IBUS_ATTR_TYPE_FOREGROUND, 0x000000, span.start, span.end);
            ibus_text_append_attribute(ibus_text, IBUS_ATTR_TYPE_BACKGROUND, 0xD1EAFF, span.start, span.end);
            break;
        case AZK_PREEDIT_STYLE_UNFOCUSED:
        case AZK_PREEDIT_STYLE_PLAIN:
            ibus_text_append_attribute(
                ibus_text, IBUS_ATTR_TYPE_UNDERLINE, IBUS_ATTR_UNDERLINE_SINGLE, span.start, span.end
            );
            break;
        }
    }
    // フォーカスが外れたとき、表示中の未確定文字列は入力先アプリが確定する
    ibus_engine_update_preedit_text_with_mode(
        IBUS_ENGINE(engine), ibus_text, cursor, visible ? TRUE : FALSE, IBUS_ENGINE_PREEDIT_COMMIT
    );
}

void azk_engine_update_lookup_table(
    AzkEngineRef engine,
    const char *const *candidates,
    const char *const *labels,
    int count,
    int cursor
) {
    if (!engine) {
        return;
    }
    if (count <= 0) {
        ibus_engine_hide_lookup_table(IBUS_ENGINE(engine));
        return;
    }
    const guint page_size = count > 16 ? 16 : (guint)count;
    IBusLookupTable *table = ibus_lookup_table_new(page_size, cursor < 0 ? 0 : (guint)cursor, cursor >= 0, FALSE);
    ibus_lookup_table_set_orientation(table, IBUS_ORIENTATION_VERTICAL);
    for (int i = 0; i < count; i++) {
        ibus_lookup_table_append_candidate(table, ibus_text_new_from_string(candidates[i]));
        ibus_lookup_table_set_label(table, (guint)i, ibus_text_new_from_string(labels ? labels[i] : " "));
    }
    ibus_engine_update_lookup_table(IBUS_ENGINE(engine), table, TRUE);
}

void azk_engine_hide_lookup_table(AzkEngineRef engine) {
    if (!engine) {
        return;
    }
    ibus_engine_hide_lookup_table(IBUS_ENGINE(engine));
}

void azk_engine_update_auxiliary_text(AzkEngineRef engine, const char *text) {
    if (!engine) {
        return;
    }
    if (!text || text[0] == '\0') {
        ibus_engine_hide_auxiliary_text(IBUS_ENGINE(engine));
        return;
    }
    ibus_engine_update_auxiliary_text(IBUS_ENGINE(engine), ibus_text_new_from_string(text), TRUE);
}

void azk_engine_update_input_mode(AzkEngineRef engine, int is_japanese) {
    if (!engine) {
        return;
    }
    IBusProperty *property = ibus_property_new(
        AZK_INPUT_MODE_PROPERTY,
        PROP_TYPE_NORMAL,
        ibus_text_new_from_string(is_japanese ? "入力モード (あ)" : "入力モード (A)"),
        NULL,
        ibus_text_new_from_string("日本語と英数を切り替える"),
        TRUE,
        TRUE,
        PROP_STATE_UNCHECKED,
        NULL
    );
    ibus_property_set_symbol(property, ibus_text_new_from_string(is_japanese ? "あ" : "A"));
    IBusProperty *setup = ibus_property_new(
        AZK_SETUP_PROPERTY,
        PROP_TYPE_NORMAL,
        ibus_text_new_from_string("設定…"),
        NULL,
        ibus_text_new_from_string("azooKey の設定を開く"),
        TRUE,
        TRUE,
        PROP_STATE_UNCHECKED,
        NULL
    );
    IBusPropList *list = ibus_prop_list_new();
    ibus_prop_list_append(list, property);
    ibus_prop_list_append(list, setup);
    // 一覧ごと登録し直す。フォーカスを得た直後でも、表示が必ず最新になる
    ibus_engine_register_properties(IBUS_ENGINE(engine), list);
}

int azk_engine_supports_surrounding_text(AzkEngineRef engine) {
    if (!engine) {
        return 0;
    }
    return (IBUS_ENGINE(engine)->client_capabilities & IBUS_CAP_SURROUNDING_TEXT) != 0;
}
