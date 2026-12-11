import Core
import Foundation
import KanaKanjiConverterModuleWithDefaultDictionary

/// 入力先 1 つ分の入力処理。azooKeyMac の `azooKeyMacInputController` に相当する。
///
/// キー入力を Core に渡し、返ってきた `ClientAction` を `SegmentsManager` と入力先アプリに反映する。
/// 状態遷移と変換は Core が決めるので、ここでは Core の指示を IBus の操作に写すだけにする。
@MainActor
public final class EngineSession {
    private let host: ConverterHost
    private let segmentsManager: SegmentsManager
    private let surroundingTextStore = SurroundingTextStore()
    private weak var client: (any EngineClient)?

    public private(set) var inputState: InputState = .none {
        didSet {
            if self.inputState == .none {
                self.endTemporaryEnglish()
            }
        }
    }
    public private(set) var inputLanguage: InputLanguage
    private var clientMarkedTextTracker = ClientMarkedTextTracker()
    private var candidateList = CandidateListState()
    private var lastAuxiliaryText: String?

    /// Shift を押した英字で打ち始めた語を、確定するまで英字のまま入れている最中か。
    ///
    /// 本家にはない Ubuntu 版だけの挙動で、規則は Mozc に合わせている。
    /// 入力モードの表示は「あ」のままで、未確定文字列がなくなると日本語に戻る。
    private var temporaryEnglish = false
    /// Shift を押した英字が続いた数。2 文字以上続いたあとの小文字は日本語に戻す (「AIが」)
    private var shiftedLetterCount = 0

    /// 入力し始めてから打った小文字の並び。小文字の英字以外を打ったあとは追わないので nil
    private var typedLetters: String? = ""
    /// 小文字で打った英単語を英字のまま見せているとき、`typedLetters` の先頭から何文字が英単語か。
    /// ローマ字として変換しているときは nil。本家にはない Ubuntu 版だけの挙動
    private var englishWordLength: Int?

    /// キーの解釈に使う入力モード。一時的に英字を入れているあいだは英数として扱う
    private var effectiveInputLanguage: InputLanguage {
        self.temporaryEnglish ? .english : self.inputLanguage
    }

    public init(host: ConverterHost, client: any EngineClient) {
        self.host = host
        self.client = client
        self.inputLanguage = host.inputLanguage
        self.segmentsManager = host.makeSegmentsManager()
        self.segmentsManager.delegate = self.surroundingTextStore
    }

    // MARK: - IBus からの通知

    public func enable() {
        self.host.reloadSettings()
        CustomInputTableStore.registerIfExists()
        self.segmentsManager.activate()
        self.client?.updateInputMode(self.inputLanguage)
    }

    public func focusIn() {
        self.host.reloadSettings()
        CustomInputTableStore.registerIfExists()
        self.segmentsManager.activate()
        // 別の入力先で切り替えた入力モードを引き継ぐ
        if self.inputState == .none, self.inputLanguage != self.host.inputLanguage {
            self.inputLanguage = self.host.inputLanguage
        }
        self.client?.updateInputMode(self.inputLanguage)
    }

    public func focusOut() {
        // 表示中の未確定文字列は、入力先アプリが確定する (IBUS_ENGINE_PREEDIT_COMMIT)。
        // こちらは状態だけを片付ける。
        self.discardCompositionCommittedByClient()
        self.segmentsManager.deactivate(flushLearningData: false)
        self.host.scheduleLearningDataCommit()
    }

    /// 入力先アプリが入力をリセットした (マウスでカーソルを動かした、など)
    public func reset() {
        self.discardCompositionCommittedByClient()
    }

    public func disable() {
        self.discardCompositionCommittedByClient()
        self.segmentsManager.deactivate(flushLearningData: true)
    }

    public func setSurroundingText(_ surroundingText: SurroundingText?) {
        self.surroundingTextStore.set(surroundingText)
    }

