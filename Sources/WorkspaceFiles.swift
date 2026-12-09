import AppKit

enum WorkspaceFileIndex {
    static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]

    static func children(of root: URL) throws -> [(url: URL, folder: Bool)] {
        let contents = try FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        return contents.compactMap { url -> (url: URL, folder: Bool)? in
            guard let metadata = try? url.resourceValues(forKeys: keys),
                  metadata.isSymbolicLink != true, metadata.isPackage != true,
                  metadata.isDirectory == true || metadata.isRegularFile == true else { return nil }
            return (url, metadata.isDirectory == true)
        }.sorted { lhs, rhs in
            if lhs.folder != rhs.folder { return lhs.folder }
            return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
        }
    }

    static func matches(in root: URL, query: String, visitLimit: Int = 20_000) -> [URL] {
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: options)
        else { return [] }
        var result: [URL] = []
        var visited = 0
        for case let url as URL in entries {
            visited += 1
            if visited > visitLimit || result.count >= 250 || Task.isCancelled { break }
            guard let metadata = try? url.resourceValues(forKeys: keys) else { continue }
            if metadata.isSymbolicLink == true || metadata.isPackage == true {
                entries.skipDescendants()
                continue
            }
            if metadata.isRegularFile == true && url.lastPathComponent.localizedCaseInsensitiveContains(query) {
                result.append(url)
            }
        }
        return result
    }
}

final class WorkspaceFilesWindow: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    private final class Entry {
        let url: URL
        let folder: Bool
        var children: [Entry]?
        init(_ url: URL, folder: Bool) { self.url = url; self.folder = folder }
    }

    private let root: URL
    private let outline = NSOutlineView()
    private let search = NSSearchField()
    private let message = NSTextField(labelWithString: "")
    private var entries: [Entry] = []
    private var filtered: [Entry]?
    private var searchTask: Task<[URL], Never>?

    init(root: URL) {
        self.root = root
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 535),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Рабочая папка: " + root.lastPathComponent
        window.center()
        let content = NSView()
        window.contentView = content
        let scroll = NSScrollView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.delegate = self
        outline.dataSource = self
        outline.target = self
        outline.doubleAction = #selector(openSelected)
        outline.rowHeight = 24
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        search.placeholderString = "Быстрый переход по имени файла"
        search.delegate = self
        search.target = self
        search.action = #selector(openSearchSelection)
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 11)
        let refresh = NSButton(title: "Обновить", target: self, action: #selector(reloadTree))
        for child in [search, refresh, message, scroll] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(child)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: refresh.leadingAnchor, constant: -8),
            refresh.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            refresh.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: message.topAnchor, constant: -5),
            message.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            message.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8)
        ])
        reloadTree()
    }

    required init?(coder: NSCoder) { nil }

    deinit { searchTask?.cancel() }

    @objc private func reloadTree() {
        searchTask?.cancel()
        search.stringValue = ""
        filtered = nil
        entries = readChildren(root)
        message.stringValue = "Дважды щёлкните по файлу, чтобы открыть его."
        outline.reloadData()
    }

    private func readChildren(_ url: URL) -> [Entry] {
        (try? WorkspaceFileIndex.children(of: url))?.map { Entry($0.url, folder: $0.folder) } ?? []
    }

    private func children(_ item: Any?) -> [Entry] {
        guard let node = item as? Entry else { return filtered ?? entries }
        guard node.folder else { return [] }
        if node.children == nil { node.children = readChildren(node.url) }
        return node.children ?? []
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(item).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(item)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Entry)?.folder == true }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = item as? Entry else { return nil }
        let text = NSTextField(labelWithString: entry.url.lastPathComponent)
        text.lineBreakMode = .byTruncatingMiddle
        text.toolTip = entry.url.path
        return text
    }

    func controlTextDidChange(_ notification: Notification) {
        searchTask?.cancel()
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { filtered = nil; outline.reloadData(); message.stringValue = ""; return }
        let folder = root
        message.stringValue = "Поиск…"
        let task = Task.detached(priority: .userInitiated) { WorkspaceFileIndex.matches(in: folder, query: query) }
        searchTask = task
        Task { [weak self] in
            let hits = await task.value
            guard !task.isCancelled, let self else { return }
            self.filtered = hits.map { Entry($0, folder: false) }
            self.outline.reloadData()
            self.message.stringValue = "Найдено: \\(hits.count) (до 250 результатов)"
        }
    }

    @objc private func openSearchSelection() {
        if outline.selectedRow < 0 && outline.numberOfRows > 0 {
            outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        activate(outline.selectedRow)
    }

    @objc private func openSelected() { activate(outline.clickedRow) }

    private func activate(_ index: Int) {
        guard index >= 0, let entry = outline.item(atRow: index) as? Entry else { return }
        if entry.folder {
            if outline.isItemExpanded(entry) { outline.collapseItem(entry) } else { outline.expandItem(entry) }
            return
        }
        // Recheck the selected file before opening, in case the tree changed on disk.
        guard let metadata = try? entry.url.resourceValues(forKeys: WorkspaceFileIndex.keys),
              metadata.isSymbolicLink != true, metadata.isRegularFile == true,
              entry.url.resolvingSymlinksInPath().path.hasPrefix(root.path + (root.path == "/" ? "" : "/"))
        else { NSSound.beep(); return }
        NSDocumentController.shared.openDocument(withContentsOf: entry.url, display: true) { [weak self] _, _, error in
            if let error { self?.window?.presentError(error) }
        }
    }
}
