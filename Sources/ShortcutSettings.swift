import AppKit

struct ShortcutChord: Codable, Equatable {
    let key: String
    let mask: UInt
    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mask) }

    static let sets: [NSEvent.ModifierFlags] = [
        .command, [.command, .shift], [.command, .option],
        [.command, .control], [.command, .option, .shift]
    ]

    private static let arrows: [Int] = [NSLeftArrowFunctionKey, NSRightArrowFunctionKey,
                                         NSUpArrowFunctionKey, NSDownArrowFunctionKey]
    static let keys: [String] = {
        let letters = "abcdefghijklmnopqrstuvwxyz0123456789".map { String($0) }
        let specials = Array(NSF1FunctionKey...NSF12FunctionKey) + arrows
        let functionKeys = specials.compactMap { UnicodeScalar($0).map { String($0) } }
        return letters + functionKeys
    }()

    init(_ key: String, _ flags: NSEvent.ModifierFlags) {
        self.key = key.lowercased()
        var normalized = flags.intersection([.command, .option, .shift, .control])
        if key != self.key { normalized.insert(.shift) }
        mask = normalized.rawValue
    }

    init(_ item: NSMenuItem) { self.init(item.keyEquivalent, item.keyEquivalentModifierMask) }

    var description: String {
        guard !key.isEmpty else { return "нет" }
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return ShortcutHelp.keys(for: item)
    }

    var isAssignable: Bool { Self.keys.contains(key) && Self.sets.contains(modifiers) }

    var reservedReason: String? {
        let flags = modifiers
        if flags == [.command, .shift], ["3", "4", "5", "6", "q"].contains(key) { return "системная команда macOS" }
        if flags == [.command, .control], key == "q" { return "блокировка экрана macOS" }
        if flags == .command, ["h", "q", "w", "a", "x", "c", "v", "z"].contains(key) { return "стандартная команда macOS" }
        if flags == [.command, .option], ["h", "d"].contains(key) { return "системная команда macOS" }
        if let code = key.unicodeScalars.first, Self.arrows.contains(Int(code.value)) {
            if flags == [.command, .option, .shift] { return "прямоугольное выделение исходника" }
            if flags == .command || flags == [.command, .shift] { return "перемещение и выделение текста в macOS" }
        }
        return nil
    }
}

final class ShortcutBindings {
    struct Entry {
        let id: String
        let title: String
        let item: NSMenuItem
        let original: ShortcutChord
        var current: ShortcutChord { ShortcutChord(item) }
    }

    private static let storeKey = "PrismShortcutBindings.v1"
    private let menu: NSMenu
    private let defaults: UserDefaults
    private var custom: [String: ShortcutChord] = [:]
    let entries: [Entry]

    init(menu: NSMenu, defaults: UserDefaults = .standard) {
        self.menu = menu
        self.defaults = defaults
        var ids = Set<String>()
        entries = Self.leaves(menu).compactMap { item, path in
            guard let id = Self.identifier(for: item), ids.insert(id).inserted else { return nil }
            return Entry(id: id, title: path, item: item, original: ShortcutChord(item))
        }
        guard let data = defaults.data(forKey: Self.storeKey), data.count <= 64 * 1024,
              let saved = try? JSONDecoder().decode([String: ShortcutChord].self, from: data) else { return }
        for entry in entries {
            if let chord = saved[entry.id], chord != entry.original, problem(chord, for: entry) == nil {
                custom[entry.id] = chord
                apply(chord, to: entry.item)
            }
        }
    }

    static func leaves(_ menu: NSMenu, path: [String] = []) -> [(item: NSMenuItem, path: String)] {
        menu.items.flatMap { item -> [(item: NSMenuItem, path: String)] in
            if let child = item.submenu { return leaves(child, path: path + [child.title]) }
            return item.isSeparatorItem ? [] : [(item, (path + [item.title]).joined(separator: " › "))]
        }
    }