    /// - Returns: キーを消費したか。false のとき、キーは入力先アプリに渡る
    public func processKeyEvent(keyval: UInt32, keycode: UInt32, state: UInt32) -> Bool {
        if KeyTranslator.isRelease(state: state) || KeyTranslator.isModifierKey(keyval: keyval) {
            return false
        }
        self.host.postponeLearningDataCommit()
        self.updateTemporaryEnglish(keyval: keyval, state: state)
        defer {
            if self.inputState == .none {
                self.endTemporaryEnglish()
            }
        }

        let keyLanguage = self.effectiveInputLanguage
        let eventCore = KeyTranslator.translate(keyval: keyval, state: state, inputLanguage: keyLanguage)
        let userAction = UserAction.getUserAction(eventCore: eventCore, inputLanguage: keyLanguage)

        // 英数モードで未確定文字列がないとき、文字はアプリに直接入力させる。
        // IME から確定すると、キーリピートやアプリ側のキー操作と食い違うことがある。
        if self.inputLanguage == .english, self.inputState == .none {
            switch userAction {
            case .input, .number, .space:
                return false
            default:
                break
            }
        }

        if self.handleTypedLetters(keyval: keyval, state: state, userAction: userAction) {
            return true
        }

        let (clientAction, clientActionCallback) = self.inputState.event(
            eventCore: eventCore,
            userAction: userAction,
            // 入力していない状態の英数モードは、Core が未確定文字列を作らずに直接入力する。
            // 一時的な英字も未確定文字列として始めたいので、打ち始めだけは本来のモードを渡す
            inputLanguage: self.inputState == .none ? self.inputLanguage : keyLanguage,
            liveConversionEnabled: Config.LiveConversion().value,
            enableDebugWindow: Config.DebugWindow().value,
            enableSuggestion: false
        )
        return self.handleClientAction(clientAction, clientActionCallback: clientActionCallback)
    }

    /// 候補ウィンドウの候補がクリックされた。`index` は表示中のページ内での位置
    public func candidateClicked(index: Int) {
        guard self.inputState == .selecting || self.inputState == .composing else {
            return
        }
        self.segmentsManager.requestSelectingRow(self.candidateList.getNumberCandidate(num: index + 1))
        self.submitSelectedCandidate()
        self.inputState = self.segmentsManager.isEmpty ? .none : .previewing
        self.refresh()
    }

    public func pageUp() {
        self.selectCandidatePage(-1)
        self.refresh()
    }

    public func pageDown() {
        self.selectCandidatePage(1)
        self.refresh()
    }

    public func cursorUp() {
        guard self.inputState == .selecting else {
            return
        }
        self.segmentsManager.requestSelectingPrevCandidate()
        self.refresh()
    }

    public func cursorDown() {
        guard self.inputState == .selecting else {
            return
        }
        self.segmentsManager.requestSelectingNextCandidate()
        self.refresh()
    }

    /// パネルの入力モード表示がクリックされた
    public func toggleInputLanguage() {
        switch self.inputLanguage {
        case .japanese:
            if !self.segmentsManager.isEmpty {
                self.insertTextToClient(self.segmentsManager.commitMarkedText(inputState: self.inputState))
                self.inputState = .none
            }
            self.switchInputLanguage(.english)
        case .english:
            self.switchInputLanguage(.japanese)
        }
        self.refresh()
    }

    // MARK: - Core の指示を反映する

    private var inputStyle: InputStyle {
        switch Config.InputStyle().value {
        case .default:
            .mapped(id: .defaultRomanToKana)
        case .defaultAZIK:
            .mapped(id: .defaultAZIK)
        case .defaultKanaUS:
            .mapped(id: .defaultKanaUS)
        case .defaultKanaJIS:
            .mapped(id: .defaultKanaJIS)
        case .custom:
            if CustomInputTableStore.exists() {
                .mapped(id: .tableName(CustomInputTableStore.tableName))
            } else {
                .mapped(id: .defaultRomanToKana)
            }
        }
    }

    /// 英数モードではローマ字変換せずそのまま入力する
    private var currentInputStyle: InputStyle {
        self.effectiveInputLanguage == .english ? .direct : self.inputStyle
    }

