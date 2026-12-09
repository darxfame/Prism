import AppKit

// Two document groups share a window for presentation only. Every tab keeps its own
// NSDocument, window controller, editor, undo manager, and layout.
final class WorkspaceSplit {
    private weak var primary: PrismWindowTabs?
    private weak var primaryWindow: DocumentWindow?
    private var presentation: SplitPresentation?
    private var right: [DocumentWindow] = []
    private(set) weak var selectedRight: DocumentWindow?
    private(set) var rightHasFocus = false
    private var fraction: CGFloat = 0.5
    private(set) var syncVertical = false
    private(set) var syncHorizontal = false
    private var scrollOffset: NSPoint?
    private var scrollBounds: (left: NSRect, right: NSRect)?
    private var synchronizingScroll = false
    private let restoreNativeTabs: Bool
    var host: DocumentWindow? { primaryWindow }
    var rightWindows: [DocumentWindow] { right }

    var dividerFraction: CGFloat { presentation?.fraction ?? fraction }

    init(primary: PrismWindowTabs, restoreNativeTabs: Bool, fraction: CGFloat = 0.5) {
        self.primary = primary
        self.restoreNativeTabs = restoreNativeTabs
        self.fraction = fraction
    }

    private var sourcePair: (left: NSScrollView, right: NSScrollView)? {
        guard presentation != nil, let left = primaryWindow?.ownEditor?.workspaceSource,
              let right = selectedRight?.ownEditor?.workspaceSource else { return nil }
        return (left, right)
    }

    func canSyncScroll(vertical: Bool) -> Bool {
        guard let pair = sourcePair else { return false }
        return vertical || (pair.left.hasHorizontalScroller && pair.right.hasHorizontalScroller)
    }

    func toggleScrollSync(vertical: Bool) {
        guard canSyncScroll(vertical: vertical) else { return }
        if vertical { syncVertical.toggle() } else { syncHorizontal.toggle() }
        resetScrollSync()
    }

    func resetScrollSync() {
        guard let pair = sourcePair else {
            scrollBounds = nil
            scrollOffset = nil
            return
        }
        let left = pair.left.contentView.bounds
        let right = pair.right.contentView.bounds
        scrollBounds = (left, right)
        scrollOffset = NSPoint(x: right.minX - left.minX, y: right.minY - left.minY)
    }

    func sourceDidScroll(_ source: NSScrollView) {
        guard !synchronizingScroll, syncVertical || syncHorizontal, let pair = sourcePair,
              source === pair.left || source === pair.right else { return }
        let left = pair.left.contentView.bounds
        let right = pair.right.contentView.bounds
        guard let previous = scrollBounds, let offset = scrollOffset,
              previous.left.size == left.size, previous.right.size == right.size else {
            resetScrollSync()
            return
        }
        let fromLeft = source === pair.left
        let previousOrigin = (fromLeft ? previous.left : previous.right).origin
        let currentOrigin = (fromLeft ? left : right).origin
        let origin = source.contentView.constrainBoundsRect(source.contentView.bounds).origin
        let target = fromLeft ? pair.right : pair.left
        let direction: CGFloat = fromLeft ? 1 : -1
        var bounds = target.contentView.bounds
        if syncVertical, currentOrigin.y != previousOrigin.y {
            bounds.origin.y = origin.y + direction * offset.y
        }
        if syncHorizontal, pair.left.hasHorizontalScroller, pair.right.hasHorizontalScroller, currentOrigin.x != previousOrigin.x {
            bounds.origin.x = origin.x + direction * offset.x
        }
        let constrained = target.contentView.constrainBoundsRect(bounds).origin
        if constrained != target.contentView.bounds.origin {
            synchronizingScroll = true
            target.contentView.scroll(to: constrained)
            target.reflectScrolledClipView(target.contentView)
            synchronizingScroll = false
        }
        scrollBounds = (pair.left.contentView.bounds, pair.right.contentView.bounds)
    }

    func attach(to window: DocumentWindow) {
        guard primaryWindow !== window || presentation == nil,
              let editor = window.ownEditor else { return }
        if let presentation { fraction = presentation.fraction }
        teardownPresentation()
        let root = SplitPresentation(workspace: self, initialFraction: fraction)
        primaryWindow = window
        presentation = root
        window.contentViewController = root
        root.placeLeft(editor)
        refreshRight()
    }

