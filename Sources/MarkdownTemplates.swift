import AppKit

struct MarkdownTemplate {
    let title: String
    let pattern: String
    var block = true
    var usesSelectedText = false

    static let all: [Self] = [
        .init(title: "Заголовок", pattern: "## ‹Заголовок›", usesSelectedText: true),
        .init(title: "Маркированный список", pattern: "- ‹Первый пункт›\n- Второй пункт", usesSelectedText: true),
        .init(title: "Нумерованный список", pattern: "1. ‹Первый пункт›\n2. Второй пункт", usesSelectedText: true),
        .init(title: "Список задач · чекбоксы", pattern: "- [ ] ‹Первая задача›\n- [ ] Вторая задача", usesSelectedText: true),
        .init(title: "Таблица", pattern: "| ‹Столбец 1› | Столбец 2 |\n| --- | --- |\n| Значение 1 | Значение 2 |"),
        .init(title: "Ссылка", pattern: "[{{text}}](‹https://example.com›)", block: false),
        .init(title: "Изображение", pattern: "![{{text}}](‹images/photo.png›)", block: false),
        .init(title: "Цитата", pattern: "> ‹Текст цитаты›", usesSelectedText: true),
        .init(title: "Блок кода", pattern: "```‹text›\nКод\n```"),
        .init(title: "Сноска", pattern: "Текст[^{{note}}]\n\n[^{{note}}]: ‹Примечание›"),
        .init(title: "Формула KaTeX", pattern: "$$\n‹a^2 + b^2 = c^2›\n$$"),
        .init(title: "Диаграмма Mermaid", pattern: "```mermaid\nflowchart LR\n    A[‹Начало›] --> B[Конец]\n```"),
        .init(title: "Диаграмма PlantUML", pattern: "```plantuml\n@startuml\n‹Alice› -> Bob: Привет\n@enduml\n```")
    ]

    func insertion(in source: NSString, replacing selection: NSRange) -> (text: String, field: NSRange) {
        let lineIndex = LineIndex(source as String)
        let first = lineIndex.starts.count > 1 ? lineIndex.starts[1] : 0
        let firstLine = source.substring(to: first)
        let newline = firstLine.hasSuffix("\r\n") ? "\r\n" : firstLine.hasSuffix("\r") ? "\r" : "\n"
        let previous = source.substring(to: selection.location)
        let following = source.substring(from: NSMaxRange(selection))
        let selected = source.substring(with: selection).split(whereSeparator: \.isNewline).joined(separator: " ")
        let label = (selected.isEmpty ? "Текст" : selected)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        var template = pattern
        if template.contains("{{note}}") {
            var note = "note"
            var index = 2
            while source.range(of: "[^\(note)]", options: .caseInsensitive).location != NSNotFound {
                note = "note-\(index)"
                index += 1
            }
            template = template.replacingOccurrences(of: "{{note}}", with: note)
        }
        let start = template.firstIndex(of: "‹")!
        let end = template.firstIndex(of: "›")!
        var prefix = String(template[..<start]).replacingOccurrences(of: "{{text}}", with: label)
        let value = usesSelectedText && !selected.isEmpty ? selected : String(template[template.index(after: start)..<end])
        var suffix = String(template[template.index(after: end)...])
        prefix = prefix.replacingOccurrences(of: "\n", with: newline)
        suffix = suffix.replacingOccurrences(of: "\n", with: newline)
        if block {
            if !previous.isEmpty, !previous.hasSuffix(newline + newline) {
                prefix = (previous.hasSuffix(newline) ? newline : newline + newline) + prefix
            }
            if !following.hasPrefix(newline + newline) {
                suffix += following.isEmpty || following.hasPrefix(newline) ? newline : newline + newline
            }
        }
        return (prefix + value + suffix, NSRange(location: selection.location + prefix.utf16.count, length: value.utf16.count))
    }
}

final class MarkdownTemplatePalette: NSWindowController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let search = NSSearchField()
    private let table = NSTableView()
    private let insert = NSButton(title: "Вставить", target: nil, action: nil)
    private let empty = NSTextField(labelWithString: "Шаблоны не найдены")
    private var results = MarkdownTemplate.all
    private(set) var chosen: MarkdownTemplate?

    init() {
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 390),
                                    styleMask: [.titled], backing: .buffered, defer: false))
        window?.title = "Шаблоны Markdown"
        search.placeholderString = "Найти шаблон"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(activate)
        table.headerView = nil
        table.rowHeight = 24
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("template")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(activate)
        table.setAccessibilityLabel("Компоненты Markdown")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let cancel = NSButton(title: "Отмена", target: self, action: #selector(closeSheet))
        cancel.keyEquivalent = "\u{1B}"
        insert.target = self
        insert.action = #selector(activate)
        insert.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, insert])
        empty.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [search, empty, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window?.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            search.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        window?.initialFirstResponder = search
        filter()
    }

    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: results[row].title)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        insert.isEnabled = results.indices.contains(table.selectedRow)
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            if !results.isEmpty {
                let step = command == #selector(NSResponder.moveUp(_:)) ? -1 : 1
                let row = min(results.count - 1, max(0, table.selectedRow + step))
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
        case #selector(NSResponder.insertNewline(_:)): activate()
        case #selector(NSResponder.cancelOperation(_:)): closeSheet()
        default: return false
        }
        return true
    }

    private func filter() {
        let words = search.stringValue.split(whereSeparator: \.isWhitespace)
        results = MarkdownTemplate.all.filter { template in
            words.allSatisfy { template.title.localizedCaseInsensitiveContains($0) }
        }
        table.reloadData()
        empty.isHidden = !results.isEmpty
        if !results.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        insert.isEnabled = !results.isEmpty
    }

    @objc private func activate() {
        guard results.indices.contains(table.selectedRow) else { return }
        chosen = results[table.selectedRow]
        closeSheet()
    }

    @objc private func closeSheet() {
        if let window { window.sheetParent?.endSheet(window) }
    }
}