    /// Shift を押した英字で打ち始めたら、確定するまで英字のまま入れる。
    ///
    /// - Shift を押した英字: 英字のまま入れ始める (「Apple」「Claude」)
    /// - Shift を押した英字が 2 文字以上続いたあとの小文字: 日本語に戻す (「AIが」)
    private func updateTemporaryEnglish(keyval: UInt32, state: UInt32) {
        guard self.inputLanguage == .japanese else {
            self.endTemporaryEnglish()
            return
        }
        // 文字を入れるキーだけを見る。ショートカットや Caps Lock 中の入力では何も変えない
        guard KeyTranslator.modifierFlags(state: state).isSubset(of: [.shift]),
              state & KeyTranslator.Modifier.lock == 0,
              keyval != KeyTranslator.Keysym.space,
              KeyTranslator.characters(keyval: keyval) != nil else {
            return
        }
        if self.inputState != .composing {
            // 候補の選択中などに打った文字は、新しい入力の始まりになる
            self.endTemporaryEnglish()
        }
        let isShifted = state & KeyTranslator.Modifier.shift != 0
        switch keyval {
        case 0x41...0x5a where isShifted:
            self.shiftedLetterCount += 1
            self.temporaryEnglish = true
        case 0x41...0x5a, 0x61...0x7a:
            if self.shiftedLetterCount >= 2 {
                self.temporaryEnglish = false
            }
            self.shiftedLetterCount = 0
        default:
            self.shiftedLetterCount = 0
        }
    }

    private func endTemporaryEnglish() {
        self.temporaryEnglish = false
        self.shiftedLetterCount = 0
    }

    // MARK: - 小文字で打った英単語

    /// 小文字で打った並びが英単語なら、ローマ字変換せず英字のまま未確定文字列に入れる。
    ///
    /// 扱うのは、入力し始めてから小文字の英字だけを打っているあいだ。英単語のあとに日本語を
    /// 続けたときは、英単語を英字のまま残して、続きをローマ字として入れる (「meetingを」)。
    ///
    /// - Returns: ここでキーを処理し終えたか。false のときは通常の処理に進む
    private func handleTypedLetters(keyval: UInt32, state: UInt32, userAction: UserAction) -> Bool {
        if self.inputState == .none {
            self.typedLetters = ""
            self.englishWordLength = nil
        }
        guard self.inputLanguage == .japanese,
              !self.temporaryEnglish,
              self.inputState == .none || self.inputState == .composing,
              Config.InputStyle().value == .default,
              let typed = self.typedLetters else {
            self.stopTrackingTypedLetters()
            return false
        }
        let detector = self.host.englishWordDetector
        let isLowercaseLetter = (0x61...0x7a).contains(keyval)
            && KeyTranslator.modifierFlags(state: state).isEmpty
            && state & KeyTranslator.Modifier.lock == 0

        guard isLowercaseLetter, let scalar = Unicode.Scalar(keyval) else {
            switch userAction {
            case .backspace where self.englishWordLength != nil && typed.count >= 2:
                // 英字のまま見せている語を 1 文字消す。消したあとも英単語かその書きかけなら、そのまま通常の処理に任せる
                let remaining = String(typed.dropLast())
                let wordLength = (1...remaining.count).last { detector.isEnglishWord(String(remaining.prefix($0))) }
                if let wordLength, wordLength == remaining.count || detector.hasLongerWord(startingWith: remaining) {
                    self.typedLetters = remaining
                    self.englishWordLength = wordLength
                    return false
                }
                self.rebuildComposition(english: "", japanese: remaining)
                self.typedLetters = remaining
                self.englishWordLength = nil
                return true
            case .function(.ten) where self.englishWordLength == nil && self.inputState == .composing:
                // F10 で英字に直した語は覚えておき、次からは自動で英字にする
                detector.learn(typed)
            default:
                break
            }
            // 英単語の書きかけ (「codewo」) で止まったままにしない
            self.settleTypedLetters()
            self.stopTrackingTypedLetters()
            return false
        }

        let newTyped = typed + String(Character(scalar))
        guard self.englishWordLength != nil else {
            if detector.isEnglishWord(newTyped) {
                self.rebuildComposition(english: newTyped, japanese: "")
                self.typedLetters = newTyped
                self.englishWordLength = newTyped.count
                return true
            }
            self.typedLetters = newTyped
            return false
        }

        let isWord = detector.isEnglishWord(newTyped)
        if isWord || detector.hasLongerWord(startingWith: newTyped) {
            // 英単語が続いている (「meetings」)、またはその書きかけ (「testi」)
            self.typedLetters = newTyped
            if isWord {
                self.englishWordLength = newTyped.count
            }
            self.segmentsManager.insertAtCursorPosition(String(Character(scalar)), inputStyle: .direct)
            self.refresh()
            return true
        }
        // 英単語が終わった。続きは日本語として入れる
        self.typedLetters = newTyped
        self.settleTypedLetters()
        return true
    }

