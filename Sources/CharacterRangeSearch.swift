import AppKit

struct CharacterCodeRange: Sendable {
    let lower: UInt32
    let upper: UInt32

    init?(_ first: String, _ last: String) {
        guard let lower = Self.code(first), let upper = Self.code(last), lower <= upper else { return nil }
        self.lower = lower
        self.upper = upper
    }

    private static func code(_ input: String) -> UInt32? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex = text.hasPrefix("u+") || text.hasPrefix("0x")
        let digits = hex ? text.dropFirst(2) : text[...]
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) || hex && (97...102).contains($0) }),
              let value = UInt32(digits, radix: hex ? 16 : 10), value <= 0x10FFFF else { return nil }
        return value
    }

    struct Match: Sendable {
        let range: NSRange
        let code: UInt32
    }

    func find(in text: String, from selection: NSRange, backwards: Bool, wraps: Bool) throws -> Match? {
        var offset = 0
        var nearest: Match?
        var fallback: Match?
        for (index, character) in text.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let length = character.utf16.count
            let range = NSRange(location: offset, length: length)
            offset += length
            if backwards && offset > selection.location && (nearest != nil || !wraps) { break }
            guard range != selection,
                  let scalar = character.unicodeScalars.first(where: { $0.value >= lower && $0.value <= upper }) else { continue }
            let match = Match(range: range, code: scalar.value)
            if backwards {
                fallback = match
                if offset <= selection.location { nearest = match }
            } else {
                if range.location >= NSMaxRange(selection) { return match }
                if fallback == nil { fallback = match }
            }
        }
        return nearest ?? (wraps ? fallback : nil)
    }
}

final class CharacterRangePanel: NSWindowController, NSTextFieldDelegate {
    private weak var editor: NSTextView?
    private let reveal: (NSRange) -> Void
    private let preset = NSPopUpButton()
    private let lower = NSTextField(string: "U+0080")
    private let upper = NSTextField(string: "U+10FFFF")
    private let wrap = NSButton(checkboxWithTitle: "По кругу", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var searchTask: Task<Void, Never>?

    init(editor: NSTextView, reveal: @escaping (NSRange) -> Void) {
        self.editor = editor
        self.reveal = reveal
        super.init(window: NSPanel(contentRect: NSRect(x: 0, y: 0, width: 485, height: 184),
                                   styleMask: [.titled], backing: .buffered, defer: false))
        window?.appearance = editor.window?.effectiveAppearance
        window?.title = "Поиск по диапазону символов"
        preset.addItems(withTitles: ["Не-ASCII", "ASCII", "Свой диапазон"])
        preset.setAccessibilityLabel("Вариант диапазона")
        preset.target = self
        preset.action = #selector(presetChanged)
        lower.placeholderString = "U+0080"
        upper.placeholderString = "U+10FFFF"
        lower.setAccessibilityLabel("Начальный код символа")
        upper.setAccessibilityLabel("Конечный код символа")
        for field in [lower, upper] {
            field.delegate = self
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        }
        let bounds = NSStackView(views: [NSTextField(labelWithString: "От"), lower, NSTextField(labelWithString: "до"), upper])
        bounds.spacing = 8
        wrap.state = .on
        wrap.target = self
        wrap.action = #selector(resetSearch)
        let hint = NSTextField(labelWithString: "Десятичные числа или коды Unicode: U+0400, 0x04FF.")
        hint.textColor = .secondaryLabelColor
        status.textColor = .secondaryLabelColor
        let done = NSButton(title: "Готово", target: self, action: #selector(closeSheet))
        done.keyEquivalent = "\u{1B}"
        let next = NSButton(title: "Найти далее", target: self, action: #selector(findNext))
        next.keyEquivalent = "\r"
        let previous = NSButton(title: "Найти выше", target: self, action: #selector(findPrevious))
        previous.keyEquivalent = "\r"
        previous.keyEquivalentModifierMask = [.shift]
        let buttons = NSStackView(views: [wrap, previous, next, done])
        buttons.spacing = 7
        let stack = NSStackView(views: [preset, bounds, hint, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let root = window?.contentView {
            root.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
                stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
                stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
                status.widthAnchor.constraint(equalTo: stack.widthAnchor)
            ])
        }
        window?.initialFirstResponder = preset
        presetChanged()
    }

    required init?(coder: NSCoder) { nil }
    deinit { searchTask?.cancel() }

    @objc private func presetChanged() {
        searchTask?.cancel()
        let custom = preset.indexOfSelectedItem == 2
        lower.isEnabled = custom
        upper.isEnabled = custom
        if !custom {
            let ascii = preset.indexOfSelectedItem == 1
            lower.stringValue = ascii ? "U+0000" : "U+0080"
            upper.stringValue = ascii ? "U+007F" : "U+10FFFF"
        } else {
            window?.makeFirstResponder(lower)
        }
        status.stringValue = ""
    }

    func controlTextDidChange(_ notification: Notification) { resetSearch() }

    @objc private func resetSearch() {
        searchTask?.cancel()
        status.stringValue = ""
    }

    @objc private func findNext() { search(backwards: false) }
    @objc private func findPrevious() { search(backwards: true) }
    @objc private func closeSheet() {
        searchTask?.cancel()
        if let window { window.sheetParent?.endSheet(window) }
    }

    private func search(backwards: Bool) {
        searchTask?.cancel()
        guard let editor else { return }
        guard let range = CharacterCodeRange(lower.stringValue, upper.stringValue) else {
            status.stringValue = "Задайте диапазон от 0 до U+10FFFF в порядке возрастания."
            return
        }
        let text = editor.string
        let selection = editor.selectedRange()
        let wraps = wrap.state == .on
        status.stringValue = "Поиск…"
        searchTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try range.find(in: text, from: selection, backwards: backwards, wraps: wraps)
            }
            let match = try? await withTaskCancellationHandler(operation: { try await worker.value },
                                                               onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, self.editor?.string.utf8.elementsEqual(text.utf8) == true else { return }
            if let match {
                self.reveal(match.range)
                self.status.stringValue = String(format: "Найден код U+%04X (%u).", match.code, match.code)
            } else {
                self.status.stringValue = "Совпадений нет."
            }
        }
    }
}
