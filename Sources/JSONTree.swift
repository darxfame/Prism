import AppKit

final class JSONTree: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Item {
        let document: JSONDocument
        let title: String
        let token: Int
        let firstToken: Int
        let page: ArraySlice<Int>?
        let object: Bool
        let path: [Int]
        lazy var children = makeChildren()

        init(document: JSONDocument, title: String, token: Int, path: [Int], firstToken: Int? = nil,
             page: ArraySlice<Int>? = nil, object: Bool? = nil) {
            self.document = document
            self.title = title
            self.token = token
            self.firstToken = firstToken ?? token
            self.page = page
            self.object = object ?? (document.kind(token) == 123)
            self.path = path
        }

        private var start: Int { document.tokens[firstToken].start }

        private var end: Int {
            let last = (page?.last).map { object ? $0 + 2 : $0 } ?? token
            return document.tokens[document.tokens[last].next - 1].end
        }

        func child(containing offset: Int) -> Item? {
            guard count > 0 else { return nil }
            var lower = 0
            var upper = children.count
            while lower < upper {
                let mid = (lower + upper) / 2
                if children[mid].start <= offset { lower = mid + 1 }
                else { upper = mid }
            }
            guard lower > 0, offset < children[lower - 1].end else { return nil }
            return children[lower - 1]
        }

        var count: Int {
            if let page { return page.count }
            let count = document.tokens[token].count
            return count > 200 ? (count + 199) / 200 : count
        }

        private func makeChildren() -> [Item] {
            if let page {
                return page.indices.map { child(at: $0, token: page[$0]) }
            }
            let elements = document.children(of: token)
            if elements.count <= 200 {
                return elements.indices.map { child(at: $0, token: elements[$0]) }
            }
            return stride(from: 0, to: elements.count, by: 200).map { start in
                let end = min(start + 200, elements.count)
                return Item(document: document, title: "\(start + 1)–\(end)",
                            token: elements[start], path: path + [start], page: elements[start..<end], object: object)
            }
        }

        private func child(at offset: Int, token: Int) -> Item {
            let title = object ? document.key(at: token) : "[\(offset)]"
            return Item(document: document, title: title, token: object ? token + 2 : token,
                        path: path + [offset], firstToken: token)
        }
    }

    private let outline = NSOutlineView()
    private let scroll = NSScrollView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private var jump: NSButton?
    private var root: Item?
    private var ready = false
    private var synchronizing = false
    var onJump: ((Int, Bool) -> Void)?
    var onClose: (() -> Void)?

    init(rpc: Bool) {
        super.init(frame: .zero)
        let key = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("key"))
        key.title = "Ключ или индекс"
        key.width = 145
        key.minWidth = 64
        let value = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
        value.title = "Значение"
        value.width = 190
        value.minWidth = 72
        outline.rowHeight = 24
        outline.addTableColumn(key)
        outline.addTableColumn(value)
        outline.outlineTableColumn = key
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(locateValue)
        outline.doubleAction = #selector(jumpToValue)
        outline.setAccessibilityLabel("Структура документа")
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        outline.backgroundColor = .clear
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        let jump = editorIcon("arrow.turn.down.right", help: "К исходнику", target: self, action: #selector(jumpToValue))
        jump.setAccessibilityLabel("К исходнику")
        jump.isEnabled = false
        self.jump = jump
        let close = editorIcon("xmark", help: "Скрыть дерево", target: self, action: #selector(closePane))
        close.setAccessibilityLabel("Скрыть дерево")
        status.textColor = .secondaryLabelColor
        status.isHidden = true
        let title = NSTextField(labelWithString: rpc ? "Дерево JSON-RPC" : "Дерево JSON")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [title, NSView(), jump, close])
        header.spacing = 6
        let stack = NSStackView(views: [header, status, scroll])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setPending() {
        ready = false
        jump?.isEnabled = false
        if root == nil {
            status.stringValue = "Загрузка дерева…"
            status.isHidden = false
        }
    }

    func update(_ result: Result<JSONDocument, Error>) {
        switch result {
        case .failure(let error):
            status.stringValue = error.localizedDescription
            status.isHidden = false
            scroll.isHidden = true
        case .success(let document):
            let origin = scroll.contentView.bounds.origin
            let expanded = (0..<outline.numberOfRows).compactMap { row -> [Int]? in
                guard let item = outline.item(atRow: row) as? Item, outline.isItemExpanded(item) else { return nil }
                return item.path
            }
            let expandRoot = root == nil
            let next = Item(document: document, title: "$", token: 0, path: [])
            root = next
            status.isHidden = true
            scroll.isHidden = false
            ready = true
            outline.reloadData()
            if expandRoot { outline.expandItem(next) }
            for path in expanded {
                var match: Item? = next
                for depth in path.indices {
                    let prefix = Array(path[...depth])
                    match = match?.children.first { $0.path == prefix }
                }
                if let match { outline.expandItem(match) }
            }
            var bounds = scroll.contentView.bounds
            bounds.origin = origin
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            jump?.isEnabled = outline.selectedRow >= 0
        }
    }

    func selectValue(atSourceLocation location: Int) {
        guard ready, let root, !synchronizing else { return }
        synchronizing = true
        defer { synchronizing = false }
        let offset = root.document.byteOffset(atSourceLocation: location)
        var item = root
        while let child = item.child(containing: offset) {
            outline.expandItem(item)
            item = child
        }
        let row = outline.row(forItem: item)
        guard row >= 0 else { return }
        if outline.selectedRow != row { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        outline.scrollRowToVisible(row)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Item)?.count ?? (root == nil ? 0 : 1)
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let item = item as? Item { return item.children[index] }
        return root!
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Item)?.count ?? 0 > 0
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? Item else { return nil }
        let isKey = column === outline.outlineTableColumn
        let value = isKey ? item.title : item.page.map { "\($0.count) элементов" } ?? item.document.valuePreview(at: item.token)
        let field = NSTextField(labelWithString: value)
        field.font = isKey ? .systemFont(ofSize: 12) : .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = value
        return field
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        jump?.isEnabled = ready && outline.selectedRow >= 0
    }

    @objc private func locateValue() { navigate(focusEditor: false) }

    @objc private func jumpToValue() { navigate(focusEditor: true) }

    private func navigate(focusEditor: Bool) {
        guard ready, !synchronizing, outline.selectedRow >= 0,
              let item = outline.item(atRow: outline.selectedRow) as? Item else { return }
        if item.page != nil {
            if focusEditor { outline.expandItem(item) }
            return
        }
        synchronizing = true
        onJump?(item.document.sourceLocation(of: item.token), focusEditor)
        synchronizing = false
    }

    @objc private func closePane() { onClose?() }
}