    /// 英字のまま見せている並びを、英単語の部分と、そのあとに打った日本語の部分に分けて入れ直す
    private func settleTypedLetters() {
        guard let typed = self.typedLetters, let englishWordLength = self.englishWordLength else {
            return
        }
        guard typed.count > englishWordLength else {
            return
        }
        let english = String(typed.prefix(englishWordLength))
        let rest = String(typed.dropFirst(englishWordLength))
        // 「point」のあとの「o」のように、末尾の子音が次の母音とつながってかなになるときは、
        // 日本語を打っている途中だったとみなす (「ぽいんと」)
        let continuesAsJapanese = RomajiReadability.analyze(english) == .pendingTail
            && rest.first.map { "aiueo".contains($0) } == true
        if continuesAsJapanese {
            self.rebuildComposition(english: "", japanese: typed)
            self.englishWordLength = nil
        } else {
            self.rebuildComposition(english: english, japanese: rest)
            self.stopTrackingTypedLetters()
        }
    }

    private func stopTrackingTypedLetters() {
        self.typedLetters = nil
        self.englishWordLength = nil
    }

    /// 未確定文字列を、英字のままの部分と、ローマ字として変換する部分から作り直す
    private func rebuildComposition(english: String, japanese: String) {
        self.segmentsManager.stopComposition()
        if !english.isEmpty {
            self.segmentsManager.insertAtCursorPosition(english, inputStyle: .direct)
        }
        if !japanese.isEmpty {
            let pieces = japanese.flatMap { character -> [InputPiece] in
                let string = String(character)
                let eventCore = KeyEventCore(
                    modifierFlags: [],
                    characters: string,
                    charactersIgnoringModifiers: string,
                    keyCode: KeyTranslator.MacKeyCode.character
                )
                guard case .input(let pieces) = UserAction.getUserAction(eventCore: eventCore, inputLanguage: .japanese) else {
                    return []
                }
                return pieces
            }
            self.segmentsManager.insertAtCursorPosition(pieces: pieces, inputStyle: self.inputStyle)
        }
        self.inputState = .composing
        self.refresh()
    }

