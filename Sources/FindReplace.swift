import AppKit

struct DocumentSearch {
    private let expression: NSRegularExpression
    private let isRegularExpression: Bool
    private let contextualBounds: NSRegularExpression.MatchingOptions = [.withTransparentBounds, .withoutAnchoringBounds]

    init(_ pattern: String, regex: Bool, caseSensitive: Bool, wholeWord: Bool = false) throws {
        isRegularExpression = regex
        let query = regex ? pattern : NSRegularExpression.escapedPattern(for: pattern)
        let bounded = wholeWord ? #"(?<!\w)(?:"# + query + #")(?!\w)"# : query
        expression = try NSRegularExpression(pattern: bounded, options: caseSensitive ? [] : .caseInsensitive)
    }

    func next(in text: String, from offset: Int, skipping: NSRange?, backwards: Bool = false,
              wraps: Bool = true, scope: NSRange? = nil) -> NSRange? {
        var fallback: NSRange?
        var next: NSRange?
        expression.enumerateMatches(in: text, options: contextualBounds, range: scope ?? fullRange(of: text)) { match, _, stop in
            guard let range = match?.range, range != skipping else { return }
            if backwards {
                fallback = range
                if NSMaxRange(range) <= offset { next = range }
                else if next != nil || !wraps { stop.pointee = true }
            } else {
                if fallback == nil { fallback = range }
                if range.location >= offset {
                    next = range
                    stop.pointee = true
                }
            }
        }
        return next ?? (wraps ? fallback : nil)
    }

    func count(in text: String, scope: NSRange? = nil) -> Int {
        expression.numberOfMatches(in: text, options: contextualBounds, range: scope ?? fullRange(of: text))
    }

    func replacement(in text: String, at range: NSRange, with replacement: String, scope: NSRange? = nil) -> String? {
        var selected: NSTextCheckingResult?
        expression.enumerateMatches(in: text, options: contextualBounds, range: scope ?? fullRange(of: text)) { match, _, stop in
            guard let match, match.range.location >= range.location else { return }
            if match.range == range { selected = match }
            stop.pointee = true
        }
        guard let selected else { return nil }
        return expression.replacementString(for: selected, in: text, offset: 0, template: template(replacement))
    }

    func replaceAll(in text: String, with replacement: String, scope: NSRange? = nil) -> (String, Int) {
        let output = NSMutableString(string: text)
        let count = expression.replaceMatches(in: output, options: contextualBounds,
                                              range: scope ?? fullRange(of: text), withTemplate: template(replacement))
        return (output as String, count)
    }

    func matchOffsets(in text: String, scope: NSRange?, limit: Int) throws -> [Int] {
        try matchRanges(in: text, scope: scope, limit: limit, includesEmpty: true).map(\.location)
    }

    func matchRanges(in text: String, scope: NSRange?, limit: Int, includesEmpty: Bool = false) throws -> [NSRange] {
        var ranges: [NSRange] = []
        expression.enumerateMatches(in: text, options: contextualBounds, range: scope ?? fullRange(of: text)) { result, _, stop in
            guard !Task.isCancelled else { stop.pointee = true; return }
            guard let result, includesEmpty || result.range.length > 0 else { return }
            ranges.append(result.range)
            if ranges.count > limit { stop.pointee = true }
        }
        try Task.checkCancellation()
        guard ranges.count <= limit else { throw WorkspaceSearchError.tooManyMatches }
        return ranges
    }

    func matches(in text: String, replacingWith replacement: String?, limit: Int) throws -> [WorkspaceMatch] {
        var matches: [WorkspaceMatch] = []
        let replacement = replacement.map { template($0) }
        expression.enumerateMatches(in: text, range: fullRange(of: text)) { result, _, stop in
            if Task.isCancelled || matches.count > limit {
                stop.pointee = true
                return
            }
            guard let result else { return }
            let value = replacement.map { expression.replacementString(for: result, in: text, offset: 0, template: $0) }
            matches.append(WorkspaceMatch(range: result.range, replacement: value))
        }
        try Task.checkCancellation()
        guard matches.count <= limit else { throw WorkspaceSearchError.tooManyMatches }
        return matches
    }

    private func fullRange(of text: String) -> NSRange {
        NSRange(location: 0, length: text.utf16.count)
    }

