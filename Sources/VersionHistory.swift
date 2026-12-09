import AppKit
import CryptoKit

struct DocumentVersion: Codable {
    let date: Date
    let text: String
}

final class VersionHistory {
    static let shared = VersionHistory(
        root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Read & Write/History", isDirectory: true),
        defaults: .standard
    )

    private let root: URL
    private let files = FileManager.default
    private let lifetime: TimeInterval = 24 * 60 * 60
    private let defaults: UserDefaults?
    private let fileBudget = 32 * 1024 * 1024
    private let snapshotLimit = 12

    init(root: URL, defaults: UserDefaults? = nil) {
        self.root = root
        self.defaults = defaults
    }

    var recordingEnabled: Bool {
        get { defaults?.bool(forKey: "VersionHistoryDisabled") != true }
        set { defaults?.set(!newValue, forKey: "VersionHistoryDisabled") }
    }

    func isExcluded(_ file: URL) -> Bool {
        excludedFiles.contains(folder(for: file).lastPathComponent)
    }

    func toggleExclusion(_ file: URL) {
        let key = folder(for: file).lastPathComponent
        var excluded = excludedFiles
        if !excluded.insert(key).inserted { excluded.remove(key) }
        defaults?.set(excluded.sorted(), forKey: "VersionHistoryExcludedFiles")
    }

    private var excludedFiles: Set<String> {
        Set(defaults?.stringArray(forKey: "VersionHistoryExcludedFiles") ?? [])
    }

    func versions(for file: URL, now: Date = Date()) throws -> [DocumentVersion] {
        let folder = self.folder(for: file)
        return try versionFiles(in: folder, now: now)
            .map { try JSONDecoder().decode(DocumentVersion.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    func record(_ text: String, for file: URL, now: Date = Date()) throws {
        guard recordingEnabled, !isExcluded(file), text.utf8.count <= 4 * 1024 * 1024 else { return }
        let folder = self.folder(for: file)
        let snapshots = try versionFiles(in: folder, now: now)
        if let latestMillis = snapshots.compactMap(timestamp).max() {
            let latest = try snapshots.filter { timestamp($0) == latestMillis }.map {
                try JSONDecoder().decode(DocumentVersion.self, from: Data(contentsOf: $0))
            }.max { $0.date < $1.date }
            if let latest, latest.text.utf8.elementsEqual(text.utf8) { return }
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let millis = Int64(now.timeIntervalSince1970 * 1000)
        let snapshot = folder.appendingPathComponent("\(millis)-\(UUID().uuidString).json")
        try JSONEncoder().encode(DocumentVersion(date: now, text: text)).write(to: snapshot, options: .atomic)
        try enforceBudget([snapshot] + snapshots.sorted { $0.lastPathComponent > $1.lastPathComponent })
    }

    func purge(now: Date = Date()) {
        for folder in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if let remaining = try? versionFiles(in: folder, now: now) {
                if remaining.isEmpty {
                    try? files.removeItem(at: folder)
                } else {
                    try? enforceBudget(remaining.sorted { $0.lastPathComponent > $1.lastPathComponent })
                }
            }
        }
    }

    private func enforceBudget(_ newestFirst: [URL]) throws {
        var remaining = fileBudget
        for (index, snapshot) in newestFirst.enumerated() {
            let size = try snapshot.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? fileBudget
            if index >= snapshotLimit || size > remaining {
                try files.removeItem(at: snapshot)
            } else {
                remaining -= size
            }
        }
    }

    private func folder(for file: URL) -> URL {
        let identity = file.resolvingSymlinksInPath().standardizedFileURL.path
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key, isDirectory: true)
    }

    private func versionFiles(in directory: URL, now: Date) throws -> [URL] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        let cutoff = Int64((now.timeIntervalSince1970 - lifetime) * 1000)
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { url in
            guard url.pathExtension == "json", let stamp = timestamp(url) else { return false }
            if stamp >= cutoff { return true }
            try files.removeItem(at: url)
            return false
        }
    }

    private func timestamp(_ url: URL) -> Int64? {
        url.lastPathComponent.split(separator: "-", maxSplits: 1).first.flatMap { Int64($0) }
    }
}

final class HistoryWindow: NSWindowController {
    private let documents: [TextDocument]
    private let versions: [DocumentVersion]
    private let current: String
    private let restore: ((String) -> Void)?
    private let diskComparison: (disk: String, editor: String)?
    private var isHistory: Bool { documents.isEmpty && diskComparison == nil }
    private let oldMenu = NSPopUpButton()
    private let newMenu = NSPopUpButton()
    private let oldScroll = NSTextView.scrollableTextView()
    private let newScroll = NSTextView.scrollableTextView()
    private let newerVersion = NSButton()
    private let olderVersion = NSButton()
    private let previousChange = NSButton()
    private let nextChange = NSButton()
    private let changeCount = NSTextField(labelWithString: "")
    private var changes: [(old: Int, new: Int)] = []
    private var changeIndex: Int?
    private var oldLines = LineIndex("")
    private var newLines = LineIndex("")
    private var oldToNew = [0]
    private var newToOld = [0]
    private var synchronizing = false
    private let restoreButton = NSButton(title: "Восстановить версию слева", target: nil, action: nil)

