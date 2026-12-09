import AppKit

struct WorkspaceProject: Codable, Equatable {
    let id: UUID
    let name: String
    fileprivate(set) var files: [URL]
}

final class WorkspaceProjectStore {
    private let defaults: UserDefaults
    private let key = "WorkspaceProjects.v1"
    private(set) var projects: [WorkspaceProject] = []
    var didChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key) {
            projects = (try? JSONDecoder().decode([WorkspaceProject].self, from: data)) ?? []
        }
    }

    var selectedID: UUID? {
        get { defaults.string(forKey: key + ".selected").flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: key + ".selected") }
    }

    func project(_ id: UUID?) -> WorkspaceProject? { projects.first { $0.id == id } }

    func create(_ input: String) -> UUID? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80,
              !projects.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        let id = UUID()
        selectedID = id
        projects.append(WorkspaceProject(id: id, name: name, files: []))
        save()
        return id
    }

    func add(_ paths: [URL], to id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        var existing = Set(projects[index].files)
        let added = paths.compactMap { url -> URL? in
            guard url.isFileURL,
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL
            return existing.insert(canonical).inserted ? canonical : nil
        }
        guard !added.isEmpty else { return }
        projects[index].files.append(contentsOf: added)
        save()
    }

    func remove(_ paths: Set<URL>, from id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }), !paths.isEmpty else { return }
        projects[index].files.removeAll { paths.contains($0) }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(projects) else { return }
        defaults.set(data, forKey: key)
        didChange?()
    }
}

final class WorkspaceProjectsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: WorkspaceProjectStore
    private let find: (UUID) -> Void
    private let picker = NSPopUpButton()
    private let table = NSTableView()
    private let add = NSButton(title: "Добавить файлы…", target: nil, action: nil)
    private let remove = NSButton(title: "Убрать из проекта", target: nil, action: nil)
    private let findButton = NSButton(title: "Искать в проекте…", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private var selected: WorkspaceProject? { store.project(picker.selectedItem?.representedObject as? UUID) }

    init(store: WorkspaceProjectStore, find: @escaping (UUID) -> Void) {
        self.store = store
        self.find = find
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 420),
                                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false))
        window?.title = "Проекты Prism"
        window?.minSize = NSSize(width: 520, height: 240)
        window?.isReleasedWhenClosed = false
        picker.target = self
        picker.action = #selector(selectProject)
        picker.setAccessibilityLabel("Проект")
        add.target = self
        add.action = #selector(addFiles)
        remove.target = self
        remove.action = #selector(removeFiles)
        remove.toolTip = "Убирает из списка. Файлы на диске не удаляются."
        findButton.target = self
        findButton.action = #selector(findInProject)
        let new = NSButton(title: "Новый проект…", target: self, action: #selector(createProject))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        column.title = "Файл"
        table.addTableColumn(column)
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openFile)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        status.textColor = .secondaryLabelColor
        let content = NSStackView(views: [
            NSStackView(views: [picker, new]), scroll,
            NSStackView(views: [add, remove, findButton]), status
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        if let root = window?.contentView {
            root.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
                content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
                content.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
                content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
                scroll.widthAnchor.constraint(equalTo: content.widthAnchor),
                picker.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
            ])
        }
        window?.center()
        refreshProjects()
    }

    required init?(coder: NSCoder) { nil }

    func refreshProjects() {
        picker.removeAllItems()
        for project in store.projects {
            picker.addItem(withTitle: project.name)
            picker.lastItem?.representedObject = project.id
        }
        if let item = picker.itemArray.first(where: { $0.representedObject as? UUID == store.selectedID }) {
            picker.select(item)
        }
        picker.isEnabled = !store.projects.isEmpty
        refreshFiles()
    }

    @objc private func selectProject() {
        store.selectedID = selected?.id
        refreshFiles()
    }

    private func refreshFiles() {
        table.deselectAll(nil)
        table.reloadData()
        add.isEnabled = selected != nil
        findButton.isEnabled = selected?.files.isEmpty == false
        remove.isEnabled = false
        status.stringValue = selected.map { "Файлов в проекте: \($0.files.count)" } ?? "Создайте проект и добавьте нужные файлы."
    }

    func numberOfRows(in tableView: NSTableView) -> Int { selected?.files.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let files = selected?.files, files.indices.contains(row) else { return nil }
        let path = files[row].path
        let cell = NSTextField(labelWithString: (path as NSString).abbreviatingWithTildeInPath)
        cell.lineBreakMode = .byTruncatingMiddle
        cell.toolTip = path
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { remove.isEnabled = !table.selectedRowIndexes.isEmpty }

    @objc private func createProject() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Название проекта"
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        name.setAccessibilityLabel("Название проекта")
        alert.accessoryView = name
        alert.window.initialFirstResponder = name
        alert.addButton(withTitle: "Создать")
        alert.addButton(withTitle: "Отмена")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            if self.store.create(name.stringValue) != nil { self.refreshProjects() }
            else { self.status.stringValue = "Укажите уникальное название длиной до 80 символов." }
        }
    }

    @objc private func addFiles() {
        guard let window, let id = selected?.id else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            self.store.add(panel.urls, to: id)
            self.refreshFiles()
        }
    }

    @objc private func removeFiles() {
        guard let project = selected else { return }
        let files = table.selectedRowIndexes.compactMap { project.files.indices.contains($0) ? project.files[$0] : nil }
        store.remove(Set(files), from: project.id)
        refreshFiles()
    }

    @objc private func findInProject() { if let id = selected?.id { find(id) } }

    @objc private func openFile() {
        guard let files = selected?.files, files.indices.contains(table.clickedRow) else { return }
        let url = files[table.clickedRow]
        guard url.resolvingSymlinksInPath().standardizedFileURL == url,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            status.stringValue = "Файл недоступен. Его можно убрать из списка проекта."
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] _, _, error in
            if let error { self?.status.stringValue = error.localizedDescription }
        }
    }
}
