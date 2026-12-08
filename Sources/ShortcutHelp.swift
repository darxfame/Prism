import AppKit

final class ShortcutHelp: NSWindowController {
    init(menu: NSMenu) {
        super.init(window: NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 510, height: 610),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        ))
        window?.title = "Горячие клавиши"
        window?.minSize = NSSize(width: 350, height: 290)
        window?.isReleasedWhenClosed = false

        let lines = NSMutableAttributedString()
        let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                  .foregroundColor: NSColor.labelColor]
        let general: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13),
                                                    .foregroundColor: NSColor.labelColor]
        let keyText: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
                                                    .foregroundColor: NSColor.labelColor]
        let rule = NSMutableParagraphStyle()
        rule.tabStops = [NSTextTab(textAlignment: .left, location: 91, options: [:])]
        rule.headIndent = 91
        rule.lineSpacing = 3
        var commandText = general
        commandText[.paragraphStyle] = rule
        var commandKeys = keyText
        commandKeys[.paragraphStyle] = rule
        for group in menu.items.compactMap(\.submenu) {
            let shortcuts = group.items.filter { !$0.keyEquivalent.isEmpty }
            guard !shortcuts.isEmpty else { continue }
            if lines.length > 0 { lines.append(NSAttributedString(string: "\n")) }
            lines.append(NSAttributedString(string: group.title + "\n", attributes: title))
            for shortcut in shortcuts {
                lines.append(NSAttributedString(string: Self.keys(for: shortcut) + "\t", attributes: commandKeys))
                lines.append(NSAttributedString(string: shortcut.title + "\n", attributes: commandText))
            }
        }

        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 23, height: 18)
            text.setAccessibilityLabel("Список горячих клавиш")
            text.textStorage?.setAttributedString(lines)
        }
        window?.contentView = scroll
        window?.center()
    }

    required init?(coder: NSCoder) { nil }

    static func keys(for item: NSMenuItem) -> String {
        let modifiers = item.keyEquivalentModifierMask
        let key = item.keyEquivalent
        let uppercaseLetter = key != key.lowercased() && key == key.uppercased()
        return (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) || uppercaseLetter ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "")
            + key.uppercased()
    }
}
