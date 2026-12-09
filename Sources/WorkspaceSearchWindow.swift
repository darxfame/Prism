import AppKit

final class WorkspaceSearchWindow: NSWindowController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let scope = NSSegmentedControl(labels: ["Открытые вкладки", "Папка"], trackingMode: .selectOne, target: nil, action: nil)
    private let folderButton = NSButton(title: "Выбрать папку…", target: nil, action: nil)
    private let filter = NSTextField(string: "")
    private let query = NSTextField(string: "")
    private let replacement = NSTextField(string: "")
    private let regex = NSButton(checkboxWithTitle: "Регулярное выражение", target: nil, action: nil)
    private let caseSensitive = NSButton(checkboxWithTitle: "Учитывать регистр", target: nil, action: nil)
    private let wholeWord = NSButton(checkboxWithTitle: "Только целые слова", target: nil, action: nil)
    private let subfolders = NSButton(checkboxWithTitle: "Включать подпапки", target: nil, action: nil)
    private let previousResult = NSButton(title: "Предыдущий результат", target: nil, action: nil)
    private let nextResult = NSButton(title: "Следующий результат", target: nil, action: nil)
    private var lastOpenedResult: Int?
    var canNavigateResults: Bool { !rows.isEmpty && window?.attachedSheet == nil }
    private let apply = NSButton(title: "Применить замены…", target: nil, action: nil)
    private let results = NSTableView()
    private let before = NSTextView.scrollableTextView()
    private let after = NSTextView.scrollableTextView()
    private let status = NSTextField(labelWithString: "")
    private var folder: URL?
    private var scan: Task<WorkspaceSearch, Error>?
    private var plan: WorkspaceSearch?
    private var rows: [(file: Int, match: Int)] = []
    private var previewReady = false
    // Keep the tab identities alive until this plan is replaced.
    private var capturedTabs: [TextDocument] = []

    init(initialQuery: String) {
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false))
        window?.title = "Поиск и замена в файлах"
        window?.minSize = NSSize(width: 720, height: 500)
        window?.isReleasedWhenClosed = false
        window?.installWindowActions()
        let editableFields = [(query, "Найти"), (replacement, "Заменить на"),
                              (filter, "Файлы: md, *.swift, !*.min.js")]
        for (field, title) in editableFields {
            field.placeholderString = title
            field.setAccessibilityLabel(title)
            field.delegate = self
        }
        filter.toolTip = "Расширения и маски через пробел или запятую. ! исключает, * и ? выбирают символы, ** — подпапки."
        query.stringValue = initialQuery
        scope.selectedSegment = 0
        scope.target = self
        scope.action = #selector(reset)
        folderButton.target = self
        folderButton.action = #selector(chooseFolder)
        folderButton.isEnabled = false
        subfolders.state = .on
        subfolders.isEnabled = false
        for toggle in [regex, caseSensitive, wholeWord, subfolders] {
            toggle.target = self
            toggle.action = #selector(reset)
        }
        let find = NSButton(title: "Найти", target: self, action: #selector(findMatches))
        find.keyEquivalent = "\r"
        let preview = NSButton(title: "Предпросмотр замены", target: self, action: #selector(previewReplacements))
        apply.target = self
        apply.action = #selector(confirmReplacements)
        apply.isEnabled = false
        status.textColor = .secondaryLabelColor

        for (id, title, width) in [("file", "Файл и строка", 300.0), ("match", "Совпадение", 450.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            results.addTableColumn(column)
        }
        results.usesAlternatingRowBackgroundColors = true
        results.target = self
        results.doubleAction = #selector(openClickedResult)
        results.dataSource = self
        results.delegate = self
        let list = NSScrollView()
        list.documentView = results
        list.hasVerticalScroller = true
        let previews = NSStackView(views: [previewColumn("До замены", before), previewColumn("После замены", after)])
        previews.distribution = .fillEqually
        previews.spacing = 12
        previews.heightAnchor.constraint(equalToConstant: 104).isActive = true
        previousResult.target = self
        previousResult.action = #selector(openPreviousResult)
        previousResult.toolTip = "Предыдущий результат поиска в файлах (⇧F4)"
        nextResult.target = self
        nextResult.action = #selector(openNextResult)
        nextResult.toolTip = "Следующий результат поиска в файлах (F4)"
        updateNavigationButtons()
        let history = SearchHistoryButton { [weak self] value in
            self?.query.stringValue = value
            self?.reset()
        }
        query.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [
            NSStackView(views: [scope, folderButton, filter]), NSStackView(views: [query, history]), replacement,
            NSStackView(views: [regex, caseSensitive, wholeWord, subfolders]),
            NSStackView(views: [find, preview, apply]), status, list,
            NSStackView(views: [previousResult, nextResult]), previews
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 9
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window?.contentView else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ] + content.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
        window?.initialFirstResponder = query
        window?.center()
    }

    required init?(coder: NSCoder) { nil }

    private func previewColumn(_ title: String, _ scroll: NSScrollView) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainerInset = NSSize(width: 5, height: 6)
            text.setAccessibilityLabel(title)
        }
        scroll.borderType = .bezelBorder
        let column = NSStackView(views: [heading, scroll])
        column.orientation = .vertical
        column.alignment = .leading
        scroll.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        return column
    }

    func controlTextDidChange(_ notification: Notification) { reset() }

    @objc private func reset() {
        scan?.cancel()
        scan = nil
        plan = nil
        capturedTabs = []
        rows = []
        lastOpenedResult = nil
        updateNavigationButtons()
        previewReady = false
        apply.isEnabled = false
        folderButton.isEnabled = scope.selectedSegment == 1
        subfolders.isEnabled = folderButton.isEnabled
        status.stringValue = ""
        results.reloadData()
        updatePreview()
    }

    @objc private func chooseFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.folder = url.resolvingSymlinksInPath().standardizedFileURL
            let name = url.lastPathComponent
            self.folderButton.title = String(name.prefix(24)) + (name.count > 24 ? "…" : "")
            self.folderButton.toolTip = url.path
            self.reset()
        }
    }

    @objc private func findMatches() { startScan(forReplacement: false) }
    @objc private func previewReplacements() { startScan(forReplacement: true) }

    private func startScan(forReplacement: Bool) {
        reset()
        guard !query.stringValue.isEmpty else { status.stringValue = "Введите текст или выражение."; return }
        let directory = scope.selectedSegment == 1 ? folder : nil
        guard scope.selectedSegment == 0 || directory != nil else {
            status.stringValue = "Сначала выберите папку."
            chooseFolder()
            return
        }
        let search: DocumentSearch
        do {
            search = try DocumentSearch(query.stringValue, regex: regex.state == .on,
                                        caseSensitive: caseSensitive.state == .on, wholeWord: wholeWord.state == .on)
        } catch { status.stringValue = "Проверьте синтаксис регулярного выражения."; return }
        let pathFilter: WorkspaceSearch.PathFilter
        do { pathFilter = try WorkspaceSearch.PathFilter(filter.stringValue) }
        catch { status.stringValue = WorkspaceSearchError.badFilter.localizedDescription; return }
        SearchHistory.record(query.stringValue)
        capturedTabs = NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
        let tabs = capturedTabs.map {
            WorkspaceSearch.Tab(id: ObjectIdentifier($0), url: $0.fileURL?.resolvingSymlinksInPath().standardizedFileURL,
                                name: $0.displayName ?? "Без названия", text: $0.text)
        }
        let value = forReplacement ? replacement.stringValue : nil
        let recurse = subfolders.state == .on
        let job = Task.detached(priority: .userInitiated) {
            try WorkspaceSearch(search: search, replacement: value, tabs: tabs, folder: directory,
                                extensions: [], includeSubfolders: recurse, pathFilter: pathFilter)
        }
        scan = job
        status.stringValue = "Поиск…"
        Task { [weak self] in
            let result = await job.result
            guard let self, !job.isCancelled else { return }
            self.scan = nil
            switch result {
            case .success(let plan):
                self.plan = plan
                self.rows = plan.files.enumerated().flatMap { index, file in
                    file.matches.indices.map { (file: index, match: $0) }
                }
                self.previewReady = forReplacement
                self.apply.isEnabled = forReplacement && plan.matchCount > 0
                let skipped = plan.skipped == 0 ? "" : " · пропущено: \(plan.skipped)"
                self.status.stringValue = "Совпадений: \(plan.matchCount) · файлов: \(plan.files.count)" + skipped
                self.results.reloadData()
                self.updateNavigationButtons()
                if plan.matchCount > 0 { self.results.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            case .failure(let error):
                self.status.stringValue = error.localizedDescription
            }
        }
    }

    private func entry(at row: Int) -> (WorkspaceSearch.File, WorkspaceMatch)? {
        guard let plan, rows.indices.contains(row) else { return nil }
        let index = rows[row]
        let file = plan.files[index.file]
        return (file, file.matches[index.match])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let (file, match) = entry(at: row) else { return nil }
        let label: String
        if column?.identifier.rawValue == "file" {
            let line = file.lines.line(containing: match.range.location)
            label = "\(file.name):\(line + 1):\(match.range.location - file.lines.starts[line] + 1)"
        } else {
            label = snippet(file, match).before.text.replacingOccurrences(of: "\n", with: " ↵ ")
        }
        let cell = NSTextField(labelWithString: label)
        cell.lineBreakMode = .byTruncatingTail
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePreview() }

    private func updatePreview() {
        let snippets = entry(at: results.selectedRow).map { snippet($0.0, $0.1) }
        show(snippets?.before, in: before, highlight: .systemRed)
        show(previewReady ? snippets?.after : nil, in: after, highlight: .systemGreen)
    }

    private typealias Excerpt = (text: String, change: NSRange)

    private func show(_ excerpt: Excerpt?, in scroll: NSScrollView, highlight: NSColor) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let output = NSMutableAttributedString(string: excerpt?.text ?? "", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor
        ])
        if let excerpt, excerpt.change.length > 0 {
            output.addAttribute(.backgroundColor, value: highlight.withAlphaComponent(0.25), range: excerpt.change)
        }
        view.textStorage?.setAttributedString(output)
        view.scrollRangeToVisible(excerpt?.change ?? NSRange(location: 0, length: 0))
    }

    private func snippet(_ file: WorkspaceSearch.File, _ match: WorkspaceMatch) -> (before: Excerpt, after: Excerpt) {
        let text = file.original as NSString
        let start = match.range.location
        let end = NSMaxRange(match.range)
        let line = file.lines.line(containing: start)
        let nextLine = file.lines.line(containing: end) + 1
        let lineEnd = file.lines.starts.indices.contains(nextLine) ? file.lines.starts[nextLine] : text.length
        let left = max(file.lines.starts[line], start - 80)
        let right = min(lineEnd, end + 100)
        let prefix = text.substring(with: NSRange(location: left, length: start - left))
        let suffix = text.substring(with: NSRange(location: end, length: right - end))
        let sample = text.substring(with: NSRange(location: start, length: min(800, match.range.length)))
        let matched = sample + (match.range.length > 800 ? "…" : "")
        let inserted = match.replacement.map { String($0.prefix(800)) + ($0.dropFirst(800).isEmpty ? "" : "…") } ?? matched
        func excerpt(_ value: String) -> Excerpt {
            (prefix + value + suffix, NSRange(location: prefix.utf16.count, length: value.utf16.count))
        }
        return (excerpt(matched), excerpt(inserted))
    }

    private func updateNavigationButtons() {
        previousResult.isEnabled = !rows.isEmpty
        nextResult.isEnabled = !rows.isEmpty
    }

    @objc private func openPreviousResult() { navigateResult(backwards: true) }
    @objc private func openNextResult() { navigateResult(backwards: false) }

    func navigateResult(backwards: Bool) {
        guard canNavigateResults else { return }
        let selected = results.selectedRow
        let row: Int
        if rows.indices.contains(selected), selected != lastOpenedResult {
            row = selected
        } else if let lastOpenedResult {
            row = (lastOpenedResult + (backwards ? rows.count - 1 : 1)) % rows.count
        } else {
            row = backwards ? rows.count - 1 : 0
        }
        results.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        results.scrollRowToVisible(row)
        openResult(at: row)
    }

    @objc private func openClickedResult() { openResult(at: results.clickedRow) }

    private func openResult(at row: Int) {
        guard let (file, match) = entry(at: row) else { return }
        lastOpenedResult = row
        if let id = file.tabID, let tab = openTabs.first(where: { ObjectIdentifier($0) == id }) {
            reveal(match, in: tab, from: file)
        } else if let url = file.url {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] document, _, error in
                if let tab = document as? TextDocument { self?.reveal(match, in: tab, from: file) }
                else if let error { self?.status.stringValue = error.localizedDescription }
            }
        }
    }

    private func reveal(_ match: WorkspaceMatch, in tab: TextDocument, from file: WorkspaceSearch.File) {
        guard tab.text.utf8.elementsEqual(file.original.utf8) else {
            status.stringValue = WorkspaceSearchError.changed.localizedDescription
            return
        }
        tab.showWindows()
        guard let target = tab.windowControllers.first?.window else { return }
        target.makeKeyAndOrderFront(nil)
        (target.contentViewController as? EditorController)?.revealSearchMatch(match.range)
    }

    private var openTabs: [TextDocument] { NSDocumentController.shared.documents.compactMap { $0 as? TextDocument } }

    @objc private func confirmReplacements() {
        guard let window, let plan, previewReady, plan.matchCount > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "Применить замены?"
        alert.informativeText = "Совпадений: \(plan.matchCount). Файлов: \(plan.files.count). Закрытые файлы будут записаны на диск."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Применить")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self, self.previewReady else { return }
            self.applyReplacements(plan)
        }
    }

    private func applyReplacements(_ plan: WorkspaceSearch) {
        let tabs = openTabs
        let paths = tabs.compactMap { document -> (URL, TextDocument)? in
            guard let url = document.fileURL else { return nil }
            return (url.resolvingSymlinksInPath().standardizedFileURL, document)
        }
        let tabsByPath = Dictionary(paths, uniquingKeysWith: { first, _ in first })
        let tabsByID = Dictionary(uniqueKeysWithValues: tabs.map { (ObjectIdentifier($0), $0) })
        var failures: [String] = []
        var changed = 0
        for file in plan.files {
            let updated = file.updatedText()
            guard !updated.utf8.elementsEqual(file.original.utf8) else { continue }
            do {
                if let id = file.tabID {
                    guard let document = tabsByID[id] else { throw WorkspaceSearchError.changed }
                    try replace(in: document, file: file, updated: updated)
                } else if let url = file.url, let document = tabsByPath[url] {
                    guard let originalBytes = file.originalBytes,
                          try Data(contentsOf: url) == originalBytes else { throw WorkspaceSearchError.changed }
                    try replace(in: document, file: file, updated: updated)
                } else {
                    try file.writeClosedFile(updated)
                }
                changed += 1
            } catch {
                failures.append(file.name + " — " + error.localizedDescription)
            }
        }
        reset()
        status.stringValue = "Изменено файлов: \(changed) · пропущено: \(failures.count)"
        if !failures.isEmpty, let window {
            let alert = NSAlert()
            alert.messageText = "Часть файлов пропущена"
            alert.informativeText = failures.prefix(8).joined(separator: "\n")
                + (failures.count > 8 ? "\n… ещё \(failures.count - 8)" : "")
            alert.beginSheetModal(for: window)
        }
    }

    private func replace(in document: TextDocument, file: WorkspaceSearch.File, updated: String) throws {
        document.checkForDiskChanges()
        guard document.fileURL?.resolvingSymlinksInPath().standardizedFileURL == file.url,
              document.text.utf8.elementsEqual(file.original.utf8),
              let editor = document.windowControllers.first?.window?.contentViewController as? EditorController,
              editor.applyWorkspaceReplacement(updated) else { throw WorkspaceSearchError.changed }
    }
}
