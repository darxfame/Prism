import AppKit

final class EditorActionPalette: NSWindowController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let search = NSSearchField()
    private let table = NSTableView()
    private let insert = NSButton()
    private let empty = NSTextField(labelWithString: "Ничего не найдено")
    private let choices: [String]
    private var results: [Int] = []
    private(set) var chosen: Int?

    init(title: String, prompt: String, button: String, choices: [String], width: CGFloat = 430) {
        self.choices = choices
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 390),
                                    styleMask: [.titled], backing: .buffered, defer: false))
        window?.title = title
        search.placeholderString = prompt
        search.delegate = self
        table.headerView = nil
        table.rowHeight = 24
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("template")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(activate)
        table.setAccessibilityLabel(title)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let cancel = NSButton(title: "Отмена", target: self, action: #selector(closeSheet))
        cancel.keyEquivalent = "\u{1B}"
        insert.title = button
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
        let label = NSTextField(labelWithString: choices[results[row]])
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = label.stringValue
        return label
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
        results = choices.indices.filter { index in
            words.allSatisfy { choices[index].localizedStandardContains($0) }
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
