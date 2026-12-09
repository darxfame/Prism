import AppKit

enum TabMark: String, CaseIterable {
    case blue, green, purple, orange, red

    var title: String {
        switch self {
        case .blue: "Синий"
        case .green: "Зелёный"
        case .purple: "Фиолетовый"
        case .orange: "Оранжевый"
        case .red: "Красный"
        }
    }

    var tint: NSColor {
        switch self {
        case .blue: .systemBlue
        case .green: .systemGreen
        case .purple: .systemPurple
        case .orange: .systemOrange
        case .red: .systemRed
        }
    }
}

extension DocumentWindow {
    var hasCustomTabStrip: Bool { rightWorkspace != nil || (prismTabs != nil && !isPostIt) }
    var protectsFromBulkClose: Bool { hasCustomTabStrip && workspaceTabPinned }

    static func pinnedFirst(_ windows: [DocumentWindow]) -> [DocumentWindow] {
        windows.filter(\.workspaceTabPinned) + windows.filter { !$0.workspaceTabPinned }
    }

    static func sortUnpinned(_ windows: [DocumentWindow], by order: TabSort, ascending: Bool) -> [DocumentWindow] {
        windows.filter(\.workspaceTabPinned)
            + order.ordered(windows.filter { !$0.workspaceTabPinned }, ascending: ascending)
    }

    func appendTabCustomization(to menu: NSMenu) {
        let pin = NSMenuItem(title: workspaceTabPinned ? "Открепить вкладку" : "Закрепить вкладку",
                             action: #selector(toggleWorkspaceTabPin(_:)), keyEquivalent: "")
        pin.target = self
        menu.addItem(pin)
        let parent = NSMenuItem(title: "Цветовая метка вкладки", action: nil, keyEquivalent: "")
        let markMenu = NSMenu(title: parent.title)
        markMenu.autoenablesItems = false
        for mark in [nil] + TabMark.allCases.map(Optional.some) {
            let item = NSMenuItem(title: mark?.title ?? "Без метки", action: #selector(chooseWorkspaceTabMark(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mark?.rawValue
            item.state = workspaceTabMark == mark ? .on : .off
            markMenu.addItem(item)
        }
        parent.submenu = markMenu
        menu.addItem(parent)
    }

    @objc private func toggleWorkspaceTabPin(_ sender: Any?) {
        guard hasCustomTabStrip, (rightWorkspace?.host ?? self).attachedSheet == nil else { return }
        setWorkspaceTabPinned(!workspaceTabPinned)
    }

    @objc private func chooseWorkspaceTabMark(_ item: NSMenuItem) {
        guard hasCustomTabStrip, (rightWorkspace?.host ?? self).attachedSheet == nil else { return }
        setWorkspaceTabMark((item.representedObject as? String).flatMap(TabMark.init(rawValue:)))
    }
}
