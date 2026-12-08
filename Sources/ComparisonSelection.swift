import AppKit

final class ComparisonSelection: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let documents: [TextDocument]
    private let table = NSTableView()
    private let compare = NSButton(title: "Сравнить", target: nil, action: nil)
    private var selected: IndexSet = [0, 1]
    private(set) var chosen: [TextDocument]?

    init(documents: [TextDocument]) {
        self.documents = documents
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 325),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false))
        window?.title = "Выбрать файлы для сравнения"
        window?.minSize = NSSize(width: 350, height: 245)

        let help = NSTextField(labelWithString: "Отметьте две или больше открытых вкладок")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("document"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 29
        table.style = .inset
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Открытые вкладки")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let cancel = NSButton(title: "Отмена", target: self, action: #selector(closeSheet))
        cancel.keyEquivalent = "\u{1B}"
        compare.target = self
        compare.action = #selector(confirm)
        compare.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, compare])
        let content = NSStackView(views: [help, scroll, buttons])
        content.orientation = .vertical
        content.alignment = .trailing
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window?.contentView else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            help.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func numberOfRows(in tableView: NSTableView) -> Int { documents.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let document = documents[row]
        let title = document.displayName ?? "Без названия"
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggle(_:)))
        button.lineBreakMode = .byTruncatingMiddle
        button.toolTip = document.fileURL?.path ?? title
        button.tag = row
        button.state = selected.contains(row) ? .on : .off
        return button
    }

    @objc private func toggle(_ button: NSButton) {
        if button.state == .on { selected.insert(button.tag) }
        else { selected.remove(button.tag) }
        compare.isEnabled = selected.count >= 2
    }

    @objc private func confirm() {
        guard selected.count >= 2 else { return }
        chosen = selected.map { documents[$0] }
        closeSheet()
    }

    @objc private func closeSheet() {
        if let window { window.sheetParent?.endSheet(window) }
    }
}
