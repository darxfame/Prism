import AppKit

enum TabSort: Int, CaseIterable {
    case name = 1, type, path, size, date

    var title: String {
        switch self {
        case .name: return "По имени"
        case .type: return "По типу"
        case .path: return "По полному пути"
        case .size: return "По размеру файла"
        case .date: return "По дате изменения файла"
        }
    }

    private enum Key {
        case text(String), size(Int), date(Date), missing

        func compare(_ other: Key) -> ComparisonResult {
            switch (self, other) {
            case let (.text(left), .text(right)): return left.localizedStandardCompare(right)
            case let (.size(left), .size(right)): return left == right ? .orderedSame : left < right ? .orderedAscending : .orderedDescending
            case let (.date(left), .date(right)): return left.compare(right)
            default: return .orderedSame
            }
        }
        var isMissing: Bool { if case .missing = self { return true }; return false }
    }

    private func key(for window: DocumentWindow) -> Key {
        let doc = window.windowController?.document as? TextDocument
        let url = doc?.fileURL
        let name = url?.lastPathComponent ?? doc?.displayName ?? window.title
        switch self {
        case .name: return .text(name)
        case .type: return .text(doc?.fileExtension ?? "")
        case .path: return url.map { .text($0.path) } ?? .missing
        case .size:
            guard let url, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return .missing }
            return .size(size)
        case .date:
            guard let url, let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return .missing }
            return .date(date)
        }
    }

    func ordered(_ windows: [DocumentWindow], ascending: Bool) -> [DocumentWindow] {
        let entries = windows.enumerated().map { ($0.offset, $0.element, key(for: $0.element)) }
        return entries.sorted { lhs, rhs in
            if lhs.2.isMissing != rhs.2.isMissing { return !lhs.2.isMissing }
            let order = lhs.2.compare(rhs.2)
            return order == .orderedSame ? lhs.0 < rhs.0 : order == (ascending ? .orderedAscending : .orderedDescending)
        }.map { $0.1 }
    }
}

// The custom strip is optional; the ordinary AppKit tab groups remain available.
final class PrismWindowTabs {
    private final class Entry {
        weak var window: DocumentWindow?
        init(_ window: DocumentWindow) { self.window = window }
    }

    var splitWorkspace: WorkspaceSplit?
    private var entries: [Entry] = []
    private(set) weak var selected: DocumentWindow?
    var windows: [DocumentWindow] { entries.compactMap(\.window) }

    func insert(_ window: DocumentWindow) {
        guard window.prismTabs == nil else { return }
        window.tabbingMode = .disallowed
        window.prismTabs = self
        entries.append(Entry(window))
        reorderByPin()
    }

    func select(_ window: DocumentWindow, sender: Any? = nil, foreground: Bool = true) {
        guard window.prismTabs === self else { return }
        let previous = selected
        if previous !== window, previous?.attachedSheet != nil { return }
        selected = window
        if let previous, previous !== window {
            if !previous.styleMask.contains(.fullScreen) { window.setFrame(previous.frame, display: false) }
            previous.refreshPrismTabs()
        }
        splitWorkspace?.attach(to: window)
        refresh()
        guard foreground else { return }
        window.presentPrismWindow(sender)
        for sibling in windows where sibling !== window {
            if sibling.isVisible { sibling.orderOut(nil) }
        }
    }

    func remove(_ window: DocumentWindow, showReplacement: Bool = true) {
        let index = windows.firstIndex(where: { $0 === window })
        entries.removeAll { $0.window == nil || $0.window === window }
        window.prismTabs = nil
        window.tabbingMode = .preferred
        window.refreshPrismTabs()
        if selected === window {
            selected = nil
            let remaining = windows
            if showReplacement, !remaining.isEmpty {
                let replacement = remaining[min(index ?? 0, remaining.count - 1)]
                replacement.setFrame(window.frame, display: false)
                DispatchQueue.main.async { [weak self, weak replacement] in
                    guard let self, self.selected == nil, let replacement else { return }
                    self.select(replacement)
                }
            }
        }
        refresh()
    }

    func move(_ source: DocumentWindow, near destination: DocumentWindow, after: Bool) {
        guard source !== destination, source.workspaceTabPinned == destination.workspaceTabPinned,
              let old = entries.firstIndex(where: { $0.window === source }) else { return }
        let entry = entries.remove(at: old)
        guard let index = entries.firstIndex(where: { $0.window === destination }) else {
            entries.insert(entry, at: old)
            return
        }
        entries.insert(entry, at: index + (after ? 1 : 0))
        refresh()
    }

