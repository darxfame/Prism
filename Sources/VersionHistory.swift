import AppKit
import CryptoKit

struct DocumentVersion: Codable {
    let date: Date
    let text: String
}

final class VersionHistory {
    static let shared = VersionHistory(
        root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Read & Write/History", isDirectory: true)
    )

    private let root: URL
    private let files = FileManager.default
    private let lifetime: TimeInterval = 24 * 60 * 60

    init(root: URL) { self.root = root }

    func versions(for file: URL, now: Date = Date()) throws -> [DocumentVersion] {
        let folder = self.folder(for: file)
        return try versionFiles(in: folder, now: now)
            .map { try JSONDecoder().decode(DocumentVersion.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }

    func record(_ text: String, for file: URL, now: Date = Date()) throws {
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
    }

    func purge(now: Date = Date()) {
        for folder in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if let remaining = try? versionFiles(in: folder, now: now), remaining.isEmpty {
                try? files.removeItem(at: folder)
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

    private init(versions: [DocumentVersion], current: String, restore: ((String) -> Void)?, documents: [TextDocument]) {
        self.versions = versions
        self.current = current
        self.restore = restore
        self.documents = documents
        super.init(window: NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 525),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        ))
        window?.title = documents.isEmpty ? "История документа · 24 часа" : "Сравнение открытых файлов"
        window?.minSize = NSSize(width: 560, height: 340)
        configure()
    }

    required init?(coder: NSCoder) { nil }

    private func configure() {
        let dates = versions.enumerated().map { index, version in
            "\(index + 1) · " + version.date.formatted(.dateTime.day().month().hour().minute().second())
        }
        if documents.isEmpty {
            oldMenu.addItems(withTitles: dates.isEmpty ? ["Нет сохранённых версий"] : dates)
            newMenu.addItems(withTitles: ["Текущий текст"] + dates)
        } else {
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
        let controls = NSStackView(views: [diffControls, NSView()] + (documents.isEmpty ? [restoreButton] : []) + [close])
        controls.spacing = 8

        let panels = NSSplitView()
        panels.isVertical = true
        panels.dividerStyle = .thin
        for (menu, scroll, title) in [(oldMenu, oldScroll, documents.isEmpty ? "Исходная версия" : "Базовый файл"),
                                     (newMenu, newScroll, "Сравнить с")] {
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isSelectable = true
                text.textContainerInset = NSSize(width: 12, height: 10)
                if !documents.isEmpty {
                    scroll.verticalRulerView = DiffLineNumbers(scrollView: scroll, client: text)
                    scroll.hasVerticalRuler = true
                    scroll.rulersVisible = true
                    scroll.contentView.postsBoundsChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(scrollChanged(_:)),
                                                           name: NSView.boundsDidChangeNotification, object: scroll.contentView)
                }
            }
            let versionControls = menu === oldMenu && documents.isEmpty ? [olderVersion, menu, newerVersion] : [menu]
            menu.cell?.lineBreakMode = .byTruncatingMiddle
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let picker = NSStackView(views: versionControls)
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            let pane = NSStackView(views: [label, picker, scroll])
            pane.orientation = .vertical
            pane.alignment = .leading
            pane.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            scroll.widthAnchor.constraint(equalTo: pane.widthAnchor).isActive = true
            picker.widthAnchor.constraint(lessThanOrEqualTo: pane.widthAnchor).isActive = true
            scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
            panels.addArrangedSubview(pane)
        }

        guard let content = window?.contentView else { return }
        let stack = NSStackView(views: [panels, controls])
        if documents.isEmpty && versions.isEmpty {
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
        if documents.isEmpty && versions.isEmpty {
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
        if documents.isEmpty {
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
        let difference = documents.isEmpty && versions.isEmpty ? [] : Array(newText.difference(from: oldText))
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
            return source.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .newlines)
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
        (scroll.verticalRulerView as? DiffLineNumbers)?.lines = lines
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

private final class DiffLineNumbers: NSRulerView {
    var lines = LineIndex("") { didSet { needsDisplay = true } }

    init(scrollView: NSScrollView, client: NSTextView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = client
        ruleThickness = 42
    }

    required init(coder: NSCoder) { fatalError("DiffLineNumbers is created programmatically") }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let text = clientView as? NSTextView, let layout = text.layoutManager,
              let container = text.textContainer else { return }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor
        ]
        func draw(_ line: Int, at row: NSRect) {
            let label = String(line + 1) as NSString
            let size = label.size(withAttributes: attributes)
            let midpoint = convert(NSPoint(x: origin.x, y: origin.y + row.midY), from: text).y
            label.draw(at: NSPoint(x: ruleThickness - size.width - 6, y: midpoint - size.height / 2), withAttributes: attributes)
        }
        layout.enumerateLineFragments(forGlyphRange: glyphs) { row, _, _, range, _ in
            let character = layout.characterIndexForGlyph(at: range.location)
            let line = self.lines.line(containing: character)
            if self.lines.starts[line] == character { draw(line, at: row) }
        }
        let last = layout.extraLineFragmentRect
        if !last.isEmpty, visible.intersects(last) { draw(lines.starts.count - 1, at: last) }
    }
}