    private func teardownPresentation() {
        guard let old = presentation else { return }
        restoreRightEditor(from: old)
        if let editor = old.takeLeft() { primaryWindow?.contentViewController = editor }
        presentation = nil
        resetScrollSync()
    }

    func focus(right: Bool) {
        guard rightHasFocus != right else { return }
        rightHasFocus = right
        primaryWindow?.refreshWorkspaceControls()
        primaryWindow?.refreshComparisonToolbar()
        (NSApp.delegate as? ApplicationDelegate)?.refreshWorkspaceFocus()
    }

    func focus(view: NSView) {
        if let side = presentation?.isRight(view: view) { focus(right: side) }
    }

    func focus(at point: NSPoint) {
        if let side = presentation?.isRight(atWindowPoint: point) { focus(right: side) }
    }

    func cycleRight(previous: Bool) {
        guard right.count > 1, let selectedRight, let index = right.firstIndex(where: { $0 === selectedRight }) else { return }
        selectRight(right[(index + right.count + (previous ? -1 : 1)) % right.count])
    }

    func selectRight(_ window: DocumentWindow, sender: Any? = nil, foreground: Bool = true) {
        guard window.rightWorkspace === self, primaryWindow?.attachedSheet == nil else { return }
        selectedRight = window
        refreshRight()
        focus(right: true)
        if foreground {
            if let primaryWindow, !primaryWindow.isKeyWindow { primaryWindow.makeKeyAndOrderFront(sender) }
            window.ownEditor?.focusWorkspaceContent()
        }
        primaryWindow?.refreshWorkspaceControls()
    }

    func refreshRight() {
        guard let presentation else { return }
        presentation.updateRightTabs(right.map(\.workspaceTab), selected: selectedRight.map(ObjectIdentifier.init))
        guard presentation.rightOwner !== selectedRight || presentation.rightEditor == nil else { return }
        defer { resetScrollSync() }
        restoreRightEditor(from: presentation)
        if let window = selectedRight, let editor = window.ownEditor {
            window.contentViewController = nil
            presentation.placeRight(editor, owner: window)
        }
    }

    private func restoreRightEditor(from root: SplitPresentation) {
        let owner = root.rightOwner
        if let editor = root.takeRight() { owner?.contentViewController = editor }
    }

    func addRight(_ window: DocumentWindow, foreground: Bool = true) -> Bool {
        guard let host = primaryWindow, host.attachedSheet == nil, host !== window,
              window.ownEditor != nil, window.attachedSheet == nil, !window.styleMask.contains(.fullScreen) else { return false }
        if window.rightWorkspace === self {
            selectRight(window, foreground: foreground)
            return true
        }
        guard window.rightWorkspace == nil, window.prismTabs?.splitWorkspace == nil || window.prismTabs === primary else { return false }
        if let group = window.prismTabs { group.remove(window) }
        if let group = window.tabGroup, group.windows.count > 1 { group.removeWindow(window) }
        window.tabbingMode = .disallowed
        window.setSearchExpanded(false)
        window.rightWorkspace = self
        right.append(window)
        right = DocumentWindow.pinnedFirst(right)
        if window.isVisible { window.orderOut(nil) }
        selectRight(window, foreground: foreground)
        return true
    }

    func reorderRightByPin() {
        right = DocumentWindow.pinnedFirst(right)
        refreshRight()
    }

    func sortRight(by order: TabSort, ascending: Bool) {
        right = DocumentWindow.sortUnpinned(right, by: order, ascending: ascending)
        refreshRight()
    }

    func canMoveTab(_ window: DocumentWindow) -> Bool {
        guard let host = primaryWindow, let primary, host.attachedSheet == nil,
              window.ownEditor != nil, window.attachedSheet == nil,
              !window.styleMask.contains(.fullScreen) else { return false }
        if window.rightWorkspace === self { return right.contains { $0 === window } }
        guard window.prismTabs === primary else { return false }
        return window !== host || replacementForHost(in: primary, excluding: window) != nil
    }

    private func replacementForHost(in primary: PrismWindowTabs, excluding window: DocumentWindow) -> DocumentWindow? {
        let candidates = primary.windows
        guard let index = candidates.firstIndex(where: { $0 === window }) else { return nil }
        return (Array(candidates.dropFirst(index + 1)) + Array(candidates.prefix(index).reversed())).first {
            $0.ownEditor != nil && $0.attachedSheet == nil && !$0.styleMask.contains(.fullScreen)
        }
    }

