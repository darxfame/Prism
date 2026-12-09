import AppKit
import QuartzCore

final class PrismTabStrip: NSView {
    struct Tab: Equatable {
        let id: ObjectIdentifier
        let title: String
        let symbol: String
        let documentEdited: Bool
    }

    static let height: CGFloat = 30
    var onSelect: ((ObjectIdentifier, NSEvent.ModifierFlags) -> Void)?
    var onClose: ((ObjectIdentifier) -> Void)?
    var onMenu: ((ObjectIdentifier) -> NSMenu?)?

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
                item.onClose = { [weak self] in self?.onClose?(tab.id) }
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
        var x: CGFloat = 5
        for tab in tabs {
            guard let item = buttons[tab.id] else { continue }
            let width = item.preferredWidth
            item.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + 1
        }
        content.frame.size = NSSize(width: max(x + 4, scroll.contentSize.width), height: scroll.contentSize.height)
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
    var onMiddleClick: (() -> Void)?
    var onMenu: (() -> NSMenu?)?
    private(set) var mouseModifiers: NSEvent.ModifierFlags = []

    override func mouseDown(with event: NSEvent) {
        mouseModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        defer { mouseModifiers = [] }
        super.mouseDown(with: event)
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
    private var tracking: NSTrackingArea?
    private var selected = false
    private var hovered = false
    private var edited = false
    var onActivate: ((NSEvent.ModifierFlags) -> Void)?
    var onClose: (() -> Void)?
    var onNavigate: ((Int) -> Void)?
    var onMenu: (() -> NSMenu?)?

    var accessibleButtons: [NSButton] { [selectButton, closeButton] }

    var preferredWidth: CGFloat {
        let labelWidth = (selectButton.title as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ]).width
        return min(244, max(116, ceil(labelWidth + 62)))
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.addSublayer(hoverBack)
        layer?.addSublayer(selectedBack)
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
        selectButton.onMiddleClick = { [weak self] in self?.onClose?() }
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
        let title = tab.title.isEmpty ? "Без названия" : tab.title
        selectButton.title = title
        selectButton.toolTip = title
        selectButton.setAccessibilityLabel(title)
        selectButton.setAccessibilityValue(selected ? 1 : 0)
        closeButton.setAccessibilityLabel("Закрыть вкладку «\(title)»")
        if tab.documentEdited {
            selectButton.setAccessibilityHelp("Есть несохранённые правки. Стрелки переключают вкладки")
        } else {
            selectButton.setAccessibilityHelp("Стрелки влево и вправо переключают вкладки")
        }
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
        closeButton.frame = NSRect(x: max(0, bounds.width - 30), y: buttonY, width: 22, height: buttonHeight)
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
            selectedBack.fillColor = (base.blended(withFraction: stronger ? 0.22 : dark ? 0.14 : 0.065, of: ink) ?? base).cgColor
            selectedBack.strokeColor = NSColor.separatorColor.cgColor
            selectedBack.lineWidth = stronger ? 1 : 0.5
            hoverBack.fillColor = (base.blended(withFraction: dark ? 0.085 : 0.04, of: ink) ?? base).cgColor
            selectButton.contentTintColor = selected || hovered ? ink : .secondaryLabelColor
            closeButton.contentTintColor = hovered ? ink : .secondaryLabelColor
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
        let marker = edited && !hovered
        closeButton.image = symbol(marker ? "circle.fill" : "xmark", fallback: "xmark", size: marker ? 7 : 9)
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
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "tabOpacity")
    }

    @objc private func activate(_ sender: Any?) {
        onActivate?(selectButton.mouseModifiers)
    }
    @objc private func close(_ sender: Any?) { onClose?() }
}
