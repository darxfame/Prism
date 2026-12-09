import AppKit

enum HexOffset {
    static func parse(_ value: String) -> Int? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digits = input.hasPrefix("0x") ? input.dropFirst(2) : input[...]
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return Int(digits, radix: 16)
    }
    static func parseRange(_ value: String, count: Int) -> Range<Int>? {
        let parts = value.replacingOccurrences(of: "–", with: "-").split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let first = parse(String(parts[0])), let last = parse(String(parts[1])),
              first <= last, last < count else { return nil }
        return first..<(last + 1)
    }

}

struct HexByteLayout: Equatable {
    static let widths = [8, 16, 32]
    static let groups = [1, 2, 4, 8]
    private static let widthKey = "PrismHexRowWidth"
    private static let groupKey = "PrismHexGroupSize"
    private static let digits = Array("0123456789ABCDEF".utf8)
    let width: Int
    let group: Int

    init(width: Int, group: Int) {
        self.width = Self.widths.contains(width) ? width : 16
        self.group = Self.groups.contains(group) ? group : 1
    }

    static func read(from defaults: UserDefaults = .standard) -> Self {
        Self(width: defaults.integer(forKey: widthKey), group: defaults.integer(forKey: groupKey))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(width, forKey: Self.widthKey)
        defaults.set(group, forKey: Self.groupKey)
    }

    func hexPosition(for byte: Int) -> Int { byte * 2 + byte / group }

    static func hex(_ bytes: Data, group: Int = 1) -> String {
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count * 3)
        for (index, byte) in bytes.enumerated() {
            if index > 0, index.isMultiple(of: group) { output.append(32) }
            output.append(digits[Int(byte >> 4)])
            output.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: output, as: UTF8.self)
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
        editor?.refresh(afterEditingAt: range.lowerBound, inserted: data.count)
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
    case tooLarge, badOffset, badRange, changedSelection, editLimit, copyLimit, changedOnDisk, alreadyOpen
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Hex‑редактор поддерживает файлы до 64 МБ."
        case .badOffset: return "Введите шестнадцатеричное смещение в пределах файла, например 0x10."
        case .badRange: return "Введите начальное и конечное смещения в пределах файла, например 0x03–0x1D."
        case .changedSelection: return "Байты в диапазоне изменились. Откройте редактирование заново."
        case .editLimit: return "Диалог правки принимает до 4 КБ за раз. Выберите меньший диапазон."
        case .copyLimit: return "При копировании в виде Hex можно выбрать до 1 МБ исходных байтов. Ничего не скопировано."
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
    private static let editLimit = 4096
    private static let copyLimit = 1024 * 1024
    private(set) var byteLayout = HexByteLayout.read()
    private(set) var selectedBytes: Range<Int>?
    private var updatingTableSelection = false
    private weak var document: HexDocument?
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private var pattern = Data()
    private var match: Range<Int>?
    private let offsetColumn = NSUserInterfaceItemIdentifier("offset")
    private let bytesColumn = NSUserInterfaceItemIdentifier("bytes")
    private let asciiColumn = NSUserInterfaceItemIdentifier("ascii")
    private var count: Int { document?.bytes.count ?? 0 }
    fileprivate var hasSelection: Bool { selectedBytes != nil }

    init(document: HexDocument) {
        self.document = document
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        let buttons = [
            ("Перейти…", #selector(goToByte)), ("Выделить диапазон…", #selector(chooseRange)),
            ("Найти…", #selector(findBytes)), ("Далее", #selector(nextMatch)),
            ("Править выделение…", #selector(editSelection)),
            ("Добавить в конец…", #selector(appendBytes))
        ].map { title, action in
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .rounded
            return button
        }
        let bar = NSStackView(views: buttons)
        bar.alignment = .centerY
        bar.spacing = 7
        let widthPicker = NSPopUpButton()
        widthPicker.addItems(withTitles: HexByteLayout.widths.map(String.init))
        widthPicker.selectItem(withTitle: String(byteLayout.width))
        widthPicker.setAccessibilityLabel("Байт в строке")
        widthPicker.target = self
        widthPicker.action = #selector(changeWidth(_:))
        let groupPicker = NSPopUpButton()
        groupPicker.addItems(withTitles: HexByteLayout.groups.map(String.init))
        groupPicker.selectItem(withTitle: String(byteLayout.group))
        groupPicker.setAccessibilityLabel("Байт в группе Hex")
        groupPicker.target = self
        groupPicker.action = #selector(changeGrouping(_:))
        let display = NSStackView(views: [
            NSTextField(labelWithString: "Байт в строке:"), widthPicker,
            NSTextField(labelWithString: "Группы по:"), groupPicker
        ])
        display.alignment = .centerY
        display.spacing = 8
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        table.setAccessibilityLabel("Байты файла")
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsMultipleSelection = false
        table.selectionHighlightStyle = .none
        table.rowHeight = 19
        table.target = self
        table.doubleAction = #selector(editSelection)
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
        for subview in [bar, display, scroll, status] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            display.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 6),
            display.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: display.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -6),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)
        ])
        updateColumnWidths()
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { (count + byteLayout.width - 1) / byteLayout.width }

