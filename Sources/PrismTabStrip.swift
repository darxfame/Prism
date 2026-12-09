import AppKit
import QuartzCore

final class PrismTabStrip: NSView {
    struct Tab: Equatable {
        let id: ObjectIdentifier
        let title: String
        let symbol: String
        let documentEdited: Bool
        var pinned = false
        var mark: TabMark?
    }

    static let height: CGFloat = 30
    var onSelect: ((ObjectIdentifier, NSEvent.ModifierFlags) -> Void)?
    var onClose: ((ObjectIdentifier) -> Void)?
    var onUnpin: ((ObjectIdentifier) -> Void)?
    var onMenu: ((ObjectIdentifier) -> NSMenu?)?

    var onDrop: ((ObjectIdentifier, ObjectIdentifier?, Bool) -> Bool)?
    private let insertionLine = CALayer()

    private let scroll = TabScrollView()
    private let content = NSView()
    private var tabs: [Tab] = []
    private var buttons: [ObjectIdentifier: TabCapsule] = [:]
    private var selected: ObjectIdentifier?
    private var mustRevealSelection = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = content
        addSubview(scroll)
        insertionLine.cornerRadius = 1
        insertionLine.isHidden = true
        layer?.addSublayer(insertionLine)
        updateColors()
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            insertionLine.backgroundColor = NSColor.labelColor.cgColor
        }
    }

    func update(tabs: [Tab], selected: ObjectIdentifier?) {
        guard self.tabs != tabs || self.selected != selected else { return }
        let orderChanged = self.tabs.map(\.id) != tabs.map(\.id)
        mustRevealSelection = mustRevealSelection || self.selected != selected || orderChanged
        self.tabs = tabs
        self.selected = selected

        let ids = Set(tabs.map(\.id))
        for id in Array(buttons.keys) where !ids.contains(id) {
            buttons.removeValue(forKey: id)?.removeFromSuperview()
        }
        for tab in tabs {
            let item: TabCapsule
            if let existing = buttons[tab.id] {
                item = existing
            } else {
                item = TabCapsule()
                item.onActivate = { [weak self] modifiers in self?.onSelect?(tab.id, modifiers) }
                item.selectButton.trackTab = { [weak self] button, event in
                    self?.trackTab(tab.id, from: button, event: event)
                }
                item.onClose = { [weak self] in self?.onClose?(tab.id) }
                item.onUnpin = { [weak self] in self?.onUnpin?(tab.id) }
                item.onNavigate = { [weak self] step in self?.navigate(from: tab.id, step: step) }
                item.onMenu = { [weak self] in self?.onMenu?(tab.id) }
                buttons[tab.id] = item
                content.addSubview(item)
            }
            item.configure(tab, selected: tab.id == selected)
        }
        if orderChanged {
            // Accessibility and Tab/Shift-Tab traversal match visual tab order.
            content.setAccessibilityChildren(tabs.compactMap { buttons[$0.id] }.flatMap(\.accessibleButtons))
            window?.recalculateKeyViewLoop()
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        var x: CGFloat = 4
        for tab in tabs {
            guard let item = buttons[tab.id] else { continue }
            let width = item.preferredWidth
            item.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + 2
        }
        content.frame.size = NSSize(width: max(x + 2, scroll.contentSize.width), height: scroll.contentSize.height)
        let viewport = scroll.contentView
        let maxX = max(0, content.frame.width - viewport.bounds.width)
        var target = min(viewport.bounds.minX, maxX)
        if mustRevealSelection, let selected, let frame = buttons[selected]?.frame {
            if frame.minX < target { target = max(0, frame.minX - 4) }
            else if frame.maxX > target + viewport.bounds.width {
                target = min(maxX, frame.maxX - viewport.bounds.width + 4)
            }
        }
        if target != viewport.bounds.minX {
            viewport.scroll(to: NSPoint(x: target, y: 0))
            scroll.reflectScrolledClipView(viewport)
        }
        mustRevealSelection = false
    }

    // Track the gesture entirely inside the original window. No pasteboard item
    // is created, so dropping elsewhere cannot move a file or export its path.
    private func trackTab(_ id: ObjectIdentifier, from button: TabSelectButton, event: NSEvent) {
        guard let host = window, let root = host.contentView else { return }
        let start = event.locationInWindow
        var dragging = false
        var target: PrismTabStrip?
        button.highlight(true)
        defer {
            button.highlight(false)
            target?.showInsertion(nil)
        }

        while let next = host.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                                        until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            guard window === host, tabs.contains(where: { $0.id == id }), host.attachedSheet == nil else { return }
            if next.type == .keyDown {
                if next.keyCode == 53 { return } // Escape.
                continue
            }
            let point: NSPoint
            if next.windowNumber == host.windowNumber {
                point = next.locationInWindow
            } else {
                let screen = next.window?.convertPoint(toScreen: next.locationInWindow) ?? next.locationInWindow
                point = host.convertPoint(fromScreen: screen)
            }
            if !dragging {
                if next.type == .leftMouseUp {
                    if button.bounds.contains(button.convert(point, from: nil)) { button.performClick(nil) }
                    return
                }
                guard hypot(point.x - start.x, point.y - start.y) >= 5 else { continue }
                dragging = true
                button.highlight(false)
            }
            let receiver = Self.strip(at: point, in: root)
            if receiver !== target { target?.showInsertion(nil) }
            target = receiver
            if let receiver, receiver.window === host,
               let source = tabs.first(where: { $0.id == id }) {
                if next.type == .leftMouseDragged { receiver.scrollTowardEdge(point) }
                let x = receiver.content.convert(point, from: nil).x
                let drop = receiver.insertion(at: x, for: source)
                if receiver.onDrop?(id, drop.before, false) == true {
                    if next.type == .leftMouseUp {
                        receiver.showInsertion(nil)
                        _ = receiver.onDrop?(id, drop.before, true)
                        return
                    }
                    receiver.showInsertion(drop.x)
                } else {
                    receiver.showInsertion(nil)
                }
            }
            if next.type == .leftMouseUp { return }
        }
    }

    private static func strip(at point: NSPoint, in view: NSView) -> PrismTabStrip? {
        guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
        if let strip = view as? PrismTabStrip { return strip }
        return view.subviews.reversed().lazy.compactMap { strip(at: point, in: $0) }.first
    }

    func insertion(at x: CGFloat, for source: Tab) -> (before: ObjectIdentifier?, x: CGFloat) {
        let gap = tabs.firstIndex { tab in (buttons[tab.id]?.frame.midX ?? 0) > x } ?? tabs.count
        let pinCount = tabs.prefix(while: \.pinned).count
        let slot = source.pinned ? min(gap, pinCount) : max(gap, pinCount)
        if tabs.indices.contains(slot), let frame = buttons[tabs[slot].id]?.frame {
            return (tabs[slot].id, frame.minX - 1)
        }
        let end = tabs.last.flatMap { buttons[$0.id]?.frame.maxX } ?? 4
        return (nil, end + 1)
    }

    private func showInsertion(_ contentX: CGFloat?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let contentX {
            let x = convert(NSPoint(x: contentX, y: 0), from: content).x
            insertionLine.frame = NSRect(x: min(max(1, x), max(1, bounds.width - 3)), y: 4,
                                         width: 2, height: max(0, bounds.height - 8))
        }
        insertionLine.isHidden = contentX == nil
        CATransaction.commit()
    }

    private func scrollTowardEdge(_ point: NSPoint) {
        let viewport = scroll.contentView
        let maxX = content.frame.width - viewport.bounds.width
        guard maxX > 0 else { return }
        let x = convert(point, from: nil).x
        let step: CGFloat = x < 18 ? -12 : x > bounds.width - 18 ? 12 : 0
        guard step != 0 else { return }
        let offset = min(maxX, max(0, viewport.bounds.minX + step))
        guard offset != viewport.bounds.minX else { return }
        viewport.scroll(to: NSPoint(x: offset, y: 0))
        scroll.reflectScrolledClipView(viewport)
    }

    private func navigate(from id: ObjectIdentifier, step: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), tabs.count > 1 else { return }
        let next = tabs[(index + step + tabs.count) % tabs.count].id
        if let item = buttons[next] { window?.makeFirstResponder(item.selectButton) }
        onSelect?(next, [])
    }
}