    @discardableResult
    func moveTab(_ window: DocumentWindow, foreground: Bool = true) -> Bool {
        guard canMoveTab(window), let primary else { return false }
        if window.rightWorkspace === self {
            focus(right: false)
            removeRight(window)
            primary.insert(window)
            primary.select(window, foreground: foreground)
            if foreground { window.ownEditor?.focusWorkspaceContent() }
            return true
        }
        if window === primaryWindow {
            guard let replacement = replacementForHost(in: primary, excluding: window) else { return false }
            primary.select(replacement, foreground: foreground)
        }
        return addRight(window, foreground: foreground)
    }

    @discardableResult
    func receiveTab(_ id: ObjectIdentifier, before next: ObjectIdentifier?, onRight: Bool, perform: Bool,
                    foreground: Bool = true) -> Bool {
        guard let host = primaryWindow, host.attachedSheet == nil, let primary else { return false }
        let left = primary.windows
        guard let source = (left + right).first(where: { ObjectIdentifier($0) == id }),
              source.attachedSheet == nil,
              let order = PrismWindowTabs.dropping(source, before: next, in: onRight ? right : left) else { return false }
        let transfer = (source.rightWorkspace === self) != onRight
        if transfer, !canMoveTab(source) { return false }
        guard perform else { return true }
        if transfer, !moveTab(source, foreground: foreground) { return false }
        if onRight { right = order; refreshRight() }
        else { primary.applyDroppedOrder(order) }
        return true
    }