    // A gap is identified by its next tab, or nil for the last gap.
    static func dropping(_ source: DocumentWindow, before next: ObjectIdentifier?,
                         in current: [DocumentWindow]) -> [DocumentWindow]? {
        if next == ObjectIdentifier(source) { return nil }
        var result = current.filter { $0 !== source }
        let gap: Int
        if let next {
            guard let index = result.firstIndex(where: { ObjectIdentifier($0) == next }) else { return nil }
            gap = index
        } else {
            gap = result.count
        }
        let pinCount = result.prefix(while: \.workspaceTabPinned).count
        result.insert(source, at: source.workspaceTabPinned ? min(gap, pinCount) : max(gap, pinCount))
        return result.elementsEqual(current, by: { $0 === $1 }) ? nil : result
    }

    func applyDroppedOrder(_ order: [DocumentWindow]) {
        entries = order.map(Entry.init)
        refresh()
    }

    func reorderByPin() {
        entries = DocumentWindow.pinnedFirst(windows).map(Entry.init)
        refresh()
    }

    func sort(by order: TabSort, ascending: Bool) {
        let ordered = DocumentWindow.sortUnpinned(windows, by: order, ascending: ascending)
        entries = ordered.map(Entry.init)
        refresh()
    }

    func cycle(from window: DocumentWindow, previous: Bool) {
        let group = windows
        guard group.count > 1, let index = group.firstIndex(where: { $0 === window }) else { return }
        select(group[(index + group.count + (previous ? -1 : 1)) % group.count])
    }

    func refresh() { selected?.refreshPrismTabs() }

    static func enable(for window: DocumentWindow) {
        guard window.prismTabs == nil, !window.isPostIt else { return }
        let native = window.tabGroup
        let others = native?.windows.compactMap { $0 as? DocumentWindow } ?? [window]
        let group = PrismWindowTabs()
        for candidate in others {
            if (native?.windows.count ?? 0) > 1 { native?.removeWindow(candidate) }
            group.insert(candidate)
        }
        group.select(window)
    }

    func disable(keeping window: DocumentWindow) {
        let existing = windows
        for member in existing { remove(member, showReplacement: false) }
        for sibling in existing where sibling !== window { window.addTabbedWindow(sibling, ordered: .above) }
        window.tabGroup?.selectedWindow = window
        window.presentPrismWindow(nil)
    }
}

extension DocumentWindow {
    func receivePrismTab(_ id: ObjectIdentifier, before next: ObjectIdentifier?, perform: Bool) -> Bool {
        guard attachedSheet == nil, !isPostIt, let group = prismTabs else { return false }
        if let split = group.splitWorkspace {
            return split.receiveTab(id, before: next, onRight: false, perform: perform)
        }
        let current = group.windows
        guard let source = current.first(where: { ObjectIdentifier($0) == id }),
              let order = PrismWindowTabs.dropping(source, before: next, in: current) else { return false }
        if perform { group.applyDroppedOrder(order) }
        return true
    }

    func prismTabMenu(_ id: ObjectIdentifier) -> NSMenu? {
        guard let group = prismTabs,
              let index = group.windows.firstIndex(where: { ObjectIdentifier($0) == id }) else { return nil }
        let windows = group.windows
        let target = windows[index]
        func canSwap(_ neighbor: Int) -> Bool {
            windows.indices.contains(neighbor) && windows[neighbor].workspaceTabPinned == target.workspaceTabPinned
        }
        let menu = NSMenu(title: "Вкладка")
        for (title, action, enabled) in [
            ("Переместить влево", #selector(movePrismTabFromMenu(_:)), canSwap(index - 1)),
            ("Переместить вправо", #selector(movePrismTabFromMenu(_:)), canSwap(index + 1)),
            ("Вкладку в новое окно", #selector(detachPrismTabFromMenu(_:)), group.windows.count > 1),
            ("Закрыть вкладку", #selector(closePrismTabFromMenu(_:)), !target.workspaceTabPinned)
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = target
            item.tag = title == "Переместить вправо" ? 1 : -1
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if let split = group.splitWorkspace {
            menu.insertItem(split.transferItem(for: target), at: 2)
        }
        menu.addItem(.separator())
        target.appendTabCustomization(to: menu)
        menu.autoenablesItems = false
        return menu
    }

    @objc private func movePrismTabFromMenu(_ item: NSMenuItem) {
        guard let group = prismTabs, let target = item.representedObject as? DocumentWindow,
              let index = group.windows.firstIndex(where: { $0 === target }),
              group.windows.indices.contains(index + item.tag) else { return }
        group.move(target, near: group.windows[index + item.tag], after: item.tag > 0)
    }

    @objc private func detachPrismTabFromMenu(_ item: NSMenuItem) {
        (item.representedObject as? DocumentWindow)?.detachPrismTab()
    }

    @objc private func closePrismTabFromMenu(_ item: NSMenuItem) {
        if let target = item.representedObject as? DocumentWindow { closePrismTab(ObjectIdentifier(target)) }
    }
}
