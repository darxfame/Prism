import AppKit

final class HeightRuler: NSView {
    var visibleHeight: CGFloat = 0 { didSet { needsDisplay = true } }
    var onChange: ((CGFloat) -> Void)?
    private let topInset: CGFloat = 1

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Высота области чтения")
        setAccessibilityHelp("Перетащите нижний маркер по вертикальной шкале.")
        toolTip = "Высота области чтения"
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.height > 0 else { return }
        let edge = min(bounds.height - 4, max(4, visibleHeight))
        let track = NSRect(x: 2, y: 0, width: bounds.width - 4, height: bounds.height)
        NSColor.quaternaryLabelColor.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
        ThemePalette.current(for: effectiveAppearance).accent.withAlphaComponent(0.19).setFill()
        NSRect(x: 2, y: 0, width: bounds.width - 4, height: max(0, edge)).fill()

        let ticks = NSBezierPath()
        ticks.lineWidth = 0.75
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        for number in stride(from: 0, to: Int(bounds.height), by: 25) {
            let y = CGFloat(number) + topInset
            let major = number.isMultiple(of: 100)
            ticks.move(to: NSPoint(x: bounds.maxX - 3, y: y))
            ticks.line(to: NSPoint(x: bounds.maxX - (major ? 12 : 7), y: y))
            if major { String(number).draw(at: NSPoint(x: 4, y: y + 2), withAttributes: attributes) }
        }
        NSColor.tertiaryLabelColor.setStroke()
        ticks.stroke()

        let handle = NSBezierPath()
        handle.move(to: NSPoint(x: bounds.maxX - 2, y: edge))
        handle.line(to: NSPoint(x: bounds.maxX - 9, y: edge - 5))
        handle.line(to: NSPoint(x: bounds.maxX - 16, y: edge - 5))
        handle.line(to: NSPoint(x: bounds.maxX - 16, y: edge + 5))
        handle.line(to: NSPoint(x: bounds.maxX - 9, y: edge + 5))
        handle.close()
        ThemePalette.current(for: effectiveAppearance).accent.setFill()
        handle.fill()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        move(to: convert(event.locationInWindow, from: nil).y)
    }

    override func mouseDragged(with event: NSEvent) {
        move(to: convert(event.locationInWindow, from: nil).y)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: move(to: visibleHeight + 10)
        case 126: move(to: visibleHeight - 10)
        default: super.keyDown(with: event)
        }
    }

    private func move(to value: CGFloat) {
        let clamped = min(bounds.height, max(min(150, bounds.height), value.rounded()))
        onChange?(clamped >= bounds.height - 3 ? 0 : clamped)
    }

    override func accessibilityValue() -> Any? { Int(visibleHeight) }
    override func accessibilityPerformIncrement() -> Bool { move(to: visibleHeight + 10); return true }
    override func accessibilityPerformDecrement() -> Bool { move(to: visibleHeight - 10); return true }
}
