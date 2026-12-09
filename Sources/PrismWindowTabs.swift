import AppKit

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
        refresh()
    }

    func select(_ window: DocumentWindow, sender: Any? = nil) {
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
        guard source !== destination, let old = entries.firstIndex(where: { $0.window === source }) else { return }
        let entry = entries.remove(at: old)
        guard let index = entries.firstIndex(where: { $0.window === destination }) else {
            entries.insert(entry, at: old)
            return
        }
        entries.insert(entry, at: index + (after ? 1 : 0))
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
    func prismTabMenu(_ id: ObjectIdentifier) -> NSMenu? {
        guard let group = prismTabs,
              let index = group.windows.firstIndex(where: { ObjectIdentifier($0) == id }) else { return nil }
        let menu = NSMenu(title: "Вкладка")
        for (title, action, enabled) in [
            ("Переместить влево", #selector(movePrismTabFromMenu(_:)), index > 0),
            ("Переместить вправо", #selector(movePrismTabFromMenu(_:)), index < group.windows.count - 1),
            ("Вкладку в новое окно", #selector(detachPrismTabFromMenu(_:)), group.windows.count > 1),
            ("Закрыть вкладку", #selector(closePrismTabFromMenu(_:)), true)
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = group.windows[index]
            item.tag = title == "Переместить вправо" ? 1 : -1
            item.isEnabled = enabled
            menu.addItem(item)
        }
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
