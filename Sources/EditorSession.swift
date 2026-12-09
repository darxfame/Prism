import AppKit

struct EditorSession: Codable {
    struct Tab: Codable {
        let path: String
        let caret: Int
        let scrollY: Double
        var scrollX: Double? = nil
        var layout: Int? = nil
        var editorOnRight: Bool? = nil
        var sourceLanguage: String? = nil
        var spellChecking: Bool? = nil
        var pinned: Bool? = nil
        var tabMark: String? = nil
    }

    struct Split: Codable {
        let rightPaths: [String]
        let selectedRightPath: String?
        let rightHasFocus: Bool
        let fraction: Double
    }

    let name: String
    let tabs: [Tab]
    let selectedPath: String? // Active left tab in a split; active tab in v1.
    var split: Split? = nil

    private static let key = "EditorSavedSessions.v1"

    static func read(from defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: key), data.count < 2 * 1024 * 1024,
              let sessions = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return sessions.filter { $0.valid }.prefix(24).map { $0 }
    }

    func store(in defaults: UserDefaults = .standard) throws {
        guard valid else { throw EditorExtensionError.invalid }
        var sessions = Self.read(from: defaults).filter { $0.name != name }
        sessions.insert(self, at: 0)
        defaults.set(try JSONEncoder().encode(Array(sessions.prefix(24))), forKey: Self.key)
    }

    private var valid: Bool {
        return validSplit && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
            && name.rangeOfCharacter(from: .controlCharacters) == nil
            && (1...80).contains(tabs.count) && Set(tabs.map(\.path)).count == tabs.count
            && tabs.allSatisfy { $0.path.hasPrefix("/") && $0.path.utf8.count < 4096
                && $0.caret >= 0 && $0.scrollY.isFinite && $0.scrollY >= 0
                && ($0.scrollX.map { $0.isFinite && $0 >= 0 } ?? true)
                && ($0.layout.map { (0...3).contains($0) } ?? true) }
            && (selectedPath == nil || tabs.contains { $0.path == selectedPath })
    }
    private var validSplit: Bool {
        guard let split else { return true }
        let right = Set(split.rightPaths)
        return right.count == split.rightPaths.count && right.count < tabs.count
            && right.isSubset(of: Set(tabs.map(\.path)))
            && (selectedPath.map { !right.contains($0) } ?? true)
            && (split.selectedRightPath.map { right.contains($0) } ?? true)
            && (0.0...1.0).contains(split.fraction)
    }

    static func capture(name: String, from window: DocumentWindow) -> Self {
        func capture(_ windows: [NSWindow]) -> [Tab] {
            windows.compactMap { candidate in
                guard let window = candidate as? DocumentWindow,
                      var tab = window.ownEditor?.captureSessionTab() else { return nil }
                tab.pinned = window.workspaceTabPinned ? true : nil
                tab.tabMark = window.workspaceTabMark?.rawValue
                return tab
            }
        }

        let left = capture(window.workspaceTabs)
        let active = window.ownEditor?.captureSessionTab()?.path
        let right = window.splitWorkspace.map { capture($0.rightWindows) } ?? []
        // Use the active workspace only, not the document controller's unrelated windows.
        let tabs = left + right
        guard let workspace = window.splitWorkspace, !left.isEmpty else {
            return Self(name: name, tabs: tabs,
                        selectedPath: left.isEmpty ? workspaceSelectedPath(window) : active)
        }
        let state = Split(rightPaths: right.map(\.path), selectedRightPath: workspaceSelectedPath(window),
                          rightHasFocus: workspace.rightHasFocus, fraction: Double(workspace.dividerFraction))
        return Self(name: name, tabs: tabs, selectedPath: active, split: state)
    }

    private static func workspaceSelectedPath(_ window: DocumentWindow) -> String? {
        window.splitWorkspace?.selectedRight?.ownEditor?.captureSessionTab()?.path
    }

    func restore(using documents: NSDocumentController, foreground: Bool = true,
                 completion: @escaping (_ unavailable: Int, _ alreadyOpen: Int) -> Void) {
        var opened: [String: DocumentWindow] = [:]
        var unavailable = 0
        var alreadyOpen = 0

        func open(_ index: Int) {
            guard tabs.indices.contains(index) else {
                // A manual open may have been queued while another session file was loading.
                opened = opened.filter { _, window in
                    guard !window.isVisible, !window.isMiniaturized, !window.isDocumentEdited, window.attachedSheet == nil,
                          window.prismTabs == nil, window.rightWorkspace == nil,
                          (window.tabGroup?.windows.count ?? 0) <= 1,
                          let document = window.windowController?.document, !document.hasUnautosavedChanges,
                          documents.documents.contains(where: { $0 === document }) else {
                        alreadyOpen += 1
                        return false
                    }
                    return true
                }
                present(opened, foreground: foreground)
                completion(unavailable, alreadyOpen)
                return
            }
            let tab = tabs[index]
            func advance() { DispatchQueue.main.async { open(index + 1) } }
            let url = URL(fileURLWithPath: tab.path)
            if documents.document(for: url) != nil { alreadyOpen += 1; advance(); return }
            guard let type = try? documents.typeForContents(of: url),
                  documents.documentClass(forType: type) == TextDocument.self else {
                unavailable += 1
                advance()
                return
            }
            documents.openDocument(withContentsOf: url, display: false) { document, wasOpen, _ in
                if wasOpen { alreadyOpen += 1 }
                else if let document = document as? TextDocument {
                    if let window = document.prepareSessionWindow() { opened[tab.path] = window }
                    else { unavailable += 1 }
                } else { unavailable += 1 }
                advance()
            }
        }
        guard valid else { completion(tabs.count, 0); return }
        open(0)
    }

    private func present(_ opened: [String: DocumentWindow], foreground: Bool) {
        let rightPaths = Set(split?.rightPaths ?? [])
        let main = tabs.filter { !rightPaths.contains($0.path) }.compactMap { opened[$0.path] }
        let side = split?.rightPaths.compactMap { opened[$0] } ?? []
        let splitState = main.isEmpty ? nil : split
        let left = splitState == nil ? main + side : main
        let selectedLeftPath = main.isEmpty ? split?.selectedRightPath : selectedPath
        guard let active = selectedLeftPath.flatMap({ opened[$0] }) ?? left.first else { return }

        for tab in tabs {
            guard let window = opened[tab.path] else { continue }
            window.setWorkspaceTabPinned(tab.pinned == true)
            window.setWorkspaceTabMark(tab.tabMark.flatMap(TabMark.init(rawValue:)))
        }
        var workspace: WorkspaceSplit?
        let smooth = UserDefaults.standard.bool(forKey: "PrismSmoothTabs")
        if splitState != nil || smooth {
            let group = PrismWindowTabs()
            left.forEach(group.insert)
            if let state = splitState {
                workspace = WorkspaceSplit(primary: group, restoreNativeTabs: !smooth,
                                           fraction: CGFloat(state.fraction))
                group.splitWorkspace = workspace
            }
            group.select(active, foreground: false)
        } else {
            for (index, window) in left.enumerated() where index > 0 {
                left[index - 1].addTabbedWindow(window, ordered: .above)
            }
        }

        if let workspace {
            for window in side { _ = workspace.addRight(window, foreground: false) }
            if let rightActive = splitState?.selectedRightPath.flatMap({ opened[$0] }) {
                workspace.selectRight(rightActive, foreground: false)
            } else if let first = workspace.rightWindows.first {
                workspace.selectRight(first, foreground: false)
            }
        }
        active.contentView?.layoutSubtreeIfNeeded()
        for tab in tabs { opened[tab.path]?.ownEditor?.restoreSessionTab(tab) }

        let focusRight = splitState?.rightHasFocus == true && workspace?.selectedRight != nil
        workspace?.focus(right: focusRight)
        if foreground {
            active.makeKeyAndOrderFront(nil)
            workspace?.focus(right: focusRight)
            active.focusedEditor?.focusWorkspaceContent()
            active.refreshWorkspaceControls()
        }
    }
}