    convenience init(versions: [DocumentVersion], current: String, restore: @escaping (String) -> Void) {
        self.init(versions: versions, current: current, restore: restore, documents: [])
    }

    convenience init(documents: [TextDocument]) {
        self.init(versions: [], current: "", restore: nil, documents: documents)
    }

    convenience init(disk: String, editor: String) {
        self.init(versions: [], current: "", restore: nil, documents: [], diskComparison: (disk, editor))
    }

    private init(versions: [DocumentVersion], current: String, restore: ((String) -> Void)?, documents: [TextDocument],
                 diskComparison: (disk: String, editor: String)? = nil) {
        self.versions = versions
        self.current = current
        self.restore = restore
        self.documents = documents
        self.diskComparison = diskComparison
        super.init(window: NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 525),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        ))
        window?.title = diskComparison != nil ? "Сравнение с диском"
            : isHistory ? "История документа · 24 часа" : "Сравнение открытых файлов"
        window?.minSize = NSSize(width: 560, height: 340)
        configure()
    }

    required init?(coder: NSCoder) { nil }

    private func configure() {
        let dates = versions.enumerated().map { index, version in
            "\(index + 1) · " + version.date.formatted(.dateTime.day().month().hour().minute().second())
        }
        if isHistory {
            oldMenu.addItems(withTitles: dates.isEmpty ? ["Нет сохранённых версий"] : dates)
            newMenu.addItems(withTitles: ["Текущий текст"] + dates)
        } else if diskComparison == nil {
            documents.forEach { add($0, to: oldMenu) }
            oldMenu.selectItem(at: 0)
            updateCandidates()
        }
        oldMenu.target = self
        oldMenu.action = #selector(selectBase)
        newMenu.target = self
        newMenu.action = #selector(compare)
        oldMenu.setAccessibilityLabel(documents.isEmpty ? "Исходная версия" : "Базовый файл")
        newMenu.setAccessibilityLabel(documents.isEmpty ? "Сравнить с версией" : "Файл для сравнения")
        oldMenu.isEnabled = !documents.isEmpty || !versions.isEmpty
        restoreButton.target = self
        restoreButton.action = #selector(restoreSelected)
        restoreButton.isEnabled = !versions.isEmpty
        let close = NSButton(title: "Готово", target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1B}"
        configure(olderVersion, symbol: "chevron.left", label: "Предыдущая версия", step: 1, action: #selector(stepVersion(_:)))
        configure(newerVersion, symbol: "chevron.right", label: "Следующая версия", step: -1, action: #selector(stepVersion(_:)))
        configure(previousChange, symbol: "chevron.up", label: "Предыдущее изменение", step: -1, action: #selector(stepChange(_:)))
        configure(nextChange, symbol: "chevron.down", label: "Следующее изменение", step: 1, action: #selector(stepChange(_:)))
        let diffControls = NSStackView(views: [previousChange, nextChange, changeCount])
        let controls = NSStackView(views: [diffControls, NSView()] + (isHistory ? [restoreButton] : []) + [close])
        controls.spacing = 8

        let panels = NSSplitView()
        panels.isVertical = true
        panels.dividerStyle = .thin
        let leftLabel = diskComparison != nil ? "На диске" : isHistory ? "Исходная версия" : "Базовый файл"
        let rightLabel = diskComparison != nil ? "В редакторе" : "Сравнить с"
        for (menu, scroll, title) in [(oldMenu, oldScroll, leftLabel), (newMenu, newScroll, rightLabel)] {
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isSelectable = true
                text.textContainerInset = NSSize(width: 12, height: 10)
                text.setAccessibilityLabel(title)
                if !isHistory {
                    scroll.verticalRulerView = EditorLineNumbers(scrollView: scroll, client: text)
                    scroll.hasVerticalRuler = true
                    scroll.rulersVisible = true
                    scroll.contentView.postsBoundsChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                                                           name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                }
            }
            let versionControls = menu === oldMenu && isHistory ? [olderVersion, menu, newerVersion] : [menu]
            menu.cell?.lineBreakMode = .byTruncatingMiddle
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let picker = NSStackView(views: versionControls)
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            let pane = NSStackView(views: diskComparison == nil ? [label, picker, scroll] : [label, scroll])
            pane.orientation = .vertical
            pane.alignment = .leading
            pane.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            scroll.widthAnchor.constraint(equalTo: pane.widthAnchor).isActive = true
            if diskComparison == nil { picker.widthAnchor.constraint(lessThanOrEqualTo: pane.widthAnchor).isActive = true }
            scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
            panels.addArrangedSubview(pane)
        }

        guard let content = window?.contentView else { return }
        let stack = NSStackView(views: [panels, controls])
        if isHistory && versions.isEmpty {
            let message = NSTextField(wrappingLabelWithString: "Снимки хранятся на этом Mac 24 часа. Сохраните изменения, чтобы начать сравнение.")
            stack.insertArrangedSubview(message, at: 0)
            message.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            panels.widthAnchor.constraint(equalTo: stack.widthAnchor),
            controls.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        content.layoutSubtreeIfNeeded()
        panels.setPosition(panels.bounds.width / 2, ofDividerAt: 0)
        compare()
    }

    private func add(_ document: TextDocument, to menu: NSPopUpButton) {
        var title = document.displayName ?? "Без названия"
        if let file = document.fileURL, documents.filter({ $0.displayName == document.displayName }).count > 1 {
            title = file.path
        }
        menu.addItem(withTitle: title)
        menu.lastItem?.representedObject = document
        menu.lastItem?.toolTip = document.fileURL?.path
    }

    private func updateCandidates() {
        let base = oldMenu.selectedItem?.representedObject as? TextDocument
        let previous = newMenu.selectedItem?.representedObject as? TextDocument
        newMenu.removeAllItems()
        documents.filter { $0 !== base }.forEach { add($0, to: newMenu) }
        if let previous, let index = newMenu.itemArray.firstIndex(where: { ($0.representedObject as? TextDocument) === previous }) {
            newMenu.selectItem(at: index)
        } else {
            newMenu.selectItem(at: 0)
        }
    }

    @objc private func selectBase() {
        if !documents.isEmpty { updateCandidates() }
        compare()
    }

    private func configure(_ button: NSButton, symbol: String, label: String, step: Int, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.bezelStyle = .rounded
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.tag = step
        button.target = self
        button.action = action
    }

    @objc private func stepVersion(_ sender: NSButton) {
        let index = oldMenu.indexOfSelectedItem + sender.tag
        guard versions.indices.contains(index) else { return }
        oldMenu.selectItem(at: index)
        compare()
    }

    @objc private func stepChange(_ sender: NSButton) {
        let index = (changeIndex ?? (sender.tag > 0 ? -1 : changes.count)) + sender.tag
        guard changes.indices.contains(index) else { return }
        changeIndex = index
        let change = changes[index]
        synchronizing = true
        reveal(line: change.old, in: oldScroll, lines: oldLines)
        reveal(line: change.new, in: newScroll, lines: newLines)
        synchronizing = false
        updateNavigation()
    }

    private func reveal(line: Int, in scroll: NSScrollView, lines: LineIndex) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        let source = textView.string as NSString
        let start = lines.starts[min(line, lines.starts.count - 1)]
        textView.scrollRangeToVisible(NSRange(location: start, length: 0))
        if start < source.length {
            var contentsEnd = start
            source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            if contentsEnd > start { textView.showFindIndicator(for: NSRange(location: start, length: contentsEnd - start)) }
        }
    }

    private func updateNavigation() {
        newerVersion.isEnabled = versions.indices.contains(oldMenu.indexOfSelectedItem - 1)
        olderVersion.isEnabled = versions.indices.contains(oldMenu.indexOfSelectedItem + 1)
        previousChange.isEnabled = !changes.isEmpty && (changeIndex ?? changes.count) > 0
        nextChange.isEnabled = !changes.isEmpty && (changeIndex ?? -1) < changes.count - 1
        if isHistory && versions.isEmpty {
            changeCount.stringValue = "Нет снимков"
        } else if let changeIndex {
            changeCount.stringValue = "\(changeIndex + 1) из \(changes.count)"
        } else {
            changeCount.stringValue = changes.isEmpty ? "Нет отличий" : "Всего изменений — \(changes.count)"
        }
    }

    @objc private func compare() {
        let left: String
        let right: String
        if let diskComparison {
            left = diskComparison.disk
            right = diskComparison.editor
        } else if isHistory {
            left = versions.indices.contains(oldMenu.indexOfSelectedItem) ? versions[oldMenu.indexOfSelectedItem].text : ""
            right = newMenu.indexOfSelectedItem > 0 ? versions[newMenu.indexOfSelectedItem - 1].text : current
        } else {
            left = (oldMenu.selectedItem?.representedObject as? TextDocument)?.text ?? ""
            right = (newMenu.selectedItem?.representedObject as? TextDocument)?.text ?? ""
        }
        oldLines = LineIndex(left)
        newLines = LineIndex(right)
        let oldText = lines(in: left as NSString, at: oldLines)
        let newText = lines(in: right as NSString, at: newLines)
        let difference = isHistory && versions.isEmpty ? [] : Array(newText.difference(from: oldText))
        var deleted = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): deleted.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        changes.removeAll()
        changeIndex = nil
        oldToNew = Array(repeating: 0, count: oldText.count)
        newToOld = Array(repeating: 0, count: newText.count)
        var old = 0
        var new = 0
        while old < oldText.count || new < newText.count {
            if deleted.contains(old) || inserted.contains(new) {
                let start = (old: old, new: new)
                changes.append(start)
                while deleted.contains(old) { old += 1 }
                while inserted.contains(new) { new += 1 }
                for line in start.old..<old { oldToNew[line] = min(newText.count - 1, start.new + min(line - start.old, max(0, new - start.new - 1))) }
                for line in start.new..<new { newToOld[line] = min(oldText.count - 1, start.old + min(line - start.new, max(0, old - start.old - 1))) }
            } else {
                if old < oldText.count { oldToNew[old] = min(new, newText.count - 1) }
                if new < newText.count { newToOld[new] = min(old, oldText.count - 1) }
                old += 1
                new += 1
            }
        }
        synchronizing = true
        show(left, lines: oldLines, changed: deleted, color: .systemRed, in: oldScroll)
        show(right, lines: newLines, changed: inserted, color: .systemGreen, in: newScroll)
        synchronizing = false
        updateNavigation()
    }

    private func lines(in source: NSString, at index: LineIndex) -> [String] {
        index.starts.enumerated().map { line, start in
            let end = line + 1 < index.starts.count ? index.starts[line + 1] : source.length
            let text = source.substring(with: NSRange(location: start, length: end - start))
            return diskComparison != nil ? text : text.trimmingCharacters(in: .newlines)
        }
    }

    private func show(_ source: String, lines: LineIndex, changed: Set<Int>, color: NSColor, in scroll: NSScrollView) {
        let text = NSMutableAttributedString(string: source, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor
        ])
        for line in changed {
            let start = lines.starts[line]
            let end = line + 1 < lines.starts.count ? lines.starts[line + 1] : text.length
            text.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.22),
                              range: NSRange(location: start, length: end - start))
        }
        (scroll.documentView as? NSTextView)?.textStorage?.setAttributedString(text)
        (scroll.verticalRulerView as? EditorLineNumbers)?.lines = lines
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @objc private func scrollChanged(_ notification: Notification) {
        guard !synchronizing, let clip = notification.object as? NSClipView else { return }
        let fromOld = clip === oldScroll.contentView
        let other = fromOld ? newScroll : oldScroll
        let origin = clip.bounds.origin
        guard let source = clip.documentView as? NSTextView, let target = other.documentView as? NSTextView,
              let layout = source.layoutManager, let container = source.textContainer,
              let targetLayout = target.layoutManager else { return }
        let point = NSPoint(x: 0, y: max(0, origin.y - source.textContainerOrigin.y))
        let character = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        let line = (fromOld ? oldLines : newLines).line(containing: character)
        let mapping = fromOld ? oldToNew : newToOld
        guard mapping.indices.contains(line) else { return }
        let targetStart = (fromOld ? newLines : oldLines).starts[mapping[line]]
        let row = targetStart < target.string.utf16.count
            ? targetLayout.lineFragmentRect(forGlyphAt: targetLayout.glyphIndexForCharacter(at: targetStart), effectiveRange: nil)
            : targetLayout.extraLineFragmentRect
        let targetClip = other.contentView
        var bounds = targetClip.bounds
        bounds.origin.y = row.minY
        synchronizing = true
        targetClip.scroll(to: targetClip.constrainBoundsRect(bounds).origin)
        other.reflectScrolledClipView(targetClip)
        synchronizing = false
    }

    @objc private func restoreSelected() {
        guard versions.indices.contains(oldMenu.indexOfSelectedItem) else { return }
        let text = versions[oldMenu.indexOfSelectedItem].text
        closeSheet()
        restore?(text)
    }

    @objc private func closeSheet() {
        if let window { window.sheetParent?.endSheet(window) }
    }
}

