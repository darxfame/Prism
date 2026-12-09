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
    private let restoreNativeTabs: Bool
    var host: DocumentWindow? { primaryWindow }

    init(primary: PrismWindowTabs, restoreNativeTabs: Bool) {
        self.primary = primary
        self.restoreNativeTabs = restoreNativeTabs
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
        if window.isVisible { window.orderOut(nil) }
        selectRight(window, foreground: foreground)
        return true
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

    func rightTabClosed(_ id: ObjectIdentifier) {
        guard let window = right.first(where: { ObjectIdentifier($0) == id }), primaryWindow?.attachedSheet == nil else { return }
        selectRight(window)
        (NSApp.delegate as? ApplicationDelegate)?.closeDocument(in: window)
    }

    var movableLeftTabs: [DocumentWindow] { primary?.windows.filter { $0 !== primaryWindow } ?? [] }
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
        split.bounds.width > 0 ? left.frame.width / split.bounds.width : 0.5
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
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if let value = initialFraction, split.bounds.width > 10 {
            initialFraction = nil
            split.setPosition(split.bounds.width * value - split.dividerThickness / 2, ofDividerAt: 0)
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
        if let window = sender.representedObject as? DocumentWindow { _ = workspace?.addRight(window) }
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
