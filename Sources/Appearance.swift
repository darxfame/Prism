import AppKit

extension NSWindow {
    @objc func toggleWorkspaceZoom(_ sender: Any?) {
        if let document = self as? DocumentWindow {
            document.toggleWorkAreaSize()
        } else {
            zoom(sender)
        }
    }
}

final class DocumentWindow: NSWindow, NSToolbarDelegate, NSDraggingDestination {
    static var redButtonQuits: Bool { !UserDefaults.standard.bool(forKey: "RedButtonClosesTab") }
    var prismTabs: PrismWindowTabs?
    weak var rightWorkspace: WorkspaceSplit?
    var ownEditor: EditorController?
    var splitWorkspace: WorkspaceSplit? { prismTabs?.splitWorkspace }
    var focusedDocumentWindow: DocumentWindow {
        if let split = splitWorkspace, split.rightHasFocus, let right = split.selectedRight { return right }
        return self
    }
    var focusedEditor: EditorController? {
        if let split = splitWorkspace, split.rightHasFocus { return split.selectedRight?.ownEditor }
        return ownEditor
    }
    private(set) var workspaceTabPinned = false
    private(set) var workspaceTabMark: TabMark?

    func setWorkspaceTabPinned(_ value: Bool) {
        guard workspaceTabPinned != value else { return }
        workspaceTabPinned = value
        prismTabs?.reorderByPin()
        rightWorkspace?.reorderRightByPin()
    }

    func setWorkspaceTabMark(_ mark: TabMark?) {
        guard workspaceTabMark != mark else { return }
        workspaceTabMark = mark
        prismTabs?.refresh()
        rightWorkspace?.refreshRight()
    }

    var workspaceTab: PrismTabStrip.Tab {
        let document = windowController?.document as? TextDocument
        let symbol = document?.fileExtension == "sql" ? "cylinder" : document?.isJSON == true ? "curlybraces" : "doc.text"
        return PrismTabStrip.Tab(id: ObjectIdentifier(self), title: title, symbol: symbol,
                               documentEdited: isDocumentEdited, pinned: workspaceTabPinned, mark: workspaceTabMark)
    }
    var workspaceTabs: [NSWindow] { prismTabs?.windows.map { $0 as NSWindow } ?? tabGroup?.windows ?? [self] }

    override var title: String { didSet { prismTabs?.refresh(); rightWorkspace?.refreshRight() } }
    override var isDocumentEdited: Bool { didSet { prismTabs?.refresh(); rightWorkspace?.refreshRight() } }

    @objc func toggleWorkspaceSplit() {
        guard attachedSheet == nil, !isPostIt else { return }
        if let splitWorkspace { splitWorkspace.disable(); return }
        setSearchExpanded(false)
        let wasNative = prismTabs == nil
        if wasNative { PrismWindowTabs.enable(for: self) }
        guard let group = prismTabs else { return }
        let workspace = WorkspaceSplit(primary: group, restoreNativeTabs: wasNative)
        group.splitWorkspace = workspace
        workspace.attach(to: self)
        ownEditor?.focusWorkspaceContent()
        refreshWorkspaceControls()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if let rightWorkspace { rightWorkspace.selectRight(self, sender: sender) }
        else if let prismTabs { prismTabs.select(self, sender: sender) }
        else { super.makeKeyAndOrderFront(sender) }
    }