    // azooKeyMacInputController.handleClientAction と同じ分岐を保つ
    // swiftlint:disable:next cyclomatic_complexity
    private func handleClientAction(_ clientAction: ClientAction, clientActionCallback: ClientActionCallback) -> Bool {
        switch clientAction {
        case .showCandidateWindow:
            self.segmentsManager.requestSetCandidateWindowState(visible: true)
        case .hideCandidateWindow:
            self.segmentsManager.requestSetCandidateWindowState(visible: false)
        case .enterFirstCandidatePreviewMode:
            self.segmentsManager.insertCompositionSeparator(inputStyle: self.inputStyle, skipUpdate: false)
            self.segmentsManager.requestSetCandidateWindowState(visible: false)
        case .enterCandidateSelectionMode:
            self.segmentsManager.insertCompositionSeparator(inputStyle: self.inputStyle, skipUpdate: true)
            self.segmentsManager.update(requestRichCandidates: true)
        case .appendToMarkedText(let string):
            self.segmentsManager.insertAtCursorPosition(string, inputStyle: self.currentInputStyle)
        case .appendPieceToMarkedText(let pieces):
            self.segmentsManager.insertAtCursorPosition(pieces: pieces, inputStyle: self.currentInputStyle)
        case .insertWithoutMarkedText(let string):
            self.insertTextToClient(string)
        case .editSegment(let count):
            self.segmentsManager.editSegment(count: count)
        case .commitMarkedText:
            self.insertTextToClient(self.segmentsManager.commitMarkedText(inputState: self.inputState))
        case .commitMarkedTextAndAppendToMarkedText(let string):
            self.insertTextToClient(self.segmentsManager.commitMarkedText(inputState: self.inputState))
            self.segmentsManager.insertAtCursorPosition(string, inputStyle: self.currentInputStyle)
        case .commitMarkedTextAndAppendPieceToMarkedText(let pieces):
            self.insertTextToClient(self.segmentsManager.commitMarkedText(inputState: self.inputState))
            self.segmentsManager.insertAtCursorPosition(pieces: pieces, inputStyle: self.currentInputStyle)
        case .submitSelectedCandidate:
            self.submitSelectedCandidate()
        case .removeLastMarkedText:
            self.segmentsManager.deleteBackwardFromCursorPosition()
            self.segmentsManager.requestResettingSelection()
        case .selectPrevCandidate:
            self.segmentsManager.requestSelectingPrevCandidate()
        case .selectNextCandidate:
            self.segmentsManager.requestSelectingNextCandidate()
        case .selectCandidatePage(let count):
            self.selectCandidatePage(count)
        case .selectNumberCandidate(let num):
            self.segmentsManager.requestSelectingRow(self.candidateList.getNumberCandidate(num: num))
            self.submitSelectedCandidate()
            self.segmentsManager.requestResettingSelection()
        case .submitHiraganaCandidate:
            self.submitCandidate(self.segmentsManager.getModifiedRubyCandidate(inputState: self.inputState) {
                $0.toHiragana()
            })
        case .submitKatakanaCandidate:
            self.submitCandidate(self.segmentsManager.getModifiedRubyCandidate(inputState: self.inputState) {
                $0.toKatakana()
            })
        case .submitHankakuKatakanaCandidate:
            self.submitCandidate(self.segmentsManager.getModifiedRubyCandidate(inputState: self.inputState) {
                $0.toKatakana().applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? $0
            })
        case .submitFullWidthRomanCandidate:
            self.submitCandidate(self.segmentsManager.getModifiedRomanCandidate {
                $0.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? $0
            })
        case .submitHalfWidthRomanCandidate:
            self.submitCandidate(self.segmentsManager.getModifiedRomanCandidate {
                $0.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? $0
            })
        case .enableDebugWindow:
            self.segmentsManager.requestDebugWindowMode(enabled: true)
        case .disableDebugWindow:
            self.segmentsManager.requestDebugWindowMode(enabled: false)
        case .stopComposition:
            self.segmentsManager.stopComposition()
        case .forgetMemory:
            self.segmentsManager.forgetMemory()
        case .selectInputLanguage(let language):
            self.switchInputLanguage(language)
        case .commitMarkedTextAndSelectInputLanguage(let language):
            self.insertTextToClient(self.segmentsManager.commitMarkedText(inputState: self.inputState))
            self.switchInputLanguage(language)
        case .acceptPredictionCandidate:
            self.segmentsManager.acceptPredictionCandidate()
        case .enterUnicodeInputMode, .appendToUnicodeInput, .removeLastUnicodeInput, .cancelUnicodeInput:
            // 状態遷移は clientActionCallback が行い、表示は refreshMarkedText が更新する
            break
        case .submitUnicodeInput(let codePoint):
            if let scalar = UInt32(codePoint, radix: 16), let unicodeScalar = Unicode.Scalar(scalar) {
                self.insertTextToClient(String(Character(unicodeScalar)))
            }
        case .submitSelectedCandidateAndEnterUnicodeInputMode:
            self.submitSelectedCandidate()
            // 残りのテキストがあればひらがなのまま確定
            if !self.segmentsManager.isEmpty {
                self.insertTextToClient(self.segmentsManager.convertTarget)
                self.segmentsManager.stopComposition()
            }
        case .requestReplaceSuggestion,
             .selectNextReplaceSuggestionCandidate,
             .selectPrevReplaceSuggestionCandidate,
             .submitReplaceSuggestionCandidate,
             .hideReplaceSuggestionWindow,
             .showPromptInputWindow,
             .transformSelectedText:
            // AI による変換 (いい感じ変換) は Linux 版では未対応。enableSuggestion が false なので通常は来ない
            break
        case .consume:
            break
        case .fallthrough:
            return false
        }

        switch clientActionCallback {
        case .fallthrough:
            break
        case .transition(let inputState):
            if inputState == .none {
                self.switchInputLanguage(self.inputLanguage)
            }
            self.inputState = inputState
        case .basedOnBackspace(let ifIsEmpty, let ifIsNotEmpty), .basedOnSubmitCandidate(let ifIsEmpty, let ifIsNotEmpty):
            self.inputState = self.segmentsManager.isEmpty ? ifIsEmpty : ifIsNotEmpty
        }

        self.refresh()
        return true
    }