    private func range(for row: Int) -> Range<Int>? {
        guard row >= 0, row < numberOfRows(in: table) else { return nil }
        let offset = row * byteLayout.width
        return offset..<min(count, offset + byteLayout.width)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let range = range(for: row), let document else { return nil }
        let identifier = column.identifier
        let field = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        field.identifier = identifier
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let bytes = document.bytes[range]
        let label: String
        switch identifier {
        case offsetColumn: label = String(format: "%08X", range.lowerBound)
        case bytesColumn: label = HexByteLayout.hex(bytes, group: byteLayout.group)
        default: label = String(decoding: bytes.map { (32...126).contains($0) ? $0 : 46 }, as: UTF8.self)
        }
        let rendered = NSMutableAttributedString(string: label, attributes: [
            .font: font, .foregroundColor: identifier == offsetColumn ? NSColor.secondaryLabelColor : NSColor.labelColor
        ])
        if identifier != offsetColumn, let selectedBytes {
            let from = max(range.lowerBound, selectedBytes.lowerBound)
            let to = min(range.upperBound, selectedBytes.upperBound)
            if from < to {
                for index in from..<to {
                    let byte = index - range.lowerBound
                    let characters = identifier == bytesColumn ? NSRange(location: byteLayout.hexPosition(for: byte), length: 2)
                                                               : NSRange(location: byte, length: 1)
                    rendered.addAttributes([.backgroundColor: NSColor.selectedTextBackgroundColor,
                                            .foregroundColor: NSColor.selectedTextColor], range: characters)
                }
            }
        }
        field.attributedStringValue = rendered
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingTableSelection else { return }
        match = nil
        selectedBytes = range(for: table.selectedRow)
        refreshSelectionPaint()
    }

    func copyHex() throws -> String? {
        guard let range = selectedBytes, let document else { return nil }
        guard range.count <= Self.copyLimit else { throw HexDocumentError.copyLimit }
        return HexByteLayout.hex(document.bytes[range])
    }

    fileprivate func copyBytes() {
        do {
            guard let value = try copyHex() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        } catch { presentHexError(error) }
    }

    func refresh(afterEditingAt offset: Int? = nil, inserted: Int = 0) {
        guard isViewLoaded else { return }
        match = nil
        if let offset, count > 0 {
            let anchor = min(max(0, offset), count - 1)
            selectedBytes = anchor..<min(count, anchor + max(1, inserted))
        } else if count == 0 {
            selectedBytes = nil
        } else {
            selectedBytes = 0..<min(count, byteLayout.width)
        }
        reloadWithSelection()
    }