private final class TabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        // A wheel with no horizontal axis can scroll overflowing tabs too.
        guard let documentView, documentView.frame.width > contentView.bounds.width,
              event.scrollingDeltaX == 0, event.scrollingDeltaY != 0 else {
            super.scrollWheel(with: event)
            return
        }
        let maxX = documentView.frame.width - contentView.bounds.width
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
        let x = min(maxX, max(0, contentView.bounds.minX - event.scrollingDeltaY * scale))
        contentView.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }
}

private final class TabSelectButton: NSButton {
    var onNavigate: ((Int) -> Void)?
    var trackTab: ((TabSelectButton, NSEvent) -> Void)?
    var onMiddleClick: (() -> Void)?
    var onMenu: (() -> NSMenu?)?
    private(set) var mouseModifiers: NSEvent.ModifierFlags = []

    override func mouseDown(with event: NSEvent) {
        mouseModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        defer { mouseModifiers = [] }
        if mouseModifiers.intersection([.command, .shift, .control, .option]).isEmpty, let trackTab {
            trackTab(self, event)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onMiddleClick?() }
        else { super.otherMouseUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() ?? super.menu(for: event) }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if event.keyCode == 123 { onNavigate?(-1); return }
            if event.keyCode == 124 { onNavigate?(1); return }
        }
        super.keyDown(with: event)
    }
}