    func transferItem(for window: DocumentWindow) -> NSMenuItem {
        let title = window.rightWorkspace === self ? "Перенести вкладку в левую группу" : "Перенести вкладку в правую группу"
        let item = NSMenuItem(title: title, action: #selector(transferTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = window
        item.isEnabled = canMoveTab(window)
        return item
    }

    @objc private func transferTab(_ item: NSMenuItem) {
        if let window = item.representedObject as? DocumentWindow { moveTab(window) }
    }

    func rightTabMenu(_ id: ObjectIdentifier) -> NSMenu? {
        guard let window = right.first(where: { ObjectIdentifier($0) == id }) else { return nil }
        let menu = NSMenu(title: "Вкладка")
        menu.autoenablesItems = false
        menu.addItem(transferItem(for: window))
        menu.addItem(.separator())
        window.appendTabCustomization(to: menu)
        return menu
    }

    func removeRight(_ window: DocumentWindow) {
        guard let index = right.firstIndex(where: { $0 === window }) else { return }
        if presentation?.rightOwner === window, let presentation { restoreRightEditor(from: presentation) }
        right.remove(at: index)
        window.rightWorkspace = nil
        window.tabbingMode = .preferred
        guard selectedRight === window else { refreshRight(); return }
        selectedRight = right.isEmpty ? nil : right[min(index, right.count - 1)]
        refreshRight()
        if rightHasFocus { selectedRight?.ownEditor?.focusWorkspaceContent() }
        primaryWindow?.refreshWorkspaceControls()
    }

    func primaryWillClose(_ window: DocumentWindow) {
        guard primaryWindow === window else { return }
        if let presentation { fraction = presentation.fraction }
        teardownPresentation()
        primaryWindow = nil
        guard primary?.windows.filter({ $0 !== window }).isEmpty != false else { return }
        // The last left document is closing, but the right documents were not closed.
        let remaining = right
        let selected = selectedRight ?? remaining.first
        releaseRightGroup()
        if let selected {
            let frame = window.frame
            DispatchQueue.main.async { [weak selected] in
                guard let selected, NSApp.isRunning,
                      selected.windowController?.document is TextDocument else { return }
                selected.setFrame(frame, display: false)
                for other in remaining where other !== selected && other.windowController?.document is TextDocument {
                    selected.addTabbedWindow(other, ordered: .above)
                }
                selected.makeKeyAndOrderFront(nil)
            }
        }
    }

    func disable() {
        guard let window = primaryWindow, window.attachedSheet == nil, let primary else { return }
        teardownPresentation()
        let remaining = right
        releaseRightGroup()
        for other in remaining { primary.insert(other) }
        primary.splitWorkspace = nil
        if restoreNativeTabs { primary.disable(keeping: window) }
        else { primary.select(window) }
        window.ownEditor?.focusWorkspaceContent()
        window.refreshWorkspaceControls()
        (NSApp.delegate as? ApplicationDelegate)?.refreshWorkspaceFocus()
    }

    private func releaseRightGroup() {
        for window in right {
            window.rightWorkspace = nil
            window.tabbingMode = .preferred
        }
        right.removeAll()
        selectedRight = nil
    }

    func openFiles() {
        guard let host = primaryWindow, host.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.beginSheetModal(for: host) { [weak self] result in
            guard result == .OK else { return }
            DispatchQueue.main.async { self?.open(picker.urls[...]) }
        }
    }

    func open(_ urls: ArraySlice<URL>) {
        guard let host = primaryWindow, let url = urls.first else { return }
        let documents = NSDocumentController.shared
        documents.openDocument(withContentsOf: url, display: false) { [weak self, weak host] document, _, error in
            guard let self, let host, self.primaryWindow === host else {
                document?.showWindows()
                return
            }
            if let document = document as? TextDocument {
                if document.windowControllers.isEmpty { document.makeWindowControllers() }
                guard let window = document.windowControllers.first?.window as? DocumentWindow else { return }
                if !self.addRight(window) {
                    document.showWindows()
                }
            } else if let error {
                host.presentError(error, modalFor: host, delegate: nil, didPresent: nil, contextInfo: nil)
            }
            if error == nil { self.open(urls.dropFirst()) }
        }
    }

    func newDocument() {
        guard let host = primaryWindow else { return }
        do {
            let controller = NSDocumentController.shared
            guard let type = controller.defaultType else { return }
            let document = try controller.makeUntitledDocument(ofType: type)
            controller.addDocument(document)
            document.makeWindowControllers()
            if let window = document.windowControllers.first?.window as? DocumentWindow, addRight(window) { return }
            document.showWindows()
        } catch { host.presentError(error) }
    }

    func rightTabSelected(_ id: ObjectIdentifier, modifiers: NSEvent.ModifierFlags) {
        guard let window = right.first(where: { ObjectIdentifier($0) == id }) else { return }
        if modifiers.contains(.command) || modifiers.contains(.shift),
           let active = (selectedRight ?? primaryWindow)?.windowController?.document as? TextDocument,
           let target = window.windowController?.document as? TextDocument {
            let order = right.compactMap { $0.windowController?.document as? TextDocument }
            TabComparison.shared.select(target, active: active, order: order,
                                        range: modifiers.contains(.shift), extend: modifiers.contains(.command))
        } else {
            selectRight(window)
        }
    }

    func rightTabUnpinned(_ id: ObjectIdentifier) {
        guard primaryWindow?.attachedSheet == nil else { return }
        right.first(where: { ObjectIdentifier($0) == id })?.setWorkspaceTabPinned(false)
    }

    func rightTabClosed(_ id: ObjectIdentifier) {
        guard let window = right.first(where: { ObjectIdentifier($0) == id }),
              !window.workspaceTabPinned, primaryWindow?.attachedSheet == nil else { return }
        selectRight(window)
        (NSApp.delegate as? ApplicationDelegate)?.closeDocument(in: window)
    }

    var movableLeftTabs: [DocumentWindow] { primary?.windows.filter(canMoveTab) ?? [] }
}

private final class SplitPresentation: NSViewController, NSSplitViewDelegate {
    private weak var workspace: WorkspaceSplit?
    private let split = NSSplitView()
    private let left = NSView()
    private let right = WorkspaceBackground()
    private let rightTabs = PrismTabStrip()
    private let rightBody = NSView()
    private var initialFraction: CGFloat?
    private var leftEditor: EditorController?
    private(set) var rightEditor: EditorController?
    private(set) weak var rightOwner: DocumentWindow?
    var fraction: CGFloat {
        initialFraction ?? (split.bounds.width > split.dividerThickness
            ? left.frame.width / (split.bounds.width - split.dividerThickness) : 0.5)
    }

