import AppKit

struct SourceContextMenu {
    private static let key = "PrismSourceContextMenu.v1"
    static let limit = 16
    static let standardCommands = ["find.files.next", "find.files.previous"]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func allowed(_ entry: ShortcutBindings.Entry) -> Bool {
        ["lines.", "comments.", "find.", "column.", "nav.", "selection."].contains(where: entry.id.hasPrefix)
            || ["view.statistics", "view.wrap", "view.foldAll", "view.unfoldAll"].contains(entry.id)
    }

    private func clean(_ ids: [String], entries: [ShortcutBindings.Entry]) -> [String] {
        let known = Set(entries.filter(Self.allowed).map(\.id))
        var seen = Set<String>()
        return Array(ids.prefix(128).filter { known.contains($0) && seen.insert($0).inserted }.prefix(Self.limit))
    }

    func ordered(in entries: [ShortcutBindings.Entry]) -> [ShortcutBindings.Entry] {
        let ids = clean(defaults.stringArray(forKey: Self.key) ?? Self.standardCommands, entries: entries)
        return ids.compactMap { id in entries.first { $0.id == id } }
    }

    func save(_ ids: [String], in entries: [ShortcutBindings.Entry]) {
        defaults.set(clean(ids, entries: entries), forKey: Self.key)
    }

    func appending(to native: NSMenu?, entries: [ShortcutBindings.Entry], source: DocumentEditor,
                   isAvailable: (NSMenuItem) -> Bool) -> NSMenu? {
        let selected = ordered(in: entries).filter { !$0.item.isHidden && !$0.item.isAlternate && $0.item.action != nil }
        guard !selected.isEmpty else { return native }
        let menu = (native?.copy() as? NSMenu) ?? NSMenu(title: "Исходник")
        let group = NSMenu(title: "Команды Prism")
        group.autoenablesItems = false
        for entry in selected {
            let original = entry.item
            let item = NSMenuItem(title: original.title, action: #selector(DocumentEditor.runSourceMenuCommand(_:)),
                                  keyEquivalent: original.keyEquivalent)
            item.keyEquivalentModifierMask = original.keyEquivalentModifierMask
            item.target = source
            item.representedObject = original
            item.isEnabled = isAvailable(original)
            item.state = original.state
            group.addItem(item)
        }
        let parent = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
        parent.submenu = group
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        menu.addItem(parent)
        return menu
    }
}

final class SourceContextMenuSettings: NSWindowController, NSTableViewDelegate, NSTableViewDataSource {
    private let model: SourceContextMenu
    private let entries: [ShortcutBindings.Entry]
    private let table = NSTableView()
    private let candidates = NSPopUpButton()
    private let add = NSButton()
    private let remove = NSButton()
    private let up = NSButton()
    private let down = NSButton()
    private let reset = NSButton()
    private var selected: [ShortcutBindings.Entry]

    init(model: SourceContextMenu, entries: [ShortcutBindings.Entry]) {
        self.model = model
        self.entries = entries.filter(SourceContextMenu.allowed)
        selected = model.ordered(in: entries)
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 396),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false))
        window?.title = "Контекстное меню исходника"
        window?.isReleasedWhenClosed = false
        window?.minSize = NSSize(width: 520, height: 318)
        for (id, name, width) in [("command", "Команда", 410.0), ("keys", "Клавиши", 95.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Порядок дополнительных команд")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let actions: [(NSButton, String, Selector)] = [
            (add, "Добавить", #selector(addCommand)), (remove, "Убрать", #selector(removeCommand)),
            (up, "Выше", #selector(moveCommand(_:))), (down, "Ниже", #selector(moveCommand(_:))),
            (reset, "Вернуть стандартное", #selector(resetMenu))
        ]
        for (button, title, action) in actions {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        up.tag = -1
        down.tag = 1
        candidates.setAccessibilityLabel("Команда для добавления")
        candidates.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        candidates.cell?.lineBreakMode = .byTruncatingMiddle
        let hint = NSTextField(wrappingLabelWithString: "Команды появятся в подменю «Команды Prism» по правому щелчку в исходнике. Стандартные команды macOS остаются на месте.")
        hint.textColor = .secondaryLabelColor
        let row = NSStackView(views: [candidates, add])
        let controls = NSStackView(views: [up, down, remove, reset])
        let body = NSStackView(views: [hint, row, scroll, controls])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 12
        body.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window?.contentView else { return }
        root.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            body.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            hint.widthAnchor.constraint(equalTo: body.widthAnchor),
            row.widthAnchor.constraint(equalTo: body.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: body.widthAnchor)
        ])
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        refresh(selection: selected.isEmpty ? nil : 0)
        window?.center()
    }

    required init?(coder: NSCoder) { nil }

    func refreshShortcuts() { table.reloadData() }

    private func refresh(selection: Int?) {
        candidates.removeAllItems()
        let current = Set(selected.map(\.id))
        for entry in entries where !current.contains(entry.id) {
            candidates.addItem(withTitle: entry.title)
            candidates.lastItem?.representedObject = entry.id
        }
        table.reloadData()
        if let selection, selected.indices.contains(selection) {
            table.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
            table.scrollRowToVisible(selection)
        } else {
            table.deselectAll(nil)
        }
        updateButtons()
    }

    private func commit(selection: Int?) {
        model.save(selected.map(\.id), in: entries)
        refresh(selection: selection)
    }

    private func updateButtons() {
        let row = table.selectedRow
        candidates.isEnabled = candidates.numberOfItems > 0 && selected.count < SourceContextMenu.limit
        add.isEnabled = candidates.isEnabled
        remove.isEnabled = selected.indices.contains(row)
        up.isEnabled = row > 0 && selected.indices.contains(row)
        down.isEnabled = row >= 0 && row + 1 < selected.count
        reset.isEnabled = !selected.isEmpty
    }

    func numberOfRows(in tableView: NSTableView) -> Int { selected.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard selected.indices.contains(row) else { return nil }
        let entry = selected[row]
        let label = NSTextField(labelWithString: column?.identifier.rawValue == "keys"
                                ? ShortcutHelp.keys(for: entry.item) : entry.title)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    @objc private func addCommand() {
        guard selected.count < SourceContextMenu.limit,
              let id = candidates.selectedItem?.representedObject as? String,
              !selected.contains(where: { $0.id == id }),
              let entry = entries.first(where: { $0.id == id }) else { return }
        selected.append(entry)
        commit(selection: selected.count - 1)
    }

    @objc private func removeCommand() {
        let row = table.selectedRow
        guard selected.indices.contains(row) else { return }
        selected.remove(at: row)
        commit(selection: min(row, selected.count - 1))
    }

    @objc private func moveCommand(_ sender: NSButton) {
        let row = table.selectedRow
        let next = row + sender.tag
        guard selected.indices.contains(row), selected.indices.contains(next) else { return }
        selected.swapAt(row, next)
        commit(selection: next)
    }

    @objc private func resetMenu() {
        let standard = SourceContextMenu.standardCommands
        selected = standard.compactMap { id in entries.first { $0.id == id } }
        commit(selection: selected.isEmpty ? nil : 0)
    }
}
