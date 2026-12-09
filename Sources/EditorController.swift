import AppKit
import UniformTypeIdentifiers
import WebKit

final class EditorController: NSViewController, NSTextViewDelegate, NSSplitViewDelegate, NSSearchFieldDelegate {
    private weak var document: TextDocument?
    private let source = DocumentEditor.scrollableTextView()
    private var updatesSourceGeometry = false
    private var wrapOverride: Bool?
    var wrapsSourceLines: Bool { wrapOverride ?? !largeJSON }
    var workspaceSource: NSScrollView? { source.superview != nil && (layout != 0 || showsSecondEditor) ? source : nil }
    private var workspace: WorkspaceSplit? { (viewIfLoaded?.window as? DocumentWindow)?.splitWorkspace }

    private var primaryEditor: NSTextView { source.documentView as! NSTextView }
    private var secondSource: NSScrollView?
    private var secondEditor: NSTextView? { secondSource?.documentView as? NSTextView }
    private weak var lastSourceEditor: NSTextView?
    private weak var contextCommandSource: DocumentEditor?

    func inSourceContext<T>(_ source: DocumentEditor, _ body: () -> T) -> T {
        let previous = contextCommandSource
        contextCommandSource = source
        defer { contextCommandSource = previous }
        return body()
    }

    private var editor: NSTextView {
        if let contextCommandSource { return contextCommandSource }
        guard let secondEditor else { return primaryEditor }
        if view.window?.firstResponder === secondEditor { return secondEditor }
        if view.window?.firstResponder === primaryEditor { return primaryEditor }
        return lastSourceEditor ?? primaryEditor
    }
    private var sourceEditors: [NSTextView] { [primaryEditor] + (secondEditor.map { [$0] } ?? []) }
    var showsSecondEditor: Bool { secondSource != nil }
    private let preview: PreviewController
    private lazy var previewPane = PreviewPane(webView: preview.webView)
    private let split = NSSplitView()
    private let outlinePane = DocumentOutline()
    private var outlineInset: NSLayoutConstraint?
    private var outlineVisible = UserDefaults.standard.bool(forKey: "OutlineVisible")
    private let editingUndo = UndoManager()
    private var macro = EditorMacro()
    private var recordingMacro = false
    private var bookmarks: Set<Int> = []
    private final class BookmarkUndo {
        let before: Set<Int>
        var after: Set<Int>
        let revision: UInt64

        init(before: Set<Int>, after: Set<Int>, revision: UInt64) {
            self.before = before
            self.after = after
            self.revision = revision
        }
    }
    private var bookmarkRevision: UInt64 = 0
    private var bookmarksBeforeEdit: Set<Int>?
    private weak var latestBookmarkEdit: BookmarkUndo?
    private var replayedBookmarks: Set<Int>?