    init(workspace: WorkspaceSplit, initialFraction: CGFloat) {
        self.workspace = workspace
        self.initialFraction = initialFraction
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = split
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        let bar = NSView()
        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "Добавить вкладку справа") ?? NSImage(),
                           target: self, action: #selector(rightMenu(_:)))
        add.bezelStyle = .rounded
        add.toolTip = "Добавить вкладку справа"
        add.setAccessibilityLabel("Добавить вкладку справа")
        let empty = NSButton(title: "Открыть файл справа…", target: self, action: #selector(openRight))
        for (container, children) in [(right, [bar, rightBody]), (bar, [rightTabs, add]), (rightBody, [empty])] {
            for child in children {
                child.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(child)
            }
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: right.topAnchor),
            bar.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: PrismTabStrip.height),
            rightTabs.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            rightTabs.topAnchor.constraint(equalTo: bar.topAnchor),
            rightTabs.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            rightTabs.trailingAnchor.constraint(equalTo: add.leadingAnchor, constant: -4),
            add.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            add.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -7),
            add.widthAnchor.constraint(equalToConstant: 26),
            rightBody.topAnchor.constraint(equalTo: bar.bottomAnchor),
            rightBody.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            rightBody.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            rightBody.bottomAnchor.constraint(equalTo: right.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: rightBody.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: rightBody.centerYAnchor)
        ])
        rightTabs.onSelect = { [weak self] id, modifiers in self?.workspace?.rightTabSelected(id, modifiers: modifiers) }
        rightTabs.onClose = { [weak self] id in self?.workspace?.rightTabClosed(id) }
        rightTabs.onUnpin = { [weak self] id in self?.workspace?.rightTabUnpinned(id) }
        rightTabs.onDrop = { [weak self] id, next, perform in
            self?.workspace?.receiveTab(id, before: next, onRight: true, perform: perform) == true
        }
        rightTabs.onMenu = { [weak self] id in self?.workspace?.rightTabMenu(id) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if let value = initialFraction, split.bounds.width > 10 {
            initialFraction = nil
            let width = split.bounds.width - split.dividerThickness
            let minimum = min(220, split.bounds.width / 3)
            split.setPosition(min(width - minimum, max(minimum, width * value)), ofDividerAt: 0)
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt _: Int) -> CGFloat {
        proposed + min(220, splitView.bounds.width / 3)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt _: Int) -> CGFloat {
        proposed - min(220, splitView.bounds.width / 3)
    }

    func isRight(view: NSView) -> Bool? {
        if view.isDescendant(of: right) { return true }
        if view.isDescendant(of: left) { return false }
        return nil
    }

    func isRight(atWindowPoint point: NSPoint) -> Bool? {
        let local = split.convert(point, from: nil)
        if right.frame.contains(local) { return true }
        if left.frame.contains(local) { return false }
        return nil
    }

    func updateRightTabs(_ tabs: [PrismTabStrip.Tab], selected: ObjectIdentifier?) {
        _ = view
        rightTabs.update(tabs: tabs, selected: selected)
    }

    func placeLeft(_ editor: EditorController) {
        _ = view
        leftEditor = editor
        place(editor, in: left)
    }

    func takeLeft() -> EditorController? {
        let previous = leftEditor
        leftEditor = nil
        return detach(previous)
    }

    func placeRight(_ editor: EditorController, owner: DocumentWindow) {
        rightEditor = editor
        rightOwner = owner
        place(editor, in: rightBody)
    }

    func takeRight() -> EditorController? {
        let previous = rightEditor
        rightEditor = nil
        rightOwner = nil
        return detach(previous)
    }

    private func place(_ editor: EditorController, in container: NSView) {
        addChild(editor)
        let content = editor.view
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    private func detach(_ editor: EditorController?) -> EditorController? {
        guard let editor else { return nil }
        editor.view.removeFromSuperview()
        editor.view.translatesAutoresizingMaskIntoConstraints = true
        editor.removeFromParent()
        return editor
    }

    @objc private func openRight() { workspace?.openFiles() }
    @objc private func newRight() { workspace?.newDocument() }
    @objc private func moveTabToRight(_ sender: NSMenuItem) {
        if let window = sender.representedObject as? DocumentWindow { workspace?.moveTab(window) }
    }

    @objc private func rightMenu(_ sender: NSButton) {
        let menu = NSMenu(title: "Правая группа")
        for (title, action) in [("Открыть файл…", #selector(openRight)), ("Новый документ", #selector(newRight))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if let workspace, !workspace.movableLeftTabs.isEmpty {
            menu.addItem(.separator())
            let move = NSMenu(title: "Перенести вкладку слева")
            for window in workspace.movableLeftTabs {
                let item = move.addItem(withTitle: window.title, action: #selector(moveTabToRight(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = window
            }
            let item = NSMenuItem(title: move.title, action: nil, keyEquivalent: "")
            item.submenu = move
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
    }
}
