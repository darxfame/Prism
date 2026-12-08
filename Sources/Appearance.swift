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

    @objc private func showWindowActions(_ sender: NSButton) {
        windowActionsMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
    }

    func windowActionsMenu() -> NSMenu {
        let menu = NSMenu(title: "Управление окном")
        let closeTitle = self is DocumentWindow ? "Завершить Prism" : "Закрыть окно"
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
        if self is DocumentWindow, let delegate = NSApp.delegate as? ApplicationDelegate {
            delegate.quitApplication(self)
        } else {
            close()
        }
    }
}

final class DocumentWindow: NSWindow, NSToolbarDelegate, NSDraggingDestination {
    private var frameBeforeZoom: NSRect?
    private static let appearance = NSToolbarItem.Identifier("ReadWrite.Appearance")
    private static let layout = NSToolbarItem.Identifier("ReadWrite.Layout")
    private static let find = NSToolbarItem.Identifier("ReadWrite.Find")
    private static let search = NSToolbarItem.Identifier("ReadWrite.Search")
    private static let rulers = NSToolbarItem.Identifier("ReadWrite.Rulers")
    private static let history = NSToolbarItem.Identifier("ReadWrite.History")
    private static let reload = NSToolbarItem.Identifier("ReadWrite.Reload")
    private static let sqlHighlighting = NSToolbarItem.Identifier("ReadWrite.SQLHighlighting")
    private static let sqlCompletion = NSToolbarItem.Identifier("ReadWrite.SQLCompletion")
    private static let sqlTrial = NSToolbarItem.Identifier("ReadWrite.SQLTrial")
    private static let shortcuts = NSToolbarItem.Identifier("ReadWrite.Shortcuts")
    private weak var outlineButton: NSButton?
    private var commandsVisible = false
    private var searchExpanded = false

    private var editor: EditorController? { contentViewController as? EditorController }
    private var commandItems: [NSToolbarItem.Identifier] {
        let searchItem = searchExpanded ? Self.search : Self.find
        if editor?.isMarkdownDocument == true { return [Self.layout, searchItem, Self.rulers, Self.shortcuts] }
        return [searchItem, Self.shortcuts]
    }

    var showsEditorCommands: Bool { commandsVisible }

    func configureToolbar() {
        registerForDraggedTypes([.fileURL])
        commandsVisible = editor?.toolbarPinned ?? false
        let toolbar = NSToolbar(identifier: "ReadWrite.WindowToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        self.toolbar = toolbar
        toolbarStyle = .unifiedCompact
        installOutlineButton()
        installWindowActions()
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

    private func installOutlineButton() {
        guard let editor, editor.isMarkdownDocument else { return }
        let button = titleBarButton("Оглавление", symbol: "sidebar.left", help: "Оглавление (⌘⇧O)",
                                    target: editor, action: #selector(EditorController.showOutline))
        button.setButtonType(.pushOnPushOff)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .left
        let size = button.frame.size
        let container = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 12, height: 26))
        button.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 5),
            button.widthAnchor.constraint(equalToConstant: size.width),
            button.heightAnchor.constraint(equalToConstant: size.height)
        ])
        accessory.view = container
        outlineButton = button
        addTitlebarAccessoryViewController(accessory)
        refreshWorkspaceControls()
    }

    func refreshWorkspaceControls() {
        let outlineOpen = editor?.showsOutline == true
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
        [.flexibleSpace, Self.layout, Self.find, Self.search, Self.rulers, Self.history, Self.shortcuts, Self.appearance,
         Self.reload, Self.sqlHighlighting, Self.sqlCompletion, Self.sqlTrial]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let sql = editor?.isSQLDocument == true ? [Self.sqlCompletion, Self.sqlTrial, Self.sqlHighlighting] : []
        return [.flexibleSpace] + (commandsVisible ? commandItems : []) + sql + [Self.reload, Self.history, Self.appearance]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        let symbol: String
        switch identifier {
        case Self.appearance:
            item.label = "Цвета"
            item.toolTip = "Цвета и оформление (⌘,)"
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
            item.view = control
            return item
        default:
            return nil
        }
        guard let target = item.target, let action = item.action else { return item }
        let button = titleBarButton(item.label, symbol: symbol, help: item.toolTip ?? item.label,
                                    target: target, action: action)
        if identifier == Self.reload { button.isEnabled = editor?.hasFileOnDisk == true }
        if identifier == Self.rulers {
            button.setButtonType(.pushOnPushOff)
            button.state = editor?.showsRulers == true ? .on : .off
            button.showsBorderOnlyWhileMouseInside = button.state != .on
        }
        if identifier == Self.sqlHighlighting {
            button.setButtonType(.pushOnPushOff)
            button.state = editor?.syntaxHighlightingEnabled == true ? .on : .off
        }
        item.view = button
        item.paletteLabel = item.label
        return item
    }

    private func titleBarImage(_ symbol: String, title: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium, scale: .medium)
        return NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(config) ?? NSImage()
    }

    private func titleBarButton(_ title: String, symbol: String, help: String,
                                target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(image: titleBarImage(symbol, title: title), target: target, action: action)
        button.title = ""
        button.alternateTitle = ""
        button.bezelStyle = .rounded
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.showsBorderOnlyWhileMouseInside = true
        button.toolTip = help
        button.setAccessibilityLabel(title)
        button.frame.size = NSSize(width: 30, height: 24)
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
            let at = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.history }) ?? toolbar.items.count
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
        if active { setCommandsVisible(true) }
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
        if event.type == .mouseMoved { updateToolbarHover(at: event.locationInWindow) }
        if event.type == .leftMouseDown, event.clickCount == 2, isTitleBar(event.locationInWindow),
           !styleMask.contains(.fullScreen) {
            toggleWorkAreaSize()
            return
        }
        super.sendEvent(event)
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