    @discardableResult
    func selectBytes(_ range: Range<Int>) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= count, !range.isEmpty else { return false }
        selectedBytes = range
        reflectByteSelection()
        return true
    }

    func changeDisplay(to layout: HexByteLayout) {
        guard byteLayout != layout else { return }
        byteLayout = layout
        layout.save()
        if isViewLoaded {
            updateColumnWidths()
            reloadWithSelection()
        }
    }

    @objc private func changeWidth(_ sender: NSPopUpButton) {
        if let value = Int(sender.titleOfSelectedItem ?? "") {
            changeDisplay(to: HexByteLayout(width: value, group: byteLayout.group))
        }
    }

    @objc private func changeGrouping(_ sender: NSPopUpButton) {
        if let value = Int(sender.titleOfSelectedItem ?? "") {
            changeDisplay(to: HexByteLayout(width: byteLayout.width, group: value))
        }
    }

    private func updateColumnWidths() {
        if let bytes = table.tableColumns.first(where: { $0.identifier == bytesColumn }) {
            let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            let cell = ("0" as NSString).size(withAttributes: [.font: font]).width
            let last = byteLayout.hexPosition(for: byteLayout.width - 1) + 2
            let width = max(148, ceil(CGFloat(last) * cell) + 16)
            bytes.title = "Hex · \(byteLayout.width) байт"
            bytes.minWidth = width
            bytes.width = width
        }
        if let ascii = table.tableColumns.first(where: { $0.identifier == asciiColumn }) {
            ascii.minWidth = max(90, CGFloat(byteLayout.width * 8 + 14))
        }
    }

    private func reloadWithSelection() {
        updatingTableSelection = true
        table.reloadData()
        reflectByteSelection()
    }

    private func reflectByteSelection() {
        updatingTableSelection = true
        if let selectedBytes {
            let row = selectedBytes.lowerBound / byteLayout.width
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else { table.deselectAll(nil) }
        updatingTableSelection = false
        refreshSelectionPaint()
    }

    private func refreshSelectionPaint() {
        let span = table.rows(in: table.visibleRect)
        if span.location != NSNotFound, span.length > 0, span.location < table.numberOfRows {
            let end = min(table.numberOfRows, NSMaxRange(span))
            let rows = IndexSet(integersIn: span.location..<end)
            table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 1..<table.numberOfColumns))
        }
        updateStatus()
    }

    private func updateStatus() {
        var label = "\(count.formatted()) байт"
        if let selectedBytes {
            let prefix = match == selectedBytes ? "Найдено" : "Выделено"
            label += String(format: "  ·  %@: 0x%08X–0x%08X, %@ байт",
                            prefix, selectedBytes.lowerBound, selectedBytes.upperBound - 1, selectedBytes.count.formatted())
        }
        status.stringValue = label
    }

    @objc private func chooseRange() {
        guard count > 0 else { NSSound.beep(); return }
        let initial = selectedBytes.map { String(format: "0x%X–0x%X", $0.lowerBound, $0.upperBound - 1) } ?? ""
        prompt("Выделить байты", "Два шестнадцатеричных смещения, обе границы включены, например 0x03–0x1D.",
               value: initial) { [weak self] value in
            guard let self, let range = HexOffset.parseRange(value, count: self.count) else { throw HexDocumentError.badRange }
            self.match = nil
            _ = self.selectBytes(range)
        }
    }

    @objc private func goToByte() {
        prompt("Перейти к байту", "Смещение в Hex, например 0x10.",
               value: selectedBytes.map { String($0.lowerBound, radix: 16) } ?? "") { [weak self] value in
            guard let self, let offset = HexOffset.parse(value), offset < self.count else { throw HexDocumentError.badOffset }
            self.match = nil
            _ = self.selectBytes(offset..<(offset + 1))
        }
    }

    @objc func findBytes() {
        prompt("Найти последовательность байтов", "Введите пары Hex, например 00 FF 41.", value: HexByteLayout.hex(pattern)) { [weak self] value in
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
        let start = min(document.bytes.count, match.map { $0.lowerBound + 1 } ?? (selectedBytes?.lowerBound ?? 0))
        guard let found = document.bytes.range(of: pattern, in: start..<document.bytes.count)
                ?? document.bytes.range(of: pattern) else {
            match = nil
            status.stringValue = "Последовательность не найдена · \(count.formatted()) байт"
            return
        }
        match = found
        _ = selectBytes(found)
    }

    @objc private func editSelection() {
        guard let document else { return }
        if count == 0 { appendBytes(); return }
        guard let range = selectedBytes else { return }
        guard range.count <= Self.editLimit else { presentHexError(HexDocumentError.editLimit); return }
        let expected = document.bytes.subdata(in: range)
        prompt(String(format: "Правка с 0x%08X, %@ байт", range.lowerBound, range.count.formatted()),
               "Введите пары Hex. Будет заменён только выделенный диапазон; пустое поле удаляет его.",
               value: HexByteLayout.hex(expected)) { value in
            guard range.upperBound <= document.bytes.count,
                  document.bytes[range] == expected else { throw HexDocumentError.changedSelection }
            try document.replace(range, with: TextConversion.hexBytes(value, limit: Self.editLimit))
        }
    }

    private func presentHexError(_ error: Error) {
        guard let parent = view.window, parent.attachedSheet == nil else { return }
        NSAlert(error: error).beginSheetModal(for: parent)
    }

    @objc private func appendBytes() {
        guard let document else { return }
        prompt("Добавить байты в конец", "Введите пары Hex, например 00 FF 41.", value: "") { value in
            let offset = document.bytes.count
            try document.replace(offset..<offset, with: TextConversion.hexBytes(value, limit: Self.editLimit))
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
