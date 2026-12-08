import AppKit
import WebKit

final class EditorController: NSViewController, NSTextViewDelegate, NSSplitViewDelegate, NSSearchFieldDelegate {
    private weak var document: TextDocument?
    private let source = DocumentEditor.scrollableTextView()
    private var editor: NSTextView { source.documentView as! NSTextView }
    private let preview: PreviewController
    private lazy var previewPane = PreviewPane(webView: preview.webView)
    private let split = NSSplitView()
    private let outlinePane = DocumentOutline()
    private var outlineInset: NSLayoutConstraint?
    private var outlineVisible = UserDefaults.standard.bool(forKey: "OutlineVisible")
    private(set) var toolbarPinned = UserDefaults.standard.bool(forKey: "ToolbarPinned")
    private let editingUndo = UndoManager()
    let search = NSSearchField()
    private var findReplacePanel: FindReplacePanel?
    private var swapButton: NSButton?
    private var editorOnRight = UserDefaults.standard.bool(forKey: "EditorOnRight")
    private var historyWindow: HistoryWindow?
    private var comparisonSelection: ComparisonSelection?
    private var templatePalette: MarkdownTemplatePalette?
    private var jsonTree: JSONTree?
    private weak var jsonTreeButton: NSButton?
    private var jsonTreeJob: Task<JSONDocument, Error>?
    private var sqlResult: SQLResult?
    private var runningSQL = false
    private var jsonHighlightRange = NSRange(location: 0, length: 0)
    private var largeJSON = false
    private var bracketJob: Task<BracketCheck?, Never>?
    private var brackets: BracketCheck?
    private var bracketHighlights: [Int] = []
    private var zoom: CGFloat = 1
    static let layoutNames = ["Чтение", "Исходник", "Рядом", "Снизу"]
    private(set) var layout = 0
    var showsOutline: Bool { outlineVisible }
    var showsRulers: Bool { previewPane.showsRulers }
    var isMarkdownDocument: Bool { document?.isMarkdown == true }
    var isJSONDocument: Bool { document?.isJSON == true }
    var isSQLDocument: Bool { document?.fileExtension == "sql" }
    private var syntaxPreference: String {
        if isJSONDocument { return "JSONSyntaxHighlighting" }
        if isSQLDocument { return "SQLSyntaxHighlighting" }
        return "SyntaxHighlighting"
    }
    var syntaxHighlightingEnabled: Bool { UserDefaults.standard.object(forKey: syntaxPreference) as? Bool ?? true }
    private var lines = LineIndex("")
    private var renderTask: DispatchWorkItem?
    private var alignmentTask: DispatchWorkItem?
    private var synchronizingFromPreview = false
    private var taskClickMonitor: Any?

    init(document: TextDocument) {
        self.document = document
        preview = PreviewController(document: document)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let taskClickMonitor { NSEvent.removeMonitor(taskClickMonitor) }
        bracketJob?.cancel()
        jsonTreeJob?.cancel()
    }

    override func loadView() {
        let background = WorkspaceBackground()
        view = background
        background.onPointer = { [weak self] position in
            if let position { self?.updateSwapButton(pointer: position) }
            else { self?.swapButton?.isHidden = true }
            if let self, let window = self.view.window as? DocumentWindow {
                let point = position.map { self.view.convert($0, to: nil) } ?? window.mouseLocationOutsideOfEventStream
                window.updateToolbarHover(at: point)
            }
        }
        background.onAppearance = { [weak self] in self?.updatePalette() }
        configureEditor()
        preview.onActivateLine = { [weak self] line, column, y in self?.goToLine(line, column: column, y: y) }
        preview.onToggleTask = { [weak self] line in self?.toggleTask(line: line) }
        preview.onReady = { [weak self] in
            guard let self else { return }
            self.previewPane.applyReadingLayout()
            self.updatePalette()
            self.render()
        }
        previewPane.onReadingLayout = { [weak self] margins, alignment in
            self?.preview.setReadingLayout(margins, alignment: alignment)
            self?.scheduleAlignment()
        }
        previewPane.onResize = { [weak self] in self?.scheduleAlignment() }

        let swap = editorIcon("arrow.left.arrow.right", help: "Поменять панели местами (⌘⇧3)", target: self, action: #selector(swapPanes))
        swap.isBordered = true
        swap.bezelStyle = .rounded
        swapButton = swap
        search.placeholderString = "Поиск"
        search.sendsSearchStringImmediately = false
        search.target = self
        search.delegate = self
        search.action = #selector(findNext)
        split.translatesAutoresizingMaskIntoConstraints = false
        split.dividerStyle = .thin
        split.delegate = self
        outlinePane.translatesAutoresizingMaskIntoConstraints = false
        outlinePane.onSelect = { [weak self] line in
            guard let self else { return }
            if self.layout == 0 { self.preview.jumpToLine(line) }
            else { self.goToLine(line) }
        }
        view.addSubview(outlinePane)
        view.addSubview(split)
        view.addSubview(swap, positioned: .above, relativeTo: split)
        let leading = split.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        outlineInset = leading
        var editorTop = view.topAnchor
        if isJSONDocument {
            let tools = makeJSONControls()
            view.addSubview(tools)
            NSLayoutConstraint.activate([
                tools.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
                tools.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
                tools.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
                tools.heightAnchor.constraint(equalToConstant: 30)
            ])
            editorTop = tools.bottomAnchor
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: editorTop),
            outlinePane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            outlinePane.topAnchor.constraint(equalTo: split.topAnchor),
            outlinePane.bottomAnchor.constraint(equalTo: split.bottomAnchor),
            outlinePane.widthAnchor.constraint(equalToConstant: 202),
            leading,
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let savedMode = UserDefaults.standard.object(forKey: "MarkdownLayout") as? Int ?? 2
        layout = document?.isMarkdown == false ? 1 : (Self.layoutNames.indices.contains(savedMode) ? savedMode : 2)
        applyLayout()
        reloadDocument()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceScrolled), name: NSView.boundsDidChangeNotification, object: source.contentView
        )
        NotificationCenter.default.addObserver(self, selector: #selector(updatePalette), name: ThemePalette.didChange, object: nil)
    }