    private func template(_ replacement: String) -> String {
        isRegularExpression ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
    }
}

final class FindReplacePanel: NSWindowController, NSTextFieldDelegate {
    private weak var editor: NSTextView?
    private let revealInSource: ((Int) -> Void)?
    private let bookmarkMatches: (([Int]) -> Int)?
    private let markMatches: (([NSRange], SearchMarkColor) -> Bool)?
    private let query = NSTextField(string: "")
    private let replacement = NSTextField(string: "")
    private let status = NSTextField(labelWithString: "")
    private let regex = NSButton(checkboxWithTitle: "Регулярное выражение", target: nil, action: nil)
    private let caseSensitive = NSButton(checkboxWithTitle: "Учитывать регистр", target: nil, action: nil)
    private let wholeWord = NSButton(checkboxWithTitle: "Только целые слова", target: nil, action: nil)
    private let inSelection = NSButton(checkboxWithTitle: "Только в выделении", target: nil, action: nil)
    private let wrap = NSButton(checkboxWithTitle: "По кругу", target: nil, action: nil)
    private var selectionScope: NSRange?
    private var scopeInvalidated = false
    private var isReplacing = false
    private var lastMatch: NSRange?
    private var scan: Task<Void, Never>?

    init(editor: NSTextView, initialQuery: String, revealInSource: ((Int) -> Void)? = nil,
         bookmarkMatches: (([Int]) -> Int)? = nil,
         markMatches: (([NSRange], SearchMarkColor) -> Bool)? = nil) {
        self.editor = editor
        self.revealInSource = revealInSource
        self.bookmarkMatches = bookmarkMatches
        self.markMatches = markMatches
        let selection = editor.selectedRange()
        selectionScope = selection.length > 0 ? selection : nil
        super.init(window: NSPanel(contentRect: NSRect(x: 0, y: 0, width: 610, height: 253),
                                   styleMask: [.titled], backing: .buffered, defer: false))
        window?.appearance = editor.window?.effectiveAppearance
        window?.title = "Найти и заменить"
        query.stringValue = initialQuery
        query.placeholderString = "Найти в текущем документе"
        query.setAccessibilityLabel("Найти")
        query.delegate = self
        replacement.placeholderString = "Заменить на"
        replacement.setAccessibilityLabel("Заменить на")
        inSelection.isEnabled = selectionScope != nil
        inSelection.toolTip = "Искать только в тексте, выделенном до открытия окна."
        wrap.state = .on
        wrap.toolTip = "После конца области продолжать с начала и наоборот."
        for option in [regex, caseSensitive, wholeWord, inSelection, wrap] {
            option.target = self
            option.action = #selector(resetMatch)
        }
        if let storage = editor.textStorage {
            NotificationCenter.default.addObserver(self, selector: #selector(sourceChanged(_:)),
                                                   name: NSTextStorage.didProcessEditingNotification, object: storage)
        }

        let close = NSButton(title: "Готово", target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1b}"
        let next = NSButton(title: "Найти далее", target: self, action: #selector(findNext))
        next.keyEquivalent = "\r"
        let previous = NSButton(title: "Найти выше", target: self, action: #selector(findPrevious))
        previous.keyEquivalent = "\r"
        previous.keyEquivalentModifierMask = [.shift]
        let count = NSButton(title: "Посчитать", target: self, action: #selector(countMatches))
        let replace = NSButton(title: "Заменить", target: self, action: #selector(replaceSelection))
        let all = NSButton(title: "Заменить всё", target: self, action: #selector(replaceAll))
        replace.isEnabled = editor.isEditable
        all.isEnabled = editor.isEditable
        let options = NSStackView(views: [regex, caseSensitive, wholeWord])
        let scope = NSStackView(views: [inSelection, wrap])
        options.spacing = 12
        scope.spacing = 12
        let buttons = NSStackView(views: [previous, next, count, replace, all, close])
        let bookmark = NSButton(title: "Отметить найденные строки", target: self, action: #selector(bookmarkMatchingLines))
        bookmark.toolTip = "Добавить закладки на строки с совпадениями, не удаляя существующие."
        bookmark.isEnabled = bookmarkMatches != nil
        let color = NSButton(title: "Отметить цветом…", target: self, action: #selector(chooseMarkColor(_:)))
        color.isEnabled = markMatches != nil
        color.toolTip = "Подсветить совпадения, не добавляя закладки и не меняя текст."
        let markActions = NSStackView(views: [bookmark, color])
        markActions.spacing = 8
        let history = SearchHistoryButton { [weak self] value in
            self?.query.stringValue = value
            self?.resetMatch()
        }
        let queryRow = NSStackView(views: [query, history])
        query.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttons.spacing = 6
        status.textColor = .secondaryLabelColor
        let content = NSStackView(views: [queryRow, replacement, options, scope, status, buttons, markActions])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window?.contentView else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            queryRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            replacement.widthAnchor.constraint(equalTo: content.widthAnchor),
            status.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        window?.initialFirstResponder = query
    }

    required init?(coder: NSCoder) { nil }

    deinit { scan?.cancel() }

    func controlTextDidChange(_ notification: Notification) { resetMatch() }

    @objc private func sourceChanged(_ notification: Notification) {
        guard !isReplacing, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        selectionScope = nil
        scopeInvalidated = inSelection.state == .on
        if !scopeInvalidated { inSelection.isEnabled = false }
        resetMatch()
        if scopeInvalidated { status.stringValue = "Текст изменился. Откройте поиск заново, чтобы выбрать область." }
    }

    @objc private func resetMatch() {
        scan?.cancel()
        lastMatch = nil
        status.stringValue = regex.state == .on ? "Группы в замене: $1, $2…" : ""
    }

    private func search() -> DocumentSearch? {
        scan?.cancel()
        if inSelection.state == .on && (scopeInvalidated || (selectionScope?.length ?? 0) == 0) {
            status.stringValue = "Выделение недоступно. Откройте поиск заново или выключите поиск по выделению."
            return nil
        }
        guard !query.stringValue.isEmpty else {
            status.stringValue = "Введите текст или выражение."
            return nil
        }
        do {
            let search = try DocumentSearch(query.stringValue, regex: regex.state == .on,
                                            caseSensitive: caseSensitive.state == .on, wholeWord: wholeWord.state == .on)
            SearchHistory.record(query.stringValue)
            return search
        } catch {
            status.stringValue = "Проверьте синтаксис регулярного выражения."
            return nil
        }
    }

    private var scope: NSRange? { inSelection.state == .on ? selectionScope : nil }

    @objc private func closeSheet() {
        scan?.cancel()
        guard let window else { return }
        window.sheetParent?.endSheet(window)
    }

    @objc private func findNext() { find(backwards: false) }
    @objc private func findPrevious() { find(backwards: true) }

    private func find(backwards: Bool) {
        guard let editor, let search = search() else { return }
        let selection = editor.selectedRange()
        let offset: Int
        if let scope, lastMatch == nil, selection == scope ||
            selection.location < scope.location || NSMaxRange(selection) > NSMaxRange(scope) {
            offset = backwards ? NSMaxRange(scope) : scope.location
        } else {
            offset = backwards ? selection.location : NSMaxRange(selection)
        }
        let wraps = wrap.state == .on
        guard let range = search.next(in: editor.string, from: offset, skipping: lastMatch,
                                      backwards: backwards, wraps: wraps, scope: scope) else {
            status.stringValue = wraps ? "Больше совпадений нет." : "В этом направлении больше нет совпадений."
            return
        }
        lastMatch = range
        revealInSource?(range.location)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        status.stringValue = "Совпадение выделено в исходнике."
    }

    @objc private func countMatches() {
        guard let editor, let search = search() else { return }
        let source = editor.string
        let scope = self.scope
        status.stringValue = "Подсчёт…"
        let job = Task.detached(priority: .userInitiated) { search.count(in: source, scope: scope) }
        scan = Task { [weak self] in
            let count = await job.value
            guard !Task.isCancelled, let self else { return }
            self.status.stringValue = "Совпадений: \(count)"
        }
    }

    @objc private func bookmarkMatchingLines() {
        guard let editor, let search = search(), bookmarkMatches != nil else { return }
        let source = editor.string
        let scope = self.scope
        status.stringValue = "Поиск строк…"
        let job = Task.detached(priority: .userInitiated) { () throws -> [Int] in
            try search.matchOffsets(in: source, scope: scope, limit: 20_000)
        }
        scan = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation: { await job.result }, onCancel: { job.cancel() })
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .success(let offsets):
                guard let editor = self.editor, editor.string.utf8.elementsEqual(source.utf8) else { return }
                let marked = self.bookmarkMatches?(offsets) ?? 0
                self.status.stringValue = marked == 0 ? "Совпадений нет." : "Строк с закладками по этому запросу: \(marked)"
            case .failure(let error):
                self.status.stringValue = error.localizedDescription
            }
        }
    }

    @objc private func chooseMarkColor(_ sender: NSButton) {
        let menu = NSMenu(title: "Цвет метки")
        for color in SearchMarkColor.allCases {
            let item = menu.addItem(withTitle: color.title, action: #selector(markMatchingText(_:)), keyEquivalent: "")
            item.tag = color.rawValue
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
    }

    @objc private func markMatchingText(_ item: NSMenuItem) {
        guard let color = SearchMarkColor(rawValue: item.tag), let editor, let search = search() else { return }
        let source = editor.string
        let selection = scope
        status.stringValue = "Поиск совпадений…"
        scan = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try search.matchRanges(in: source, scope: selection, limit: SearchMarks.limit)
            }
            do {
                let ranges = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                   onCancel: { worker.cancel() })
                guard let self, !Task.isCancelled, self.editor?.string.utf8.elementsEqual(source.utf8) == true else { return }
                if ranges.isEmpty {
                    self.status.stringValue = "Нет совпадений ненулевой длины."
                } else if self.markMatches?(ranges, color) == true {
                    self.status.stringValue = "Совпадений отмечено: \(ranges.count)."
                } else {
                    self.status.stringValue = "Лимит меток этого цвета. Очистите их и повторите поиск."
                }
            } catch {
                if !Task.isCancelled { self?.status.stringValue = "Не удалось отметить совпадения: лимит \(SearchMarks.limit)." }
            }
        }
    }

    @objc private func replaceSelection() {
        guard let editor, editor.isEditable, let search = search() else { return }
        let range = editor.selectedRange()
        guard (range.length > 0 || lastMatch == range),
              let value = search.replacement(in: editor.string, at: range, with: replacement.stringValue, scope: scope) else {
            findNext()
            return
        }
        guard replace(range, in: editor, with: value) else { status.stringValue = "Текст не изменён."; return }
        lastMatch = nil
        status.stringValue = "Замена выполнена."
    }

    @objc private func replaceAll() {
        guard let editor, editor.isEditable, let search = search() else { return }
        let original = editor.string
        let (updated, count) = search.replaceAll(in: original, with: replacement.stringValue, scope: scope)
        if !original.utf8.elementsEqual(updated.utf8) {
            let replaced = scope ?? NSRange(location: 0, length: original.utf16.count)
            let newLength = replaced.length + updated.utf16.count - original.utf16.count
            let changed = (updated as NSString).substring(with: NSRange(location: replaced.location, length: newLength))
            let caret = min(editor.selectedRange().location, updated.utf16.count)
            guard replace(replaced, in: editor, with: changed) else { status.stringValue = "Текст не изменён."; return }
            let string = updated as NSString
            let position = caret < string.length ? string.rangeOfComposedCharacterSequence(at: caret).location : caret
            editor.setSelectedRange(NSRange(location: position, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        lastMatch = nil
        status.stringValue = count == 0 ? "Совпадений нет." : "Заменено совпадений: \(count)"
    }

    private func replace(_ range: NSRange, in editor: NSTextView, with value: String) -> Bool {
        let before = editor.string as NSString
        if before.substring(with: range).utf8.elementsEqual(value.utf8) { return true }
        isReplacing = true
        defer { isReplacing = false }
        editor.breakUndoCoalescing()
        editor.insertText(value, replacementRange: range)
        editor.breakUndoCoalescing()
        let after = editor.string as NSString
        let delta = value.utf16.count - range.length
        let inserted = NSRange(location: range.location, length: value.utf16.count)
        guard after.length == before.length + delta, NSMaxRange(inserted) <= after.length,
              after.substring(with: inserted).utf8.elementsEqual(value.utf8) else { return false }
        if let scope {
            selectionScope = NSRange(location: scope.location, length: scope.length + delta)
        } else if selectionScope != nil {
            selectionScope = nil
            inSelection.isEnabled = false
        }
        return true
    }
}
