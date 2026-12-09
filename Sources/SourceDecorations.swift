import AppKit

struct SourceDecorations: OptionSet {
    let rawValue: Int
    static let whitespace = Self(rawValue: 1 << 0)
    static let endings = Self(rawValue: 1 << 1)
    static let guides = Self(rawValue: 1 << 2)
    static let softWraps = Self(rawValue: 1 << 3)

    static func beginsWrappedFragment(at offset: Int, in text: NSString) -> Bool {
        guard offset > 0, offset < text.length else { return false }
        switch text.character(at: offset - 1) {
        case 10, 13, 0x2028, 0x2029: return false
        default: return true
        }
    }
    static let invisible: Self = [.whitespace, .endings]

    static func lineEnding(at index: Int, in text: NSString) -> String? {
        switch text.character(at: index) {
        case 13: index + 1 < text.length && text.character(at: index + 1) == 10 ? "CRLF" : "CR"
        case 10: index > 0 && text.character(at: index - 1) == 13 ? nil : "LF"
        default: nil
        }
    }

    func draw(with manager: NSLayoutManager, glyphs: NSRange, origin: NSPoint) {
        guard !isEmpty, glyphs.length > 0, let storage = manager.textStorage,
              let container = manager.textContainer(forGlyphAt: glyphs.location, effectiveRange: nil),
              let view = container.textView, let font = view.font,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let text = storage.string as NSString
        let color = NSColor.secondaryLabelColor
        let shade = color.withAlphaComponent(0.45)
        let tabWidth = SourceTabWidth.value
        let spaceWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        let interval = spaceWidth * CGFloat(tabWidth)
        let labelStyle: [NSAttributedString.Key: Any] = [
            .foregroundColor: color,
            .font: NSFont.monospacedSystemFont(ofSize: max(7, font.pointSize * 0.62), weight: .medium)
        ]
        let clip = context.boundingBoxOfClipPath.offsetBy(dx: -origin.x, dy: -origin.y)
        manager.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, fragment, _ in
            guard line.maxY >= clip.minY, line.minY <= clip.maxY else { return }
            let visible = NSIntersectionRange(glyphs, fragment)
            guard visible.length > 0 else { return }
            let start = manager.characterIndexForGlyph(at: fragment.location)
            let first = manager.location(forGlyphAt: fragment.location)
            if contains(.softWraps), line.height > 0,
               Self.beginsWrappedFragment(at: start, in: text) {
                let x = origin.x + line.minX + first.x - 3
                let y = origin.y + line.midY
                let arrow = NSBezierPath()
                arrow.move(to: NSPoint(x: x - 8, y: y - 4))
                arrow.line(to: NSPoint(x: x - 8, y: y))
                arrow.line(to: NSPoint(x: x, y: y))
                arrow.move(to: NSPoint(x: x - 3, y: y - 2))
                arrow.line(to: NSPoint(x: x, y: y))
                arrow.line(to: NSPoint(x: x - 3, y: y + 2))
                shade.setStroke()
                arrow.lineWidth = 1
                arrow.stroke()
            }
            if contains(.guides), start < text.length,
               start == 0 || text.character(at: start - 1) == 10
                    || (text.character(at: start - 1) == 13 && text.character(at: start) != 10) {
                let x = line.minX + first.x
                let chars = manager.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
                var column = 0
                var nextGuide = 0
                shade.setFill()
                for index in start..<min(NSMaxRange(chars), text.length) {
                    let unit = text.character(at: index)
                    if unit == 32 { column += 1 }
                    else if unit == 9 { column += tabWidth - column % tabWidth }
                    else { break }
                    while nextGuide < column / tabWidth {
                        let guide = x + interval * CGFloat(nextGuide)
                        if guide >= clip.minX, guide <= clip.maxX {
                            NSRect(x: origin.x + guide + 0.5, y: origin.y + line.minY + 1,
                                   width: 0.75, height: max(0, line.height - 2)).fill()
                        }
                        nextGuide += 1
                    }
                    if x + interval * CGFloat(nextGuide) > clip.maxX { break }
                }
            }

            guard !intersection(.invisible).isEmpty else { return }
            // Ask TextKit for the visible horizontal span as well: a single unwrapped
            // line can have far more glyphs than fit within the drawing clip.
            let left = manager.glyphIndex(for: NSPoint(x: clip.minX - font.pointSize * 3, y: line.midY), in: container)
            let right = manager.glyphIndex(for: NSPoint(x: clip.maxX + font.pointSize, y: line.midY), in: container)
            guard left != NSNotFound, right != NSNotFound else { return }
            let lower = max(visible.location, min(left, right))
            let upper = min(NSMaxRange(visible), max(left, right) + 1)
            guard lower < upper else { return }
            for glyph in lower..<upper {
                let index = manager.characterIndexForGlyph(at: glyph)
                guard index < text.length else { continue }
                let unit = text.character(at: index)
                guard (contains(.whitespace) && (unit == 32 || unit == 9))
                        || (contains(.endings) && (unit == 10 || unit == 13)) else { continue }
                let x = line.minX + manager.location(forGlyphAt: glyph).x
                let point = NSPoint(x: origin.x + x, y: origin.y + line.midY)
                if unit == 32 {
                    shade.setFill()
                    let radius = max(0.75, font.pointSize / 15)
                    NSBezierPath(ovalIn: NSRect(x: point.x + spaceWidth / 2 - radius,
                                               y: point.y - radius, width: radius * 2, height: radius * 2)).fill()
                } else if unit == 9 {
                    let next = glyph + 1 < NSMaxRange(fragment)
                        ? line.minX + manager.location(forGlyphAt: glyph + 1).x
                        : x + max(spaceWidth, interval - (x - line.minX - first.x).truncatingRemainder(dividingBy: interval))
                    let length = min(font.pointSize * 0.8, max(0, next - x - 2))
                    guard length >= 3 else { continue }
                    shade.setStroke()
                    let arrow = NSBezierPath()
                    arrow.lineWidth = 0.85
                    arrow.move(to: NSPoint(x: point.x + 1, y: point.y))
                    let end = NSPoint(x: point.x + length, y: point.y)
                    arrow.line(to: end)
                    for dy: CGFloat in [-2, 2] {
                        arrow.move(to: NSPoint(x: end.x - 2, y: end.y + dy))
                        arrow.line(to: end)
                    }
                    arrow.stroke()
                } else if let title = Self.lineEnding(at: index, in: text) {
                    let label = title as NSString
                    let size = label.size(withAttributes: labelStyle)
                    label.draw(at: NSPoint(x: point.x + 2, y: point.y - size.height / 2), withAttributes: labelStyle)
                }
            }
        }
    }
}