    private func configureEditor() {
        editor.registerForDraggedTypes(editor.registeredDraggedTypes + [.fileURL])
        editor.delegate = self
        if isJSONDocument {
            (editor as? DocumentEditor)?.onSourceClick = { [weak self] in self?.syncJSONTreeToCaret() }
        }
        editor.isRichText = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = isSQLDocument
        editor.font = .monospacedSystemFont(ofSize: 14 * zoom, weight: .regular)
        editor.textContainerInset = NSSize(width: 20, height: 22)
        editor.drawsBackground = false
        taskClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.toggleSourceTask(at: event) == true ? nil : event
        }
        source.drawsBackground = false
        source.borderType = .noBorder
        source.contentView.postsBoundsChangedNotifications = true
    }

    var hasFileOnDisk: Bool { document?.fileURL != nil }

    @objc func reloadFile() { document?.requestDiskReload() }

    func reloadDocument(preservingSelection: Bool = false) {
        guard isViewLoaded else { return }
        let text = document?.text ?? ""
        let selection = editor.selectedRange()
        updateJSONSize(text)
        if preservingSelection { editingUndo.removeAllActions() }
        editor.string = text
        if isMarkdownDocument { lines = LineIndex(text) }
        indexBrackets(in: text)
        if preservingSelection {
            let sourceText = text as NSString
            func clamped(_ offset: Int) -> Int {
                let position = min(offset, sourceText.length)
                guard position < sourceText.length else { return position }
                return sourceText.rangeOfComposedCharacterSequence(at: position).location
            }
            let start = clamped(selection.location)
            let end = selection.location == NSNotFound ? start : clamped(NSMaxRange(selection))
            editor.setSelectedRange(NSRange(location: start, length: end - start))
        }
        applyHighlighting()
        updateJSONTree(with: text)
        render()
    }

    private func applyLayout() {
        split.subviews.forEach { $0.removeFromSuperview() }
        split.isVertical = layout == 2 || jsonTree != nil
        if let jsonTree { split.addArrangedSubview(jsonTree) }
        if layout == 2 && editorOnRight { split.addArrangedSubview(previewPane) }
        if layout != 0 { split.addArrangedSubview(source) }
        if layout != 1 && !(layout == 2 && editorOnRight) { split.addArrangedSubview(previewPane) }
        if jsonTree != nil {
            split.autosaveName = "JSONTreeSplit"
        } else {
            split.autosaveName = layout >= 2 ? "DocumentSplit-\(layout)" + (layout == 2 && editorOnRight ? "-right" : "") : nil
        }
        split.adjustSubviews()
        if layout >= 2 || jsonTree != nil {
            let size = split.isVertical ? split.bounds.width : split.bounds.height
            let editorSize = split.isVertical ? source.frame.width : source.frame.height
            if size > 0, min(editorSize, size - editorSize) < 120 {
                split.setPosition(size / 2, ofDividerAt: 0)
            }
        }
        render()
        view.window?.makeFirstResponder(layout == 0 ? preview.webView : editor)
        updateOutlineVisibility()
        updateSwapButton()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateSwapButton()
        scheduleAlignment()
    }

    func splitViewDidResizeSubviews(_ notification: Notification) { updateSwapButton() }

    private func updateSwapButton(pointer: NSPoint? = nil) {
        guard let swapButton, layout == 2, let first = split.arrangedSubviews.first,
              split.arrangedSubviews.count == 2 else { swapButton?.isHidden = true; return }
        let center = split.convert(NSPoint(x: first.frame.maxX + split.dividerThickness / 2, y: split.bounds.midY), to: view)
        swapButton.frame = NSRect(x: center.x - 19, y: center.y - 15, width: 38, height: 30)
        let mouse = pointer ?? view.window.map { view.convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        let area = view.convert(split.bounds, from: split)
        swapButton.isHidden = mouse.map { !area.contains($0) || abs($0.x - center.x) > 20 } ?? true
    }

    @objc private func updatePalette() {
        guard isViewLoaded else { return }
        view.needsDisplay = true
        previewPane.needsDisplay = true
        previewPane.subviews.forEach { $0.needsDisplay = true }
        let appearance = ThemeConfiguration.savedAppearance.name.flatMap(NSAppearance.init(named:))
            ?? view.effectiveAppearance
        let palette = ThemePalette.current(for: appearance)
        view.window?.backgroundColor = palette.start
        preview.applyPalette(palette, dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        editor.textColor = palette.ink
        editor.insertionPointColor = palette.ink ?? .textColor
        applyHighlighting()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        proposedMinimumPosition + (jsonTree == nil ? 120 : 165)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        proposedMaximumPosition - 120
    }

    func undoManager(for view: NSTextView) -> UndoManager? { editingUndo }

    func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange range: NSRange,
                  indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
        guard isSQLDocument else { return words }
        let prefix = (textView.string as NSString).substring(with: range).uppercased()
        return SQLWorkbench.keywords.filter { $0.hasPrefix(prefix) && $0 != prefix }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        clearBracketHighlights()
        return true
    }

    func textDidChange(_ notification: Notification) {
        let text = editor.string
        document?.replaceText(with: text)
        if isMarkdownDocument { lines = LineIndex(text) }
        updateJSONSize(text)
        indexBrackets(in: text)
        updateJSONTree(with: text)
        renderTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            self?.applyHighlighting()
            self?.render()
        }
        renderTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(90), execute: task)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        highlightBracketPair()
        syncJSONTreeToCaret()
        if !synchronizingFromPreview { scheduleAlignment() }
        if !outlinePane.isHidden { outlinePane.highlight(line: lines.line(containing: editor.selectedRange().location)) }
    }

    private func syncJSONTreeToCaret() {
        guard let jsonTree else { return }
        jsonTree.selectValue(atSourceLocation: editor.selectedRange().location)
    }

    private func indexBrackets(in text: String) {
        bracketJob?.cancel()
        brackets = nil
        let fileExtension = document?.fileURL == nil && isMarkdownDocument ? "md" : document?.fileExtension ?? ""
        let job = Task.detached(priority: .utility) { () -> BracketCheck? in
            do {
                try await Task.sleep(for: .milliseconds(150))
                return try BracketCheck(text, fileExtension: fileExtension)
            } catch { return nil }
        }
        bracketJob = job
        Task { [weak self] in
            guard let result = await job.value, !job.isCancelled, let self else { return }
            self.brackets = result
            self.highlightBracketPair()
        }
    }

    private func clearBracketHighlights() {
        if let manager = editor.layoutManager, let length = manager.textStorage?.length {
            for offset in bracketHighlights where offset < length {
                manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: offset, length: 1))
            }
        }
        bracketHighlights.removeAll()
    }

    private func highlightBracketPair() {
        clearBracketHighlights()
        let caret = editor.selectedRange()
        guard caret.length == 0, let brackets, let manager = editor.layoutManager else { return }
        let index = brackets.pairs[caret.location] == nil ? caret.location - 1 : caret.location
        guard let partner = brackets.pairs[index], let length = manager.textStorage?.length,
              max(index, partner) < length else { return }
        bracketHighlights = [index, partner]
        for offset in bracketHighlights {
            manager.addTemporaryAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.34),
                                          forCharacterRange: NSRange(location: offset, length: 1))
        }
    }

    @objc private func sourceScrolled() {
        scheduleAlignment()
        if largeJSON { applyHighlighting() }
    }

    private func updateJSONSize(_ text: String) {
        let next = isJSONDocument && (text as NSString).length > 512_000
        guard next != largeJSON else { return }
        largeJSON = next
        editor.layoutManager?.allowsNonContiguousLayout = next
        source.hasHorizontalScroller = next
        editor.isHorizontallyResizable = next
        editor.textContainer?.widthTracksTextView = !next
        editor.textContainer?.containerSize = NSSize(
            width: next ? CGFloat.greatestFiniteMagnitude : max(1, source.contentSize.width),
            height: CGFloat.greatestFiniteMagnitude
        )
        if !next { editor.setFrameSize(NSSize(width: source.contentSize.width, height: editor.frame.height)) }
    }

    private func render() {
        if layout != 1 {
            preview.render(text: editor.string, markdown: document?.isMarkdown ?? true, anchor: anchor())
        }
        if !outlinePane.isHidden { loadOutline() }
    }

    private func scheduleAlignment() {
        guard layout >= 2 else { return }
        alignmentTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, let anchor = self.anchor() else { return }
            self.preview.align(anchor)
        }
        alignmentTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15), execute: task)
    }

    private func anchor() -> PreviewAnchor? {
        guard layout >= 2, let window = view.window else { return nil }
        let position = editor.selectedRange().location
        let caretRect = editor.firstRect(forCharacterRange: NSRange(location: position, length: 0), actualRange: nil)
        let editorBounds = window.convertToScreen(source.convert(source.bounds, to: nil))
        guard editorBounds.minY <= caretRect.midY, caretRect.midY <= editorBounds.maxY else { return nil }
        let previewBounds = window.convertToScreen(preview.webView.convert(preview.webView.bounds, to: nil))
        let y = layout == 2 ? previewBounds.maxY - caretRect.midY : editorBounds.maxY - caretRect.midY
        let line = lines.line(containing: position)
        return PreviewAnchor(line: line, column: position - lines.starts[line], y: y / preview.webView.pageZoom)
    }

    private func goToLine(_ line: Int, column: Int = 0, y: CGFloat? = nil) {
        guard layout != 0, lines.starts.indices.contains(line) else { return }
        synchronizingFromPreview = true
        let lineEnd = lines.starts.indices.contains(line + 1) ? lines.starts[line + 1] - 1 : (editor.string as NSString).length
        let selection = NSRange(location: min(lineEnd, lines.starts[line] + column), length: 0)
        editor.setSelectedRange(selection)
        editor.scrollRangeToVisible(selection)
        if let y, let window = view.window {
            let caret = editor.firstRect(forCharacterRange: selection, actualRange: nil)
            let editorBounds = window.convertToScreen(source.convert(source.bounds, to: nil))
            let desired = min(editorBounds.height - 4, max(4, y))
            let clip = source.contentView
            var proposed = clip.bounds
            proposed.origin.y += editorBounds.maxY - caret.midY - desired
            clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
            source.reflectScrolledClipView(clip)
        }
        view.window?.makeFirstResponder(editor)
        synchronizingFromPreview = false
        scheduleAlignment()
    }
}

