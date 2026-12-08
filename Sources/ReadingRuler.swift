import AppKit

struct ReadingMargins: Equatable {
    let left: CGFloat
    let right: CGFloat

    static func automatic(in width: CGFloat, maximum: CGFloat) -> Self {
        let inset = max(min(24, width / 4), (width - maximum) / 2)
        return Self(left: inset, right: inset)
    }

    func fitted(to width: CGFloat) -> Self {
        let available = max(0, width - min(width, ReadingRuler.minimumTextWidth))
        let total = left + right
        guard total > available, total > 0 else { return self }
        return Self(left: left * available / total, right: right * available / total)
    }
}

enum ReadingAlignment: String, CaseIterable {
    case left, center, right

    var title: String {
        switch self {
        case .left: "По левому краю"
        case .center: "По центру"
        case .right: "По правому краю"
        }
    }

    var symbol: String { "text.align" + rawValue }
}

final class ReadingRuler: NSView {
    static let minimumTextWidth: CGFloat = 110
    private enum Grip { case left, area, right }
    private var activeGrip = Grip.area
    private var start: (x: CGFloat, margins: ReadingMargins)?
    var margins = ReadingMargins(left: 0, right: 0) { didSet { needsDisplay = true } }
    var onChange: ((ReadingMargins) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Поля текста")
        setAccessibilityHelp("Перетащите левый или правый маркер. Перетащите середину, чтобы сдвинуть всю область.")
        toolTip = "Потяните маркеры полей или перетащите всю выделенную область"
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard bounds.width > 0 else { return }
        let start = margins.left
        let end = max(start, bounds.width - margins.right)
        let track = NSRect(x: 0, y: 4, width: bounds.width, height: 17)
        NSColor.quaternaryLabelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        ThemePalette.current(for: effectiveAppearance).accent.withAlphaComponent(0.16).setFill()
        NSRect(x: start, y: track.minY, width: end - start, height: track.height).fill()

        let tick = NSBezierPath()
        tick.lineWidth = 0.75
        let font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        for x in stride(from: 0, to: Int(bounds.width), by: 25) {
            let column = CGFloat(x) + 0.5
            tick.move(to: NSPoint(x: column, y: 5))
            tick.line(to: NSPoint(x: column, y: x.isMultiple(of: 100) ? 10 : 8))
            if x.isMultiple(of: 100), column + 28 < bounds.width {
                String(x).draw(at: NSPoint(x: column + 3, y: 10), withAttributes: attributes)
            }
        }
        NSColor.tertiaryLabelColor.setStroke()
        tick.stroke()
        drawMarker(at: start, active: activeGrip == .left)
        drawMarker(at: end, active: activeGrip == .right)
    }

    private func drawMarker(at x: CGFloat, active: Bool) {
        let handle = NSBezierPath()
        handle.move(to: NSPoint(x: x, y: 2))
        handle.line(to: NSPoint(x: x - 5, y: 7))
        handle.line(to: NSPoint(x: x - 5, y: 13))
        handle.line(to: NSPoint(x: x + 5, y: 13))
        handle.line(to: NSPoint(x: x + 5, y: 7))
        handle.close()
        let accent = ThemePalette.current(for: effectiveAppearance).accent
        (active ? accent.blended(withFraction: 0.22, of: .white) ?? accent : accent).setFill()
        handle.fill()
        NSColor.windowBackgroundColor.withAlphaComponent(0.65).setStroke()
        handle.lineWidth = 0.75
        handle.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if abs(x - margins.left) <= 11 {
            activeGrip = .left
        } else if abs(x - (bounds.width - margins.right)) <= 11 {
            activeGrip = .right
        } else if x >= margins.left, x <= bounds.width - margins.right {
            activeGrip = .area
        } else {
            return
        }
        window?.makeFirstResponder(self)
        start = (x, margins)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let x = convert(event.locationInWindow, from: nil).x
        adjust(by: x - start.x, from: start.margins)
    }

    override func mouseUp(with event: NSEvent) { start = nil }

    override func keyDown(with event: NSEvent) {
        let direction: CGFloat
        switch event.keyCode {
        case 123: direction = -1
        case 124: direction = 1
        default: super.keyDown(with: event); return
        }
        adjust(by: direction * (event.modifierFlags.contains(.shift) ? 20 : 4), from: margins)
    }

    private func adjust(by delta: CGFloat, from initial: ReadingMargins) {
        let free = max(0, bounds.width - min(Self.minimumTextWidth, bounds.width) - initial.left - initial.right)
        let left = initial.left
        let right = initial.right
        let adjusted: ReadingMargins
        switch activeGrip {
        case .left:
            adjusted = ReadingMargins(left: left + max(-left, min(free, delta)), right: right)
        case .right:
            adjusted = ReadingMargins(left: left, right: right - max(-free, min(right, delta)))
        case .area:
            let shift = max(-left, min(right, delta))
            adjusted = ReadingMargins(left: left + shift, right: right - shift)
        }
        apply(adjusted)
    }

    private func apply(_ value: ReadingMargins) {
        margins = value
        onChange?(value)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "Расположение области текста")
        for (index, alignment) in ReadingAlignment.allCases.enumerated() {
            let item = NSMenuItem(title: "Область · " + alignment.title, action: #selector(positionArea(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func positionArea(_ item: NSMenuItem) {
        let available = margins.left + margins.right
        let left: CGFloat
        switch ReadingAlignment.allCases[item.tag] {
        case .left: left = 0
        case .center: left = available / 2
        case .right: left = available
        }
        apply(ReadingMargins(left: left, right: available - left))
    }

    override func accessibilityValue() -> Any? {
        "Слева \(Int(margins.left)) пт, справа \(Int(margins.right)) пт"
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(by: 4, from: margins); return true }
    override func accessibilityPerformDecrement() -> Bool { adjust(by: -4, from: margins); return true }
}