    func problem(_ chord: ShortcutChord, for entry: Entry) -> String? {
        guard chord.isAssignable else { return "Выберите клавишу и сочетание с ⌘." }
        if let reserved = chord.reservedReason { return "Занято: \(reserved)." }
        if let other = otherMenuPath(for: chord, excluding: entry) { return "Занято: \(other)." }
        // Keep another command's default available so Reset cannot create a collision.
        if let other = entries.first(where: { $0.id != entry.id && $0.original == chord }) {
            return "Зарезервировано для стандартного сочетания: \(other.title)."
        }
        return nil
    }

    func otherMenuPath(for chord: ShortcutChord, excluding entry: Entry) -> String? {
        guard !chord.key.isEmpty else { return nil }
        return Self.leaves(menu).first {
            $0.item !== entry.item && ShortcutChord($0.item) == chord
        }?.path
    }

    @discardableResult
    func set(_ chord: ShortcutChord, for entry: Entry) -> Bool {
        guard entries.contains(where: { $0.id == entry.id && $0.item === entry.item }),
              chord != entry.original, problem(chord, for: entry) == nil else { return false }
        custom[entry.id] = chord
        apply(chord, to: entry.item)
        save()
        return true
    }

    func reset(_ entry: Entry) {
        guard entries.contains(where: { $0.id == entry.id && $0.item === entry.item }) else { return }
        custom.removeValue(forKey: entry.id)
        apply(entry.original, to: entry.item)
        save()
    }

    private func save() {
        if let payload = try? JSONEncoder().encode(custom) { defaults.set(payload, forKey: Self.storeKey) }
    }

    private func apply(_ chord: ShortcutChord, to item: NSMenuItem) {
        item.keyEquivalent = chord.key
        item.keyEquivalentModifierMask = chord.modifiers
    }

    private static func identifier(for item: NSMenuItem) -> String? {
        guard let action = item.action else { return nil }
        switch NSStringFromSelector(action) {
        case "editLines:":
            return (item.representedObject as? String).flatMap(LineCommand.init(rawValue:)).map { "lines." + $0.rawValue }
        case "commentLines:":
            return (item.representedObject as? String).flatMap(LineComment.init(rawValue:)).map { "comments." + $0.rawValue }
        case "goToLine": return "nav.line"
        case "jumpToBracket": return "nav.bracket"
        case "markBookmark": return "nav.bookmark.toggle"
        case "nextBookmark": return "nav.bookmark.next"
        case "previousBookmark": return "nav.bookmark.previous"
        case "findAndReplace": return "find.replace"
        case "findInFiles": return "find.files"
        case "findInCharacterRange": return "find.characterRange"
        case "nextResult": return "find.next"
        case "previousResult": return "find.previous"
        case "nextSearchFileResult": return "find.files.next"
        case "previousSearchFileResult": return "find.files.previous"
        case "selectBetweenPoints": return "selection.anchor"
        case "selectColumn": return "column.select"
        case "columnEditor": return "column.editor"
        case "selectColumnBetweenPoints": return "column.anchor"
        case "toggleSourceWrap": return "view.wrap"
        case "toggleSourceSplit": return "view.splitSource"
        case "toggleWorkspaceSplit": return "view.splitWorkspace"
        case "showDocumentStatistics": return "view.statistics"
        case "foldAllSourceBlocks": return "view.foldAll"
        case "unfoldAllSourceBlocks": return "view.unfoldAll"
        default: return nil
        }
    }
}

final class ShortcutSettings: NSWindowController {
    private let bindings: ShortcutBindings
    private let changed: () -> Void
    private let commands = NSPopUpButton()
    private let modifiers = NSPopUpButton()
    private let keys = NSPopUpButton()
    private let current = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let apply = NSButton()
    private let reset = NSButton()