    private func switchInputLanguage(_ language: InputLanguage) {
        // 一時的に英字を入れている最中の切り替えは、まずそれを終わらせる。
        // Ctrl+Space や「かな」キーで、未確定文字列を保ったまま日本語に戻せる
        self.endTemporaryEnglish()
        let changed = self.inputLanguage != language
        self.inputLanguage = language
        self.host.inputLanguage = language
        if language == .english {
            self.segmentsManager.stopJapaneseInput()
        }
        if changed {
            self.client?.updateInputMode(language)
        }
    }

    private func selectCandidatePage(_ count: Int) {
        guard self.inputState == .selecting else {
            return
        }
        if count < 0, self.candidateList.getNumberCandidate(num: 1) == 0 {
            self.segmentsManager.requestSelectingAdditionalCandidates()
        } else if let row = self.candidateList.selectCandidatePage(count) {
            self.segmentsManager.requestSelectingRow(row)
        }
    }

    private func submitCandidate(_ candidate: Candidate) {
        // インサートを行う前にコンテキストを取得する
        let cleanLeftSideContext = self.segmentsManager.getCleanLeftSideContext(maxCount: 30)
        self.insertTextToClient(candidate.text)
        self.segmentsManager.prefixCandidateCommited(candidate, leftSideContext: cleanLeftSideContext ?? "")
    }

    private func submitSelectedCandidate() {
        if let candidate = self.segmentsManager.selectedCandidate {
            self.submitCandidate(candidate)
            self.segmentsManager.requestResettingSelection()
        }
    }

    /// 入力先アプリに文字列を確定させる。
    ///
    /// macOS の `insertText` と違い、IBus では確定しても未確定文字列は消えない。
    /// 残したままにすると、入力先がリセットされるたびに IBus が同じ文字列をもう一度確定する。
    /// そのため「アプリ側に未確定文字列が残っている」扱いのままにして、続く `refreshMarkedText` で消す。
    private func insertTextToClient(_ text: String) {
        guard !text.isEmpty else {
            return
        }
        self.client?.commitText(text)
    }

    /// 入力先アプリと IBus が持っている未確定文字列を消す
    private func clearClientMarkedText() {
        self.client?.updatePreedit(.empty)
        self.clientMarkedTextTracker.didSendMarkedText(markedTextIsEmpty: true)
    }

    /// 入力先アプリが未確定文字列を自分で確定したあとの片付け
    private func discardCompositionCommittedByClient() {
        guard self.inputState != .none || !self.segmentsManager.isEmpty else {
            return
        }
        if !self.segmentsManager.isEmpty {
            // 学習に反映するため、確定として扱う。文字列はアプリが確定済みなので送らない
            _ = self.segmentsManager.commitMarkedText(inputState: self.inputState)
        }
        self.segmentsManager.stopComposition()
        self.inputState = .none
        self.endTemporaryEnglish()
        // アプリ側は確定済みでも、IBus が同じ文字列を持ち続けていることがあるので、こちらからも消す
        self.clearClientMarkedText()
        self.candidateList.hide()
        self.client?.updateLookupTable(nil)
        self.updateAuxiliaryText(nil)
    }

    // MARK: - 表示の更新