final class EditorLineNumbers: NSRulerView {
    var lines = LineIndex("") { didSet { needsDisplay = true } }

    var showsNumbers = true {
        didSet {
            if oldValue != showsNumbers { updateGutterWidth(); needsDisplay = true }
        }
    }
    var markedOffsets: Set<Int> = [] { didSet { if oldValue != markedOffsets { needsDisplay = true } } }

    var foldMarkers: [Int: Bool] = [:] {
        didSet {
            if oldValue.isEmpty != foldMarkers.isEmpty { updateGutterWidth() }
            if oldValue != foldMarkers { needsDisplay = true }
        }
    }
    var onFold: ((Int) -> Void)?
    private var foldRows: [(rect: NSRect, header: Int)] = []

    private func updateGutterWidth() {
        ruleThickness = (showsNumbers ? 48 : 16) + (foldMarkers.isEmpty ? 0 : 13)
    }

    override func mouseDown(with event: NSEvent) {
        let position = convert(event.locationInWindow, from: nil)
        if let target = foldRows.first(where: { $0.rect.contains(position) }), let onFold {
            onFold(target.header)
        } else {
            super.mouseDown(with: event)
        }
    }

    init(scrollView: NSScrollView, client: NSTextView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = client
        ruleThickness = 42
    }

    required init(coder: NSCoder) { fatalError("EditorLineNumbers is created programmatically") }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        foldRows.removeAll(keepingCapacity: true)
        guard let text = clientView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer else { return }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor
        ]
        func draw(_ line: Int, at row: NSRect) {
            guard row.height > 0 else { return }
            let midpoint = convert(NSPoint(x: origin.x, y: origin.y + row.midY), from: text).y
            let header = lines.starts[line]
            let markerColumn: CGFloat = foldMarkers.isEmpty ? 4 : 17
            if let collapsed = foldMarkers[header] {
                foldRows.append((NSRect(x: 0, y: midpoint - row.height / 2, width: 14, height: row.height), header))
                let triangle = NSBezierPath()
                if collapsed {
                    triangle.move(to: NSPoint(x: 4, y: midpoint - 3))
                    triangle.line(to: NSPoint(x: 10, y: midpoint))
                    triangle.line(to: NSPoint(x: 4, y: midpoint + 3))
                } else {
                    let top = midpoint + (isFlipped ? -2 : 2)
                    triangle.move(to: NSPoint(x: 3, y: top))
                    triangle.line(to: NSPoint(x: 10, y: top))
                    triangle.line(to: NSPoint(x: 6.5, y: midpoint + (isFlipped ? 3 : -3)))
                }
                triangle.close()
                NSColor.secondaryLabelColor.setFill()
                triangle.fill()
            }
            if markedOffsets.contains(header) {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: markerColumn, y: midpoint - 3.5, width: 7, height: 7)).fill()
            }
            if showsNumbers {
                let label = String(line + 1) as NSString
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: midpoint - size.height / 2), withAttributes: attributes)
            }
        }
        layout.enumerateLineFragments(forGlyphRange: glyphs) { row, _, _, range, _ in
            guard row.height > 0, range.length > 0 else { return }
            let character = layout.characterIndexForGlyph(at: range.location)
            let line = self.lines.line(containing: character)
            if self.lines.starts[line] == character { draw(line, at: row) }
        }
        let last = layout.extraLineFragmentRect
        if !last.isEmpty, visible.intersects(last) { draw(lines.starts.count - 1, at: last) }
    }
}