private final class TabCapsule: NSView {
    let selectButton = TabSelectButton()
    private let closeButton = NSButton()
    private let selectedBack = CAShapeLayer()
    private let hoverBack = CAShapeLayer()
    private let tabMark = CALayer()
    private let pinnedEditDot = CALayer()
    private var pinned = false
    private var mark: TabMark?
    private var tracking: NSTrackingArea?
    private var selected = false
    private var hovered = false
    private var edited = false
    var onActivate: ((NSEvent.ModifierFlags) -> Void)?
    var onClose: (() -> Void)?
    var onUnpin: (() -> Void)?
    var onNavigate: ((Int) -> Void)?
    var onMenu: (() -> NSMenu?)?

    var accessibleButtons: [NSButton] { [selectButton, closeButton] }

    var preferredWidth: CGFloat {
        let labelWidth = (selectButton.title as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ]).width
        return min(244, max(116, ceil(labelWidth + 64)))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.addSublayer(hoverBack)
        layer?.addSublayer(selectedBack)
        layer?.addSublayer(tabMark)
        layer?.addSublayer(pinnedEditDot)
        tabMark.cornerRadius = 1
        pinnedEditDot.cornerRadius = 1.5
        hoverBack.opacity = 0
        selectedBack.opacity = 0

        selectButton.bezelStyle = .regularSquare
        selectButton.isBordered = false
        selectButton.setButtonType(.momentaryChange)
        selectButton.alignment = .left
        selectButton.imagePosition = .imageLeading
        selectButton.imageHugsTitle = true
        selectButton.lineBreakMode = .byTruncatingTail
        selectButton.focusRingType = .default
        selectButton.target = self
        selectButton.action = #selector(activate(_:))
        selectButton.onNavigate = { [weak self] step in self?.onNavigate?(step) }
        selectButton.onMiddleClick = { [weak self] in
            if self?.pinned == false { self?.onClose?() }
        }
        selectButton.onMenu = { [weak self] in self?.onMenu?() }
        selectButton.setAccessibilityRole(.radioButton)
        selectButton.setAccessibilityHelp("Стрелки влево и вправо переключают вкладки")

