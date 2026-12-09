import AppKit

struct ComparisonSelection {
    typealias ID = ObjectIdentifier
    static let maximum = 5

    private(set) var chosen: [ID] = []
    private(set) var isActive = false
    private var anchor: ID?

    mutating func begin(with base: ID) {
        chosen = [base]
        anchor = base
        isActive = true
    }

    @discardableResult
    mutating func add(_ target: ID) -> Bool {
        guard !chosen.contains(target) else { return true }
        guard chosen.count < Self.maximum else { return false }
        chosen.append(target)
        isActive = true
        anchor = target
        return true
    }

    @discardableResult
    mutating func select(_ target: ID, active: ID, order: [ID], range: Bool, extend: Bool = false) -> Bool {
        if !isActive { begin(with: active) }
        if range, let start = order.firstIndex(of: anchor ?? active), let end = order.firstIndex(of: target) {
            let span = start <= end ? Array(order[start...end]) : Array(order[end...start].reversed())
            if !extend { chosen = [] }
            for item in span where !chosen.contains(item) {
                guard chosen.count < Self.maximum else { return false }
                chosen.append(item)
            }
        } else if let index = chosen.firstIndex(of: target) {
            chosen.remove(at: index)
            anchor = target
        } else {
            return add(target)
        }
        return true
    }

    mutating func retain(_ available: Set<ID>) {
        chosen.removeAll { !available.contains($0) }
        if let anchor, !available.contains(anchor) { self.anchor = chosen.first }
    }
}

final class TabComparison {
    static let shared = TabComparison()
    static let didChange = Notification.Name("PrismTabComparisonDidChange")
    private(set) var selection = ComparisonSelection()

    private init() {}

    static func documents(near window: NSWindow?) -> [TextDocument] {
        let localTabs = (window as? DocumentWindow)?.workspaceTabs ?? window?.tabGroup?.windows ?? []
        let local = localTabs.compactMap { $0.windowController?.document as? TextDocument }
        let all = NSDocumentController.shared.documents.compactMap { $0 as? TextDocument }
            .filter { !$0.windowControllers.isEmpty }
        let localIDs = Set(local.map(ObjectIdentifier.init))
        return local + all.filter { !localIDs.contains(ObjectIdentifier($0)) }
    }

    func begin(with document: TextDocument) {
        selection.begin(with: ObjectIdentifier(document))
        notify()
    }

    func add(_ document: TextDocument) {
        let added = selection.add(ObjectIdentifier(document))
        if !added { NSSound.beep() }
        notify()
    }

    func select(_ document: TextDocument, active: TextDocument, order: [TextDocument],
                range: Bool, extend: Bool = false) {
        let selected = selection.select(ObjectIdentifier(document), active: ObjectIdentifier(active),
                                        order: order.map(ObjectIdentifier.init), range: range, extend: extend)
        if !selected { NSSound.beep() }
        notify()
    }

    func prune() {
        let before = selection.chosen
        selection.retain(Set(Self.documents(near: nil).map(ObjectIdentifier.init)))
        if before != selection.chosen { notify() }
    }

    func clear() {
        selection = ComparisonSelection()
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

final class TabComparisonBar: NSView {
    private let tabs = NSStackView()
    private let scroll = NSScrollView()
    private let compare = NSButton(title: "Сравнить", target: nil, action: nil)
    private let countLabel = NSTextField(labelWithString: "")
    private var identifiers: [ObjectIdentifier] = []
    private var buttons: [NSButton] = []
    var onCompare: (() -> Void)?
    var onSelect: ((ObjectIdentifier, NSEvent.ModifierFlags) -> Void)?

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        tabs.spacing = 4
        scroll.documentView = tabs
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        compare.target = self
        compare.action = #selector(compareTabs)
        compare.toolTip = "Сравнить выбранные файлы (от 2 до \(ComparisonSelection.maximum))"
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.toolTip = "Для сравнения выберите от 2 до \(ComparisonSelection.maximum) файлов"
        let cancel = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Сбросить выбор") ?? NSImage(),
                              target: self, action: #selector(clear))
        cancel.toolTip = "Сбросить выбор (Esc)"
        cancel.bezelStyle = .rounded
        cancel.showsBorderOnlyWhileMouseInside = true
        let row = NSStackView(views: [scroll, countLabel, compare, cancel])
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 26),
            cancel.widthAnchor.constraint(equalToConstant: 25)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func update(documents: [TextDocument], selection: ComparisonSelection) {
        let visibleIDs = documents.map(ObjectIdentifier.init)
        if identifiers != visibleIDs {
            for button in buttons {
                tabs.removeArrangedSubview(button)
                button.removeFromSuperview()
            }
            identifiers = visibleIDs
            buttons = documents.indices.map { index in
                let button = NSButton(title: "", target: self, action: #selector(selectTab(_:)))
                button.setButtonType(.pushOnPushOff)
                button.bezelStyle = .rounded
                button.controlSize = .small
                button.lineBreakMode = .byTruncatingMiddle
                button.tag = index
                tabs.addArrangedSubview(button)
                button.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
                return button
            }
        }
        let selected = Set(selection.chosen)
        let names = Dictionary(grouping: documents, by: { $0.displayName ?? "Без названия" })
        for (index, button) in buttons.enumerated() {
            let doc = documents[index]
            let id = ObjectIdentifier(doc)
            let title = doc.displayName ?? "Без названия"
            let base = selection.chosen.first == id
            let folder = doc.fileURL?.deletingLastPathComponent().lastPathComponent
            let label = (names[title]?.count ?? 0) > 1 && folder != nil ? "\(title) · \(folder ?? "")" : title
            button.title = label
            button.state = selected.contains(id) ? .on : .off
            button.showsBorderOnlyWhileMouseInside = !selected.contains(id)
            button.imagePosition = .imageLeading
            button.image = base ? NSImage(systemSymbolName: "flag.fill", accessibilityDescription: "Базовый файл") : nil
            button.toolTip = (base ? "Базовый файл · " : "") + (doc.fileURL?.path ?? title)
            button.setAccessibilityLabel(base ? "Базовый файл: \(label)" : label)
        }
        let size = tabs.fittingSize
        tabs.frame = NSRect(x: 0, y: 0, width: size.width, height: 26)
        let count = selected.count
        if let last = selection.chosen.last, let index = visibleIDs.firstIndex(of: last) {
            tabs.scrollToVisible(buttons[index].frame)
        }
        countLabel.stringValue = "\(count)/\(ComparisonSelection.maximum)"
        countLabel.setAccessibilityLabel("Выбрано файлов: \(count) из \(ComparisonSelection.maximum)")
        compare.isEnabled = count >= 2
        compare.title = count > 1 ? "Сравнить (\(count))" : "Сравнить"
    }

    @objc private func selectTab(_ sender: NSButton) {
        guard identifiers.indices.contains(sender.tag) else { return }
        onSelect?(identifiers[sender.tag], NSApp.currentEvent?.modifierFlags ?? [])
    }

    func focusSelection() {
        if let firstUnselected = buttons.first(where: { $0.state == .off }) {
            window?.makeFirstResponder(firstUnselected)
            tabs.scrollToVisible(firstUnselected.frame)
        }
    }

    @objc private func compareTabs() { onCompare?() }
    @objc private func clear() { TabComparison.shared.clear() }
}
