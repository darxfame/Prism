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

        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 23, height: 18)
            text.setAccessibilityLabel("Список горячих клавиш")
        }
        window?.contentView = scroll
        window?.center()
        refresh(menu: menu)
    }

    func refresh(menu: NSMenu) {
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
            let shortcuts = ShortcutBindings.leaves(group).filter { !$0.item.keyEquivalent.isEmpty && !$0.item.isHidden }
            guard !shortcuts.isEmpty else { continue }
            if lines.length > 0 { lines.append(NSAttributedString(string: "\n")) }
            lines.append(NSAttributedString(string: group.title + "\n", attributes: title))
            for shortcut in shortcuts {
                lines.append(NSAttributedString(string: Self.keys(for: shortcut.item) + "\t", attributes: commandKeys))
                lines.append(NSAttributedString(string: shortcut.path + "\n", attributes: commandText))
            }
        }

        lines.append(NSAttributedString(string: "\nИсходник\n", attributes: title))
        lines.append(NSAttributedString(string: "⌥⇧⌘ + стрелки\t", attributes: commandKeys))
        lines.append(NSAttributedString(string: "Расширить прямоугольное выделение\n", attributes: commandText))
        lines.append(NSAttributedString(string: "⌥⇧⌘ + Home/End\t", attributes: commandKeys))
        lines.append(NSAttributedString(string: "До начала или конца строки\n", attributes: commandText))
        lines.append(NSAttributedString(string: "⌥⇧⌘ + PgUp/PgDn\t", attributes: commandKeys))
        lines.append(NSAttributedString(string: "На страницу вверх или вниз\n", attributes: commandText))

        let scroll = window?.contentView as? NSScrollView
        (scroll?.documentView as? NSTextView)?.textStorage?.setAttributedString(lines)
    }

    required init?(coder: NSCoder) { nil }

    static func keys(for item: NSMenuItem) -> String {
        guard let scalar = item.keyEquivalent.unicodeScalars.first else { return "" }
        let modifiers = item.keyEquivalentModifierMask
        let glyph: String
        switch Int(scalar.value) {
        case NSF1FunctionKey...NSF35FunctionKey: glyph = "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
        case NSLeftArrowFunctionKey: glyph = "←"
        case NSRightArrowFunctionKey: glyph = "→"
        case NSUpArrowFunctionKey: glyph = "↑"
        case NSDownArrowFunctionKey: glyph = "↓"
        case 0x7F: glyph = "⌫"
        case 0x0D: glyph = "↩"
        case 0x09: glyph = "⇥"
        case 0x20: glyph = "Пробел"
        case 0xF700...0xF8FF: return ""
        default: glyph = item.keyEquivalent.uppercased()
        }
        let shift = modifiers.contains(.shift) || item.keyEquivalent.lowercased() != item.keyEquivalent
        return (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
            + (shift ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "") + glyph
    }
}