    func presentPrismWindow(_ sender: Any?) { super.makeKeyAndOrderFront(sender) }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let focused = super.makeFirstResponder(responder)
        if focused, let view = responder as? NSView { splitWorkspace?.focus(view: view) }
        return focused
    }

    override func close() {
        rightWorkspace?.removeRight(self)
        splitWorkspace?.primaryWillClose(self)
        prismTabs?.remove(self)
        super.close()
    }

    func refreshPrismTabs() {
        guard let ownEditor, ownEditor.isViewLoaded else { return }
        let members = isPostIt ? [] : (prismTabs?.windows ?? [])
        ownEditor.updatePrismTabs(members.map(\.workspaceTab), selected: prismTabs?.selected.map(ObjectIdentifier.init))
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
            splitWorkspace?.focus(right: false)
            prismTabs.select(target)
            target.ownEditor?.focusWorkspaceContent()
        }
    }

    func unpinPrismTab(_ id: ObjectIdentifier) {
        guard attachedSheet == nil,
              let target = prismTabs?.windows.first(where: { ObjectIdentifier($0) == id }) else { return }
        target.setWorkspaceTabPinned(false)
    }

    func closePrismTab(_ id: ObjectIdentifier) {
        guard attachedSheet == nil, let prismTabs,
              let target = prismTabs.windows.first(where: { ObjectIdentifier($0) == id }),
              !target.workspaceTabPinned, let delegate = NSApp.delegate as? ApplicationDelegate else { return }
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
        isStandalone && splitWorkspace == nil && !styleMask.contains(.fullScreen) && attachedSheet == nil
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
        if !styleMask.contains(.fullScreen), splitWorkspace == nil { detachPrismTab() }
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
    private static let history = NSToolbarItem.Identifier("ReadWrite.History")
    private static let reload = NSToolbarItem.Identifier("ReadWrite.Reload")
    private static let workspaceSplit = NSToolbarItem.Identifier("ReadWrite.WorkspaceSplit")
    private static let shortcuts = NSToolbarItem.Identifier("ReadWrite.Shortcuts")
    private static let toolbarButtonSide: CGFloat = 24

    private enum ClassicCommand: String, CaseIterable {
        case new, open, save, saveAll, cut, copy, paste, undo, redo, replace, lines, diffAdd, diffCompare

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
            case .diffAdd: return "Добавить файл к сравнению"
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
            case .replace: return "text.magnifyingglass"
            case .lines: return "list.number"
            case .diffAdd: return "plus.square.on.square"
            case .diffCompare: return "arrow.left.arrow.right.square"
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
            case .editor: return [.replace, .lines]
            case .diff: return [.diffAdd, .diffCompare]
            }
        }
    }

    private var classicItems: [NSToolbarItem.Identifier] {
        [ClassicGroup.files.identifier, ClassicGroup.clipboard.identifier, ClassicGroup.history.identifier,
         searchExpanded ? Self.search : Self.find, ClassicGroup.editor.identifier, ClassicGroup.diff.identifier,
         Self.outline, Self.layout, Self.rulers, Self.workspaceSplit, Self.shortcuts]
    }

    private var searchExpanded = false

    private var editor: EditorController? { focusedEditor }

    var showsEditorCommands: Bool { toolbar?.isVisible == true }

    func configureToolbar() {
        registerForDraggedTypes([.fileURL])
        let toolbar = NSToolbar(identifier: "ReadWrite.ClassicToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.sizeMode = .small
        toolbar.allowsDisplayModeCustomization = false
        self.toolbar = toolbar
        toolbar.isVisible = UserDefaults.standard.object(forKey: "ToolbarVisible") as? Bool ?? true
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
        splitWorkspace?.focus(at: sender.draggingLocation)
        makeKeyAndOrderFront(nil)
        if let splitWorkspace, splitWorkspace.rightHasFocus { splitWorkspace.open(files[...]) }
        else { openDroppedFiles(files[...]) }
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
        let markdown = editor?.isMarkdownDocument == true
        for item in toolbar?.items ?? [] {
            switch item.itemIdentifier {
            case Self.outline, Self.rulers:
                let button = item.view as? NSButton
                item.target = editor
                button?.target = editor
                item.menuFormRepresentation?.target = editor
                let visible = item.itemIdentifier == Self.outline ? editor?.showsOutline : editor?.showsRulers
                let active = markdown && visible == true
                button?.state = active ? .on : .off
                button?.showsBorderOnlyWhileMouseInside = !active
                item.isEnabled = markdown
                button?.isEnabled = markdown
                item.menuFormRepresentation?.isEnabled = markdown
            case Self.layout:
                let control = item.view as? NSSegmentedControl
                control?.target = editor
                item.menuFormRepresentation?.submenu?.items.forEach { $0.target = editor }
                control?.selectedSegment = markdown ? (editor?.layout ?? 1) : 1
                for index in EditorController.layoutNames.indices {
                    control?.setEnabled(markdown || index == 1, forSegment: index)
                    let option = item.menuFormRepresentation?.submenu?.items.first { $0.tag == index }
                    option?.isEnabled = markdown || index == 1
                    option?.state = index == control?.selectedSegment ? .on : .off
                }
            case Self.history, Self.reload, Self.find:
                item.target = editor
                (item.view as? NSButton)?.target = editor
                item.menuFormRepresentation?.target = editor
                let available = item.itemIdentifier == Self.reload ? editor?.hasFileOnDisk == true : editor != nil
                item.isEnabled = available
                (item.view as? NSButton)?.isEnabled = available
                item.menuFormRepresentation?.isEnabled = available
            case Self.search:
                if let search = editor?.search, let control = item as? NSSearchToolbarItem, control.searchField !== search {
                    control.searchField = search
                }
            case Self.workspaceSplit:
                let button = item.view as? NSButton
                button?.state = splitWorkspace != nil ? .on : .off
                button?.showsBorderOnlyWhileMouseInside = splitWorkspace == nil
                item.isEnabled = !isPostIt
                button?.isEnabled = !isPostIt
            default:
                break
            }
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ClassicGroup.allCases.map(\.identifier)
            + [.flexibleSpace, Self.layout, Self.find, Self.search, Self.outline, Self.rulers, Self.history, Self.shortcuts,
               Self.appearance, Self.reload, Self.workspaceSplit]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        classicItems + [.flexibleSpace, Self.reload, Self.history, Self.appearance]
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
        case Self.workspaceSplit:
            item.label = "Разделить рабочую область"
            item.toolTip = "Разделить рабочую область между двумя разными файлами"
            item.target = self
            item.action = #selector(workspaceSplitFromToolbar(_:))
            item.visibilityPriority = .high
            symbol = "rectangle.split.2x1"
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
            search.toolTip = "Поиск (⌘F)"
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
            let alternatives = NSMenu(title: "Режим просмотра")
            alternatives.autoenablesItems = false
            for (index, label) in EditorController.layoutNames.enumerated() {
                let allowed = editor.isMarkdownDocument || index == 1
                control.setWidth(28, forSegment: index)
                control.setToolTip("\(label) (⌘\(index + 1))", forSegment: index)
                control.setEnabled(allowed, forSegment: index)
                let option = alternatives.addItem(withTitle: label, action: #selector(selectLayoutFromToolbar(_:)),
                                                  keyEquivalent: "")
                option.target = self
                option.tag = index
                option.image = images[index]
                option.isEnabled = allowed
                option.state = index == editor.layout ? .on : .off
            }
            control.selectedSegment = editor.layout
            control.setAccessibilityLabel("Режим просмотра")
            control.sizeToFit()
            item.label = "Режим просмотра"
            item.toolTip = "Режим просмотра (⌘1–⌘4)"
            item.view = control
            let fallback = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
            fallback.submenu = alternatives
            item.menuFormRepresentation = fallback
            return item
        default:
            return nil
        }
        guard let target = item.target, let action = item.action else { return item }
        let button = titleBarButton(item.label, symbol: symbol, help: item.toolTip ?? item.label,
                                    target: target, action: action)
        if identifier == Self.reload || identifier == Self.rulers || identifier == Self.outline {
            // Fixed positions, with availability refreshed when the selected document changes.
            item.autovalidates = false
            let available = identifier == Self.reload ? editor?.hasFileOnDisk == true : editor?.isMarkdownDocument == true
            item.isEnabled = available
            button.isEnabled = available
        }
        if identifier == Self.workspaceSplit { button.setButtonType(.pushOnPushOff) }
        if identifier == Self.rulers || identifier == Self.outline {
            button.setButtonType(.pushOnPushOff)
            let active = identifier == Self.outline ? editor?.showsOutline : editor?.showsRulers
            button.state = active == true ? .on : .off
            button.showsBorderOnlyWhileMouseInside = button.state != .on
        }
        item.view = button
        item.paletteLabel = item.label
        let fallback = NSMenuItem(title: item.label, action: action, keyEquivalent: "")
        fallback.target = target
        fallback.toolTip = item.toolTip
        fallback.isEnabled = item.isEnabled
        item.menuFormRepresentation = fallback
        return item
    }

    private func configureClassicGroup(_ item: NSToolbarItem, group: ClassicGroup) {
        let buttonSize = Self.toolbarButtonSide
        let spacing: CGFloat = 2
        let groupWidth = CGFloat(group.commands.count) * (buttonSize + spacing) - spacing
        let groupPadding: CGFloat = group == .diff ? 0 : 4
        let view = NSView(frame: NSRect(x: 0, y: 0, width: groupWidth + groupPadding, height: buttonSize))
        let submenu = NSMenu(title: group.label)
        for (index, command) in group.commands.enumerated() {
            let button = titleBarButton(command.label, symbol: command.symbol, help: command.label,
                                        target: self, action: #selector(runClassicToolbarCommand(_:)))
            button.frame = NSRect(x: CGFloat(index) * (buttonSize + spacing), y: 0, width: buttonSize, height: buttonSize)
            button.identifier = NSUserInterfaceItemIdentifier(command.rawValue)
            if command == .lines {
                button.setButtonType(.pushOnPushOff)
                button.state = editor?.showsLineNumbers == true ? .on : .off
            }
            view.addSubview(button)
            let overflow = NSMenuItem(title: command.label, action: #selector(runClassicToolbarCommand(_:)), keyEquivalent: "")
            overflow.target = self
            overflow.representedObject = command.rawValue
            overflow.image = titleBarImage(command.symbol, title: command.label)
            overflow.toolTip = command.label
            submenu.addItem(overflow)
        }
        let menu = NSMenuItem(title: group.label, action: nil, keyEquivalent: "")
        menu.submenu = submenu
        item.view = view
        item.label = group.label
        item.paletteLabel = group.label
        view.widthAnchor.constraint(equalToConstant: groupWidth + groupPadding).isActive = true
        view.heightAnchor.constraint(equalToConstant: buttonSize).isActive = true
        item.menuFormRepresentation = menu
    }

    @objc private func runClassicToolbarCommand(_ sender: Any) {
        let raw = (sender as? NSButton)?.identifier?.rawValue
            ?? (sender as? NSMenuItem)?.representedObject as? String
        guard let raw, let command = ClassicCommand(rawValue: raw) else { return }
        let documents = NSDocumentController.shared
        switch command {
        case .new: (NSApp.delegate as? ApplicationDelegate)?.newInWorkspace(sender)
        case .open: (NSApp.delegate as? ApplicationDelegate)?.openInWorkspace(sender)
        case .save: (NSApp.delegate as? ApplicationDelegate)?.saveInWorkspace(sender)
        case .saveAll: documents.saveAllDocuments(sender)
        case .replace: editor?.showFindReplace()
        case .lines: editor?.toggleLineNumbers()
        case .diffAdd: editor?.markTabForComparison()
        case .diffCompare: editor?.compareSelectedDocuments()
        case .undo: editor?.sourceUndoManager.undo()
        case .redo: editor?.sourceUndoManager.redo()
        case .cut, .copy, .paste:
            let action = command == .cut ? #selector(NSText.cut(_:))
                : command == .copy ? #selector(NSText.copy(_:)) : #selector(NSText.paste(_:))
            NSApp.sendAction(action, to: nil, from: sender)
        }
        refreshLineNumbersToolbar()
    }

    func refreshLineNumbersToolbar() {
        let item = toolbar?.items.first { $0.itemIdentifier == ClassicGroup.editor.identifier }
        let id = ClassicCommand.lines.rawValue
        let state: NSControl.StateValue = editor?.showsLineNumbers == true ? .on : .off
        let buttons = item?.view?.subviews.compactMap { $0 as? NSButton } ?? []
        buttons.first { $0.identifier?.rawValue == id }?.state = state
        let options = item?.menuFormRepresentation?.submenu?.items ?? []
        options.first { ($0.representedObject as? String) == id }?.state = state
    }

    func refreshComparisonToolbar() {
        guard let item = toolbar?.items.first(where: { $0.itemIdentifier == ClassicGroup.diff.identifier }) else { return }
        let selection = TabComparison.shared.selection.chosen
        let count = selection.count
        let limit = ComparisonSelection.maximum
        let added = editor?.textDocument.map { selection.contains(ObjectIdentifier($0)) } ?? false
        let tips: [ClassicCommand: String] = [
            .diffAdd: added ? "Файл уже выбран (\(count)/\(limit))"
                : count == limit ? "Уберите один файл из сравнения, чтобы добавить новый"
                : "Добавить файл к сравнению (\(count)/\(limit))",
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
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular, scale: .medium)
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
        button.frame.size = NSSize(width: Self.toolbarButtonSide, height: Self.toolbarButtonSide)
        return button
    }

    @objc private func workspaceSplitFromToolbar(_ sender: Any?) { toggleWorkspaceSplit() }

    @objc private func selectLayoutFromToolbar(_ sender: NSMenuItem) {
        editor?.setLayout(sender.tag)
        refreshWorkspaceControls()
    }

    func setCommandsVisible(_ visible: Bool) { toolbar?.isVisible = visible }

    func setSearchExpanded(_ active: Bool) {
        guard let toolbar, active != searchExpanded else { return }
        let previous = searchExpanded ? Self.search : Self.find
        searchExpanded = active
        guard let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == previous }) else { return }
        toolbar.removeItem(at: index)
        toolbar.insertItem(withItemIdentifier: active ? Self.search : Self.find, at: index)
        if active {
            (toolbar.items[index] as? NSSearchToolbarItem)?.beginSearchInteraction()
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if attachedSheet == nil {
            if event.type == .magnify {
                let point = event.locationInWindow
                if ownEditor?.magnify(by: event.magnification, at: point, in: self) == true
                    || splitWorkspace?.selectedRight?.ownEditor?.magnify(by: event.magnification, at: point, in: self) == true {
                    return
                }
            }
            if event.type == .leftMouseDown { splitWorkspace?.focus(at: event.locationInWindow) }
            if let splitWorkspace, splitWorkspace.rightHasFocus, event.type == .keyDown, event.keyCode == 48,
               event.modifierFlags.intersection([.control, .command, .option]) == .control {
                splitWorkspace.cycleRight(previous: event.modifierFlags.contains(.shift))
                return
            }
            if let prismTabs, event.type == .keyDown, event.keyCode == 48,
               event.modifierFlags.intersection([.control, .command, .option]) == .control {
                prismTabs.cycle(from: self, previous: event.modifierFlags.contains(.shift))
                return
            }
            if event.type == .keyDown, event.keyCode == 53, focusedEditor?.cancelSelectionAnchor() == true { return }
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
    weak var contextCommandOwner: EditorController?

    override func menu(for event: NSEvent) -> NSMenu? {
        let native = super.menu(for: event)
        guard let app = NSApp.delegate as? ApplicationDelegate else { return native }
        return app.sourceContextMenu(native, for: self)
    }

    @objc func runSourceMenuCommand(_ item: NSMenuItem) {
        guard let original = item.representedObject as? NSMenuItem else { return }
        (NSApp.delegate as? ApplicationDelegate)?.runContextCommand(original, from: self)
    }

    var onSourceClick: (() -> Void)?
    var onToggleSourceSpelling: (() -> Void)?

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        if let onToggleSourceSpelling { onToggleSourceSpelling() }
        else { super.toggleContinuousSpellChecking(sender) }
    }

    var sourceLineIsHidden: ((Int) -> Bool)?
    var sourceLineIndex: (() -> LineIndex)?
    var sourceIndentLanguage: (() -> String)?
    private var rectangle: (anchor: ColumnSelection.Position, head: ColumnSelection.Position, lines: LineIndex)?
    private var columnAnchor: ColumnSelection.Position?
    private var columnLines: LineIndex?
    private var columnSegments: [ColumnSelection.Segment] = []
    private var nativeColumnRanges: [NSValue] = []

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.option, .shift, .control, .command])
        if modifiers == [.command, .option, .shift], !hasMarkedText(),
           let key = event.charactersIgnoringModifiers?.unicodeScalars.first {
            switch Int(key.value) {
            case NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey,
                 NSHomeFunctionKey, NSEndFunctionKey, NSPageUpFunctionKey, NSPageDownFunctionKey:
                extendRectangle(towards: Int(key.value))
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    private func extendRectangle(towards key: Int) {
        validateColumnSelection()
        let lines = rectangle?.lines ?? sourceLineIndex?() ?? LineIndex(string)
        let source = string as NSString
        let tabWidth = SourceTabWidth.value
        let anchor = rectangle?.anchor ?? ColumnSelection.position(at: selectedRange().location, in: lines,
                                                                   source: source, tabWidth: tabWidth)
        var head = rectangle?.head ?? anchor
        switch key {
        case NSUpArrowFunctionKey, NSDownArrowFunctionKey, NSPageUpFunctionKey, NSPageDownFunctionKey:
            let step = (key == NSUpArrowFunctionKey || key == NSPageUpFunctionKey) ? -1 : 1
            var count = 1
            if (key == NSPageUpFunctionKey || key == NSPageDownFunctionKey), let layoutManager, let font {
                let viewport = enclosingScrollView?.contentView.bounds.height ?? bounds.height
                let rows = viewport / max(1, layoutManager.defaultLineHeight(for: font))
                if rows.isFinite {
                    count = max(1, Int(min(CGFloat(ColumnSelection.maximumRows), rows)) - 1)
                }
            }
            var row = head.row + step
            while count > 0, lines.starts.indices.contains(row), abs(row - anchor.row) < ColumnSelection.maximumRows {
                if sourceLineIsHidden?(lines.starts[row]) != true {
                    head.row = row
                    count -= 1
                }
                row += step
            }
            guard head.row != (rectangle?.head ?? anchor).row else { return }
        case NSHomeFunctionKey:
            head.column = 0
        case NSEndFunctionKey:
            let row = SourceLine(head.row, in: lines, source: source)
            head.column = row.content.reduce(0) { SourceTabWidth.advance($0, by: $1, width: tabWidth) }
        case NSLeftArrowFunctionKey:
            head.column = max(0, head.column - 1)
        case NSRightArrowFunctionKey:
            head.column = min(max(anchor.column + 8192, head.column), head.column + 1)
        default: return
        }
        if selectRectangle(from: anchor, to: head, lines: lines) {
            let edge = head.row < anchor.row ? columnSegments.first : columnSegments.last
            if let edge {
                let position = head.column < anchor.column ? edge.range.location : NSMaxRange(edge.range)
                scrollRangeToVisible(NSRange(location: position, length: 0))
            }
        }
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable, selectedRanges.count == 1, columnSegments.isEmpty, !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        let selection = selectedRange()
        let lines = sourceLineIndex?() ?? LineIndex(string)
        guard selection.location <= lines.length else { super.insertNewline(sender); return }
        let text = SourceLine.newline(at: selection.location, in: lines, source: string as NSString,
                                      inheritIndent: SourceAutoIndent.enabled,
                                      language: sourceIndentLanguage?() ?? "", tabWidth: SourceTabWidth.value)
        insertText(text, replacementRange: selection)
    }

    override func mouseDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.option, .shift, .control, .command])
        if modifiers == .option, event.clickCount == 1, let window, window.makeFirstResponder(self) {
            let lines = sourceLineIndex?() ?? LineIndex(string)
            columnLines = lines
            let point = convert(event.locationInWindow, from: nil)
            columnAnchor = columnPosition(at: point, lines: lines)
            updateColumnSelection(at: point)
            return
        }
        clearColumnSelection()
        super.mouseDown(with: event)
        onSourceClick?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard columnAnchor != nil else { super.mouseDragged(with: event); return }
        autoscroll(with: event)
        updateColumnSelection(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard columnAnchor != nil else { super.mouseUp(with: event); return }
        updateColumnSelection(at: convert(event.locationInWindow, from: nil))
        columnAnchor = nil
        columnLines = nil
        onSourceClick?()
    }

    private func columnPosition(at point: NSPoint, lines: LineIndex) -> ColumnSelection.Position {
        let source = string as NSString
        let offset = characterIndexForInsertion(at: point)
        var position = ColumnSelection.position(at: offset, in: lines, source: source, tabWidth: SourceTabWidth.value)
        let line = SourceLine(position.row, in: lines, source: source)
        let bodyEnd = line.range.location + line.content.utf16.count
        // At the end of short lines, keep the pointer's horizontal column instead of narrowing the rectangle.
        if offset == bodyEnd, let font, let end = lineEndRect(at: bodyEnd) {
            let cell = (" " as NSString).size(withAttributes: [.font: font]).width
            let x = point.x - textContainerOrigin.x - end.minX
            if cell > 0 { position.column += Int(min(8192, max(0, x / cell).rounded())) }
        }
        return position
    }

    private func updateColumnSelection(at point: NSPoint) {
        guard let anchor = columnAnchor, let lines = columnLines, lines.length == (string as NSString).length else { return }
        let target = columnPosition(at: point, lines: lines)
        selectRectangle(from: anchor, to: target, lines: lines)
    }

    @discardableResult
    func selectRectangle(from anchor: ColumnSelection.Position, to target: ColumnSelection.Position, lines: LineIndex) -> Bool {
        let segments = ColumnSelection.segments(from: anchor, to: target, in: lines, source: string as NSString,
                                                tabWidth: SourceTabWidth.value) { sourceLineIsHidden?($0) != true }
        guard !segments.isEmpty else { return false }
        installColumnSegments(segments)
        rectangle = (anchor, target, lines)
        return true
    }

    private func installColumnSegments(_ segments: [ColumnSelection.Segment]) {
        columnSegments = []
        selectedRanges = segments.map { NSValue(range: $0.range) }
        nativeColumnRanges = selectedRanges
        columnSegments = segments
        needsDisplay = true
    }

    func clearColumnSelection() {
        guard !columnSegments.isEmpty else { return }
        columnSegments.removeAll()
        nativeColumnRanges.removeAll()
        rectangle = nil
        needsDisplay = true
    }

    func validateColumnSelection() {
        if nativeColumnRanges != selectedRanges { clearColumnSelection() }
    }

    override func cancelOperation(_ sender: Any?) {
        if columnSegments.isEmpty { super.cancelOperation(sender) }
        else { clearColumnSelection(); setSelectedRange(selectedRange()) }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let text = (insertString as? String) ?? (insertString as? NSAttributedString)?.string
        if replacementRange.location == NSNotFound, let text, replaceVirtualRectangle(with: text) { return }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    override func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string), replaceVirtualRectangle(with: text) { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string), replaceVirtualRectangle(with: text) { return }
        super.pasteAsPlainText(sender)
    }

    private func replaceVirtualRectangle(with text: String) -> Bool {
        validateColumnSelection()
        let segments = columnSegments
        guard isEditable, !text.isEmpty,
              segments.contains(where: \.hasVirtualPart) || segments.count != nativeColumnRanges.count else { return false }
        guard let values = ColumnSelection.pasteValues(text, count: segments.count) else { NSSound.beep(); return true }
        clearColumnSelection()
        let history = undoManager
        breakUndoCoalescing()
        history?.beginUndoGrouping()
        defer { history?.endUndoGrouping() }
        let changes = zip(segments, values).map { segment, value in
            (segment.range, value.isEmpty ? "" : String(repeating: " ", count: segment.padding) + value)
        }
        for (range, value) in changes.reversed() where !value.isEmpty || range.length > 0 {
            setSelectedRange(range)
            super.insertText(value, replacementRange: range)
            breakUndoCoalescing()
        }
        var delta = 0
        let carets = changes.map { range, value in
            let count = value.utf16.count
            let end = range.location + delta + count
            delta += count - range.length
            return ColumnSelection.Segment(range: NSRange(location: end, length: 0), lineEnd: end,
                                           padding: 0, virtualWidth: 0)
        }
        if carets.last?.range.location ?? 0 <= (string as NSString).length { installColumnSegments(carets) }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard columnSegments.contains(where: \.hasVirtualPart), let font else { return }
        let cell = (" " as NSString).size(withAttributes: [.font: font]).width
        let origin = textContainerOrigin
        for segment in columnSegments where segment.hasVirtualPart {
            guard let rect = lineEndRect(at: segment.lineEnd) else { continue }
            let marker = NSRect(x: origin.x + rect.minX + CGFloat(segment.padding) * cell,
                                y: origin.y + rect.minY, width: max(1, CGFloat(segment.virtualWidth) * cell),
                                height: rect.height)
            if marker.intersects(dirtyRect) {
                NSColor.selectedTextBackgroundColor.withAlphaComponent(segment.virtualWidth == 0 ? 0.9 : 0.55).setFill()
                marker.fill()
            }
        }
    }

    private func lineEndRect(at offset: Int) -> NSRect? {
        guard let manager = layoutManager, let container = textContainer, let font else { return nil }
        let length = (string as NSString).length
        guard offset <= length else { return nil }
        if offset < length {
            let glyph = manager.glyphIndexForCharacter(at: offset)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let end = manager.location(forGlyphAt: glyph)
            return NSRect(x: line.minX + end.x, y: line.minY, width: 0, height: line.height)
        }
        if manager.extraLineFragmentTextContainer === container, manager.extraLineFragmentRect.height > 0 {
            let line = manager.extraLineFragmentRect
            return NSRect(x: line.minX + container.lineFragmentPadding, y: line.minY, width: 0, height: line.height)
        }
        if length > 0 {
            let glyph = manager.glyphIndexForCharacter(at: length - 1)
            let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return NSRect(x: line.maxX - container.lineFragmentPadding, y: line.minY, width: 0, height: line.height)
        }
        return NSRect(x: container.lineFragmentPadding, y: 0, width: 0, height: manager.defaultLineHeight(for: font))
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
