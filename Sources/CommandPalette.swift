import AppKit

enum CommandPalette {
    struct Entry {
        let item: NSMenuItem
        let label: String
    }

    static func entries(in menu: NSMenu, excluding excluded: Selector, path: [String] = []) -> [Entry] {
        menu.items.flatMap { item -> [Entry] in
            guard !item.isHidden, !item.isAlternate, !item.isSeparatorItem else { return [] }
            if let submenu = item.submenu {
                return entries(in: submenu, excluding: excluded, path: path + [submenu.title])
            }
            guard item.action != excluded, availableTarget(for: item) != nil else { return [] }
            let title = (path + [item.title]).joined(separator: " › ")
            let shortcut = ShortcutHelp.keys(for: item)
            return [Entry(item: item, label: shortcut.isEmpty ? title : title + "   " + shortcut)]
        }
    }

    static func availableTarget(for item: NSMenuItem) -> AnyObject? {
        guard !item.isHidden, let action = item.action,
              let target = NSApp.target(forAction: action, to: item.target, from: item) as AnyObject? else { return nil }
        if item.menu?.autoenablesItems == false { return item.isEnabled ? target : nil }
        if let validator = target as? NSMenuItemValidation, !validator.validateMenuItem(item) { return nil }
        if !(target is NSMenuItemValidation),
           let validator = target as? NSUserInterfaceValidations, !validator.validateUserInterfaceItem(item) { return nil }
        return target
    }
}
