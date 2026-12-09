import AppKit

extension NSWindow {
    func installWindowActions() {
        let button = NSButton(image: NSImage(systemSymbolName: "macwindow", accessibilityDescription: "Управление окном") ?? NSImage(),
                              target: self, action: #selector(showWindowActions(_:)))
        button.bezelStyle = .rounded
        button.showsBorderOnlyWhileMouseInside = true
        button.toolTip = "Управление окном"
        button.setAccessibilityLabel("Управление окном")
        button.setAccessibilityRole(.popUpButton)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 26))
        button.frame = NSRect(x: 3, y: 1, width: 30, height: 24)
        container.addSubview(button)
        accessory.view = container
        addTitlebarAccessoryViewController(accessory)
    }

    @objc fileprivate func showWindowActions(_ sender: NSButton) {
        windowActionsMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
    }

    func windowActionsMenu() -> NSMenu {
        let menu = NSMenu(title: "Управление окном")
        let closeTitle: String
        if self is DocumentWindow {
            closeTitle = DocumentWindow.redButtonQuits ? "Завершить Prism" : "Закрыть вкладку"
        } else {
            closeTitle = "Закрыть окно"
        }
        for (title, action) in [
            ("Свернуть", #selector(miniaturize(_:))),
            ("Развернуть или восстановить", #selector(toggleWorkspaceZoom(_:))),
            (styleMask.contains(.fullScreen) ? "Выйти из полноэкранного режима" : "На весь экран", #selector(toggleFullScreen(_:))),
            (closeTitle, #selector(closeFromWindowActions(_:)))
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            if action == #selector(toggleFullScreen(_:)) { menu.addItem(.separator()) }
        }
        return menu
    }

    @objc func toggleWorkspaceZoom(_ sender: Any?) {
        if let document = self as? DocumentWindow {
            document.toggleWorkAreaSize()
        } else {
            zoom(sender)
        }
    }

    @objc private func closeFromWindowActions(_ sender: Any?) {
        if self is DocumentWindow, DocumentWindow.redButtonQuits, let delegate = NSApp.delegate as? ApplicationDelegate {
            delegate.quitApplication(self)
        } else if let delegate = NSApp.delegate as? ApplicationDelegate,
                  windowController?.document is NSDocument {
            delegate.closeDocument(in: self)
        } else {
            performClose(nil)
        }
    }
}

final class DocumentWindow: NSWindow, NSToolbarDelegate, NSDraggingDestination {
    static var redButtonQuits: Bool { !UserDefaults.standard.bool(forKey: "RedButtonClosesTab") }
    var prismTabs: PrismWindowTabs?
    var workspaceTabs: [NSWindow] { prismTabs?.windows.map { $0 as NSWindow } ?? tabGroup?.windows ?? [self] }

    override var title: String { didSet { prismTabs?.refresh() } }
    override var isDocumentEdited: Bool { didSet { prismTabs?.refresh() } }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if let prismTabs { prismTabs.select(self, sender: sender) }
        else { super.makeKeyAndOrderFront(sender) }
    }

    func presentPrismWindow(_ sender: Any?) { super.makeKeyAndOrderFront(sender) }

    override func close() {
        prismTabs?.remove(self)
        super.close()
    }

    func refreshPrismTabs() {
        guard let editor, editor.isViewLoaded else { return }
        let members = isPostIt ? [] : (prismTabs?.windows ?? [])
        let tabs = members.map { window in
            let document = window.windowController?.document as? TextDocument
            let symbol: String
            if document?.fileExtension == "sql" { symbol = "cylinder" }
            else if document?.isJSON == true { symbol = "curlybraces" }
            else { symbol = "doc.text" }
            return PrismTabStrip.Tab(id: ObjectIdentifier(window), title: window.title,
                                     symbol: symbol, documentEdited: window.isDocumentEdited)
        }
        editor.updatePrismTabs(tabs, selected: prismTabs?.selected.map(ObjectIdentifier.init))
    }

    func selectPrismTab(_ id: ObjectIdentifier, modifiers: NSEvent.ModifierFlags) {
        guard attachedSheet == nil, let prismTabs,
              let target = prismTabs.windows.first(where: { ObjectIdentifier($0) == id }) else { return }
        let extend = modifiers.contains(.command), range = modifiers.contains(.shift)
        if (range || extend), modifiers.intersection([.option, .control]).isEmpty,
           let current = windowController?.document as? TextDocument,
           let document = target.windowController?.document as? TextDocument {
            TabComparison.shared.select(document, active: current, order: TabComparison.documents(near: self),
                                        range: range, extend: extend)
        } else {
            prismTabs.select(target)
        }
    }

    func closePrismTab(_ id: ObjectIdentifier) {
        guard attachedSheet == nil, let prismTabs,
              let target = prismTabs.windows.first(where: { ObjectIdentifier($0) == id }),
              let delegate = NSApp.delegate as? ApplicationDelegate else { return }
        if target.isDocumentEdited { prismTabs.select(target) }
        delegate.closeDocument(in: target)
    }

    func detachPrismTab() {
        guard let group = prismTabs, group.windows.count > 1, attachedSheet == nil else { return }
        let wasSelected = group.selected === self
        group.remove(self, showReplacement: false)
        if wasSelected, let neighbor = group.windows.first {
            neighbor.setFrame(frame, display: false)
            group.select(neighbor)
        }
        let standalone = PrismWindowTabs()
        standalone.insert(self)
        cascadeTopLeft(from: NSPoint(x: frame.minX + 28, y: frame.maxY - 28))
        standalone.select(self)
    }

    private var frameBeforeZoom: NSRect?
    private var pinnedTabbingMode: NSWindow.TabbingMode?
    private var postItPresentation: (level: NSWindow.Level, tabbing: NSWindow.TabbingMode, toolbar: Bool)?
    var isPostIt: Bool { postItPresentation != nil }
    var isStandalone: Bool { workspaceTabs.count == 1 }

    var canToggleFloating: Bool {
        isStandalone && !styleMask.contains(.fullScreen) && attachedSheet == nil
    }

    func toggleAlwaysOnTop() {
        guard canToggleFloating, !isPostIt else { return }
        if let mode = pinnedTabbingMode {
            tabbingMode = mode
            pinnedTabbingMode = nil
            level = .normal
        } else {
            pinnedTabbingMode = tabbingMode
            tabbingMode = .disallowed
            level = .floating
        }
    }

    func togglePostIt() {
        guard canToggleFloating else { return }
        if let presentation = postItPresentation {
            postItPresentation = nil
            level = presentation.level
            tabbingMode = presentation.tabbing
            toolbar?.isVisible = presentation.toolbar
        } else {
            // Keep AppKit's document window and title bar intact, including close and save handling.
            postItPresentation = (level, tabbingMode, toolbar?.isVisible ?? false)
            tabbingMode = .disallowed
            level = .floating
            if searchExpanded { setSearchExpanded(false) }
            toolbar?.isVisible = false
        }
        if prismTabs != nil { tabbingMode = .disallowed }
        editor?.setCompactPresentation(isPostIt)
        refreshPrismTabs()
    }

    override func toggleFullScreen(_ sender: Any?) {
        if !styleMask.contains(.fullScreen) { detachPrismTab() }
        if isPostIt { togglePostIt() }
        if pinnedTabbingMode != nil { toggleAlwaysOnTop() }
        super.toggleFullScreen(sender)
    }
    private static let appearance = NSToolbarItem.Identifier("ReadWrite.Appearance")
    private static let layout = NSToolbarItem.Identifier("ReadWrite.Layout")
    private static let find = NSToolbarItem.Identifier("ReadWrite.Find")
    private static let search = NSToolbarItem.Identifier("ReadWrite.Search")
    private static let rulers = NSToolbarItem.Identifier("ReadWrite.Rulers")
    private static let outline = NSToolbarItem.Identifier("ReadWrite.Outline")
    private static let windowActions = NSToolbarItem.Identifier("ReadWrite.WindowActions")
    private static let history = NSToolbarItem.Identifier("ReadWrite.History")
    private static let reload = NSToolbarItem.Identifier("ReadWrite.Reload")
    private static let sqlHighlighting = NSToolbarItem.Identifier("ReadWrite.SQLHighlighting")
    private static let sqlCompletion = NSToolbarItem.Identifier("ReadWrite.SQLCompletion")
    private static let sqlTrial = NSToolbarItem.Identifier("ReadWrite.SQLTrial")
    private static let shortcuts = NSToolbarItem.Identifier("ReadWrite.Shortcuts")
    private enum ClassicCommand: String, CaseIterable {
        case new, open, save, saveAll, cut, copy, paste, undo, redo, replace, lines, split, diffAdd, diffCompare

        var label: String {
            switch self {
            case .new: return "Новый документ"
            case .open: return "Открыть файл"
            case .save: return "Сохранить"
            case .saveAll: return "Сохранить всё"
            case .cut: return "Вырезать"
            case .copy: return "Копировать"
            case .paste: return "Вставить"
            case .undo: return "Отменить"
            case .redo: return "Повторить"
            case .replace: return "Найти и заменить"
            case .lines: return "Номера строк"
            case .split: return "Две панели исходника"
            case .diffAdd: return "Добавить вкладку к Diff"
            case .diffCompare: return "Сравнить выбранные файлы"
            }
        }

        var symbol: String {
            switch self {
            case .new: return "doc.badge.plus"
            case .open: return "folder"
            case .save: return "square.and.arrow.down"
            case .saveAll: return "square.stack"
            case .cut: return "scissors"
            case .copy: return "doc.on.doc"
            case .paste: return "clipboard"
            case .undo: return "arrow.uturn.backward"
            case .redo: return "arrow.uturn.forward"
            case .replace: return "arrow.left.arrow.right"
            case .lines: return "list.number"
            case .split: return "rectangle.split.2x1"
            case .diffAdd: return "plus.square.on.square"
            case .diffCompare: return "doc.text.magnifyingglass"
            }
        }

    }

    private enum ClassicGroup: String, CaseIterable {
        case files, clipboard, history, editor, diff

        var identifier: NSToolbarItem.Identifier { .init("ReadWrite.ClassicGroup." + rawValue) }

        var label: String {
            switch self {
            case .files: return "Файл"
            case .clipboard: return "Буфер обмена"
            case .history: return "Отмена и повтор"
            case .editor: return "Правка и вид"
            case .diff: return "Сравнение файлов"
            }
        }

        var commands: [ClassicCommand] {
            switch self {
            case .files: return [.new, .open, .save, .saveAll]
            case .clipboard: return [.cut, .copy, .paste]
            case .history: return [.undo, .redo]
            case .editor: return [.replace, .lines, .split]
            case .diff: return [.diffAdd, .diffCompare]
            }
        }
    }

    private var classicItems: [NSToolbarItem.Identifier] {
        [ClassicGroup.files.identifier, ClassicGroup.clipboard.identifier, ClassicGroup.history.identifier,
         searchExpanded ? Self.search : Self.find, ClassicGroup.editor.identifier, ClassicGroup.diff.identifier]
            + (editor?.isMarkdownDocument == true ? [Self.outline] : [])
    }

    private var commandsVisible = false
    private var searchExpanded = false

    private var editor: EditorController? { contentViewController as? EditorController }
    private var commandItems: [NSToolbarItem.Identifier] {
        if editor?.isMarkdownDocument == true { return [Self.layout, Self.rulers, Self.shortcuts] }
        return [Self.shortcuts]
    }

    var showsEditorCommands: Bool { commandsVisible }

    func configureToolbar() {
        registerForDraggedTypes([.fileURL])
        commandsVisible = editor?.toolbarPinned ?? false
        let toolbar = NSToolbar(identifier: "ReadWrite.ClassicToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.sizeMode = .small
        toolbar.allowsDisplayModeCustomization = false
        self.toolbar = toolbar
        toolbarStyle = .expanded
        titlebarAppearsTransparent = false
        titlebarSeparatorStyle = .line
        refreshWorkspaceControls()
        refreshComparisonToolbar()
    }

    static func draggedFiles(_ info: NSDraggingInfo) -> [URL] {
        guard info.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.draggedFiles(sender).isEmpty ? [] : .copy
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = Self.draggedFiles(sender)
        guard !files.isEmpty else { return false }
        makeKeyAndOrderFront(nil)
        openDroppedFiles(files[...])
        return true
    }

    private func openDroppedFiles(_ files: ArraySlice<URL>) {
        guard let file = files.first else { return }
        let controller = NSDocumentController.shared
        let path = file.standardizedFileURL.resolvingSymlinksInPath()
        if let opened = controller.documents.first(where: { $0.fileURL?.standardizedFileURL.resolvingSymlinksInPath() == path }) {
            opened.showWindows()
            opened.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
            openDroppedFiles(files.dropFirst())
            return
        }
        controller.openDocument(withContentsOf: file, display: true) { [weak self] _, _, error in
            if let error { NSApp.presentError(error) }
            self?.openDroppedFiles(files.dropFirst())
        }
    }

    func refreshWorkspaceControls() {
        let outlineOpen = editor?.showsOutline == true
        let outlineButton = toolbar?.items.first(where: { $0.itemIdentifier == Self.outline })?.view as? NSButton
        outlineButton?.state = outlineOpen ? .on : .off
        outlineButton?.showsBorderOnlyWhileMouseInside = !outlineOpen
        outlineButton?.isEnabled = editor?.isMarkdownDocument == true
        let control = toolbar?.items.first(where: { $0.itemIdentifier == Self.layout })?.view as? NSSegmentedControl
        if let editor { control?.selectedSegment = editor.layout }
        let ruler = toolbar?.items.first(where: { $0.itemIdentifier == Self.rulers })?.view as? NSButton
        let rulersOpen = editor?.showsRulers == true
        ruler?.state = rulersOpen ? .on : .off
        ruler?.showsBorderOnlyWhileMouseInside = !rulersOpen
        let sql = toolbar?.items.first(where: { $0.itemIdentifier == Self.sqlHighlighting })?.view as? NSButton
        sql?.state = editor?.syntaxHighlightingEnabled == true ? .on : .off
        let reload = toolbar?.items.first(where: { $0.itemIdentifier == Self.reload })?.view as? NSButton
        reload?.isEnabled = editor?.hasFileOnDisk == true
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ClassicGroup.allCases.map(\.identifier)
            + [.flexibleSpace, Self.layout, Self.find, Self.search, Self.outline, Self.rulers, Self.history, Self.shortcuts,
               Self.appearance, Self.reload, Self.sqlHighlighting, Self.sqlCompletion, Self.sqlTrial, Self.windowActions]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let sql = editor?.isSQLDocument == true ? [Self.sqlCompletion, Self.sqlTrial, Self.sqlHighlighting] : []
        return classicItems + (commandsVisible ? commandItems : []) + [.flexibleSpace] + sql
            + [Self.reload, Self.history, Self.appearance, Self.windowActions]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        if let group = ClassicGroup.allCases.first(where: { $0.identifier == identifier }) {
            configureClassicGroup(item, group: group)
            return item
        }
        let symbol: String
        switch identifier {
        case Self.windowActions:
            item.label = "Управление окном"
            item.toolTip = "Управление окном"
            item.target = self
            item.action = #selector(showWindowActions(_:))
            symbol = "macwindow"
        case Self.appearance:
            item.label = "Настройки"
            item.toolTip = "Настройки Prism (⌘,)"
            item.target = NSApp.delegate
            item.action = #selector(ApplicationDelegate.openSettings)
            item.visibilityPriority = .high
            symbol = "gearshape"
        case Self.find:
            item.label = "Поиск"
            item.toolTip = "Поиск (⌘F)"
            item.target = editor
            item.action = #selector(EditorController.startFind)
            symbol = "magnifyingglass"
        case Self.outline:
            item.label = "Оглавление"
            item.toolTip = "Оглавление (⌘⇧O)"
            item.target = editor
            item.action = #selector(EditorController.showOutline)
            symbol = "sidebar.left"
        case Self.rulers:
            item.label = "Линейки"
            item.toolTip = "Линейки (⌘⇧U)"
            item.target = editor
            item.action = #selector(EditorController.toggleRulers)
            symbol = "ruler"
        case Self.sqlHighlighting:
            item.label = "Подсветка SQL"
            item.toolTip = "Подсветка SQL (⌘⇧L)"
            item.target = editor
            item.action = #selector(EditorController.toggleHighlighting)
            item.visibilityPriority = .high
            symbol = "paintbrush.pointed"
        case Self.sqlCompletion:
            item.label = "Дополнить SQL"
            item.toolTip = "Дополнить ключевое слово SQL (⌘⇧K)"
            item.target = editor
            item.action = #selector(EditorController.showSQLCompletions)
            item.visibilityPriority = .high
            symbol = "text.badge.plus"
        case Self.sqlTrial:
            item.label = "Пробный запуск SQL"
            item.toolTip = "Пробный запуск в SQLite (⌘⇧R)"
            item.target = editor
            item.action = #selector(EditorController.runSQLTrial)
            item.visibilityPriority = .high
            symbol = "play.circle"
        case Self.reload:
            item.label = "Обновить с диска"
            item.toolTip = "Обновить с диска (⌘⌥R)"
            item.target = editor
            item.action = #selector(EditorController.reloadFile)
            symbol = "arrow.clockwise"
        case Self.history:
            item.label = "История"
            item.toolTip = "История версий (⌘⇧H)"
            item.target = editor
            item.action = #selector(EditorController.showHistory)
            item.visibilityPriority = .high
            symbol = "clock.arrow.circlepath"
        case Self.shortcuts:
            item.label = "Клавиши"
            item.toolTip = "Горячие клавиши (⌘/)"
            item.target = NSApp.delegate
            item.action = #selector(ApplicationDelegate.showShortcuts)
            item.visibilityPriority = .low
            symbol = "keyboard"
        case Self.search:
            let search = NSSearchToolbarItem(itemIdentifier: identifier)
            search.label = "Поиск"
            search.toolTip = "Введите текст для поиска (⌘F)"
            search.preferredWidthForSearchField = 180
            if let editor { search.searchField = editor.search }
            return search
        case Self.layout:
            guard let editor else { return nil }
            let symbols = ["book", "chevron.left.forwardslash.chevron.right", "rectangle.split.2x1", "rectangle.split.1x2"]
            let images = zip(symbols, EditorController.layoutNames).map { titleBarImage($0, title: $1) }
            let control = NSSegmentedControl(
                images: images, trackingMode: .selectOne, target: editor,
                action: #selector(EditorController.selectLayout(_:))
            )
            control.segmentStyle = .rounded
            for (index, label) in EditorController.layoutNames.enumerated() {
                control.setWidth(29, forSegment: index)
                control.setToolTip("\(label) (⌘\(index + 1))", forSegment: index)
            }
            control.selectedSegment = editor.layout
            control.setAccessibilityLabel("Режим просмотра")
            control.sizeToFit()
            item.label = "Режим просмотра"
            item.toolTip = "Режим просмотра (⌘1–⌘4)"
            item.view = control
            return item
        default:
            return nil
        }
        guard let target = item.target, let action = item.action else { return item }
        let button = titleBarButton(item.label, symbol: symbol, help: item.toolTip ?? item.label,
                                    target: target, action: action)
        if identifier == Self.reload { button.isEnabled = editor?.hasFileOnDisk == true }
        if identifier == Self.rulers || identifier == Self.outline {
            button.setButtonType(.pushOnPushOff)
            let active = identifier == Self.outline ? editor?.showsOutline : editor?.showsRulers
            button.state = active == true ? .on : .off
            button.showsBorderOnlyWhileMouseInside = button.state != .on
        }
        if identifier == Self.sqlHighlighting {
            button.setButtonType(.pushOnPushOff)
            button.state = editor?.syntaxHighlightingEnabled == true ? .on : .off
        }
        item.view = button
        item.paletteLabel = item.label
        let fallback = NSMenuItem(title: item.label, action: action, keyEquivalent: "")
        fallback.target = target
        fallback.toolTip = item.toolTip
        if identifier == Self.windowActions {
            button.setAccessibilityRole(.popUpButton)
            fallback.submenu = windowActionsMenu()
            fallback.action = nil
        }
        item.menuFormRepresentation = fallback
        return item
    }

    private func configureClassicGroup(_ item: NSToolbarItem, group: ClassicGroup) {
        let buttonSize: CGFloat = 24
        let spacing: CGFloat = 1
        let groupWidth = CGFloat(group.commands.count) * (buttonSize + spacing) - spacing
        let dividerWidth: CGFloat = group == .diff ? 0 : 6
        let view = NSView(frame: NSRect(x: 0, y: 0, width: groupWidth + dividerWidth, height: buttonSize))
        let submenu = NSMenu(title: group.label)
        for (index, command) in group.commands.enumerated() {
            let button = titleBarButton(command.label, symbol: command.symbol, help: command.label,
                                        target: self, action: #selector(runClassicToolbarCommand(_:)))
            button.frame = NSRect(x: CGFloat(index) * (buttonSize + spacing), y: 0, width: buttonSize, height: buttonSize)
            button.identifier = NSUserInterfaceItemIdentifier(command.rawValue)
            if [.lines, .split].contains(command) {
                button.setButtonType(.pushOnPushOff)
                button.state = (command == .lines ? editor?.showsLineNumbers : editor?.showsSecondEditor) == true ? .on : .off
            }
            view.addSubview(button)
            let overflow = NSMenuItem(title: command.label, action: #selector(runClassicToolbarCommand(_:)), keyEquivalent: "")
            overflow.target = self
            overflow.representedObject = command.rawValue
            overflow.image = titleBarImage(command.symbol, title: command.label)
            overflow.toolTip = command.label
            submenu.addItem(overflow)
        }
        if dividerWidth > 0 {
            let divider = NSBox(frame: NSRect(x: groupWidth + 4, y: 4, width: 1, height: buttonSize - 8))
            divider.boxType = .separator
            view.addSubview(divider)
        }
        let menu = NSMenuItem(title: group.label, action: nil, keyEquivalent: "")
        menu.submenu = submenu
        item.view = view
        item.label = group.label
        item.paletteLabel = group.label
        view.widthAnchor.constraint(equalToConstant: groupWidth + dividerWidth).isActive = true
        view.heightAnchor.constraint(equalToConstant: buttonSize).isActive = true
        item.menuFormRepresentation = menu
    }

    @objc private func runClassicToolbarCommand(_ sender: Any) {
        let raw = (sender as? NSButton)?.identifier?.rawValue
            ?? (sender as? NSMenuItem)?.representedObject as? String
        guard let raw, let command = ClassicCommand(rawValue: raw) else { return }
        let documents = NSDocumentController.shared
        switch command {
        case .new: documents.newDocument(sender)
        case .open: documents.openDocument(sender)
        case .save: (windowController?.document as? NSDocument)?.save(sender)
        case .saveAll: documents.saveAllDocuments(sender)
        case .replace: editor?.showFindReplace()
        case .lines: editor?.toggleLineNumbers()
        case .split: editor?.toggleSecondEditor()
        case .diffAdd: editor?.markTabForComparison()
        case .diffCompare: editor?.compareSelectedDocuments()
        case .undo: undoManager?.undo()
        case .redo: undoManager?.redo()
        case .cut, .copy, .paste:
            let action = command == .cut ? #selector(NSText.cut(_:))
                : command == .copy ? #selector(NSText.copy(_:)) : #selector(NSText.paste(_:))
            NSApp.sendAction(action, to: nil, from: sender)
        }
        refreshClassicToggles()
    }

    func refreshClassicToggles() {
        let item = toolbar?.items.first { $0.itemIdentifier == ClassicGroup.editor.identifier }
        for command in [ClassicCommand.lines, .split] {
            let active = command == .lines ? editor?.showsLineNumbers : editor?.showsSecondEditor
            let buttons = item?.view?.subviews.compactMap { $0 as? NSButton } ?? []
            buttons.first { $0.identifier?.rawValue == command.rawValue }?.state = active == true ? .on : .off
            let options = item?.menuFormRepresentation?.submenu?.items ?? []
            options.first { ($0.representedObject as? String) == command.rawValue }?.state = active == true ? .on : .off
        }
    }

    func refreshComparisonToolbar() {
        guard let item = toolbar?.items.first(where: { $0.itemIdentifier == ClassicGroup.diff.identifier }) else { return }
        let selection = TabComparison.shared.selection.chosen
        let count = selection.count
        let limit = ComparisonSelection.maximum
        let document = windowController?.document as? TextDocument
        let added = document.map { selection.contains(ObjectIdentifier($0)) } ?? false
        let tips: [ClassicCommand: String] = [
            .diffAdd: added ? "Вкладка уже в Diff (\(count)/\(limit))"
                : count == limit ? "В Diff уже \(limit) файлов. Снимите отметку с одного, чтобы добавить новый."
                : "Добавить текущую вкладку к Diff (\(count)/\(limit))",
            .diffCompare: count >= 2 ? "Сравнить выбранные файлы (\(count))"
                : "Сравнить файлы: выберите от 2 до \(limit) вкладок"
        ]
        for (command, tip) in tips {
            let buttons = item.view?.subviews.compactMap { $0 as? NSButton } ?? []
            buttons.first { $0.identifier?.rawValue == command.rawValue }?.toolTip = tip
            item.menuFormRepresentation?.submenu?.items.first { ($0.representedObject as? String) == command.rawValue }?.toolTip = tip
        }
    }

    private func titleBarImage(_ symbol: String, title: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular, scale: .medium)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = true
        return image
    }

    private func titleBarButton(_ title: String, symbol: String, help: String,
                                target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(image: titleBarImage(symbol, title: title), target: target, action: action)
        button.title = ""
        button.alternateTitle = ""
        button.bezelStyle = .rounded
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .labelColor
        button.showsBorderOnlyWhileMouseInside = true
        button.toolTip = help
        button.setAccessibilityLabel(title)
        button.frame.size = NSSize(width: 24, height: 24)
        return button
    }

    func updateToolbarHover(at point: NSPoint) {
        let overHeader = point.x >= 0 && point.x <= frame.width
            && point.y >= contentLayoutRect.maxY - 12 && point.y <= frame.height
        setCommandsVisible(overHeader || editor?.toolbarPinned == true || searchExpanded)
    }

    func setCommandsVisible(_ visible: Bool) {
        guard let toolbar, visible != commandsVisible else { return }
        commandsVisible = visible
        if visible {
            let at = toolbar.items.firstIndex(where: { $0.itemIdentifier == .flexibleSpace }) ?? toolbar.items.count
            for (offset, identifier) in commandItems.enumerated() {
                toolbar.insertItem(withItemIdentifier: identifier, at: at + offset)
            }
        } else {
            for index in toolbar.items.indices.reversed() where commandItems.contains(toolbar.items[index].itemIdentifier) {
                toolbar.removeItem(at: index)
            }
        }
    }

    func setSearchExpanded(_ active: Bool) {
        guard let toolbar, active != searchExpanded else { return }
        let previous = searchExpanded ? Self.search : Self.find
        searchExpanded = active
        guard let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == previous }) else { return }
        toolbar.removeItem(at: index)
        toolbar.insertItem(withItemIdentifier: active ? Self.search : Self.find, at: index)
        if active {
            (toolbar.items[index] as? NSSearchToolbarItem)?.beginSearchInteraction()
        } else {
            updateToolbarHover(at: mouseLocationOutsideOfEventStream)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if attachedSheet == nil {
            if let prismTabs, event.type == .keyDown, event.keyCode == 48,
               event.modifierFlags.intersection([.control, .command, .option]) == .control {
                prismTabs.cycle(from: self, previous: event.modifierFlags.contains(.shift))
                return
            }
            if event.type == .keyDown, event.keyCode == 53, TabComparison.shared.selection.isActive {
                TabComparison.shared.clear()
                return
            }
            if event.type == .leftMouseDown, selectTabForComparison(event) { return }
            if event.type == .rightMouseDown, let (menu, tab) = comparisonMenu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: tab)
                return
            }
        }
        if event.type == .mouseMoved { updateToolbarHover(at: event.locationInWindow) }
        if event.type == .leftMouseDown, event.clickCount == 2, isTitleBar(event.locationInWindow),
           !styleMask.contains(.fullScreen) {
            toggleWorkAreaSize()
            return
        }
        super.sendEvent(event)
    }

    private func selectTabForComparison(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags
        let range = modifiers.contains(.shift)
        let extend = modifiers.contains(.command)
        guard range || extend, modifiers.intersection([.control, .option]).isEmpty,
              let active = windowController?.document as? TextDocument,
              let (target, order, _) = comparisonTab(at: event.locationInWindow) else { return false }
        TabComparison.shared.select(target, active: active, order: order, range: range, extend: extend)
        return true
    }

    private func comparisonTab(at point: NSPoint) -> (TextDocument, [TextDocument], NSView?)? {
        guard let group = tabGroup, group.isTabBarVisible, group.windows.count > 1 else { return nil }
        let position = convertPoint(toScreen: point)
        guard let bar = accessibilityChildren()?.compactMap({ $0 as? NSAccessibilityProtocol }).first(where: {
            $0.accessibilityRole() == .tabGroup && $0.accessibilityFrame().contains(position)
        }) else { return nil }
        // AppKit still owns activation, reordering and dragging. Use the public AX tab frames for hit testing.
        let tabs = bar.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityProtocol }
            .filter { $0.accessibilityRole() == .radioButton } ?? []
        let windows = group.windows
        guard tabs.count == windows.count,
              zip(tabs, windows).allSatisfy({ $0.accessibilityTitle() == $1.title }),
              let index = tabs.firstIndex(where: { $0.accessibilityFrame().contains(position) }),
              let target = windows[index].windowController?.document as? TextDocument else { return nil }
        let closeButtonHit = tabs[index].accessibilityChildren()?.compactMap { $0 as? NSAccessibilityProtocol }.contains {
            $0.accessibilityRole() == .button && $0.accessibilityFrame().contains(position)
        } ?? false
        guard !closeButtonHit else { return nil }
        return (target, windows.compactMap { $0.windowController?.document as? TextDocument }, tabs[index] as? NSView)
    }

    func comparisonMenu(for event: NSEvent) -> (NSMenu, NSView)? {
        guard let (document, _, tab) = comparisonTab(at: event.locationInWindow), let tab,
              let original = tab.menu(for: event), let menu = original.copy() as? NSMenu else { return nil }

        menu.addItem(.separator())
        let mark = menu.addItem(withTitle: "Добавить к Diff", action: #selector(markTabFromMenu(_:)), keyEquivalent: "")
        mark.target = self
        mark.representedObject = document
        let baseline = TabComparison.shared.selection.chosen.first.flatMap { id in
            TabComparison.documents(near: self).first { ObjectIdentifier($0) == id }
        } ?? (windowController?.document as? TextDocument)
        if let baseline, baseline !== document {
            let title = baseline.displayName ?? "Без названия"
            let compare = menu.addItem(withTitle: "Сравнить с «\(title)»",
                                       action: #selector(compareTabFromMenu(_:)), keyEquivalent: "")
            compare.target = self
            compare.representedObject = [baseline, document]
        }
        return (menu, tab)
    }

    @objc private func markTabFromMenu(_ item: NSMenuItem) {
        guard let document = item.representedObject as? TextDocument else { return }
        TabComparison.shared.prune()
        TabComparison.shared.add(document)
    }

    @objc private func compareTabFromMenu(_ item: NSMenuItem) {
        guard let pair = item.representedObject as? [TextDocument], pair.count == 2 else { return }
        let comparison = TabComparison.shared
        comparison.begin(with: pair[0])
        comparison.select(pair[1], active: pair[0], order: pair, range: false)
        editor?.compareOpenDocuments()
    }

    func toggleWorkAreaSize() {
        guard !styleMask.contains(.fullScreen), let visibleFrame = screen?.visibleFrame else { return }
        if let previous = frameBeforeZoom {
            frameBeforeZoom = nil
            setFrame(previous, display: true, animate: true)
        } else {
            frameBeforeZoom = frame
            setFrame(visibleFrame, display: true, animate: true)
        }
    }

    private func isTitleBar(_ point: NSPoint) -> Bool {
        let close = standardWindowButton(.closeButton)
        let bottom = close.map { $0.convert($0.bounds, to: nil).minY - 5 } ?? contentLayoutRect.maxY
        guard point.y >= bottom, point.y <= frame.height else { return false }
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let chrome = buttons.compactMap(standardWindowButton)
            + titlebarAccessoryViewControllers.map(\.view)
            + (toolbar?.visibleItems?.compactMap(\.view) ?? [])
        return !chrome.contains {
            $0.convert($0.bounds, to: nil).insetBy(dx: -3, dy: -3).contains(point)
        }
    }
}

final class DocumentEditor: NSTextView {
    var onSourceClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        onSourceClick?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !DocumentWindow.draggedFiles(sender).isEmpty, let window = window as? DocumentWindow {
            return window.draggingEntered(sender)
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !DocumentWindow.draggedFiles(sender).isEmpty, let window = window as? DocumentWindow {
            return window.draggingEntered(sender)
        }
        return super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !DocumentWindow.draggedFiles(sender).isEmpty { return true }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !DocumentWindow.draggedFiles(sender).isEmpty, let window = window as? DocumentWindow {
            return window.performDragOperation(sender)
        }
        return super.performDragOperation(sender)
    }
}

final class WorkspaceBackground: NSView {
    var onPointer: ((NSPoint?) -> Void)?
    var onAppearance: (() -> Void)?
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        pointerArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { onPointer?(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil) }

    override func draw(_ dirtyRect: NSRect) {
        let palette = ThemePalette.current(for: effectiveAppearance)
        NSGradient(starting: palette.start, ending: palette.end)?.draw(in: bounds, angle: -22)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearance?()
    }
}

func editorIcon(_ symbol: String, help: String, target: AnyObject, action: Selector) -> NSButton {
    let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular, scale: .small)
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?
        .withSymbolConfiguration(configuration) ?? NSImage()
    let button = NSButton(image: image, target: target, action: action)
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.toolTip = help
    button.setAccessibilityLabel(help)
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 27).isActive = true
    return button
}