struct LineIndex {
    let starts: [Int]

    init(_ text: String) {
        let units = Array(text.utf16)
        var offsets = [0]
        for (index, unit) in units.enumerated() {
            if unit == 10 || (unit == 13 && (index + 1 == units.count || units[index + 1] != 10)) {
                offsets.append(index + 1)
            }
        }
        starts = offsets
    }

    func line(containing location: Int) -> Int {
        var lower = 0
        var upper = starts.count
        while upper - lower > 1 {
            let middle = (upper + lower) / 2
            if starts[middle] <= location {
                lower = middle
            } else {
                upper = middle
            }
        }
        return lower
    }
}

extension EditorController {
    @objc func showSQLCompletions() {
        guard isSQLDocument else { return }
        view.window?.makeFirstResponder(editor)
        editor.complete(nil)
    }

    func showSQLExamples() {
        guard isSQLDocument, let parent = view.window, parent.attachedSheet == nil else { return }
        let help = NSAlert()
        help.messageText = "Синтаксис SQL"
        help.informativeText = """
            SELECT столбец FROM таблица WHERE условие;
            INSERT INTO таблица (столбец) VALUES (значение);
            UPDATE таблица SET столбец = значение WHERE условие;

            Пробный запуск использует пустую SQLite-базу. Добавьте CREATE TABLE и несколько INSERT перед запросом, если для проверки нужны таблицы и данные.
            """
        help.beginSheetModal(for: parent)
    }