    init(bindings: ShortcutBindings, changed: @escaping () -> Void) {
        self.bindings = bindings
        self.changed = changed
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 224),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false))
        window?.title = "Сочетания клавиш Prism"
        window?.isReleasedWhenClosed = false
        commands.setAccessibilityLabel("Команда для переназначения")
        commands.addItems(withTitles: bindings.entries.map(\.title))
        commands.target = self
        commands.action = #selector(selectCommand)
        commands.cell?.lineBreakMode = .byTruncatingMiddle
        modifiers.setAccessibilityLabel("Модификаторы сочетания")
        modifiers.addItems(withTitles: ["⌘", "⇧⌘", "⌥⌘", "⌃⌘", "⌥⇧⌘"])
        keys.setAccessibilityLabel("Клавиша сочетания")
        keys.addItem(withTitle: "Клавиша")
        keys.addItems(withTitles: ShortcutChord.keys.map { ShortcutChord($0, []).description })
        for picker in [modifiers, keys] {
            picker.target = self
            picker.action = #selector(updateControls)
        }
        apply.title = "Назначить"
        apply.bezelStyle = .rounded
        apply.target = self
        apply.action = #selector(assign)
        reset.title = "Вернуть стандартное"
        reset.bezelStyle = .rounded
        reset.target = self
        reset.action = #selector(resetOne)
        status.textColor = .secondaryLabelColor
        let picker = NSStackView(views: [modifiers, keys, apply, reset])
        let hint = NSTextField(wrappingLabelWithString: "Выберите команду и свободное сочетание. Системные клавиши macOS не меняются.")
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [hint, commands, current, picker, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let body = window?.contentView else { return }
        body.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: body.topAnchor, constant: 16),
            commands.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        selectCommand()
        window?.center()
    }

    required init?(coder: NSCoder) { nil }

    private var selectedEntry: ShortcutBindings.Entry? {
        let index = commands.indexOfSelectedItem
        return bindings.entries.indices.contains(index) ? bindings.entries[index] : nil
    }

    private var candidate: ShortcutChord? {
        let index = keys.indexOfSelectedItem - 1
        let flags = modifiers.indexOfSelectedItem
        guard ShortcutChord.keys.indices.contains(index), ShortcutChord.sets.indices.contains(flags) else { return nil }
        return ShortcutChord(ShortcutChord.keys[index], ShortcutChord.sets[flags])
    }

    @objc private func selectCommand() {
        if let entry = selectedEntry {
            keys.selectItem(at: ShortcutChord.keys.firstIndex(of: entry.current.key).map { $0 + 1 } ?? 0)
            modifiers.selectItem(at: ShortcutChord.sets.firstIndex(of: entry.current.modifiers) ?? 0)
        }
        updateControls()
    }

    @objc private func updateControls() {
        guard let entry = selectedEntry else {
            apply.isEnabled = false
            reset.isEnabled = false
            return
        }
        current.stringValue = "Действующее: \(entry.current.description)   ·   Стандартное: \(entry.original.description)"
        reset.isEnabled = entry.current != entry.original
        guard let chord = candidate, chord != entry.current else {
            apply.isEnabled = false
            let conflict = bindings.otherMenuPath(for: entry.current, excluding: entry)
            status.stringValue = conflict.map { "Действующее сочетание совпадает с: " + $0 + "." } ?? ""
            return
        }
        if chord == entry.original {
            apply.isEnabled = false
            status.stringValue = "Для восстановления нажмите «Вернуть стандартное»."
            return
        }
        let problem = bindings.problem(chord, for: entry)
        status.stringValue = problem ?? "\(chord.description) свободно."
        apply.isEnabled = problem == nil
    }

    @objc private func assign() {
        guard let chord = candidate, let entry = selectedEntry, bindings.set(chord, for: entry) else {
            updateControls()
            return
        }
        changed()
        updateControls()
    }

    @objc private func resetOne() {
        guard let entry = selectedEntry else { return }
        bindings.reset(entry)
        changed()
        selectCommand()
    }
}
