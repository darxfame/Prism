import AppKit

enum HexOffset {
    static func parse(_ value: String) -> Int? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digits = input.hasPrefix("0x") ? input.dropFirst(2) : input[...]
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return Int(digits, radix: 16)
    }
}

@objc(PrismHexDocument)
final class HexDocument: NSDocument {
    static let type = "local.readwrite.hex-bytes"
    static let limit = 64 * 1024 * 1024
    private(set) var bytes = Data()
    private var savedBytes = Data()
    private weak var editor: HexEditor?

    override class var autosavesInPlace: Bool { false }

    override func read(from url: URL, ofType typeName: String) throws {
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.limit {
            throw HexDocumentError.tooLarge
        }
        let data = try LocalEditorFile.read(url, limit: Self.limit)
        bytes = data
        savedBytes = data
        editor?.refresh()
    }

    override func data(ofType typeName: String) throws -> Data { bytes }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = []
        savePanel.allowsOtherFileTypes = true
        savePanel.isExtensionHidden = false
        return super.prepareSavePanel(savePanel)
    }

    override func writeSafely(to url: URL, ofType typeName: String, for operation: SaveOperationType) throws {
        let explicit = operation == .saveOperation || operation == .saveAsOperation
        if let other = NSDocumentController.shared.document(for: url), other !== self {
            throw HexDocumentError.alreadyOpen
        }
        if explicit, fileURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath(),
           (try? LocalEditorFile.read(url, limit: Self.limit)) != savedBytes {
            throw HexDocumentError.changedOnDisk
        }
        try super.writeSafely(to: url, ofType: typeName, for: operation)
        if explicit { savedBytes = bytes }
    }

    func replace(_ range: Range<Int>, with data: Data) throws {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count else { throw HexDocumentError.badOffset }
        guard data.count <= Self.limit - (bytes.count - range.count) else { throw HexDocumentError.tooLarge }
        let original = bytes.subdata(in: range)
        guard original != data else { return }
        let undo = undoManager
        let separateGroup = undo?.isUndoing == false && undo?.isRedoing == false
        if separateGroup { undo?.beginUndoGrouping() }
        bytes.replaceSubrange(range, with: data)
        undo?.registerUndo(withTarget: self) { document in
            try? document.replace(range.lowerBound..<(range.lowerBound + data.count), with: original)
        }
        undo?.setActionName("Правка байтов")
        if separateGroup { undo?.endUndoGrouping() }
        editor?.refresh(at: range.lowerBound)
    }

    override func makeWindowControllers() {
        let editor = HexEditor(document: self)
        self.editor = editor
        let window = HexWindow(contentViewController: editor)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.tabbingMode = .disallowed
        window.appearance = ThemeConfiguration.savedAppearance.name.flatMap(NSAppearance.init(named:))
        window.setContentSize(NSSize(width: 825, height: 525))
        window.contentMinSize = NSSize(width: 680, height: 280)
        window.center()
        addWindowController(NSWindowController(window: window))
    }
}

private enum HexDocumentError: LocalizedError {
    case tooLarge, badOffset, changedOnDisk, alreadyOpen
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Hex‑редактор поддерживает файлы до 64 МБ."
        case .badOffset: return "Введите шестнадцатеричное смещение в пределах файла, например 0x10."
        case .changedOnDisk: return "Файл изменился на диске. Сохраните правки в новый файл через «Сохранить как…»."
        case .alreadyOpen: return "Этот файл уже открыт в другом окне Prism."
        }
    }
}

final class HexWindow: NSWindow {
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) { return (contentViewController as? HexEditor)?.hasSelection == true }
        return super.validateMenuItem(item)
    }

    @objc func copy(_ sender: Any?) { (contentViewController as? HexEditor)?.copyBytes() }
}