        closeButton.bezelStyle = .regularSquare
        closeButton.setButtonType(.momentaryChange)
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.focusRingType = .default
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.toolTip = "Закрыть вкладку"
        addSubview(selectButton)
        addSubview(closeButton)
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ tab: PrismTabStrip.Tab, selected: Bool) {
        let stateChanged = self.selected != selected
        self.selected = selected
        edited = tab.documentEdited
        pinned = tab.pinned
        mark = tab.mark
        let title = tab.title.isEmpty ? "Без названия" : tab.title
        selectButton.title = title
        selectButton.toolTip = pinned ? title + " (закреплена)" : title
        selectButton.setAccessibilityLabel(title)
        selectButton.setAccessibilityValue(selected ? 1 : 0)
        let action = pinned ? "Открепить вкладку" : "Закрыть вкладку"
        closeButton.toolTip = action
        closeButton.setAccessibilityLabel(action + " «" + title + "»")
        var help = ["Стрелки влево и вправо переключают вкладки."]
        if pinned { help.append("Вкладка закреплена.") }
        if edited { help.append("Есть несохранённые правки.") }
        if let mark { help.append("Цветовая метка: " + mark.title.lowercased() + ".") }
        selectButton.setAccessibilityHelp(help.joined(separator: " "))
        selectButton.font = .systemFont(ofSize: 12, weight: selected ? .medium : .regular)
        selectButton.image = symbol(tab.symbol, fallback: "doc", size: 12)
        updateCloseImage()
        updateColors()
        if stateChanged { updateOpacity(animate: true) }
    }

    private func symbol(_ name: String, fallback: String, size: CGFloat) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    override func layout() {
        super.layout()
        let buttonHeight: CGFloat = 24
        let buttonY = max(0, (bounds.height - buttonHeight) / 2)
        closeButton.frame = NSRect(x: max(0, bounds.width - 32), y: buttonY, width: 24, height: buttonHeight)
        selectButton.frame = NSRect(x: 12, y: buttonY, width: max(0, closeButton.frame.minX - 12), height: buttonHeight)

        // The lower shoulders flare inside this tab's own frame, never into its neighbor.
        let w = bounds.width, h = bounds.height
        guard w > 26, h > 10 else { return }
        let curve = CGMutablePath()
        curve.move(to: CGPoint(x: 1, y: 1))
        curve.addCurve(to: CGPoint(x: 7, y: 8), control1: CGPoint(x: 4, y: 1), control2: CGPoint(x: 7, y: 4))
        curve.addLine(to: CGPoint(x: 7, y: h - 10))
        curve.addQuadCurve(to: CGPoint(x: 14, y: h - 3), control: CGPoint(x: 7, y: h - 3))
        curve.addLine(to: CGPoint(x: w - 14, y: h - 3))
        curve.addQuadCurve(to: CGPoint(x: w - 7, y: h - 10), control: CGPoint(x: w - 7, y: h - 3))
        curve.addLine(to: CGPoint(x: w - 7, y: 8))
        curve.addCurve(to: CGPoint(x: w - 1, y: 1), control1: CGPoint(x: w - 7, y: 4), control2: CGPoint(x: w - 4, y: 1))
        curve.closeSubpath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for backing in [selectedBack, hoverBack] {
            backing.frame = bounds
            backing.path = curve
        }
        tabMark.frame = NSRect(x: 14, y: 3, width: 16, height: 2)
        pinnedEditDot.frame = NSRect(x: closeButton.frame.maxX - 2, y: closeButton.frame.midY - 1.5,
                                    width: 3, height: 3)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.windowBackgroundColor
            let ink = NSColor.labelColor
            let stronger = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            selectedBack.fillColor = (base.blended(withFraction: stronger ? 0.22 : dark ? 0.12 : 0.07, of: ink) ?? base).cgColor
            selectedBack.strokeColor = NSColor.separatorColor.cgColor
            selectedBack.lineWidth = stronger ? 1 : 0.5
            hoverBack.fillColor = (base.blended(withFraction: dark ? 0.06 : 0.04, of: ink) ?? base).cgColor
            selectButton.contentTintColor = selected || hovered || stronger ? ink : .secondaryLabelColor
            closeButton.contentTintColor = hovered || stronger ? ink : .secondaryLabelColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tabMark.isHidden = mark == nil
            tabMark.backgroundColor = mark?.tint.cgColor
            pinnedEditDot.isHidden = !pinned || !edited
            pinnedEditDot.backgroundColor = NSColor.secondaryLabelColor.cgColor
            CATransaction.commit()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private func updateCloseImage() {
        let editedDot = edited && !hovered
        let name = pinned ? "pin.fill" : editedDot ? "circle.fill" : "xmark"
        closeButton.image = symbol(name, fallback: pinned ? "pin" : "xmark", size: pinned ? 10 : editedDot ? 7 : 9)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() ?? super.menu(for: event) }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        updateCloseImage()
        updateColors()
        updateOpacity(animate: true)
    }

    private func updateOpacity(animate: Bool) {
        let smooth = animate && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setOpacity(selectedBack, selected ? 1 : 0, animate: smooth)
        setOpacity(hoverBack, hovered && !selected ? 1 : 0, animate: smooth)
    }

    private func setOpacity(_ layer: CALayer, _ target: Float, animate: Bool) {
        let origin = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "tabOpacity")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
        guard animate, abs(origin - target) > 0.01 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = origin
        fade.toValue = target
        fade.duration = 0.15
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "tabOpacity")
    }

    @objc private func activate(_ sender: Any?) {
        onActivate?(selectButton.mouseModifiers)
    }
    @objc private func close(_ sender: Any?) {
        if pinned { onUnpin?() } else { onClose?() }
    }
}