    private func refresh() {
        self.refreshMarkedText()
        self.refreshCandidateWindow()
        self.refreshPredictionWindow()
    }

    private func refreshMarkedText() {
        let currentMarkedText = self.segmentsManager.getCurrentMarkedText(inputState: self.inputState)
        var text = ""
        var spans: [Preedit.Span] = []
        var offset = 0
        for part in currentMarkedText where !part.content.isEmpty {
            let length = part.content.unicodeScalars.count
            let style: Preedit.Style = switch part.focus {
            case .focused: .focused
            case .unfocused: .unfocused
            case .none: .plain
            }
            spans.append(.init(start: offset, end: offset + length, style: style))
            text += part.content
            offset += length
        }
        // 確定直後など、入力先アプリに未確定文字列が残っていないときは、空の未確定文字列を送らない
        guard self.clientMarkedTextTracker.shouldSendMarkedText(markedTextIsEmpty: text.isEmpty) else {
            return
        }
        let selectionLocation = currentMarkedText.selectionRange.location
        let cursor = if selectionLocation == NSNotFound {
            offset
        } else {
            // selectionRange は文字 (Character) 単位で作られているので、スカラー単位に直す
            String(text.prefix(selectionLocation)).unicodeScalars.count
        }
        self.client?.updatePreedit(Preedit(text: text, spans: spans, cursor: cursor))
        self.clientMarkedTextTracker.didSendMarkedText(markedTextIsEmpty: text.isEmpty)
    }

    private func refreshCandidateWindow() {
        switch self.segmentsManager.getCurrentCandidateWindow(inputState: self.inputState) {
        case .selecting(let candidates, let selectionIndex):
            self.candidateList.showCandidateIndex = true
            self.candidateList.update(
                self.segmentsManager.makeCandidatePresentations(candidates),
                selectionIndex: selectionIndex
            )
        case .composing(let candidates, let selectionIndex):
            self.candidateList.showCandidateIndex = false
            self.candidateList.update(
                self.segmentsManager.makeCandidatePresentations(candidates),
                selectionIndex: selectionIndex
            )
        case .hidden:
            self.candidateList.hide()
        }
        self.client?.updateLookupTable(self.candidateList.lookupTable)
    }

    /// 予測変換の候補を補助テキストとして出す。Tab で確定できる
    private func refreshPredictionWindow() {
        guard self.inputState == .composing else {
            self.updateAuxiliaryText(nil)
            return
        }
        let predictions = SegmentsManager.preferredPredictionCandidates(
            typoCorrectionCandidates: self.segmentsManager.requestTypoCorrectionPredictionCandidates(),
            predictionCandidates: self.segmentsManager.requestPredictionCandidates()
        )
        if let prediction = predictions.first {
            self.updateAuxiliaryText("⇥ \(prediction.displayText)")
        } else {
            self.updateAuxiliaryText(nil)
        }
    }

    private func updateAuxiliaryText(_ text: String?) {
        guard text != self.lastAuxiliaryText else {
            return
        }
        self.lastAuxiliaryText = text
        self.client?.updateAuxiliaryText(text)
    }
}

/// 入力先アプリから受け取った前後の文字列を保持し、Core に文脈として渡す
final class SurroundingTextStore: SegmentManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var surroundingText: SurroundingText?

    func set(_ surroundingText: SurroundingText?) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.surroundingText = surroundingText
    }

    private var current: SurroundingText? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.surroundingText
    }

    func getLeftSideContext(maxCount: Int) -> String? {
        guard let current = self.current else {
            return nil
        }
        let scalars = Array(current.text.unicodeScalars)
        let end = max(0, min(min(current.cursor, current.anchor), scalars.count))
        let start = max(0, end - maxCount)
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end])
        return String(view)
    }

    func getRightSideContext(maxCount: Int) -> String? {
        guard let current = self.current else {
            return nil
        }
        let scalars = Array(current.text.unicodeScalars)
        let start = max(0, min(max(current.cursor, current.anchor), scalars.count))
        guard start < scalars.count else {
            return nil
        }
        let end = min(scalars.count, start + maxCount)
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end])
        return String(view)
    }
}