    private var occurrenceOrder: [NSRange] = []
    private var selectionAnchor: (offset: Int, column: Bool)?
    private var computingStatistics = false
    private(set) var followsFile = false
    private(set) var isSourceReadOnly = false
    private(set) var sourceDecorations: SourceDecorations = []
    private let status = NSTextField(labelWithString: "")
    private let zoomStatus = NSTextField(labelWithString: "Масштаб 100 %")
    private let zoomControls = NSStackView()
    private lazy var zoomMinus = makeZoomButton("−", help: "Уменьшить масштаб (⌘−)", action: #selector(lowerPageZoom))
    private lazy var zoomPlus = makeZoomButton("+", help: "Увеличить масштаб (⌘=)", action: #selector(raisePageZoom))
    private var statusHeight: NSLayoutConstraint?
    private var compactPresentation = false
    var isRecordingMacro: Bool { recordingMacro }
    var canReplayMacro: Bool { !recordingMacro && !macro.steps.isEmpty }
    var recordedMacro: EditorMacro? { canReplayMacro ? macro : nil }
    var hasBookmarks: Bool { !bookmarks.isEmpty }
    let search = NSSearchField()
    private var findReplacePanel: FindReplacePanel?
    private var characterRangePanel: CharacterRangePanel?
    private var swapButton: NSButton?
    private var editorOnRight = UserDefaults.standard.bool(forKey: "EditorOnRight")
    private var restoredSessionLayout = false
    private var historyWindow: HistoryWindow?
    private let prismTabs = PrismTabStrip()
    private var prismTabsHeight: NSLayoutConstraint?
    private let tabComparisonBar = TabComparisonBar()
    private var comparisonBarHeight: NSLayoutConstraint?
    private var templatePalette: EditorActionPalette?
    private var jsonTree: JSONTree?
    private weak var jsonTreeButton: NSButton?
    private var jsonTreeJob: Task<JSONDocument, Error>?
    private var sqlResult: SQLResult?
    private var runningSQL = false
    private var largeJSON = false
    private var bracketJob: Task<(BracketCheck, [Int: SourceFold])?, Never>?
    private let folding = SourceFolding()
    private let searchMarks = SearchMarks()
    var hasSearchMarks: Bool { !searchMarks.isEmpty }
    private var foldEditInvalidation: NSRange?
    var hasFoldableBlocks: Bool { !folding.regions.isEmpty || !folding.collapsed.isEmpty }
    var hasFoldedBlocks: Bool { !folding.collapsed.isEmpty }
    var hasManuallyHiddenLines: Bool { !folding.manuallyHidden.isEmpty }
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
    private(set) var sourceLanguage: SourceLanguage = .automatic
    private(set) var sourceSpellChecking = false

    private var sourceSyntaxExtension: String {
        let detected = isMarkdownDocument ? "md" : document?.fileExtension ?? ""
        return sourceLanguage.extensionForSource(detected)
    }
    private var syntaxPreference: String {
        if isJSONDocument { return "JSONSyntaxHighlighting" }
        if isSQLDocument { return "SQLSyntaxHighlighting" }
        return "SyntaxHighlighting"
    }
    var syntaxHighlightingEnabled: Bool { UserDefaults.standard.object(forKey: syntaxPreference) as? Bool ?? true }
    private var lines = LineIndex("")
    private lazy var lineNumbers = EditorLineNumbers(scrollView: source, client: editor)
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
        previewPane.onReadingLayout = { [weak self] margins, alignment, indent in
            self?.preview.setReadingLayout(margins, alignment: alignment, paragraphIndent: indent)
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
        prismTabs.translatesAutoresizingMaskIntoConstraints = false
        prismTabs.isHidden = true
        view.addSubview(prismTabs)
        let tabsHeight = prismTabs.heightAnchor.constraint(equalToConstant: 0)
        prismTabsHeight = tabsHeight
        NSLayoutConstraint.activate([
            prismTabs.topAnchor.constraint(equalTo: view.topAnchor),
            prismTabs.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            prismTabs.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabsHeight
        ])
        prismTabs.onSelect = { [weak self] id, modifiers in
            (self?.view.window as? DocumentWindow)?.selectPrismTab(id, modifiers: modifiers)
        }
        prismTabs.onClose = { [weak self] id in (self?.view.window as? DocumentWindow)?.closePrismTab(id) }
        prismTabs.onUnpin = { [weak self] id in (self?.view.window as? DocumentWindow)?.unpinPrismTab(id) }
        prismTabs.onDrop = { [weak self] id, next, perform in
            (self?.view.window as? DocumentWindow)?.receivePrismTab(id, before: next, perform: perform) == true
        }
        prismTabs.onMenu = { [weak self] id in (self?.view.window as? DocumentWindow)?.prismTabMenu(id) }
        tabComparisonBar.translatesAutoresizingMaskIntoConstraints = false
        tabComparisonBar.isHidden = true
        view.addSubview(tabComparisonBar)
        let barHeight = tabComparisonBar.heightAnchor.constraint(equalToConstant: 0)
        comparisonBarHeight = barHeight
        NSLayoutConstraint.activate([
            tabComparisonBar.topAnchor.constraint(equalTo: prismTabs.bottomAnchor),
            tabComparisonBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabComparisonBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            barHeight
        ])
        tabComparisonBar.onCompare = { [weak self] in self?.compareSelectedDocuments() }
        tabComparisonBar.onSelect = { [weak self] id, modifiers in
            guard let self, let active = self.document else { return }
            let order = TabComparison.documents(near: self.view.window)
            guard let target = order.first(where: { ObjectIdentifier($0) == id }) else { return }
            TabComparison.shared.select(target, active: active, order: order,
                                        range: modifiers.contains(.shift), extend: modifiers.contains(.command))
        }
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(refreshTabComparison), name: TabComparison.didChange, object: nil)
        notifications.addObserver(self, selector: #selector(refreshTabComparison), name: NSWindow.didBecomeKeyNotification, object: nil)
        notifications.addObserver(self, selector: #selector(tabClosed), name: NSWindow.willCloseNotification, object: nil)
        var editorTop = tabComparisonBar.bottomAnchor
        if isJSONDocument {
            let tools = makeJSONControls()
            view.addSubview(tools)
            NSLayoutConstraint.activate([
                tools.topAnchor.constraint(equalTo: tabComparisonBar.bottomAnchor, constant: 5),
                tools.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
                tools.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
                tools.heightAnchor.constraint(equalToConstant: 30)
            ])
            editorTop = tools.bottomAnchor
        }
        status.translatesAutoresizingMaskIntoConstraints = false
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        view.addSubview(status)
        zoomStatus.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        zoomStatus.textColor = .secondaryLabelColor
        zoomStatus.alignment = .center
        let resetZoom = makeZoomButton("Сбросить", help: "Вернуть масштаб 100 % (⌘0)", action: #selector(resetPageZoom))
        zoomControls.orientation = .horizontal
        zoomControls.alignment = .centerY
        zoomControls.spacing = 4
        zoomControls.translatesAutoresizingMaskIntoConstraints = false
        for item in [zoomMinus, zoomStatus, zoomPlus, resetZoom] { zoomControls.addArrangedSubview(item) }
        view.addSubview(zoomControls)
        let statusHeight = status.heightAnchor.constraint(equalToConstant: 22)
        self.statusHeight = statusHeight
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(equalTo: zoomControls.leadingAnchor, constant: -8),
            zoomControls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            zoomControls.centerYAnchor.constraint(equalTo: status.centerYAnchor),
            zoomStatus.widthAnchor.constraint(equalToConstant: 94),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusHeight,
            split.topAnchor.constraint(equalTo: editorTop),
            outlinePane.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            outlinePane.topAnchor.constraint(equalTo: split.topAnchor),
            outlinePane.bottomAnchor.constraint(equalTo: split.bottomAnchor),
            outlinePane.widthAnchor.constraint(equalToConstant: 202),
            leading,
            split.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: status.topAnchor)
        ])

        let savedMode = UserDefaults.standard.object(forKey: "MarkdownLayout") as? Int ?? 2
        layout = document?.isMarkdown == false ? 1 : (Self.layoutNames.indices.contains(savedMode) ? savedMode : 2)
        applyLayout()
        reloadDocument()
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(finishBookmarkReplay),
                                                   name: name, object: editingUndo)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceScrolled), name: NSView.boundsDidChangeNotification, object: source.contentView
        )
        NotificationCenter.default.addObserver(self, selector: #selector(updatePalette), name: ThemePalette.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applyLineNumbersPreference),
                                               name: SourceLineNumbersPreference.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applyTabWidth),
                                               name: SourceTabWidth.didChange, object: nil)
    }

    private func configureEditor() {
        primaryEditor.textContainer?.replaceLayoutManager(FoldingLayoutManager(folding: folding, marks: searchMarks))
        NotificationCenter.default.addObserver(self, selector: #selector(searchMarksStorageChanged(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: primaryEditor.textStorage)
        editor.registerForDraggedTypes(editor.registeredDraggedTypes + [.fileURL])
        editor.delegate = self
        (primaryEditor as? DocumentEditor)?.contextCommandOwner = self
        configureSourceSpelling(primaryEditor)
        (primaryEditor as? DocumentEditor)?.sourceLineIndex = { [weak self] in self?.lines ?? LineIndex("") }
        (primaryEditor as? DocumentEditor)?.sourceIndentLanguage = { [weak self] in self?.sourceSyntaxExtension ?? "" }
        (primaryEditor as? DocumentEditor)?.sourceLineIsHidden = { [weak self] in self?.folding.contains($0) == true }
        if isJSONDocument {
            (editor as? DocumentEditor)?.onSourceClick = { [weak self] in self?.syncJSONTreeToCaret() }
        }
        editor.isRichText = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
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
        source.verticalRulerView = lineNumbers
        source.hasVerticalRuler = true
        source.rulersVisible = SourceLineNumbersPreference.enabled
        source.contentView.postsBoundsChangedNotifications = true
    }

    var hasFileOnDisk: Bool { document?.fileURL != nil }

    @objc func reloadFile() { document?.requestDiskReload() }

    func printOperation(settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let base = document?.printInfo ?? NSPrintInfo.shared
        let info = NSPrintInfo(dictionary: base.dictionary() as? [NSPrintInfo.AttributeKey: Any] ?? [:])
        info.dictionary().addEntries(from: settings)
        if isMarkdownDocument, layout != 1, !showsSecondEditor, preview.isReady {
            return preview.webView.printOperation(with: info)
        }
        let options = SourcePrintOptions.read()
        options.apply(to: info)
        let source = SourcePrintView(text: editor.string, title: document?.displayName ?? "Без названия",
                                     options: options, info: info)
        return NSPrintOperation(view: source, printInfo: info)
    }

    func exportHTML() {
        guard isMarkdownDocument, let window = view.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = (document?.fileURL?.deletingPathExtension().lastPathComponent ?? "Документ") + ".html"
        let source = editor.string
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task { @MainActor in
                do {
                    if url.standardizedFileURL == self.document?.fileURL?.standardizedFileURL {
                        throw CocoaError(.fileWriteInvalidFileName)
                    }
                    let html = try await self.preview.exportHTML(source: source)
                    try html.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    self.presentError(error)
                }
            }
        }
    }

    func reloadDocument(preservingSelection: Bool = false) {
        guard isViewLoaded else { return }
        let text = document?.text ?? ""
        let selection = editor.selectedRange()
        updateJSONSize(text)
        if preservingSelection {
            editingUndo.removeAllActions()
            bookmarks.removeAll()
            bookmarkRevision &+= 1
            bookmarksBeforeEdit = nil
            latestBookmarkEdit = nil
            replayedBookmarks = nil
            recordingMacro = false
        }
        selectionAnchor = nil
        _ = folding.reset()
        searchMarks.clear()
        foldEditInvalidation = nil
        sourceEditors.forEach { ($0 as? DocumentEditor)?.clearColumnSelection() }
        editor.string = text
        applyTabWidth()
        refreshSourceLines(text)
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
        if followsFile {
            let end = NSRange(location: lines.length, length: 0)
            editor.setSelectedRange(end)
            editor.scrollRangeToVisible(end)
        }
        updateSourceStatus()
        render()
    }

    func toggleSecondEditor() {
        if showsSecondEditor {
            removeSecondEditor()
            applyLayout()
            return
        }
        guard let storage = primaryEditor.textStorage else { return }
        let container = NSTextContainer(size: NSSize(width: 350, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = wrapsSourceLines
        let manager = FoldingLayoutManager(folding: folding, marks: searchMarks)
        manager.allowsNonContiguousLayout = largeJSON
        manager.decorations = sourceDecorations
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let mirror = NSScrollView()
        mirror.hasVerticalScroller = true
        mirror.hasHorizontalScroller = !wrapsSourceLines
        mirror.autohidesScrollers = true
        mirror.drawsBackground = false
        let text = DocumentEditor(frame: NSRect(origin: .zero, size: NSSize(width: 350, height: 600)), textContainer: container)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = !wrapsSourceLines
        text.autoresizingMask = wrapsSourceLines ? [.width] : []
        text.textContainerInset = primaryEditor.textContainerInset
        text.font = primaryEditor.font
        text.textColor = primaryEditor.textColor
        text.insertionPointColor = primaryEditor.insertionPointColor
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.usesFindBar = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.contextCommandOwner = self
        configureSourceSpelling(text)
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticTextCompletionEnabled = isSQLDocument
        text.isEditable = primaryEditor.isEditable
        text.delegate = self
        text.sourceLineIndex = { [weak self] in self?.lines ?? LineIndex("") }
        text.sourceIndentLanguage = { [weak self] in self?.sourceSyntaxExtension ?? "" }
        text.sourceLineIsHidden = { [weak self] in self?.folding.contains($0) == true }
        text.setSelectedRange(primaryEditor.selectedRange())
        text.setAccessibilityLabel("Вторая панель исходника")
        mirror.documentView = text
        mirror.verticalRulerView = EditorLineNumbers(scrollView: mirror, client: text)
        mirror.hasVerticalRuler = true
        secondSource = mirror
        applySourceWrapping()
        applyTabWidth()
        refreshSourceGutter()
        applyLayout()
        text.scrollRangeToVisible(text.selectedRange())
        applyHighlighting()
    }

    private func removeSecondEditor() {
        guard let secondEditor else { return }
        secondEditor.delegate = nil
        if let manager = secondEditor.layoutManager { primaryEditor.textStorage?.removeLayoutManager(manager) }
        secondSource = nil
        lastSourceEditor = nil
    }

    private func applyLayout() {
        updatesSourceGeometry = true
        defer {
            updatesSourceGeometry = false
            workspace?.resetScrollSync()
        }
        split.subviews.forEach { $0.removeFromSuperview() }
        if let secondSource {
            split.autosaveName = nil
            split.isVertical = true
            split.addArrangedSubview(source)
            split.addArrangedSubview(secondSource)
            split.adjustSubviews()
            split.setPosition(split.bounds.width / 2, ofDividerAt: 0)
            outlinePane.isHidden = true
            outlineInset?.constant = 0
            swapButton?.isHidden = true
            view.window?.makeFirstResponder(primaryEditor)
            return
        }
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
        guard let swapButton, layout == 2, !showsSecondEditor, let first = split.arrangedSubviews.first,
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
        for text in sourceEditors {
            text.textColor = palette.ink
            text.insertionPointColor = palette.ink ?? .textColor
        }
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
        guard !followsFile, !isSourceReadOnly else { return false }
        if let replacementString {
            if recordingMacro && textView.selectedRanges.count > 1 {
                recordingMacro = false
                macro.start(at: affectedCharRange.location)
            }
            if recordingMacro && !macro.record(affectedCharRange, replacement: replacementString) {
                recordingMacro = false
                macro.start(at: affectedCharRange.location)
                NSSound.beep()
            }
            let delta = replacementString.utf16.count - affectedCharRange.length
            if let changed = folding.prepareEdit(affectedCharRange, delta: delta) {
                foldEditInvalidation = foldEditInvalidation.map { NSUnionRange($0, changed) } ?? changed
            }
            if !editingUndo.isUndoing && !editingUndo.isRedoing && bookmarksBeforeEdit == nil {
                bookmarksBeforeEdit = bookmarks
            }
            if !bookmarks.isEmpty {
                bookmarks = LineBookmarks.afterEdit(bookmarks, range: affectedCharRange,
                                                    replacement: replacementString, lines: lines)
            }
        }
        return true
    }

    private func registerBookmarkUndo(_ record: BookmarkUndo, restoreBefore: Bool = true) {
        editingUndo.registerUndo(withTarget: self) { controller in
            if record.revision == controller.bookmarkRevision {
                controller.replayedBookmarks = restoreBefore ? record.before : record.after
            }
            controller.registerBookmarkUndo(record, restoreBefore: !restoreBefore)
        }
    }

    @objc private func finishBookmarkReplay() {
        guard let restored = replayedBookmarks else { return }
        replayedBookmarks = nil
        bookmarks = restored.intersection(lines.starts)
        refreshSourceGutter()
        updateSourceStatus()
    }

    @objc private func searchMarksStorageChanged(_ notification: Notification) {
        guard !searchMarks.isEmpty, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        let edited = storage.editedRange
        let delta = storage.changeInLength
        searchMarks.prepareEdit(NSRange(location: edited.location, length: max(0, edited.length - delta)), delta: delta)
        sourceEditors.forEach { $0.needsDisplay = true }
    }

    func textDidBeginEditing(_ notification: Notification) {
        lastSourceEditor = notification.object as? NSTextView
    }

    func textDidChange(_ notification: Notification) {
        let text = editor.string
        sourceEditors.forEach { ($0 as? DocumentEditor)?.clearColumnSelection() }
        selectionAnchor = nil
        document?.replaceText(with: text)
        invalidateFoldLayout(foldEditInvalidation)
        foldEditInvalidation = nil
        refreshSourceLines(text)
        if let before = bookmarksBeforeEdit {
            bookmarksBeforeEdit = nil
            latestBookmarkEdit = nil
            if (!before.isEmpty || !bookmarks.isEmpty), editingUndo.isUndoRegistrationEnabled,
               !editingUndo.isUndoing, !editingUndo.isRedoing {
                let record = BookmarkUndo(before: before, after: bookmarks, revision: bookmarkRevision)
                registerBookmarkUndo(record)
                latestBookmarkEdit = record
            }
        }
        updateSourceStatus()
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
        (notification.object as? DocumentEditor)?.validateColumnSelection()
        if let sender = notification.object as? NSTextView, view.window?.firstResponder === sender {
            lastSourceEditor = sender
            if let changed = folding.reveal(sender.selectedRange().location) {
                refreshFoldLayout(changed)
            }
        }
        updateSourceStatus()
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
        let fileExtension = sourceSyntaxExtension
        let lines = self.lines
        let job = Task.detached(priority: .utility) { () -> (BracketCheck, [Int: SourceFold])? in
            do {
                try await Task.sleep(for: .milliseconds(150))
                let brackets = try BracketCheck(text, fileExtension: fileExtension)
                let regions = try SourceFold.regions(in: text, lines: lines, extension: fileExtension, brackets: brackets)
                return (brackets, regions)
            } catch { return nil }
        }
        bracketJob = job
        Task { [weak self] in
            guard let (brackets, regions) = await job.value, !job.isCancelled, let self else { return }
            self.brackets = brackets
            self.refreshFoldLayout(self.folding.updateRegions(regions))
            self.highlightBracketPair()
        }
    }

    private func invalidateFoldLayout(_ range: NSRange?) {
        guard let range else { return }
        let length = editor.string.utf16.count
        let start = min(range.location, length)
        let end = min(NSMaxRange(range), length)
        guard end > start else { return }
        let affected = NSRange(location: start, length: end - start)
        for text in sourceEditors {
            text.layoutManager?.invalidateLayout(forCharacterRange: affected, actualCharacterRange: nil)
            text.layoutManager?.invalidateDisplay(forCharacterRange: affected)
            text.needsDisplay = true
        }
    }

    private func refreshFoldLayout(_ range: NSRange?) {
        invalidateFoldLayout(range)
        refreshSourceGutter()
        updateSourceStatus()
        if range != nil { scheduleAlignment() }
    }

    private func showSourceForFolding() {
        if layout == 0 && !showsSecondEditor { setLayout(2) }
    }

    func toggleCurrentFold() {
        showSourceForFolding()
        let caret = editor.selectedRange().location
        let start = lines.starts[lines.line(containing: caret)]
        guard let fold = folding.closest(at: caret, line: start) else { NSSound.beep(); return }
        toggleFold(at: fold.header)
    }

    func foldAllBlocks() {
        showSourceForFolding()
        applyFoldVisibility(folding.collapseAll())
    }

    func setFoldLevel(_ level: Int, collapsed: Bool) {
        showSourceForFolding()
        let changed = folding.setLevel(level, collapsed: collapsed)
        if collapsed { applyFoldVisibility(changed) }
        else { refreshFoldLayout(changed) }
    }

    func hideSourceLines() {
        showSourceForFolding()
        let selection = editor.selectedRange()
        let first = max(1, lines.line(containing: selection.location))
        let end = selection.length == 0 ? selection.location : NSMaxRange(selection) - 1
        let last = min(lines.starts.count - 2, lines.line(containing: end))
        guard first <= last else { return }
        let range = NSRange(location: lines.starts[first], length: lines.starts[last + 1] - lines.starts[first])
        // A selection may begin on the first (always visible) line and extend into hidden text.
        for text in sourceEditors where text.selectedRanges.contains(where: {
            NSIntersectionRange($0.rangeValue, range).length > 0
        }) {
            text.setSelectedRange(NSRange(location: text.selectedRange().location, length: 0))
        }
        applyFoldVisibility(folding.hideLines(range))
    }

    func showHiddenSourceLines() { refreshFoldLayout(folding.showHiddenLines()) }

    private func applyFoldVisibility(_ changed: NSRange?) {
        for text in sourceEditors {
            let caret = text.selectedRange().location
            let index = folding.firstRange(endingAfter: caret)
            if folding.hidden.indices.contains(index), NSLocationInRange(caret, folding.hidden[index]) {
                let previous = max(0, folding.hidden[index].location - 1)
                text.setSelectedRange(NSRange(location: lines.starts[lines.line(containing: previous)], length: 0))
            }
        }
        refreshFoldLayout(changed)
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    func unfoldAllBlocks() { refreshFoldLayout(folding.reset(keepingMarkers: true)) }

    private func toggleFold(at header: Int) {
        let collapsing = folding.collapsed[header] == nil
        if collapsing, let fold = folding.regions[header] {
            for text in sourceEditors where NSLocationInRange(text.selectedRange().location, fold.body) {
                text.setSelectedRange(NSRange(location: header, length: 0))
            }
        }
        refreshFoldLayout(folding.toggle(header: header))
    }

    private func clearBracketHighlights() {
        for text in sourceEditors {
            guard let manager = text.layoutManager, let length = manager.textStorage?.length else { continue }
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
        if !updatesSourceGeometry { workspace?.sourceDidScroll(source) }
        scheduleAlignment()
        if largeJSON { applyHighlighting() }
    }

    private func updateJSONSize(_ text: String) {
        let next = isJSONDocument && (text as NSString).length > 512_000
        guard next != largeJSON else { return }
        largeJSON = next
        for text in sourceEditors { text.layoutManager?.allowsNonContiguousLayout = next }
        applySourceWrapping()
    }

    func toggleSourceWrap() {
        updatesSourceGeometry = true
        defer {
            updatesSourceGeometry = false
            workspace?.resetScrollSync()
        }
        wrapOverride = !wrapsSourceLines
        let caret = primaryEditor.selectedRange()
        applySourceWrapping()
        primaryEditor.scrollRangeToVisible(caret)
    }

    private func applySourceWrapping() {
        let wasUpdatingGeometry = updatesSourceGeometry
        updatesSourceGeometry = true
        defer {
            updatesSourceGeometry = wasUpdatingGeometry
            workspace?.resetScrollSync()
        }
        let wraps = wrapsSourceLines
        for pane in [source] + (secondSource.map { [$0] } ?? []) {
            guard let text = pane.documentView as? NSTextView else { continue }
            pane.hasHorizontalScroller = !wraps
            text.isHorizontallyResizable = !wraps
            text.autoresizingMask = wraps ? [.width] : []
            text.textContainer?.widthTracksTextView = wraps
            text.textContainer?.containerSize = NSSize(
                width: wraps ? max(1, pane.contentSize.width) : CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            if wraps { text.setFrameSize(NSSize(width: pane.contentSize.width, height: text.frame.height)) }
        }
    }

    private func render() {
        if layout != 1 && !showsSecondEditor {
            preview.render(text: editor.string, markdown: document?.isMarkdown ?? true, anchor: anchor())
        }
        if !outlinePane.isHidden { loadOutline() }
    }

    private func scheduleAlignment() {
        guard layout >= 2, !showsSecondEditor, !synchronizingFromPreview else { return }
        alignmentTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, let anchor = self.anchor() else { return }
            self.preview.align(anchor)
        }
        alignmentTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15), execute: task)
    }

    private func anchor() -> PreviewAnchor? {
        guard layout >= 2, !showsSecondEditor, let window = view.window else { return nil }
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
        if let changed = folding.reveal(lines.starts[line]) { refreshFoldLayout(changed) }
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
    let ending: String
    let length: Int

    init(_ text: String) {
        let units = Array(text.utf16)
        var offsets = [0]
        var endings = Set<String>()
        for (index, unit) in units.enumerated() {
            if unit == 10 {
                offsets.append(index + 1)
                endings.insert(index > 0 && units[index - 1] == 13 ? "CRLF" : "LF")
            } else if unit == 13 && (index + 1 == units.count || units[index + 1] != 10) {
                offsets.append(index + 1)
                endings.insert("CR")
            }
        }
        starts = offsets
        length = units.count
        ending = endings.count > 1 ? "Смешанные" : (endings.first ?? "Без переноса")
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
            guard let (result, _) = await job.value, !job.isCancelled, let self, parent.attachedSheet == nil else { return }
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
        if layout == 0 && !showsSecondEditor { setLayout(1) }
        let range = NSRange(location: min(location, (editor.string as NSString).length), length: 0)
        if let changed = folding.reveal(range.location) { refreshFoldLayout(changed) }
        if focusEditor { view.window?.makeFirstResponder(editor) }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
    }

    @objc func showTemplates() {
        guard isMarkdownDocument, let parent = view.window, parent.attachedSheet == nil else { return }
        let palette = EditorActionPalette(title: "Шаблоны Markdown", prompt: "Найти шаблон",
                                          button: "Вставить", choices: MarkdownTemplate.all.map(\.title))
        guard let sheet = palette.window else { return }
        templatePalette = palette
        parent.beginSheet(sheet) { [weak self] _ in
            guard let self else { return }
            let chosen = self.templatePalette?.chosen
            self.templatePalette = nil
            if let chosen { self.insertTemplate(MarkdownTemplate.all[chosen]) }
        }
    }

    private func insertTemplate(_ template: MarkdownTemplate) {
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        let selection = editor.selectedRange()
        let insertion = template.insertion(in: editor.string as NSString, replacing: selection)
        view.window?.makeFirstResponder(editor)
        editor.breakUndoCoalescing()
        editor.insertText(insertion.text, replacementRange: selection)
        editor.breakUndoCoalescing()
        editor.setSelectedRange(insertion.field)
        editor.scrollRangeToVisible(insertion.field)
    }

    var textDocument: TextDocument? { document }
    var sourceUndoManager: UndoManager { editingUndo }

    func focusWorkspaceContent() {
        view.window?.makeFirstResponder(layout == 0 ? preview.webView : editor)
    }

    func setLayout(_ selected: Int) {
        guard Self.layoutNames.indices.contains(selected), selected == 1 || isMarkdownDocument else { return }
        if showsSecondEditor { removeSecondEditor() }
        layout = selected
        (view.window as? DocumentWindow)?.refreshWorkspaceControls()
        if document?.isMarkdown == true { UserDefaults.standard.set(layout, forKey: "MarkdownLayout") }
        applyLayout()
    }

    func persistWorkspace() {
        let defaults = UserDefaults.standard
        if !restoredSessionLayout {
            if document?.isMarkdown == true { defaults.set(layout, forKey: "MarkdownLayout") }
            defaults.set(editorOnRight, forKey: "EditorOnRight")
        }
        defaults.set(outlineVisible, forKey: "OutlineVisible")
        defaults.set(previewPane.showsRulers, forKey: "ShowPreviewRulers")
    }

    @objc func swapPanes() {
        guard layout == 2, !showsSecondEditor else { return }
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
        guard let window = view.window as? DocumentWindow, !window.isPostIt else { return }
        let visible = window.toolbar?.isVisible != true
        UserDefaults.standard.set(visible, forKey: "ToolbarVisible")
        window.setCommandsVisible(visible)
    }

    @objc func startFind() {
        let window = view.window as? DocumentWindow
        if compactPresentation || window?.splitWorkspace != nil || window?.toolbar?.isVisible == false { showFindReplace() }
        else { window?.setSearchExpanded(true) }
    }

    func updatePrismTabs(_ tabs: [PrismTabStrip.Tab], selected: ObjectIdentifier?) {
        prismTabsHeight?.constant = tabs.isEmpty ? 0 : PrismTabStrip.height
        prismTabs.isHidden = tabs.isEmpty
        prismTabs.update(tabs: tabs, selected: selected)
        refreshTabComparison()
    }

    func setCompactPresentation(_ active: Bool) {
        compactPresentation = active
        status.isHidden = active
        zoomControls.isHidden = active
        statusHeight?.constant = active ? 0 : 22
        refreshTabComparison()
    }

    func showFindReplace() {
        guard let parent = view.window, parent.attachedSheet == nil else { return }
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        let panel = FindReplacePanel(editor: editor, initialQuery: search.stringValue, revealInSource: { [weak self] offset in
            guard let self, let changed = self.folding.reveal(offset) else { return }
            self.refreshFoldLayout(changed)
        }, bookmarkMatches: { [weak self] offsets in
            self?.markSearchResultLines(offsets) ?? 0
        }, markMatches: { [weak self] ranges, color in
            guard let self, self.searchMarks.add(ranges, color: color) else { return false }
            self.sourceEditors.forEach { $0.needsDisplay = true }
            return true
        })
        guard let sheet = panel.window else { return }
        findReplacePanel = panel
        parent.beginSheet(sheet) { [weak self] _ in
            guard let self else { return }
            self.findReplacePanel = nil
            parent.makeFirstResponder(self.editor)
        }
    }

    func showCharacterRangeSearch() {
        guard let parent = view.window, parent.attachedSheet == nil else { return }
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        let panel = CharacterRangePanel(editor: editor) { [weak self] range in
            self?.revealSearchMatch(range, focus: false)
        }
        guard let sheet = panel.window else { return }
        characterRangePanel = panel
        parent.beginSheet(sheet) { [weak self] _ in
            self?.characterRangePanel = nil
            if let self { parent.makeFirstResponder(self.editor) }
        }
    }

    func markSelectedText(_ color: SearchMarkColor) {
        let selection = editor.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !selection.isEmpty, searchMarks.add(selection, color: color) else { NSSound.beep(); return }
        sourceEditors.forEach { $0.needsDisplay = true }
    }

    func copySearchMarks() {
        let source = editor.string as NSString
        let fragments = searchMarks.copyableRanges().compactMap { range in
            NSMaxRange(range) <= source.length ? source.substring(with: range) : nil
        }
        guard !fragments.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fragments.joined(separator: "\n"), forType: .string)
    }

    func clearSearchMarks(_ color: SearchMarkColor? = nil) {
        searchMarks.clear(color: color)
        sourceEditors.forEach { $0.needsDisplay = true }
    }

    func navigateSearchMarks(backwards: Bool) {
        guard let range = searchMarks.next(from: editor.selectedRange(), backwards: backwards) else {
            NSSound.beep()
            return
        }
        revealSearchMatch(range)
    }

    func revealSearchMatch(_ range: NSRange, focus: Bool = true) {
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        if let changed = folding.reveal(range.location) { refreshFoldLayout(changed) }
        if focus { view.window?.makeFirstResponder(editor) }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        scheduleAlignment()
    }

    func applyWorkspaceReplacement(_ text: String) -> Bool {
        guard editor.isEditable else { return false }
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
        view.window?.makeFirstResponder(layout == 0 && !showsSecondEditor ? preview.webView : editor)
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
        if layout == 0 && !showsSecondEditor {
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
        if let changed = folding.reveal(wrapped.location) { refreshFoldLayout(changed) }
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
        let visible = outlineVisible && document?.isMarkdown == true && !showsSecondEditor
        outlineInset?.constant = visible ? 202 : 0
        outlinePane.isHidden = !visible
        (view.window as? DocumentWindow)?.refreshWorkspaceControls()
    }

    private func loadOutline() {
        preview.headings(in: editor.string) { [weak self] headings in self?.outlinePane.update(headings) }
    }

    func toggleSourceTask(at event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.option) else { return false }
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

    func compareWithDisk() {
        guard let document, let parent = view.window, parent.attachedSheet == nil else { return }
        do {
            let comparison = try document.diskComparison()
            let diff = HistoryWindow(disk: comparison.disk, editor: comparison.editor)
            guard let sheet = diff.window else { return }
            historyWindow = diff
            parent.beginSheet(sheet) { [weak self] _ in self?.historyWindow = nil }
        } catch {
            document.presentError(error)
        }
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

    var showsLineNumbers: Bool { SourceLineNumbersPreference.enabled }

    func toggleLineNumbers() {
        SourceLineNumbersPreference.set(!SourceLineNumbersPreference.enabled)
    }

    @objc private func applyLineNumbersPreference() {
        refreshSourceGutter()
        (view.window as? DocumentWindow)?.refreshLineNumbersToolbar()
        scheduleAlignment()
    }

    @objc private func applyTabWidth() {
        guard let font = primaryEditor.font else { return }
        let style = SourceTabWidth.paragraphStyle(font: font)
        for text in sourceEditors {
            text.defaultParagraphStyle = style
            text.typingAttributes[.paragraphStyle] = style
        }
        if let storage = primaryEditor.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        }
        scheduleAlignment()
    }

    private func refreshSourceLines(_ text: String) {
        lines = LineIndex(text)
        bookmarks = Set(bookmarks.map { lines.starts[lines.line(containing: $0)] })
        occurrenceOrder.removeAll()
        refreshSourceGutter()
    }

    private func refreshSourceGutter() {
        let markers = folding.markers
        let visible = showsLineNumbers || hasBookmarks || !markers.isEmpty
        for pane in [source] + (secondSource.map { [$0] } ?? []) {
            if pane.rulersVisible != visible { pane.rulersVisible = visible }
            guard visible, let ruler = pane.verticalRulerView as? EditorLineNumbers else { continue }
            ruler.showsNumbers = showsLineNumbers
            ruler.markedOffsets = bookmarks
            if ruler.onFold == nil {
                ruler.onFold = { [weak self] header in self?.toggleFold(at: header) }
            }
            ruler.foldMarkers = markers
            ruler.lines = lines
        }
    }

    func updateSourceStatus() {
        let selection = editor.selectedRange()
        let position = min(selection.location, lines.length)
        let line = lines.line(containing: position)
        let column = position - lines.starts[line] + 1
        let encoding = document?.encodingLabel ?? "UTF-8"
        let kind = sourceLanguage == .automatic
            ? (document?.fileExtension.uppercased() ?? "") : sourceLanguage.title
        let mode = (recordingMacro ? "  |  Запись макроса" : "") + (followsFile ? "  |  Наблюдение" : "")
            + (isSourceReadOnly ? "  |  Только чтение" : "")
            + (bookmarks.contains(lines.starts[line]) ? "  |  Закладка" : "")
            + (hasManuallyHiddenLines ? "  |  Есть скрытые строки" : "")
            + (selectionAnchor == nil ? "" : "  |  Начало выделения отмечено")
        status.stringValue = "Стр. \(line + 1), стлб. \(column)  |  Строк: \(lines.starts.count)  |  \(lines.ending)  |  \(encoding)  |  \(kind.isEmpty ? "Текст" : kind)" + mode
    }

    func captureSessionTab() -> EditorSession.Tab? {
        guard let file = document?.fileURL, file.isFileURL, isViewLoaded else { return nil }
        return EditorSession.Tab(path: file.standardizedFileURL.path, caret: primaryEditor.selectedRange().location,
                                 scrollY: Double(max(0, source.contentView.bounds.origin.y)),
                                 scrollX: Double(max(0, source.contentView.bounds.origin.x)),
                                 layout: layout, editorOnRight: editorOnRight,
                                 sourceLanguage: sourceLanguage == .automatic ? nil : sourceLanguage.rawValue,
                                 spellChecking: sourceSpellChecking ? true : nil)
    }

    func restoreSessionTab(_ tab: EditorSession.Tab) {
        guard isViewLoaded else { return }
        if let mode = tab.layout, Self.layoutNames.indices.contains(mode), mode == 1 || isMarkdownDocument {
            layout = mode
            restoredSessionLayout = true
            if let side = tab.editorOnRight { editorOnRight = side }
            applyLayout()
        }
        if let language = tab.sourceLanguage.flatMap(SourceLanguage.init(rawValue:)) { setSourceLanguage(language) }
        if let spellChecking = tab.spellChecking { setSourceSpellChecking(spellChecking) }
        let text = primaryEditor.string as NSString
        let bounded = min(tab.caret, text.length)
        let caret = bounded < text.length ? text.rangeOfComposedCharacterSequence(at: bounded).location : bounded
        primaryEditor.setSelectedRange(NSRange(location: caret, length: 0))
        view.layoutSubtreeIfNeeded()
        let clip = source.contentView
        var bounds = clip.bounds
        if let x = tab.scrollX { bounds.origin.x = CGFloat(x) }
        bounds.origin.y = CGFloat(tab.scrollY)
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        source.reflectScrolledClipView(clip)
        updateSourceStatus()
    }

    func normalizeLineEndings(to separator: String) {
        guard ["\n", "\r\n", "\r"].contains(separator) else { return }
        let updated = editor.string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let converted = separator == "\n" ? updated : updated.replacingOccurrences(of: "\n", with: separator)
        guard !editor.string.utf8.elementsEqual(converted.utf8) else { return }
        _ = applyWorkspaceReplacement(converted)
    }

    func toggleSourceDecoration(_ group: SourceDecorations) {
        if sourceDecorations.isSuperset(of: group) { sourceDecorations.subtract(group) }
        else { sourceDecorations.formUnion(group) }
        for text in sourceEditors {
            (text.layoutManager as? FoldingLayoutManager)?.decorations = sourceDecorations
            text.needsDisplay = true
        }
    }

    func toggleSourceReadOnly() {
        isSourceReadOnly.toggle()
        sourceEditors.forEach { $0.isEditable = !isSourceReadOnly && !followsFile }
        updateSourceStatus()
    }

    func toggleFollowFile() throws {
        if followsFile {
            followsFile = false
            sourceEditors.forEach { $0.isEditable = !isSourceReadOnly }
            updateSourceStatus()
            return
        }
        guard let document, document.fileURL != nil else { return }
        guard !document.isDocumentEdited, !document.hasUnautosavedChanges else {
            throw CocoaError(.userCancelled, userInfo: [
                NSLocalizedDescriptionKey: "Сохраните правки перед включением наблюдения за файлом."
            ])
        }
        followsFile = true
        sourceEditors.forEach { $0.isEditable = false }
        document.checkForDiskChanges()
        revealSearchMatch(NSRange(location: lines.length, length: 0))
        updateSourceStatus()
    }

    func selectNextOccurrence() { selectOccurrences(all: false, matchCase: true, wholeWord: false) }

    func selectOccurrences(all: Bool, matchCase: Bool, wholeWord: Bool, skip: Bool = false) {
        let selection = editor.selectedRange()
        let existing = editor.selectedRanges.map(\.rangeValue)
        let inOrder = occurrenceOrder.sorted { $0.location < $1.location } == existing ? occurrenceOrder : existing
        let text = editor.string as NSString
        let word = inOrder.last.flatMap { $0.length > 0 ? $0 : nil } ?? editor.selectionRange(
            forProposedRange: selection, granularity: .selectByWord
        )
        guard word.length > 0, NSMaxRange(word) <= text.length else { NSSound.beep(); return }
        let query = text.substring(with: word)
        guard selection.length > 0 || query.rangeOfCharacter(from: .alphanumerics.union(CharacterSet(charactersIn: "_"))) != nil else {
            NSSound.beep()
            return
        }
        let escaped = NSRegularExpression.escapedPattern(for: query)
        let pattern = wholeWord ? "(?<!\\w)" + escaped + "(?!\\w)" : escaped
        guard let regex = try? NSRegularExpression(pattern: pattern, options: matchCase ? [] : .caseInsensitive) else { return }
        let limit = 4096
        if all {
            var results: [NSRange] = []
            regex.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { match, _, stop in
                if let match { results.append(match.range) }
                if results.count > limit { stop.pointee = true }
            }
            guard !results.isEmpty, results.count <= limit else { NSSound.beep(); return }
            setOccurrenceSelection(results, reveal: word)
            return
        }
        if selection.length == 0 && existing.count == 1 {
            setOccurrenceSelection([word], reveal: word)
            return
        }
        guard inOrder.count < limit else { NSSound.beep(); return }
        let end = NSMaxRange(word)
        let regions = [NSRange(location: end, length: text.length - end), NSRange(location: 0, length: end)]
        for bounds in regions where bounds.length > 0 {
            var result: NSRange?
            regex.enumerateMatches(in: text as String, options: [.withTransparentBounds], range: bounds) { match, _, stop in
                guard let range = match?.range, !inOrder.contains(where: { NSIntersectionRange($0, range).length > 0 }) else {
                    return
                }
                result = range
                stop.pointee = true
            }
            if let result {
                setOccurrenceSelection((skip ? Array(inOrder.dropLast()) : inOrder) + [result], reveal: result)
                return
            }
        }
        NSSound.beep()
    }

    var hasMultipleSelections: Bool { editor.selectedRanges.count > 1 }

    func undoOccurrenceSelection() {
        let existing = editor.selectedRanges.map(\.rangeValue)
        guard existing.count > 1 else { return }
        let ordered = occurrenceOrder.sorted { $0.location < $1.location } == existing ? occurrenceOrder : existing
        let remaining = Array(ordered.dropLast())
        setOccurrenceSelection(remaining, reveal: remaining[remaining.count - 1])
    }

    private func setOccurrenceSelection(_ ranges: [NSRange], reveal: NSRange) {
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        view.window?.makeFirstResponder(editor)
        occurrenceOrder = ranges
        editor.selectedRanges = ranges.sorted { $0.location < $1.location }.map { NSValue(range: $0) }
        editor.scrollRangeToVisible(reveal)
    }


    private func markSearchResultLines(_ offsets: [Int]) -> Int {
        let found = Set(offsets.map { lines.starts[lines.line(containing: $0)] })
        if !found.isSubset(of: bookmarks) {
            bookmarkRevision &+= 1
            bookmarks.formUnion(found)
        }
        refreshSourceGutter()
        updateSourceStatus()
        return found.count
    }

    func toggleLineBookmark() {
        let offset = lines.starts[lines.line(containing: editor.selectedRange().location)]
        bookmarkRevision &+= 1
        if bookmarks.remove(offset) == nil { bookmarks.insert(offset) }
        refreshSourceGutter()
        updateSourceStatus()
    }

    func jumpToBookmark(backward: Bool = false) {
        let line = lines.line(containing: editor.selectedRange().location)
        let marked = Set(bookmarks.map { lines.line(containing: $0) }).sorted()
        let next = backward ? (marked.last { $0 < line } ?? marked.last) : (marked.first { $0 > line } ?? marked.first)
        guard let next else { NSSound.beep(); return }
        revealSearchMatch(NSRange(location: lines.starts[next], length: 0))
    }

    func clearBookmarks() {
        if !bookmarks.isEmpty { bookmarkRevision &+= 1 }
        bookmarks.removeAll()
        refreshSourceGutter()
        updateSourceStatus()
    }

    func editBookmarkedLines(_ command: BookmarkLines) {
        if command == .invert {
            bookmarkRevision &+= 1
            bookmarks = Set(lines.starts).subtracting(bookmarks)
            refreshSourceGutter()
            updateSourceStatus()
            return
        }
        let source = editor.string as NSString
        let index = lines
        guard hasBookmarks, command == .copy || editor.isEditable else { return }
        let pasteboard = NSPasteboard.general
        if command == .copy || command == .cut {
            let selected = index.starts.indices.filter { bookmarks.contains(index.starts[$0]) }
            let ending = selected.lazy.map { SourceLine($0, in: index, source: source).ending }.first { !$0.isEmpty }
                ?? (index.ending == "CRLF" ? "\\r\\n" : index.ending == "CR" ? "\\r" : "\\n")
            let copied = selected.map { SourceLine($0, in: index, source: source).content }.joined(separator: ending)
            pasteboard.clearContents()
            guard pasteboard.setString(copied, forType: .string), command != .copy else { return }
        }
        let clip = command == .paste ? pasteboard.string(forType: .string) : nil
        if command == .paste && clip == nil { return }

        var offsets = Set<Int>()
        var output = ""
        var offset = 0
        for number in index.starts.indices {
            let line = SourceLine(number, in: index, source: source)
            let marked = bookmarks.contains(line.range.location)
            if command == .removeUnmarked && !marked { continue }
            if (command == .cut || command == .removeMarked) && marked { continue }
            if marked { offsets.insert(offset) }
            let part = (marked ? clip ?? line.content : line.content) + line.ending
            output += part
            offset += part.utf16.count
        }

        if applyLineEdit(LineCommand.Edit(range: NSRange(location: 0, length: source.length), text: output,
                                         selection: NSRange(location: editor.selectedRange().location, length: 0)),
                         preserveBookmarks: false) {
            bookmarks = offsets
            latestBookmarkEdit?.after = bookmarks
            refreshSourceGutter()
            updateSourceStatus()
        }
    }

    func selectInsideBrackets() {
        let selection = editor.selectedRange()
        let caret = selection.location
        guard let brackets else { NSSound.beep(); return }
        let enclosing = brackets.pairs.lazy.filter {
            $0.key < $0.value && $0.key < caret && $0.value >= NSMaxRange(selection)
        }.max { $0.key < $1.key }
        let neighbor = brackets.pairs[caret].map { (key: min(caret, $0), value: max(caret, $0)) }
        guard let pair = neighbor ?? enclosing else { NSSound.beep(); return }
        revealSearchMatch(NSRange(location: pair.key + 1, length: pair.value - pair.key - 1))
    }

    func insertDateTime(long: Bool) {
        let formatter = DateFormatter()
        formatter.dateStyle = long ? .long : .short
        formatter.timeStyle = long ? .medium : .short
        insertDateTime(formatter)
    }

    func insertCustomDateTime() {
        guard editor.isEditable, let window = view.window, window.attachedSheet == nil else { return }
        let field = NSTextField(string: UserDefaults.standard.string(forKey: "CustomDateTimeFormat") ?? "yyyy-MM-dd HH:mm")
        field.frame.size = NSSize(width: 285, height: 24)
        field.setAccessibilityLabel("Формат даты и времени")
        let alert = NSAlert()
        alert.messageText = "Формат даты и времени"
        alert.informativeText = "Например, yyyy-MM-dd HH:mm или dd.MM.yyyy."
        alert.accessoryView = field
        alert.addButton(withTitle: "Вставить")
        alert.addButton(withTitle: "Отмена")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self, !field.stringValue.isEmpty else { return }
            let formatter = DateFormatter()
            formatter.dateFormat = field.stringValue
            UserDefaults.standard.set(field.stringValue, forKey: "CustomDateTimeFormat")
            self.insertDateTime(formatter)
        }
    }

    private func insertDateTime(_ formatter: DateFormatter) {
        let range = editor.selectedRange()
        let value = formatter.string(from: Date())
        guard !value.isEmpty else { NSSound.beep(); return }
        applyLineEdit(LineCommand.Edit(range: range, text: value,
                                       selection: NSRange(location: range.location + value.utf16.count, length: 0)))
    }

    func jumpToBracket() {
        let caret = editor.selectedRange().location
        guard let brackets, let partner = brackets.pairs[caret] ?? brackets.pairs[caret - 1] else {
            NSSound.beep()
            return
        }
        revealSearchMatch(NSRange(location: partner, length: 0))
    }

    func toggleMacroRecording() {
        if !recordingMacro { macro.start(at: editor.selectedRange().location) }
        recordingMacro.toggle()
        updateSourceStatus()
    }

    func replayMacro(_ saved: EditorMacro? = nil, repetitions: Int = 1) {
        guard !recordingMacro, let playback = saved ?? recordedMacro,
              let (text, caret) = playback.apply(to: editor.string, startingAt: editor.selectedRange().location, repetitions: repetitions),
              applyWorkspaceReplacement(text) else { NSSound.beep(); return }
        revealSearchMatch(NSRange(location: caret, length: 0))
    }

    func isSelectionAnchorSet(column: Bool) -> Bool { selectionAnchor?.column == column }

    @discardableResult
    func cancelSelectionAnchor() -> Bool {
        guard selectionAnchor != nil else { return false }
        selectionAnchor = nil
        updateSourceStatus()
        return true
    }

    func selectBetweenPoints(column: Bool) {
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        let caret = min(editor.selectedRange().location, lines.length)
        guard let anchor = selectionAnchor, anchor.column == column else {
            selectionAnchor = (caret, column)
            view.window?.makeFirstResponder(editor)
            updateSourceStatus()
            return
        }
        if column {
            guard applyColumnSelection(from: anchor.offset, to: caret, allowSingleLine: true) else { return }
        } else {
            editor.setSelectedRange(NSRange(location: min(anchor.offset, caret), length: abs(caret - anchor.offset)))
        }
        selectionAnchor = nil
        updateSourceStatus()
        view.window?.makeFirstResponder(editor)
        editor.scrollRangeToVisible(NSRange(location: caret, length: 0))
    }

    func showDocumentStatistics() {
        guard !computingStatistics, let document, let host = view.window, host.attachedSheet == nil else { return }
        let snapshot = editor.string
        let selections = editor.selectedRanges.map(\.rangeValue)
        let (encoding, bomBytes) = document.summaryEncoding
        let encodingLabel = document.encodingLabel
        let url = document.fileURL
        let title = document.displayName ?? "Без имени"
        computingStatistics = true
        Task { @MainActor [weak self, weak host] in
            guard let self else { return }
            defer { self.computingStatistics = false }
            let (stats, createdAt, modifiedAt) = await Task.detached(priority: .userInitiated) {
                let metrics = DocumentStatistics(text: snapshot, selections: selections, encoding: encoding, bomBytes: bomBytes)
                let dates = try? url?.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                return (metrics, dates?.creationDate, dates?.contentModificationDate)
            }.value
            guard let host, host.isVisible, self.view.window === host, host.attachedSheet == nil,
                  (host as? DocumentWindow)?.focusedEditor === self else { return }
            let byteLabel: (Int?) -> String = { $0.map { "\($0.formatted()) байт" } ?? "не представимо в \(encodingLabel)" }
            var details = ["Строки: \(stats.lineCount.formatted())",
                           "Слова: \(stats.wordCount.formatted())",
                           "Символы без переносов: \(stats.characterCount.formatted())",
                           "Размер текста (\(encodingLabel)): \(byteLabel(stats.byteCount))"]
            if stats.selectedRanges > 0 {
                details.append("Выделено: \(stats.selectedCharacters.formatted()) симв., \(byteLabel(stats.selectedBytes)); диапазонов: \(stats.selectedRanges.formatted())")
            }
            if let url { details.append("Файл: " + url.path) }
            if let created = createdAt {
                details.append("Создан: " + created.formatted(date: .abbreviated, time: .shortened))
            }
            if let modified = modifiedAt {
                details.append("Изменён на диске: " + modified.formatted(date: .abbreviated, time: .shortened))
            }
            let summary = details.joined(separator: "\n")
            let alert = NSAlert()
            alert.messageText = "Сводка: " + title
            alert.informativeText = summary
            alert.addButton(withTitle: "Готово")
            alert.addButton(withTitle: "Скопировать")
            alert.beginSheetModal(for: host) { result in
                guard result == .alertSecondButtonReturn else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(summary, forType: .string)
            }
        }
    }

    func selectColumn() {
        let selection = editor.selectedRange()
        _ = applyColumnSelection(from: selection.location, to: NSMaxRange(selection), allowSingleLine: false)
    }

    private func applyColumnSelection(from start: Int, to end: Int, allowSingleLine: Bool) -> Bool {
        let source = editor.string as NSString
        let width = SourceTabWidth.value
        let from = ColumnSelection.position(at: start, in: lines, source: source, tabWidth: width)
        let to = ColumnSelection.position(at: end, in: lines, source: source, tabWidth: width)
        guard (allowSingleLine || from.row != to.row), abs(to.row - from.row) < ColumnSelection.maximumRows else {
            NSSound.beep()
            return false
        }
        return (editor as? DocumentEditor)?.selectRectangle(from: from, to: to, lines: lines) == true
    }

    func showColumnEditor() {
        guard editor.isEditable, let window = view.window, window.attachedSheet == nil else { return }
        let selections = editor.selectedRanges.map(\.rangeValue)
        let selection = editor.selectedRange()
        let first = lines.line(containing: selection.location)
        let last = selection.length == 0 ? lines.starts.count - 1
            : lines.line(containing: NSMaxRange(selection) - 1)
        let targets = selections.count > 1 ? selections.count : last - first + 1
        let text = NSTextField(string: "")
        let start = NSTextField(string: "1")
        let step = NSTextField(string: "1")
        let repeats = NSTextField(string: "1")
        let base = NSPopUpButton()
        base.addItems(withTitles: ["10", "16", "8", "2"])
        let padding = NSPopUpButton()
        padding.addItems(withTitles: ["Без заполнения", "Нулями", "Пробелами"])

        func row(_ title: String, _ control: NSControl) -> NSStackView {
            let label = NSTextField(labelWithString: title)
            label.widthAnchor.constraint(equalToConstant: 126).isActive = true
            control.setAccessibilityLabel(title)
            control.widthAnchor.constraint(equalToConstant: 180).isActive = true
            let row = NSStackView(views: [label, control])
            row.alignment = .centerY
            return row
        }
        let form = NSStackView(views: [row("Текст", text), row("Начальное число", start), row("Шаг", step),
                                       row("Повтор каждого", repeats), row("Основание", base), row("Заполнение", padding)])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 7
        form.frame.size = form.fittingSize
        let alert = NSAlert()
        alert.messageText = "Редактор столбца"
        alert.informativeText = "Строк или выделений: \(targets). Короткие строки дополняются пробелами."
        alert.accessoryView = form
        alert.addButton(withTitle: "Вставить текст")
        alert.addButton(withTitle: "Вставить числа")
        let cancel = alert.addButton(withTitle: "Отмена")
        cancel.keyEquivalent = "\u{1B}"
        alert.window.initialFirstResponder = text
        let original = editor.string
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.editor.isEditable, self.editor.string.utf8.elementsEqual(original.utf8) else { return }
            if response == .alertFirstButtonReturn {
                let value = text.stringValue
                guard !value.isEmpty, !value.contains(where: \.isNewline) else { NSSound.beep(); return }
                self.insertColumn(Array(repeating: value, count: targets), selection: selection, selections: selections)
            } else if response == .alertSecondButtonReturn {
                guard let initial = Int64(start.stringValue.trimmingCharacters(in: .whitespaces)),
                      let increment = Int64(step.stringValue.trimmingCharacters(in: .whitespaces)),
                      let repeatEach = Int(repeats.stringValue.trimmingCharacters(in: .whitespaces)), repeatEach > 0 else {
                    self.showColumnInputError("Введите целые начальное число и шаг, а также положительное число повторов.")
                    return
                }
                let radix = Int(base.titleOfSelectedItem ?? "") ?? 10
                var values: [String] = []
                for row in 0..<targets {
                    let (delta, deltaOverflow) = increment.multipliedReportingOverflow(by: Int64(row / repeatEach))
                    let (value, overflow) = initial.addingReportingOverflow(delta)
                    guard !deltaOverflow, !overflow else {
                        self.showColumnInputError("Последовательность выходит за диапазон 64-битных целых чисел.")
                        return
                    }
                    values.append(String(value, radix: radix, uppercase: true))
                }
                if padding.indexOfSelectedItem > 0 {
                    let width = values.map(\.count).max() ?? 0
                    let zero = padding.indexOfSelectedItem == 1
                    values = values.map { value in
                        let fill = String(repeating: zero ? "0" : " ", count: width - value.count)
                        return zero && value.hasPrefix("-") ? "-" + fill + String(value.dropFirst()) : fill + value
                    }
                }
                self.insertColumn(values, selection: selection, selections: selections)
            }
        }
    }

    private func showColumnInputError(_ explanation: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Не удалось заполнить столбец"
        alert.informativeText = explanation
        alert.beginSheetModal(for: window)
    }

    private func insertColumn(_ values: [String], selection: NSRange, selections: [NSRange]) {
        let source = editor.string as NSString
        let first = lines.line(containing: selection.location)
        let last = selection.length == 0 ? lines.starts.count - 1
            : lines.line(containing: NSMaxRange(selection) - 1)
        let tabWidth = SourceTabWidth.value
        func advance(_ position: Int, by character: Character) -> Int {
            SourceTabWidth.advance(position, by: character, width: tabWidth)
        }
        let changes: [(NSRange, String)]
        if selections.count > 1 {
            changes = zip(selections.sorted { $0.location < $1.location }, values).map { ($0, $1) }
        } else {
            let prefix = source.substring(with: NSRange(location: lines.starts[first],
                                                         length: selection.location - lines.starts[first]))
            let column = prefix.reduce(0, advance)
            changes = zip(first...last, values).map { number, value in
                let line = SourceLine(number, in: lines, source: source)
                var offset = 0, current = 0
                for character in line.content where current < column {
                    let next = advance(current, by: character)
                    if next > column {
                        let tab = NSRange(location: line.range.location + offset, length: 1)
                        return (tab, String(repeating: " ", count: column - current) + value
                                + String(repeating: " ", count: next - column))
                    }
                    current = next
                    offset += character.utf16.count
                }
                let range = NSRange(location: line.range.location + offset, length: 0)
                return (range, String(repeating: " ", count: column - current) + value)
            }
        }
        guard let firstChange = changes.first, let lastChange = changes.last else { return }
        let start = firstChange.0.location
        let range = NSRange(location: start, length: NSMaxRange(lastChange.0) - start)
        let updated = NSMutableString(string: source.substring(with: range))
        for (replacement, value) in changes.reversed() {
            updated.replaceCharacters(in: NSRange(location: replacement.location - start, length: replacement.length), with: value)
        }
        applyLineEdit(LineCommand.Edit(range: range, text: updated as String,
                                       selection: NSRange(location: start + firstChange.1.utf16.count, length: 0)))
    }


    var hasSourceSelection: Bool { editor.selectedRange().length > 0 }

    func changeSelectionCase(_ mode: SelectionCase) {
        let selection = editor.selectedRange()
        guard editor.isEditable, selection.length > 0 else { return }
        let transformed = mode.apply((editor.string as NSString).substring(with: selection))
        applyLineEdit(LineCommand.Edit(range: selection, text: transformed,
            selection: NSRange(location: selection.location, length: transformed.utf16.count)))
    }

    private var commentSyntax: LineComment.Syntax {
        .forExtension(sourceSyntaxExtension)
    }

    func canComment(_ command: LineComment) -> Bool { editor.isEditable && command.available(for: commentSyntax) }

    func comment(_ command: LineComment) {
        guard canComment(command), let edit = command.edit(editor.string, selection: editor.selectedRange(),
                                                           syntax: commentSyntax) else { NSSound.beep(); return }
        applyLineEdit(edit)
    }

    private var selectionOrSource: NSRange {
        let selection = editor.selectedRange()
        return selection.length > 0 ? selection : NSRange(location: 0, length: editor.string.utf16.count)
    }

    func convertText(_ conversion: TextConversion) throws {
        guard editor.isEditable else { throw CocoaError(.fileWriteNoPermission) }
        let range = selectionOrSource
        guard range.length > 0 else { return }
        let input = (editor.string as NSString).substring(with: range)
        let result = try conversion.apply(to: input)
        applyLineEdit(LineCommand.Edit(range: range, text: result,
                                       selection: NSRange(location: range.location, length: result.utf16.count)))
    }

    func copyDigest(_ algorithm: EditorDigest) {
        let source = (editor.string as NSString).substring(with: selectionOrSource)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(algorithm.text(source), forType: .string)
    }

    func classicPluginSnapshot() throws -> ClassicPlugin.Snapshot {
        guard isSourceEditable else { throw CocoaError(.fileWriteNoPermission) }
        let original = editor.string
        let range = selectionOrSource
        guard range.length > 0 else { throw EditorExtensionError.noSelection }
        guard !hasMultipleSelections else { throw EditorExtensionError.noSelection }
        guard range.length <= ClassicPlugin.maxInput else { throw ClassicPlugin.Failure.tooLarge }
        let input = (original as NSString).substring(with: range)
        guard input.utf8.count <= ClassicPlugin.maxInput else { throw ClassicPlugin.Failure.tooLarge }
        return ClassicPlugin.Snapshot(source: original, range: range, input: input,
                                      isSelection: editor.selectedRange().length > 0)
    }

    func validateClassicPluginSnapshot(_ snapshot: ClassicPlugin.Snapshot) throws {
        guard isSourceEditable, editor.string.utf8.elementsEqual(snapshot.source.utf8) else {
            throw ClassicPlugin.Failure.changed
        }
    }

    func applyClassicPlugin(_ result: String, to snapshot: ClassicPlugin.Snapshot) throws {
        try validateClassicPluginSnapshot(snapshot)
        _ = applyLineEdit(LineCommand.Edit(range: snapshot.range, text: result,
                                           selection: NSRange(location: snapshot.range.location, length: result.utf16.count)))
    }

    func runEditorExtension(_ command: EditorExtension.Command) throws {
        guard editor.isEditable else { throw CocoaError(.fileWriteNoPermission) }
        let original = editor.string as NSString
        let range = command.scope == .selection ? editor.selectedRange() : NSRange(location: 0, length: original.length)
        if command.scope == .selection && range.length == 0 { throw EditorExtensionError.noSelection }
        let transformed = try command.apply(to: original.substring(with: range))
        if original.substring(with: range).utf8.elementsEqual(transformed.utf8) { return }
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        view.window?.makeFirstResponder(editor)
        editor.breakUndoCoalescing()
        editor.insertText(transformed, replacementRange: range)
        editor.breakUndoCoalescing()
        revealSearchMatch(NSRange(location: range.location, length: transformed.utf16.count))
    }

    var isSourceEditable: Bool { editor.isEditable }

    func editLines(_ command: LineCommand) {
        guard editor.isEditable else { return }
        let selection = editor.selectedRange()
        let breaks = command == .split ? visualLineBreaks(in: selection) : []
        guard let change = command.edit(editor.string, selection: selection,
                                        tabWidth: SourceTabWidth.value, softBreaks: breaks) else { return }
        let reorder = command == .moveUp || command == .moveDown || LineCommand.sorting.contains(command)
        applyLineEdit(change, preserveBookmarks: command != .delete, reorderedBy: reorder ? command : nil)
    }

    private func visualLineBreaks(in selection: NSRange) -> [Int] {
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        view.layoutSubtreeIfNeeded()
        guard let manager = editor.layoutManager, let container = editor.textContainer else { return [] }
        let first = lines.line(containing: selection.location)
        let last = lines.line(containing: max(selection.location, NSMaxRange(selection) - 1))
        let end = last + 1 < lines.starts.count ? lines.starts[last + 1] : lines.length
        let chars = NSRange(location: lines.starts[first], length: end - lines.starts[first])
        guard chars.length > 0 else { return [] }
        manager.ensureLayout(forCharacterRange: chars)
        let glyphs = manager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        var offsets: [Int] = []
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, fragmentContainer, range, _ in
            if fragmentContainer === container, range.length > 0 {
                offsets.append(manager.characterIndexForGlyph(at: range.location))
            }
        }
        return offsets
    }

    @discardableResult
    private func applyLineEdit(_ change: LineCommand.Edit, preserveBookmarks: Bool = true,
                               reorderedBy command: LineCommand? = nil) -> Bool {
        guard editor.isEditable else { return false }
        let source = editor.string as NSString
        let before = source.substring(with: change.range)
        let changesText = !before.utf8.elementsEqual(change.text.utf8)
        guard changesText || command != nil else { return false }
        if layout == 0 && !showsSecondEditor { setLayout(2) }
        view.window?.makeFirstResponder(editor)
        let previousLines = lines
        let first = previousLines.line(containing: change.range.location)
        let affectedMarkers: Set<Int> = preserveBookmarks && change.range.length > 0
            ? Set(bookmarks.filter { NSLocationInRange($0, change.range) }.map { previousLines.line(containing: $0) - first })
            : []
        let mapped = command.map {
            LineBookmarks.reorderedRows(affectedMarkers, before: before, after: change.text, command: $0)
        } ?? affectedMarkers
        if changesText {
            editor.breakUndoCoalescing()
            editor.insertText(change.text, replacementRange: change.range)
            editor.breakUndoCoalescing()
        }
        if !affectedMarkers.isEmpty {
            let replacedEnd = change.range.location + change.text.utf16.count
            if command != nil {
                bookmarks = bookmarks.filter { $0 < change.range.location || $0 >= replacedEnd }
            }
            let includesEmptyLastRow = command != nil && replacedEnd == lines.length
                && NSMaxRange(change.range) == previousLines.length
            for old in mapped where lines.starts.indices.contains(first + old)
                && (lines.starts[first + old] < replacedEnd || includesEmptyLastRow && lines.starts[first + old] == replacedEnd) {
                bookmarks.insert(lines.starts[first + old])
            }
            if changesText { latestBookmarkEdit?.after = bookmarks }
            else { bookmarkRevision &+= 1 }
            refreshSourceGutter()
            updateSourceStatus()
        }
        let updated = editor.string as NSString
        func boundary(_ offset: Int) -> Int {
            let position = min(offset, updated.length)
            return position == updated.length ? position : updated.rangeOfComposedCharacterSequence(at: position).location
        }
        let start = boundary(change.selection.location)
        let end = boundary(NSMaxRange(change.selection))
        let selection = NSRange(location: start, length: end - start)
        editor.setSelectedRange(selection)
        editor.scrollRangeToVisible(selection)
        return true
    }

    func showGoToLine() {
        guard let parent = view.window, parent.attachedSheet == nil else { return }
        let location = NSTextField(string: "")
        location.placeholderString = "Строка или строка:столбец"
        location.frame.size = NSSize(width: 235, height: 24)
        let alert = NSAlert()
        alert.messageText = "Перейти к строке"
        alert.accessoryView = location
        alert.addButton(withTitle: "Перейти")
        alert.addButton(withTitle: "Отмена")
        alert.window.initialFirstResponder = location
        alert.beginSheetModal(for: parent) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let parts = location.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
            let column = parts.count == 2 ? Int(parts[1]) : 1
            guard (1...2).contains(parts.count), let line = Int(parts[0]), line > 0,
                  let column, column > 0 else { NSSound.beep(); return }
            let source = self.editor.string as NSString
            let index = LineIndex(self.editor.string)
            guard index.starts.indices.contains(line - 1) else { NSSound.beep(); return }
            let start = index.starts[line - 1]
            let next = index.starts.indices.contains(line) ? index.starts[line] : source.length
            let content = source.substring(with: NSRange(location: start, length: next - start))
            let columnOffset = content.prefix(column - 1).prefix { !$0.isNewline }.utf16.count
            self.revealSourceLocation(start + columnOffset)
        }
    }

    func markTabForComparison() {
        guard let document else { return }
        let comparison = TabComparison.shared
        comparison.prune()
        comparison.add(document)
    }

    @objc private func tabClosed() {
        DispatchQueue.main.async { [weak self] in
            TabComparison.shared.prune()
            self?.refreshTabComparison()
        }
    }

    @objc private func refreshTabComparison() {
        let selection = TabComparison.shared.selection
        let visible = selection.isActive && !compactPresentation
        comparisonBarHeight?.constant = visible ? 30 : 0
        tabComparisonBar.isHidden = !visible
        let tabs = visible ? TabComparison.documents(near: view.window) : []
        tabComparisonBar.update(documents: tabs, selection: selection)
        (view.window as? DocumentWindow)?.refreshComparisonToolbar()
    }

    func compareSelectedDocuments() { compareOpenDocuments(allowImplicitPair: false) }

    func compareOpenDocuments(allowImplicitPair: Bool = true) {
        guard let document, let parent = view.window, parent.attachedSheet == nil else { return }
        let all = TabComparison.documents(near: parent)
        let comparison = TabComparison.shared
        comparison.prune()
        var chosen = comparison.selection.chosen.compactMap { id in
            all.first { ObjectIdentifier($0) == id }
        }
        if allowImplicitPair, chosen.count == 1, chosen[0] !== document {
            chosen.append(document)
        } else if allowImplicitPair, chosen.count < 2, all.count == 2, let other = all.first(where: { $0 !== document }) {
            chosen = [document, other]
        }
        guard chosen.count >= 2 else {
            if comparison.selection.chosen.isEmpty { comparison.add(document) }
            tabComparisonBar.focusSelection()
            return
        }
        let diff = HistoryWindow(documents: chosen)
        guard let sheet = diff.window else { return }
        comparison.clear()
        historyWindow = diff
        parent.beginSheet(sheet) { [weak self] _ in self?.historyWindow = nil }
    }

    private func makeZoomButton(_ title: String, help: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .inline
        button.controlSize = .small
        button.toolTip = help
        button.setAccessibilityLabel(help)
        return button
    }

    @objc private func lowerPageZoom() { changeZoom(-0.1) }
    @objc private func raisePageZoom() { changeZoom(0.1) }
    @objc private func resetPageZoom() { changeZoom(0) }

    func changeZoom(_ delta: CGFloat) {
        setZoom(delta == 0 ? 1 : zoom + delta)
    }

    // Consume the event before WebKit can apply an independent visual-only pinch.
    func magnify(by delta: CGFloat, at point: NSPoint, in window: NSWindow) -> Bool {
        guard isMarkdownDocument, viewIfLoaded?.window === window else { return false }
        let visibleSources = sourceEditors.filter { text in
            guard let scroll = text.enclosingScrollView else { return false }
            return scroll.isDescendant(of: view) && text.window === window && !text.isHiddenOrHasHiddenAncestor
        }
        let target = visibleSources.first { text in
            guard let clip = text.enclosingScrollView?.contentView else { return false }
            return clip.bounds.contains(clip.convert(point, from: nil))
        }
        let web = previewPane.webView
        let overPreview = web.isDescendant(of: view) && !web.isHiddenOrHasHiddenAncestor
            && web.bounds.contains(web.convert(point, from: nil))
        guard target != nil || overPreview else { return false }

        let factor = min(2, max(0.7, zoom * (1 + delta)))
        guard delta.isFinite, factor != zoom else { return true }
        let anchors = visibleSources.compactMap { text -> (NSTextView, Int, CGFloat)? in
            guard let clip = text.enclosingScrollView?.contentView else { return nil }
            let top = NSPoint(x: clip.bounds.minX + 1, y: clip.bounds.minY + 1)
            let local = text === target ? text.convert(point, from: nil) : text.convert(top, from: clip)
            let index = text.characterIndexForInsertion(at: local)
            guard index != NSNotFound else { return nil }
            let rect = text.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
            return (text, index, rect.midY)
        }
        let wasSynchronizing = synchronizingFromPreview
        synchronizingFromPreview = true
        // Preview pinching shouldn't be pulled back to a source caret by queued work.
        alignmentTask?.cancel()
        setZoom(factor)
        for (text, index, previousY) in anchors {
            guard let scroll = text.enclosingScrollView else { continue }
            let rect = text.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
            let clip = scroll.contentView
            var proposed = clip.bounds
            proposed.origin.y += previousY - rect.midY
            clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
            scroll.reflectScrolledClipView(clip)
        }
        synchronizingFromPreview = wasSynchronizing
        if !overPreview { scheduleAlignment() }
        return true
    }

    private func setZoom(_ level: CGFloat) {
        let factor = min(2, max(0.7, level))
        guard factor != zoom else { return }
        zoom = factor
        zoomStatus.stringValue = "Масштаб \(Int((zoom * 100).rounded())) %"
        zoomMinus.isEnabled = zoom > 0.7
        zoomPlus.isEnabled = zoom < 2
        sourceEditors.forEach { $0.font = .monospacedSystemFont(ofSize: 14 * zoom, weight: .regular) }
        applyTabWidth()
        preview.zoom(to: zoom)
        previewPane.applyReadingLayout()
        scheduleAlignment()
    }

    func setSourceLanguage(_ language: SourceLanguage) {
        guard language != sourceLanguage else { return }
        let previous = sourceSyntaxExtension
        sourceLanguage = language
        if previous != sourceSyntaxExtension { refreshSourceLanguage() }
        else { updateSourceStatus() }
    }

    func refreshSourceLanguage() {
        clearBracketHighlights()
        refreshFoldLayout(folding.updateRegions([:]))
        indexBrackets(in: primaryEditor.string)
        applyHighlighting()
        updateSourceStatus()
    }

    private func configureSourceSpelling(_ text: NSTextView) {
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isGrammarCheckingEnabled = false
        text.isContinuousSpellCheckingEnabled = sourceSpellChecking
        (text as? DocumentEditor)?.onToggleSourceSpelling = { [weak self] in
            guard let self else { return }
            self.setSourceSpellChecking(!self.sourceSpellChecking)
        }
    }

    func setSourceSpellChecking(_ enabled: Bool) {
        sourceSpellChecking = enabled
        sourceEditors.forEach { $0.isContinuousSpellCheckingEnabled = enabled }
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
        for view in sourceEditors { applyHighlighting(in: view) }
    }

    private func applyHighlighting(in view: NSTextView) {
        guard let manager = view.layoutManager else { return }
        let text = view.string
        let whole = NSRange(location: 0, length: (text as NSString).length)
        let foldingManager = manager as? FoldingLayoutManager
        var range = whole
        if largeJSON, let container = view.textContainer {
            let origin = view.textContainerOrigin
            let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
            let offset = glyphs.length > 0 ? manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location : 0
            let start = min(whole.length, max(0, offset - 512))
            range = NSRange(location: start, length: min(32_768, whole.length - start))
            if let previous = foldingManager?.syntaxHighlightRange {
                manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSIntersectionRange(whole, previous))
            }
        } else {
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        }
        foldingManager?.syntaxHighlightRange = range
        guard syntaxHighlightingEnabled else { return }
        let ext = sourceSyntaxExtension
        if ext != "md" {
            guard Self.highlightedExtensions.contains(ext) else { return }
            let json = ["json", "jsonrpc", "json-rpc"].contains(ext)
            let colors = json ? Self.jsonColors : ext == "sql" ? Self.sqlColors : Self.codeColors
            colors.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match else { return }
                let color: NSColor
                if !json, match.range(withName: "comment").location != NSNotFound { color = .secondaryLabelColor }
                else if match.range(withName: "key").location != NSNotFound { color = .systemTeal }
                else if match.range(withName: "string").location != NSNotFound { color = .systemGreen }
                else if match.range(withName: "literal").location != NSNotFound { color = .systemOrange }
                else { color = .systemPurple }
                manager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
            }
            return
        }
        for (regex, color) in Self.markdownColors {
            regex.enumerateMatches(in: text, range: range) { match, _, _ in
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