    @objc func runSQLTrial() {
        guard isSQLDocument, !runningSQL, let parent = view.window, parent.attachedSheet == nil else { return }
        let selection = editor.selectedRange()
        let source = editor.string as NSString
        let script = selection.length == 0 ? source as String : source.substring(with: selection)
        runningSQL = true
        let task = Task.detached(priority: .userInitiated) { SQLWorkbench.run(script) }
        Task { [weak self, weak parent] in
            let trial = await task.value
            guard let self else { return }
            self.runningSQL = false
            guard let parent, parent.isVisible, parent.attachedSheet == nil else { return }
            let result = SQLResult(trial: trial)
            guard let sheet = result.window else { return }
            self.sqlResult = result
            parent.beginSheet(sheet) { [weak self] _ in self?.sqlResult = nil }
        }
    }

    func checkBrackets() {
        guard let parent = view.window, parent.attachedSheet == nil, let job = bracketJob else { return }
        Task { [weak self] in
            guard let result = await job.value, !job.isCancelled, let self, parent.attachedSheet == nil else { return }
            let alert = NSAlert()
            if let issue = result.issue {
                let source = self.editor.string as NSString
                let lines = LineIndex(source as String)
                let line = lines.line(containing: issue.offset)
                alert.messageText = "Скобки не совпадают"
                alert.informativeText = "Строка \(line + 1), столбец \(issue.offset - lines.starts[line] + 1). \(issue.message)"
                alert.addButton(withTitle: "К ошибке")
                alert.addButton(withTitle: "Закрыть")
                alert.beginSheetModal(for: parent) { [weak self] response in
                    if response == .alertFirstButtonReturn { self?.revealSourceLocation(issue.offset) }
                }
            } else {
                alert.messageText = "Все скобки согласованы"
                alert.beginSheetModal(for: parent) { _ in }
            }
        }
    }

    enum JSONCommand: Int, CaseIterable, Sendable {
        case tree, format, compact, validate

        var title: String {
            switch self {
            case .tree: return "Дерево объектов"
            case .format: return "Форматировать"
            case .compact: return "Минифицировать"
            case .validate: return "Проверить"
            }
        }

        var symbol: String {
            switch self {
            case .tree: return "list.bullet.indent"
            case .format: return "increase.indent"
            case .compact: return "arrow.down.right.and.arrow.up.left"
            case .validate: return "checkmark.circle"
            }
        }
    }

