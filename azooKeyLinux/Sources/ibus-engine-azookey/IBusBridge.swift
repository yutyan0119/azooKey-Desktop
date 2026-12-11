import AzooKeyLinuxCore
import CAzooKeyIBus
import Core
import Foundation

/// IBus のエンジン 1 つに対応する、Swift 側の持ち物
@MainActor
final class EngineBox: EngineClient {
    private var engine: AzkEngineRef?
    private(set) var session: EngineSession!

    init(engine: AzkEngineRef, host: ConverterHost) {
        self.engine = engine
        self.session = EngineSession(host: host, client: self)
    }

    /// エンジンが破棄された。以降は IBus に触らない
    func invalidate() {
        self.engine = nil
    }

    var supportsSurroundingText: Bool {
        guard let engine else {
            return false
        }
        return azk_engine_supports_surrounding_text(engine) != 0
    }

    // MARK: - EngineClient

    func commitText(_ text: String) {
        guard let engine else {
            return
        }
        azk_engine_commit_text(engine, text)
    }

    func updatePreedit(_ preedit: Preedit) {
        guard let engine else {
            return
        }
        let spans = preedit.spans.map { span in
            let style = switch span.style {
            case .plain: AZK_PREEDIT_STYLE_PLAIN
            case .unfocused: AZK_PREEDIT_STYLE_UNFOCUSED
            case .focused: AZK_PREEDIT_STYLE_FOCUSED
            }
            return AzkPreeditSpan(start: UInt32(span.start), end: UInt32(span.end), style: style)
        }
        spans.withUnsafeBufferPointer { buffer in
            azk_engine_update_preedit(
                engine,
                preedit.text,
                buffer.baseAddress,
                Int32(buffer.count),
                UInt32(preedit.cursor),
                preedit.isEmpty ? 0 : 1
            )
        }
    }

    func updateLookupTable(_ table: LookupTable?) {
        guard let engine else {
            return
        }
        guard let table, !table.candidates.isEmpty else {
            azk_engine_hide_lookup_table(engine)
            return
        }
        Self.withCStringArray(table.candidates) { candidates in
            if let labels = table.labels {
                Self.withCStringArray(labels) { labels in
                    azk_engine_update_lookup_table(
                        engine, candidates, labels, Int32(table.candidates.count), Int32(table.cursor ?? -1)
                    )
                }
            } else {
                azk_engine_update_lookup_table(
                    engine, candidates, nil, Int32(table.candidates.count), Int32(table.cursor ?? -1)
                )
            }
        }
    }

    func updateAuxiliaryText(_ text: String?) {
        guard let engine else {
            return
        }
        azk_engine_update_auxiliary_text(engine, text)
    }

    func updateInputMode(_ language: InputLanguage) {
        guard let engine else {
            return
        }
        azk_engine_update_input_mode(engine, language == .japanese ? 1 : 0)
    }

    /// `[String]` を C の `const char *const *` として渡す
    private static func withCStringArray(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> Void) {
        let pointers = strings.map { UnsafePointer<CChar>(strdup($0)) }
        defer {
            for pointer in pointers {
                free(UnsafeMutablePointer(mutating: pointer))
            }
        }
        pointers.withUnsafeBufferPointer { buffer in
            if let baseAddress = buffer.baseAddress {
                body(baseAddress)
            }
        }
    }
}

/// IBus のコールバックを Swift の処理につなぐ。
///
/// コールバックは GLib のメインループを回すスレッドで呼ばれる。Core は `@MainActor` を前提にしているので、
/// メインスレッドに移してから処理する。キー入力は消費したかどうかを返す必要があるため、同期で待つ。
enum IBusBridge {
    nonisolated(unsafe) static var host: ConverterHost!

    private static func onMain<Result: Sendable>(_ body: @MainActor @Sendable () -> Result) -> Result {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                body()
            }
        }
    }

    private static func box(_ context: UnsafeMutableRawPointer?) -> Unmanaged<EngineBox>? {
        context.map { Unmanaged<EngineBox>.fromOpaque($0) }
    }

    /// context から `EngineBox` を取り出して、メインスレッドで処理する
    private static func withBox(_ context: UnsafeMutableRawPointer?, _ body: @MainActor @Sendable (EngineBox) -> Void) {
        guard let unmanaged = Self.box(context) else {
            return
        }
        let unmanagedBox = unmanaged
        Self.onMain {
            body(unmanagedBox.takeUnretainedValue())
        }
    }

    static func makeCallbacks() -> AzkEngineCallbacks {
        var callbacks = AzkEngineCallbacks()
        callbacks.create = { engine in
            guard let engine else {
                return nil
            }
            nonisolated(unsafe) let engineRef = engine
            let address: UInt = IBusBridge.onMain {
                let box = EngineBox(engine: engineRef, host: IBusBridge.host)
                return UInt(bitPattern: Unmanaged.passRetained(box).toOpaque())
            }
            return UnsafeMutableRawPointer(bitPattern: address)
        }
        callbacks.destroy = { context in
            guard let unmanaged = IBusBridge.box(context) else {
                return
            }
            let unmanagedBox = unmanaged
            IBusBridge.onMain {
                let box = unmanagedBox.takeRetainedValue()
                box.session.disable()
                box.invalidate()
            }
        }
        callbacks.process_key_event = { context, keyval, keycode, state in
            guard let unmanaged = IBusBridge.box(context) else {
                return 0
            }
            let unmanagedBox = unmanaged
            let handled: Bool = IBusBridge.onMain {
                unmanagedBox.takeUnretainedValue().session.processKeyEvent(keyval: keyval, keycode: keycode, state: state)
            }
            return handled ? 1 : 0
        }
        callbacks.focus_in = { context in
            IBusBridge.withBox(context) { box in
                if !box.supportsSurroundingText {
                    box.session.setSurroundingText(nil)
                }
                box.session.focusIn()
            }
        }
        callbacks.focus_out = { context in
            IBusBridge.withBox(context) { $0.session.focusOut() }
        }
        callbacks.reset = { context in
            IBusBridge.withBox(context) { $0.session.reset() }
        }
        callbacks.enable = { context in
            IBusBridge.withBox(context) { $0.session.enable() }
        }
        callbacks.disable = { context in
            IBusBridge.withBox(context) { $0.session.disable() }
        }
        callbacks.page_up = { context in
            IBusBridge.withBox(context) { $0.session.pageUp() }
        }
        callbacks.page_down = { context in
            IBusBridge.withBox(context) { $0.session.pageDown() }
        }
        callbacks.cursor_up = { context in
            IBusBridge.withBox(context) { $0.session.cursorUp() }
        }
        callbacks.cursor_down = { context in
            IBusBridge.withBox(context) { $0.session.cursorDown() }
        }
        callbacks.candidate_clicked = { context, index, _, _ in
            IBusBridge.withBox(context) { $0.session.candidateClicked(index: Int(index)) }
        }
        callbacks.property_activate = { context, name, _ in
            switch name.map({ String(cString: $0) }) {
            case "InputMode":
                IBusBridge.withBox(context) { $0.session.toggleInputLanguage() }
            case "Setup":
                SetupLauncher.launch()
            default:
                break
            }
        }
        callbacks.set_surrounding_text = { context, text, cursor, anchor in
            let surroundingText = SurroundingText(
                text: text.map { String(cString: $0) } ?? "",
                cursor: Int(cursor),
                anchor: Int(anchor)
            )
            IBusBridge.withBox(context) { $0.session.setSurroundingText(surroundingText) }
        }
        return callbacks
    }
}
