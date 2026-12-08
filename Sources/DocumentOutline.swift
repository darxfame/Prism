import AppKit

final class DocumentOutline: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private struct Heading: Equatable {
        let title: String
        let line: Int
        let depth: Int
    }

    private let table = NSTableView()
    private let search = NSSearchField()
    private var headings: [Heading] = []
    private var filtered: [Heading] = []
    private let empty = NSTextField(labelWithString: "")
    var onSelect: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let header = NSTextField(labelWithString: "Оглавление")
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        search.placeholderString = "Поиск по заголовкам"
        search.delegate = self
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("heading")))
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .sourceList
        table.rowHeight = 24
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(activateHeading)
        table.setAccessibilityLabel("Заголовки документа")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 11)

        let stack = NSStackView(views: [header, search, empty, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            search.widthAnchor.constraint(equalTo: widthAnchor, constant: -20),
            scroll.widthAnchor.constraint(equalTo: widthAnchor, constant: -20)
        ])
        applyFilter()
    }

    required init?(coder: NSCoder) { nil }

    func update(_ entries: [[String: Any]]) {
        let updated = entries.compactMap { result -> Heading? in
            guard let title = result["title"] as? String, let line = result["line"] as? Int,
                  let depth = result["depth"] as? Int else { return nil }
            return Heading(title: title, line: line, depth: depth)
        }
        guard updated != headings else { return }
        headings = updated
        applyFilter()
    }

    func highlight(line: Int) {
        let index = filtered.lastIndex(where: { $0.line <= line })
        if let index, table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
    }

    func controlTextDidChange(_ notification: Notification) { applyFilter() }
    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = filtered[row]
        let label = NSTextField(labelWithString: item.title)
        label.font = .systemFont(ofSize: 12, weight: item.depth <= 2 ? .medium : .regular)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = item.title
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: CGFloat(min(4, max(0, item.depth - 1))) * 10 + 3),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -3)
        ])
        return cell
    }

    @objc private func activateHeading() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        if filtered.indices.contains(row) { onSelect?(filtered[row].line) }
    }

    private func applyFilter() {
        let selected = filtered.indices.contains(table.selectedRow) ? filtered[table.selectedRow].line : nil
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filtered = query.isEmpty ? headings : headings.filter { $0.title.localizedCaseInsensitiveContains(query) }
        empty.stringValue = query.isEmpty ? "В документе нет заголовков" : "Нет совпадений"
        empty.isHidden = !filtered.isEmpty
        table.reloadData()
        if let selected, let index = filtered.firstIndex(where: { $0.line == selected }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
    }
}