    private func makeJSONControls() -> NSStackView {
        let buttons = JSONCommand.allCases.map { command in
            let help = command == .tree ? "Дерево объектов (⌘⇧J)" : command.title
            let button = editorIcon(command.symbol, help: help, target: self, action: #selector(chooseJSONAction(_:)))
            button.tag = command.rawValue
            button.imagePosition = .imageOnly
            button.isBordered = true
            button.showsBorderOnlyWhileMouseInside = true
            button.bezelStyle = .rounded
            button.setAccessibilityLabel(command.title)
            if command == .tree {
                button.setButtonType(.pushOnPushOff)
                jsonTreeButton = button
            }
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            button.heightAnchor.constraint(equalToConstant: 26).isActive = true
            return button
        }
        let stack = NSStackView(views: buttons)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.spacing = 6
        return stack
    }

    @objc private func chooseJSONAction(_ sender: NSButton) {
        guard let command = JSONCommand(rawValue: sender.tag) else { return }
        runJSON(command)
    }

    private enum JSONOutput: Sendable {
        case text(String)
        case valid
    }

    private func toggleJSONTree() {
        if jsonTree != nil {
            jsonTreeJob?.cancel()
            jsonTreeJob = nil
            jsonTree = nil
            jsonTreeButton?.state = .off
            applyLayout()
            return
        }
        let tree = JSONTree(rpc: document?.isJSONRPC == true)
        tree.onClose = { [weak self] in self?.toggleJSONTree() }
        tree.onJump = { [weak self] location, focus in self?.revealSourceLocation(location, focusEditor: focus) }
        jsonTree = tree
        jsonTreeButton?.state = .on
        applyLayout()
        updateJSONTree(with: editor.string)
    }

    private func updateJSONTree(with text: String) {
        guard let tree = jsonTree else { return }
        jsonTreeJob?.cancel()
        tree.setPending()
        let job = Task.detached(priority: .userInitiated) {
            try await Task.sleep(for: .milliseconds(130))
            return try JSONDocument(text)
        }
        jsonTreeJob = job
        Task { [weak self, weak tree] in
            let result = await job.result
            guard !job.isCancelled, let tree, let self else { return }
            tree.update(result)
            self.syncJSONTreeToCaret()
        }
    }

    func runJSON(_ command: JSONCommand) {
        guard isJSONDocument, let parent = view.window, parent.attachedSheet == nil else { return }
        if command == .tree {
            toggleJSONTree()
            return
        }
        let text = editor.string
        let sourceText = text as NSString
        let first = sourceText.rangeOfCharacter(from: .newlines)
        let newline: String
        if first.location != NSNotFound, sourceText.character(at: first.location) == 13 {
            let next = first.location + 1
            newline = next < sourceText.length && sourceText.character(at: next) == 10 ? "\r\n" : "\r"
        } else {
            newline = "\n"
        }

        let progress = NSAlert()
        progress.messageText = "Обработка JSON…"
        progress.addButton(withTitle: "Отмена")
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        spinner.style = .spinning
        progress.accessoryView = spinner
        spinner.startAnimation(nil)
        let worker = Task.detached(priority: .userInitiated) { () throws -> JSONOutput in
            let parsed = try JSONDocument(text)
            try Task.checkCancellation()
            if command == .validate { return .valid }
            return .text(parsed.formatted(pretty: command == .format, newline: newline))
        }
        var outcome: Result<JSONOutput, Error>?
        progress.beginSheetModal(for: parent) { [weak self] response in
            guard response == .OK, let outcome else {
                worker.cancel()
                return
            }
            self?.finishJSON(outcome, original: text, parent: parent)
        }
        Task {
            let result = await worker.result
            guard progress.window.sheetParent === parent else { return }
            outcome = result
            parent.endSheet(progress.window, returnCode: .OK)
        }
    }

    private func finishJSON(_ result: Result<JSONOutput, Error>, original: String, parent: NSWindow) {
        guard editor.string.utf8.elementsEqual(original.utf8) else { return }
        switch result {
        case .success(.text(let text)):
            guard !text.utf8.elementsEqual(original.utf8) else { return }
            if layout != 1 { setLayout(1) }
            parent.makeFirstResponder(editor)
            editor.breakUndoCoalescing()
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (original as NSString).length))
            editor.breakUndoCoalescing()
            revealSourceLocation(0)
        case .success(.valid):
            let alert = NSAlert()
            alert.messageText = "Синтаксис JSON корректен"
            alert.beginSheetModal(for: parent)
        case .failure(let error):
            let alert = NSAlert()
            alert.messageText = "Ошибка синтаксиса JSON"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "К ошибке")
            alert.addButton(withTitle: "Закрыть")
            alert.beginSheetModal(for: parent) { [weak self] response in
                if response == .alertFirstButtonReturn, let error = error as? JSONDocument.SyntaxError {
                    self?.revealSourceLocation(error.location)
                }
            }
        }
    }

    private func revealSourceLocation(_ location: Int, focusEditor: Bool = true) {
        if layout == 0 { setLayout(1) }
        let range = NSRange(location: min(location, (editor.string as NSString).length), length: 0)
        if focusEditor { view.window?.makeFirstResponder(editor) }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
    }

    @objc func showTemplates() {
        guard isMarkdownDocument, let parent = view.window, parent.attachedSheet == nil else { return }
        let palette = MarkdownTemplatePalette()
        guard let sheet = palette.window else { return }
        templatePalette = palette
        parent.beginSheet(sheet) { [weak self] _ in
            guard let self else { return }
            let chosen = self.templatePalette?.chosen
            self.templatePalette = nil
            if let chosen { self.insertTemplate(chosen) }
        }
    }

    private func insertTemplate(_ template: MarkdownTemplate) {
        if layout == 0 { setLayout(2) }
        let selection = editor.selectedRange()
        let insertion = template.insertion(in: editor.string as NSString, replacing: selection)
        view.window?.makeFirstResponder(editor)
        editor.breakUndoCoalescing()
        editor.insertText(insertion.text, replacementRange: selection)
        editor.breakUndoCoalescing()
        editor.setSelectedRange(insertion.field)
        editor.scrollRangeToVisible(insertion.field)
    }

    func setLayout(_ selected: Int) {
        guard Self.layoutNames.indices.contains(selected), selected == 1 || isMarkdownDocument else { return }
        layout = selected
        (view.window as? DocumentWindow)?.refreshWorkspaceControls()
        if document?.isMarkdown == true { UserDefaults.standard.set(layout, forKey: "MarkdownLayout") }
        applyLayout()
    }

    func persistWorkspace() {
        let defaults = UserDefaults.standard
        if document?.isMarkdown == true { defaults.set(layout, forKey: "MarkdownLayout") }
        defaults.set(editorOnRight, forKey: "EditorOnRight")
        defaults.set(outlineVisible, forKey: "OutlineVisible")
        defaults.set(previewPane.showsRulers, forKey: "ShowPreviewRulers")
        defaults.set(toolbarPinned, forKey: "ToolbarPinned")
    }

    @objc func swapPanes() {
        guard layout == 2 else { return }
        let editorWidth = source.frame.width
        editorOnRight.toggle()
        UserDefaults.standard.set(editorOnRight, forKey: "EditorOnRight")
        applyLayout()
        let divider = editorOnRight ? split.bounds.width - editorWidth - split.dividerThickness : editorWidth
        let available = split.bounds.width - split.dividerThickness
        split.setPosition(min(available - 120, max(120, divider)), ofDividerAt: 0)
        scheduleAlignment()
    }

    @objc func toggleToolbar() {
        toolbarPinned.toggle()
        UserDefaults.standard.set(toolbarPinned, forKey: "ToolbarPinned")
        (view.window as? DocumentWindow)?.setCommandsVisible(toolbarPinned)
    }

    @objc func startFind() { (view.window as? DocumentWindow)?.setSearchExpanded(true) }

    func showFindReplace() {
        guard let parent = view.window, parent.attachedSheet == nil else { return }
        if layout == 0 { setLayout(2) }
        let panel = FindReplacePanel(editor: editor, initialQuery: search.stringValue)
        guard let sheet = panel.window else { return }
        findReplacePanel = panel
        parent.beginSheet(sheet) { [weak self] _ in
            guard let self else { return }
            self.findReplacePanel = nil
            parent.makeFirstResponder(self.editor)
        }
    }

    func revealSearchMatch(_ range: NSRange) {
        if layout == 0 { setLayout(2) }
        view.window?.makeFirstResponder(editor)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        scheduleAlignment()
    }

    func applyWorkspaceReplacement(_ text: String) -> Bool {
        let caret = editor.selectedRange().location
        let range = NSRange(location: 0, length: editor.string.utf16.count)
        editor.breakUndoCoalescing()
        editor.insertText(text, replacementRange: range)
        editor.breakUndoCoalescing()
        guard editor.string.utf8.elementsEqual(text.utf8) else { return false }
        let sourceText = text as NSString
        let position = caret < sourceText.length ? sourceText.rangeOfComposedCharacterSequence(at: caret).location : sourceText.length
        editor.setSelectedRange(NSRange(location: position, length: 0))
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.search.currentEditor() == nil else { return }
            (self.view.window as? DocumentWindow)?.setSearchExpanded(false)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === search, commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        view.window?.makeFirstResponder(layout == 0 ? preview.webView : editor)
        (view.window as? DocumentWindow)?.setSearchExpanded(false)
        return true
    }

    @objc func selectLayout(_ control: NSSegmentedControl) {
        setLayout(control.selectedSegment)
    }

    @objc func findNext() { find(backwards: false) }

    func findPrevious() { find(backwards: true) }

    private func find(backwards: Bool) {
        let term = search.stringValue
        guard !term.isEmpty else { return }
        if layout == 0 {
            preview.find(term, backwards: backwards)
            return
        }

        let source = editor.string as NSString
        let options: NSString.CompareOptions = backwards ? [.caseInsensitive, .backwards] : .caseInsensitive
        let selection = editor.selectedRange()
        let from = backwards ? NSRange(location: 0, length: selection.location)
            : NSRange(location: NSMaxRange(selection), length: source.length - NSMaxRange(selection))
        let match = source.range(of: term, options: options, range: from)
        let wrapped = match.location == NSNotFound ? source.range(of: term, options: options) : match
        if wrapped.location == NSNotFound { NSSound.beep(); return }
        editor.setSelectedRange(wrapped)
        editor.scrollRangeToVisible(wrapped)
        scheduleAlignment()
    }

    @objc func showOutline() {
        guard isMarkdownDocument else { return }
        guard document?.isMarkdown == true else { return }
        outlineVisible.toggle()
        UserDefaults.standard.set(outlineVisible, forKey: "OutlineVisible")
        updateOutlineVisibility()
        if outlineVisible { loadOutline() }
    }

    private func updateOutlineVisibility() {
        let visible = outlineVisible && document?.isMarkdown == true
        outlineInset?.constant = visible ? 202 : 0
        outlinePane.isHidden = !visible
        (view.window as? DocumentWindow)?.refreshWorkspaceControls()
    }

    private func loadOutline() {
        preview.headings(in: editor.string) { [weak self] headings in self?.outlinePane.update(headings) }
    }

    func toggleSourceTask(at event: NSEvent) -> Bool {
        guard layout != 0, document?.isMarkdown == true, let window = view.window, event.window === window,
              event.clickCount == 1, event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
              source.contentView.convert(source.contentView.bounds, to: nil).contains(event.locationInWindow),
              let manager = editor.layoutManager, let container = editor.textContainer,
              manager.numberOfGlyphs > 0 else { return false }
        let point = editor.convert(event.locationInWindow, from: nil)
        let origin = editor.textContainerOrigin
        let location = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = manager.glyphIndex(for: location, in: container)
        guard glyph < manager.numberOfGlyphs else { return false }
        let offset = manager.characterIndexForGlyph(at: glyph)
        let line = lines.line(containing: offset)
        guard let marker = MarkdownTask.marker(in: editor.string, start: lines.starts[line]),
              NSLocationInRange(offset, NSRange(location: marker.location - 1, length: 3)) else { return false }
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: marker.location - 1, length: 3), actualCharacterRange: nil)
        let brackets = manager.boundingRect(forGlyphRange: glyphs, in: container)
        guard brackets.contains(location) else { return false }
        window.makeFirstResponder(editor)
        toggleTask(line: line)
        return true
    }

    func toggleTask(line: Int) {
        guard document?.isMarkdown == true, lines.starts.indices.contains(line),
              let marker = MarkdownTask.marker(in: editor.string, start: lines.starts[line]) else { return }
        let value = (editor.string as NSString).substring(with: marker)
        editor.insertText(value == " " ? "x" : " ", replacementRange: marker)
    }

    @objc func showHistory() {
        guard let document, let parent = view.window, parent.attachedSheet == nil else { return }
        guard let file = document.fileURL else {
            let alert = NSAlert()
            alert.messageText = "Сначала сохраните документ"
            alert.beginSheetModal(for: parent)
            return
        }
        do {
            let versions = try VersionHistory.shared.versions(for: file)
            let history = HistoryWindow(versions: versions, current: editor.string) { [weak self, weak document] text in
                guard let self, let document else { return }
                do {
                    try VersionHistory.shared.record(self.editor.string, for: file)
                    let wholeDocument = NSRange(location: 0, length: (self.editor.string as NSString).length)
                    self.editor.insertText(text, replacementRange: wholeDocument)
                    document.autosave(withImplicitCancellability: false) { error in
                        if let error { document.presentError(error) }
                    }
                } catch {
                    document.presentError(error)
                }
            }
            guard let sheet = history.window else { return }
            historyWindow = history
            parent.beginSheet(sheet) { [weak self] _ in self?.historyWindow = nil }
        } catch {
            document.presentError(error)
        }
    }

    @objc func compareOpenDocuments() {
        guard let document, let parent = view.window, parent.attachedSheet == nil else { return }
        let others = NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
            .filter { $0 !== document && !$0.windowControllers.isEmpty }
        guard !others.isEmpty else { return }
        let selection = ComparisonSelection(documents: [document] + others)
        guard let sheet = selection.window else { return }
        comparisonSelection = selection
        parent.beginSheet(sheet) { [weak self, weak parent] _ in
            guard let self else { return }
            let chosen = self.comparisonSelection?.chosen
            self.comparisonSelection = nil
            guard let chosen, let parent else { return }
            let comparison = HistoryWindow(documents: chosen)
            guard let sheet = comparison.window else { return }
            self.historyWindow = comparison
            parent.beginSheet(sheet) { [weak self] _ in self?.historyWindow = nil }
        }
    }

    func changeZoom(_ delta: CGFloat) {
        zoom = delta == 0 ? 1 : min(2, max(0.7, zoom + delta))
        editor.font = .monospacedSystemFont(ofSize: 14 * zoom, weight: .regular)
        preview.zoom(to: zoom)
        previewPane.applyReadingLayout()
        scheduleAlignment()
    }

    @objc func toggleHighlighting() {
        UserDefaults.standard.set(!syntaxHighlightingEnabled, forKey: syntaxPreference)
        applyHighlighting()
        (view.window as? DocumentWindow)?.refreshWorkspaceControls()
    }

    func refreshPreview() { preview.refresh() }

    @objc func toggleRulers() {
        guard isMarkdownDocument else { return }
        if layout == 1 { setLayout(2) }
        previewPane.showsRulers.toggle()
        (view.window as? DocumentWindow)?.refreshWorkspaceControls()
    }

    private static let markdownColors: [(NSRegularExpression, NSColor)] = [
        (#"(?m)^[ \t]{0,3}#{1,6}(?=[ \t])[^\r\n]*"#, NSColor.systemGreen),
        (#"(?m)^[ \t]{0,3}(?:>|[-*+] |\d+\. )"#, NSColor.secondaryLabelColor),
        (#"[*_]{2}[^*_\r\n]+[*_]{2}|!?\[[^\r\n\]]+\]\([^\r\n)]+\)"#, NSColor.systemOrange)
    ].compactMap { pattern, color in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, color) }
    }

    private static let codeColors = try! NSRegularExpression(pattern:
        #"(?<comment>//[^\r\n]*|/\*[\s\S]*?\*/|^[ \t]*[#;][^\r\n]*)|(?<key>"(?:\\.|[^"\\\r\n])*"(?=\s*:)|\b[\w.-]+(?=[ \t]*[:=]))|(?<string>"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*')|(?<literal>\b(?:true|false|null|nil|None|True|False|\d+(?:\.\d+)?)\b)|(?<keyword>\b(?:let|var|const|func|def|function|class|struct|return|if|else|import|from|package|public|private|for|while|switch)\b)"#,
        options: .anchorsMatchLines
    )
    private static let sqlColors = try! NSRegularExpression(pattern:
        #"(?<comment>--[^\r\n]*|/\*[\s\S]*?\*/)|(?<key>"(?:""|[^"])*")|(?<string>'(?:''|[^'])*')|(?<literal>\b(?:TRUE|FALSE|NULL|\d+(?:\.\d+)?)\b)|(?<keyword>\b(?:"# +
        SQLWorkbench.keywords.joined(separator: "|") + #")\b)"#,
        options: .caseInsensitive
    )
    private static let jsonColors = try! NSRegularExpression(pattern:
        #"(?<key>"(?:\\.|[^"\\\r\n])*"(?=[ \t\r\n]*:))|(?<string>"(?:\\.|[^"\\\r\n])*")|(?<literal>(?<![\w.])-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?|\b(?:true|false|null)\b)|(?<keyword>[{}\[\],:])"#
    )
    private static let highlightedExtensions: Set<String> = [
        "json", "jsonrpc", "json-rpc", "yaml", "yml", "toml", "ini", "swift", "js", "jsx", "mjs", "ts", "tsx", "py", "rb",
        "kt", "kts", "java", "c", "h", "cpp", "hpp", "cs", "go", "rs", "sh", "zsh", "sql", "css", "html", "xml"
    ]

    private func applyHighlighting() {
        guard let manager = editor.layoutManager else { return }
        let text = editor.string
        let whole = NSRange(location: 0, length: (text as NSString).length)
        var range = whole
        if largeJSON, let container = editor.textContainer {
            let origin = editor.textContainerOrigin
            let visible = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
            let offset = glyphs.length > 0 ? manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location : 0
            let start = min(whole.length, max(0, offset - 512))
            range = NSRange(location: start, length: min(32_768, whole.length - start))
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSIntersectionRange(whole, jsonHighlightRange))
            jsonHighlightRange = range
        } else {
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            jsonHighlightRange = whole
        }
        guard syntaxHighlightingEnabled, let document else { return }
        if !document.isMarkdown {
            guard Self.highlightedExtensions.contains(document.fileExtension) else { return }
            let colors = document.isJSON ? Self.jsonColors : isSQLDocument ? Self.sqlColors : Self.codeColors
            colors.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match else { return }
                let color: NSColor
                if !document.isJSON, match.range(withName: "comment").location != NSNotFound { color = .secondaryLabelColor }
                else if match.range(withName: "key").location != NSNotFound { color = .systemTeal }
                else if match.range(withName: "string").location != NSNotFound { color = .systemGreen }
                else if match.range(withName: "literal").location != NSNotFound { color = .systemOrange }
                else { color = .systemPurple }
                manager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
            }
            return
        }
        for (regex, color) in Self.markdownColors {
            regex.enumerateMatches(in: editor.string, range: range) { match, _, _ in
                if let match { manager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range) }
            }
        }
    }
}

enum MarkdownTask {
    private static let task = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:>[ \t]*)*(?:[-+*]|\d+[.)])[ \t]+\[([ xX])\](?:[ \t]|$)"#
    )

    static func marker(in text: String, start: Int) -> NSRange? {
        let source = text as NSString
        guard start < source.length else { return nil }
        let line = source.lineRange(for: NSRange(location: start, length: 0))
        guard let match = task.firstMatch(in: text, options: [.withTransparentBounds], range: line) else { return nil }
        return match.range(at: 1)
    }
}
