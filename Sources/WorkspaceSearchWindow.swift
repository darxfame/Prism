import AppKit

final class WorkspaceSearchWindow: NSWindowController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let scope = NSSegmentedControl(labels: ["Открытые вкладки", "Папка", "Проект"], trackingMode: .selectOne, target: nil, action: nil)
    private let folderButton = NSButton(title: "Выбрать папку…", target: nil, action: nil)
    private let projectPicker = NSPopUpButton()
    private var projects: [WorkspaceProject] = []
    private let filter = NSTextField(string: "")
    private let query = NSTextField(string: "")
    private let replacement = NSTextField(string: "")
    private let regex = NSButton(checkboxWithTitle: "Регулярное выражение", target: nil, action: nil)
    private let caseSensitive = NSButton(checkboxWithTitle: "Учитывать регистр", target: nil, action: nil)
    private let wholeWord = NSButton(checkboxWithTitle: "Только целые слова", target: nil, action: nil)
    private let subfolders = NSButton(checkboxWithTitle: "Включать подпапки", target: nil, action: nil)
    private let hiddenFiles = NSButton(checkboxWithTitle: "Включать скрытые файлы и папки", target: nil, action: nil)
    private let diskVersion = NSButton(checkboxWithTitle: "Только версия на диске", target: nil, action: nil)
    private let replacementPreview = NSButton(title: "Предпросмотр замены", target: nil, action: nil)
    private let beforeHeading = NSTextField(labelWithString: "До замены")
    private var afterColumn: NSView?
    private var navigationID: UUID?
    private var usesProject: Bool { scope.selectedSegment == 2 }
    private var usesDiskVersion: Bool { scope.selectedSegment != 0 && diskVersion.state == .on }
    private var allowsReplacement: Bool { !usesDiskVersion }
    private var selectedProjectID: UUID? { projectPicker.selectedItem?.representedObject as? UUID }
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
    private let inclusion = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("include"))
    private var previewID: UUID?
    private var selectedFiles = IndexSet()
    // Keep the tab identities alive until this plan is replaced.
    private var capturedTabs: [TextDocument] = []

    init(initialQuery: String) {
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false))
        window?.title = "Поиск и замена в файлах"
        window?.minSize = NSSize(width: 720, height: 500)
        window?.isReleasedWhenClosed = false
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
        projectPicker.target = self
        projectPicker.action = #selector(reset)
        projectPicker.setAccessibilityLabel("Проект для поиска")
        subfolders.state = .on
        subfolders.isEnabled = false
        diskVersion.toolTip = "Искать только сохранённый текст на диске, без замены и перезагрузки вкладок."
        hiddenFiles.toolTip = "Включить скрытые файлы. Скрытые подпапки обходятся, только если включён обход подпапок."
        for toggle in [regex, caseSensitive, wholeWord, subfolders, hiddenFiles, diskVersion] {
            toggle.target = self
            toggle.action = #selector(reset)
        }
        let find = NSButton(title: "Найти", target: self, action: #selector(findMatches))
        find.keyEquivalent = "\r"
        replacementPreview.target = self
        replacementPreview.action = #selector(previewReplacements)
        apply.target = self
        apply.action = #selector(confirmReplacements)
        apply.isEnabled = false
        status.textColor = .secondaryLabelColor

        inclusion.title = "Весь файл"
        inclusion.headerToolTip = "Флажок включает или исключает все совпадения в файле."
        inclusion.width = 90
        inclusion.minWidth = 85
        inclusion.isHidden = true
        results.addTableColumn(inclusion)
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
        let afterColumn = previewColumn(NSTextField(labelWithString: "После замены"), after)
        self.afterColumn = afterColumn
        let previews = NSStackView(views: [previewColumn(beforeHeading, before), afterColumn])
        previews.distribution = .fillEqually
        previews.spacing = 12
        previews.heightAnchor.constraint(equalToConstant: 104).isActive = true
        previousResult.target = self
        previousResult.action = #selector(openPreviousResult)
        previousResult.toolTip = "Предыдущий результат поиска в файлах"
        nextResult.target = self
        nextResult.action = #selector(openNextResult)
        nextResult.toolTip = "Следующий результат поиска в файлах"
        updateNavigationButtons()
        let history = SearchHistoryButton { [weak self] value in
            self?.query.stringValue = value
            self?.reset()
        }
        query.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = NSStackView(views: [
            NSStackView(views: [scope, folderButton, projectPicker, filter]), NSStackView(views: [query, history]), replacement,
            NSStackView(views: [regex, caseSensitive, wholeWord]),
            NSStackView(views: [subfolders, hiddenFiles, diskVersion]),
            NSStackView(views: [find, replacementPreview, apply]), status, list,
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
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            projectPicker.widthAnchor.constraint(lessThanOrEqualToConstant: 205)
        ] + content.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
        window?.initialFirstResponder = query
        window?.center()
        reset()
    }

    required init?(coder: NSCoder) { nil }

    func setProjects(_ updated: [WorkspaceProject], selecting requested: UUID? = nil) {
        guard projects != updated || requested != nil else { return }
        let previous = selectedProjectID
        projects = updated
        projectPicker.removeAllItems()
        for project in projects {
            projectPicker.addItem(withTitle: project.name)
            projectPicker.lastItem?.representedObject = project.id
        }
        let selected = requested ?? previous
        if let item = projectPicker.itemArray.first(where: { $0.representedObject as? UUID == selected }) {
            projectPicker.select(item)
        }
        if requested != nil { scope.selectedSegment = 2 }
        if usesProject { reset() }
    }

    private func previewColumn(_ heading: NSTextField, _ scroll: NSScrollView) -> NSStackView {
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainerInset = NSSize(width: 5, height: 6)
            text.setAccessibilityLabel(heading.stringValue)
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
        navigationID = nil
        updateNavigationButtons()
        previewID = nil
        selectedFiles.removeAll()
        inclusion.isHidden = true
        apply.isEnabled = false
        folderButton.isHidden = usesProject
        folderButton.isEnabled = scope.selectedSegment == 1
        projectPicker.isHidden = !usesProject
        projectPicker.isEnabled = !projects.isEmpty
        subfolders.isEnabled = folderButton.isEnabled
        hiddenFiles.isEnabled = folderButton.isEnabled
        diskVersion.isEnabled = scope.selectedSegment != 0
        replacement.isEnabled = allowsReplacement
        replacementPreview.isEnabled = allowsReplacement
        afterColumn?.isHidden = !allowsReplacement
        beforeHeading.stringValue = usesDiskVersion ? "Фрагмент из файла на диске" : "До замены"
        before.documentView?.setAccessibilityLabel(beforeHeading.stringValue)
        status.stringValue = usesDiskVersion ? "Поиск только по диску. Несохранённые правки не учитываются."
            : usesProject ? "Поиск и замена только в списке файлов проекта." : ""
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
        let diskOnly = usesDiskVersion
        guard !forReplacement || allowsReplacement else { return }
        guard !query.stringValue.isEmpty else { status.stringValue = "Введите текст или выражение."; return }
        let directory = scope.selectedSegment == 1 ? folder : nil
        guard scope.selectedSegment != 1 || directory != nil else {
            status.stringValue = "Сначала выберите папку."
            chooseFolder()
            return
        }
        let projectFiles = usesProject ? projects.first(where: { $0.id == selectedProjectID })?.files : nil
        if usesProject, projectFiles?.isEmpty != false {
            status.stringValue = "Добавьте файлы через «Файл → Проекты…»."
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
        capturedTabs = diskOnly ? [] : openTabs
        let tabs = capturedTabs.map {
            WorkspaceSearch.Tab(id: ObjectIdentifier($0), url: $0.fileURL?.resolvingSymlinksInPath().standardizedFileURL,
                                name: $0.displayName ?? "Без названия", text: $0.text,
                                diskSnapshot: forReplacement ? $0.workspaceDiskSnapshot : nil)
        }
        let value = forReplacement ? replacement.stringValue : nil
        let recurse = subfolders.state == .on
        let includeHidden = hiddenFiles.state == .on
        let job = Task.detached(priority: .userInitiated) {
            try WorkspaceSearch(search: search, replacement: value, tabs: tabs, folder: directory,
                                extensions: [], includeSubfolders: recurse, pathFilter: pathFilter,
                                includeHidden: includeHidden, diskOnly: diskOnly, projectFiles: projectFiles)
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
                if forReplacement, plan.matchCount > 0 {
                    self.previewID = UUID()
                    self.selectedFiles = IndexSet(integersIn: plan.files.indices)
                    self.inclusion.isHidden = false
                    self.updateReplacementSelection(plan)
                } else {
                    let skipped = plan.skipped == 0 ? "" : " · пропущено: \(plan.skipped)"
                    let source = plan.diskOnly ? "На диске · " : ""
                    self.status.stringValue = source + "Совпадений: \(plan.matchCount) · файлов: \(plan.files.count)" + skipped
                }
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
        if column === inclusion {
            let item = rows[row]
            guard item.match == 0, previewID != nil else { return nil }
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleFile(_:)))
            check.tag = item.file
            check.state = selectedFiles.contains(item.file) ? .on : .off
            check.setAccessibilityLabel("Включить замены в файле \(file.name)")
            check.toolTip = "Включить все совпадения в этом файле. \(file.url?.path ?? file.name)"
            return check
        }
        let label: String
        if column?.identifier.rawValue == "file" {
            let line = file.lines.line(containing: match.range.location)
            label = "\(file.name):\(line + 1):\(match.range.location - file.lines.starts[line] + 1)"
        } else {
            label = snippet(file, match).before.text.replacingOccurrences(of: "\n", with: " ↵ ")
        }
        let cell = NSTextField(labelWithString: label)
        cell.lineBreakMode = .byTruncatingTail
        cell.toolTip = file.url?.path
        return cell
    }

    @objc private func toggleFile(_ sender: NSButton) {
        guard previewID != nil, let plan, plan.files.indices.contains(sender.tag) else { return }
        if sender.state == .on { selectedFiles.insert(sender.tag) }
        else { selectedFiles.remove(sender.tag) }
        updateReplacementSelection(plan)
        updatePreview()
    }

    private func updateReplacementSelection(_ plan: WorkspaceSearch) {
        let matches = selectedFiles.reduce(0) { $0 + plan.files[$1].matches.count }
        let skipped = plan.skipped == 0 ? "" : " · пропущено: \(plan.skipped)"
        apply.isEnabled = !selectedFiles.isEmpty
        status.stringValue = "К замене: \(matches) из \(plan.matchCount) совпадений · файлов: \(selectedFiles.count) из \(plan.files.count)" + skipped
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updatePreview() }

    private func updatePreview() {
        let snippets = entry(at: results.selectedRow).map { snippet($0.0, $0.1) }
        show(snippets?.before, in: before, highlight: .systemRed)
        let row = results.selectedRow
        let included = rows.indices.contains(row) && selectedFiles.contains(rows[row].file)
        show(previewID != nil && included ? snippets?.after : nil, in: after, highlight: .systemGreen)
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
        let id = UUID()
        navigationID = id
        if plan?.diskOnly == true || (usesProject && file.tabID == nil && file.originalBytes != nil) {
            Task { [weak self] in
                let current = await Task.detached(priority: .userInitiated) { file.hasCurrentDiskSnapshot() }.value
                guard let self, self.navigationID == id else { return }
                guard current else {
                    self.status.stringValue = WorkspaceSearchError.changed.localizedDescription
                    return
                }
                self.openDiskResult(match, from: file, id: id)
            }
            return
        }
        if let id = file.tabID, let tab = openTabs.first(where: { ObjectIdentifier($0) == id }) {
            reveal(match, in: tab, from: file)
        } else if let url = file.url {
            guard !usesProject || url.resolvingSymlinksInPath().standardizedFileURL == url else {
                status.stringValue = WorkspaceSearchError.changed.localizedDescription
                return
            }
            NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { [weak self] document, _, error in
                guard let self, self.navigationID == id else { return }
                if let tab = document as? TextDocument { self.reveal(match, in: tab, from: file) }
                else if let error { self.status.stringValue = error.localizedDescription }
            }
        }
    }

    private func openDiskResult(_ match: WorkspaceMatch, from file: WorkspaceSearch.File, id: UUID) {
        guard let url = file.url else { return }
        if let tab = openTabs.first(where: { $0.fileURL?.resolvingSymlinksInPath().standardizedFileURL == url }) {
            reveal(match, in: tab, from: file, diskOnly: true)
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { [weak self] document, _, error in
            guard let self, self.navigationID == id else { return }
            if let tab = document as? TextDocument {
                self.reveal(match, in: tab, from: file, diskOnly: true)
            } else if let error {
                self.status.stringValue = error.localizedDescription
            }
        }
    }

    private func reveal(_ match: WorkspaceMatch, in tab: TextDocument, from file: WorkspaceSearch.File, diskOnly: Bool = false) {
        guard tab.text.utf8.elementsEqual(file.original.utf8) else {
            status.stringValue = diskOnly
                ? "Текст вкладки отличается от диска. Совпадение показано ниже; вкладка не изменена."
                : WorkspaceSearchError.changed.localizedDescription
            return
        }
        if tab.windowControllers.isEmpty { tab.makeWindowControllers() }
        tab.showWindows()
        guard let target = tab.windowControllers.first?.window as? DocumentWindow else { return }
        // showWindows selects a Split tab in its host; its owner window must stay hidden.
        if let workspace = target.rightWorkspace {
            guard workspace.selectedRight === target, workspace.host?.attachedSheet == nil else { return }
        } else {
            target.makeKeyAndOrderFront(nil)
        }
        target.ownEditor?.revealSearchMatch(match.range)
    }

    private var openTabs: [TextDocument] { NSDocumentController.shared.documents.compactMap { $0 as? TextDocument } }

    @objc private func confirmReplacements() {
        guard let window, window.attachedSheet == nil, let plan, !plan.diskOnly, allowsReplacement,
              let id = previewID, !selectedFiles.isEmpty else { return }
        let files = selectedFiles.map { plan.files[$0] }
        let matches = files.reduce(0) { $0 + $1.matches.count }
        let alert = NSAlert()
        alert.messageText = "Применить замены?"
        alert.informativeText = "Совпадений: \(matches). Файлов: \(files.count). Открытые файлы изменятся во вкладках, закрытые будут сразу записаны на диск."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Применить")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self, self.previewID == id else { return }
            let outcome = Self.applyConfirmedReplacements(files, tabs: self.openTabs)
            self.reset()
            self.status.stringValue = "Правки во вкладках: \(outcome.tabs) · записано на диск: \(outcome.disk) · пропущено: \(outcome.failures.count)"
            if !outcome.failures.isEmpty, let window = self.window {
                let failures = outcome.failures
                let alert = NSAlert()
                alert.messageText = "Часть файлов пропущена"
                alert.informativeText = failures.prefix(8).joined(separator: "\n")
                    + (failures.count > 8 ? "\n… ещё \(failures.count - 8)" : "")
                alert.beginSheetModal(for: window)
            }
        }
    }

    static func applyConfirmedReplacements(_ files: [WorkspaceSearch.File], tabs: [TextDocument])
        -> (tabs: Int, disk: Int, failures: [String]) {
        let paths = tabs.compactMap { document -> (URL, TextDocument)? in
            guard let url = document.fileURL else { return nil }
            return (url.resolvingSymlinksInPath().standardizedFileURL, document)
        }
        let tabsByPath = Dictionary(paths, uniquingKeysWith: { first, _ in first })
        let tabsByID = Dictionary(uniqueKeysWithValues: tabs.map { (ObjectIdentifier($0), $0) })
        var failures: [String] = []
        var editedTabs = 0
        var diskWrites = 0
        for file in files {
            let updated = file.updatedText()
            guard !updated.utf8.elementsEqual(file.original.utf8) else { continue }
            do {
                if let id = file.tabID {
                    guard let document = tabsByID[id] else { throw WorkspaceSearchError.changed }
                    try replace(in: document, file: file, updated: updated)
                    editedTabs += 1
                } else if let url = file.url, let document = tabsByPath[url] {
                    guard file.originalBytes != nil else { throw WorkspaceSearchError.changed }
                    try replace(in: document, file: file, updated: updated)
                    editedTabs += 1
                } else {
                    try file.writeClosedFile(updated)
                    diskWrites += 1
                }
            } catch {
                failures.append(file.name + " — " + error.localizedDescription)
            }
        }
        return (editedTabs, diskWrites, failures)
    }

    private static func replace(in document: TextDocument, file: WorkspaceSearch.File, updated: String) throws {
        try document.validateWorkspaceReplacement(from: file.original, to: updated, at: file.url,
                                                  previewBytes: file.originalBytes)
        guard let editor = (document.windowControllers.first?.window as? DocumentWindow)?.ownEditor,
              editor.applyWorkspaceReplacement(updated) else { throw WorkspaceSearchError.changed }
    }
}