final class HexEditor: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let width = 16
    private weak var document: HexDocument?
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private var pattern = Data()
    private var match: Range<Int>?
    private let offsetColumn = NSUserInterfaceItemIdentifier("offset")
    private let bytesColumn = NSUserInterfaceItemIdentifier("bytes")
    private let asciiColumn = NSUserInterfaceItemIdentifier("ascii")
    private var count: Int { document?.bytes.count ?? 0 }
    fileprivate var hasSelection: Bool { table.selectedRow >= 0 && table.selectedRow < table.numberOfRows }

    init(document: HexDocument) {
        self.document = document
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        let buttons = [
            ("Перейти…", #selector(goToByte)), ("Найти…", #selector(findBytes)),
            ("Далее", #selector(nextMatch)), ("Править строку…", #selector(editRow)),
            ("Добавить в конец…", #selector(appendBytes))
        ].map { title, action in
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            return button
        }
        let bar = NSStackView(views: buttons)
        bar.alignment = .centerY
        bar.spacing = 7
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        table.setAccessibilityLabel("Байты файла")
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsMultipleSelection = false
        table.rowHeight = 19
        table.target = self
        table.doubleAction = #selector(editRow)
        for (id, label, width) in [(offsetColumn, "Смещение", 105.0), (bytesColumn, "Hex · 16 байт", 390.0), (asciiColumn, "ASCII", 140.0)] {
            let column = NSTableColumn(identifier: id)
            column.title = label
            column.width = width
            column.minWidth = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        for subview in [bar, scroll, status] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -6),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)
        ])
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { (count + Self.width - 1) / Self.width }

    private func range(for row: Int) -> Range<Int>? {
        guard row >= 0, row < numberOfRows(in: table) else { return nil }
        let offset = row * Self.width
        return offset..<min(count, offset + Self.width)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let range = range(for: row), let document else { return nil }
        let identifier = column.identifier
        let field = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        field.identifier = identifier
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.textColor = identifier == offsetColumn ? .secondaryLabelColor : .labelColor
        switch identifier {
        case offsetColumn:
            field.stringValue = String(format: "%08X", range.lowerBound)
        case bytesColumn:
            field.stringValue = hex(document.bytes[range])
        default:
            field.stringValue = String(decoding: document.bytes[range].map { (32...126).contains($0) ? $0 : 46 }, as: UTF8.self)
        }
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateStatus() }

    fileprivate func copyBytes() {
        guard let range = range(for: table.selectedRow), let document else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex(document.bytes[range]), forType: .string)
    }

    private func hex(_ bytes: Data) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    func refresh(at offset: Int? = nil) {
        guard isViewLoaded else { return }
        match = nil
        let selected = offset ?? table.selectedRow * Self.width
        table.reloadData()
        if count > 0 { select(max(0, min(count - 1, selected))) }
        updateStatus()
    }

    private func select(_ offset: Int) {
        let row = offset / Self.width
        guard row < table.numberOfRows else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func updateStatus() {
        var label = "\(count.formatted()) байт"
        if let match { label += String(format: "  ·  Найдено: 0x%08X, %d байт", match.lowerBound, match.count) }
        else if let range = range(for: table.selectedRow) {
            label += String(format: "  ·  Строка: 0x%08X–0x%08X", range.lowerBound, range.upperBound - 1)
        }
        status.stringValue = label
    }

    @objc private func goToByte() {
        prompt("Перейти к байту", "Смещение в Hex, например 0x10.",
               value: range(for: table.selectedRow).map { String($0.lowerBound, radix: 16) } ?? "") { [weak self] value in
            guard let self, let offset = HexOffset.parse(value), offset < self.count else { throw HexDocumentError.badOffset }
            self.match = nil
            self.select(offset)
            self.status.stringValue = String(format: "%@ байт  ·  Смещение: 0x%08X", self.count.formatted(), offset)
        }
    }

    @objc func findBytes() {
        prompt("Найти последовательность байтов", "Введите пары Hex, например 00 FF 41.", value: hex(pattern)) { [weak self] value in
            guard let self else { return }
            let bytes = try TextConversion.hexBytes(value, limit: 256)
            guard !bytes.isEmpty else { throw TextUtilityError.invalidHex }
            self.pattern = bytes
            self.match = nil
            self.nextMatch()
        }
    }

    @objc private func nextMatch() {
        guard !pattern.isEmpty else { findBytes(); return }
        guard let document else { return }
        let start = min(document.bytes.count, match.map { $0.lowerBound + 1 } ?? (range(for: table.selectedRow)?.lowerBound ?? 0))
        guard let found = document.bytes.range(of: pattern, in: start..<document.bytes.count)
                ?? document.bytes.range(of: pattern) else {
            match = nil
            status.stringValue = "Последовательность не найдена · \(count.formatted()) байт"
            return
        }
        match = found
        select(found.lowerBound)
        updateStatus()
    }

    @objc private func editRow() {
        guard let document else { return }
        if count == 0 { appendBytes(); return }
        guard let range = range(for: table.selectedRow) else { return }
        prompt(String(format: "Правка с 0x%08X", range.lowerBound),
               "Пары Hex через пробел. Добавьте или удалите пары, чтобы изменить длину строки.",
               value: hex(document.bytes[range])) { value in
            try document.replace(range, with: TextConversion.hexBytes(value, limit: 256))
        }
    }

    @objc private func appendBytes() {
        guard let document else { return }
        prompt("Добавить байты в конец", "Введите пары Hex, например 00 FF 41.", value: "") { value in
            let offset = document.bytes.count
            try document.replace(offset..<offset, with: TextConversion.hexBytes(value, limit: 256))
        }
    }

    private func prompt(_ title: String, _ detail: String, value: String, apply: @escaping (String) throws -> Void) {
        guard let parent = view.window, parent.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSTextField(string: value)
        field.frame.size = NSSize(width: 470, height: 25)
        field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        field.setAccessibilityLabel(title)
        alert.accessoryView = field
        alert.addButton(withTitle: "Готово")
        alert.addButton(withTitle: "Отмена")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: parent) { response in
            guard response == .alertFirstButtonReturn else { return }
            do { try apply(field.stringValue) }
            catch {
                DispatchQueue.main.async {
                    guard parent.isVisible, parent.attachedSheet == nil else { return }
                    NSAlert(error: error).beginSheetModal(for: parent)
                }
            }
        }
    }
}
