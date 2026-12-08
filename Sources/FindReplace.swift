import AppKit

struct DocumentSearch {
    private let expression: NSRegularExpression
    private let isRegularExpression: Bool

    init(_ pattern: String, regex: Bool, caseSensitive: Bool) throws {
        isRegularExpression = regex
        expression = try NSRegularExpression(
            pattern: regex ? pattern : NSRegularExpression.escapedPattern(for: pattern),
            options: caseSensitive ? [] : .caseInsensitive
        )
    }

    func next(in text: String, from offset: Int, skipping: NSRange?) -> NSRange? {
        var first: NSRange?
        var next: NSRange?
        expression.enumerateMatches(in: text, range: fullRange(of: text)) { match, _, stop in
            guard let range = match?.range, range != skipping else { return }
            if first == nil { first = range }
            if range.location >= offset {
                next = range
                stop.pointee = true
            }
        }
        return next ?? first
    }

    func replacement(in text: String, at range: NSRange, with replacement: String) -> String? {
        var selected: NSTextCheckingResult?
        expression.enumerateMatches(in: text, range: fullRange(of: text)) { match, _, stop in
            guard let match, match.range.location >= range.location else { return }
            if match.range == range { selected = match }
            stop.pointee = true
        }
        guard let selected else { return nil }
        return expression.replacementString(for: selected, in: text, offset: 0, template: template(replacement))
    }

    func replaceAll(in text: String, with replacement: String) -> (String, Int) {
        let output = NSMutableString(string: text)
        let count = expression.replaceMatches(in: output, range: fullRange(of: text), withTemplate: template(replacement))
        return (output as String, count)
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
    private let query = NSTextField(string: "")
    private let replacement = NSTextField(string: "")
    private let status = NSTextField(labelWithString: "")
    private let regex = NSButton(checkboxWithTitle: "Регулярное выражение", target: nil, action: nil)
    private let caseSensitive = NSButton(checkboxWithTitle: "Учитывать регистр", target: nil, action: nil)
    private var lastMatch: NSRange?

    init(editor: NSTextView, initialQuery: String) {
        self.editor = editor
        super.init(window: NSPanel(contentRect: NSRect(x: 0, y: 0, width: 505, height: 190),
                                   styleMask: [.titled], backing: .buffered, defer: false))
        window?.appearance = editor.window?.effectiveAppearance
        window?.title = "Найти и заменить"
        query.stringValue = initialQuery
        query.placeholderString = "Найти в текущем документе"
        query.setAccessibilityLabel("Найти")
        query.delegate = self
        replacement.placeholderString = "Заменить на"
        replacement.setAccessibilityLabel("Заменить на")
        regex.target = self
        regex.action = #selector(resetMatch)
        caseSensitive.target = self
        caseSensitive.action = #selector(resetMatch)

        let close = NSButton(title: "Готово", target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1b}"
        let next = NSButton(title: "Найти далее", target: self, action: #selector(findNext))
        next.keyEquivalent = "\r"
        let replace = NSButton(title: "Заменить", target: self, action: #selector(replaceSelection))
        let all = NSButton(title: "Заменить всё", target: self, action: #selector(replaceAll))
        let options = NSStackView(views: [regex, caseSensitive])
        options.spacing = 16
        let buttons = NSStackView(views: [close, next, replace, all])
        status.textColor = .secondaryLabelColor
        let content = NSStackView(views: [query, replacement, options, status, buttons])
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
            query.widthAnchor.constraint(equalTo: content.widthAnchor),
            replacement.widthAnchor.constraint(equalTo: content.widthAnchor),
            status.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
        window?.initialFirstResponder = query
    }

    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ notification: Notification) { resetMatch() }

    @objc private func resetMatch() {
        lastMatch = nil
        status.stringValue = regex.state == .on ? "Группы в замене: $1, $2…" : ""
    }

    private func search() -> DocumentSearch? {
        guard !query.stringValue.isEmpty else {
            status.stringValue = "Введите текст или выражение."
            return nil
        }
        do {
            return try DocumentSearch(query.stringValue, regex: regex.state == .on,
                                      caseSensitive: caseSensitive.state == .on)
        } catch {
            status.stringValue = "Проверьте синтаксис регулярного выражения."
            return nil
        }
    }

    @objc private func closeSheet() {
        guard let window else { return }
        window.sheetParent?.endSheet(window)
    }

    @objc private func findNext() {
        guard let editor, let search = search() else { return }
        let selection = editor.selectedRange()
        guard let range = search.next(in: editor.string, from: NSMaxRange(selection), skipping: lastMatch) else {
            status.stringValue = lastMatch == nil ? "Совпадений нет." : "Других совпадений нет."
            return
        }
        lastMatch = range
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        status.stringValue = "Совпадение выделено в исходнике."
    }

    @objc private func replaceSelection() {
        guard let editor, let search = search() else { return }
        let range = editor.selectedRange()
        guard (range.length > 0 || lastMatch == range),
              let value = search.replacement(in: editor.string, at: range, with: replacement.stringValue) else {
            findNext()
            return
        }
        replace(range, in: editor, with: value)
        lastMatch = nil
        status.stringValue = "Замена выполнена."
    }

    @objc private func replaceAll() {
        guard let editor, let search = search() else { return }
        let original = editor.string
        let (updated, count) = search.replaceAll(in: original, with: replacement.stringValue)
        if !original.utf8.elementsEqual(updated.utf8) {
            let caret = min(editor.selectedRange().location, updated.utf16.count)
            replace(NSRange(location: 0, length: original.utf16.count), in: editor, with: updated)
            let string = updated as NSString
            let position = caret < string.length ? string.rangeOfComposedCharacterSequence(at: caret).location : caret
            editor.setSelectedRange(NSRange(location: position, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        lastMatch = nil
        status.stringValue = count == 0 ? "Совпадений нет." : "Заменено совпадений: \(count)"
    }

    private func replace(_ range: NSRange, in editor: NSTextView, with value: String) {
        editor.breakUndoCoalescing()
        editor.insertText(value, replacementRange: range)
        editor.breakUndoCoalescing()
    }
}
