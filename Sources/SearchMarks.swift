import AppKit

enum SearchMarkColor: Int, CaseIterable {
    case yellow, green, blue, purple, red

    var title: String {
        switch self {
        case .yellow: "Жёлтый"
        case .green: "Зелёный"
        case .blue: "Синий"
        case .purple: "Фиолетовый"
        case .red: "Красный"
        }
    }

    var tint: NSColor {
        switch self {
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .red: .systemRed
        }
    }
}

final class SearchMarks {
    static let limit = 5_000
    private var styles: [SearchMarkColor: [NSRange]] = [:]
    private var paintedSpans: [SearchMarkColor: [NSRange]] = [:]
    var isEmpty: Bool { styles.isEmpty }

    @discardableResult
    func add(_ ranges: [NSRange], color: SearchMarkColor) -> Bool {
        let combined = Set((styles[color] ?? []) + ranges.filter { $0.length > 0 })
        guard combined.count <= Self.limit else { return false }
        if !combined.isEmpty {
            update(combined.sorted { ($0.location, $0.length) < ($1.location, $1.length) }, color: color)
        }
        return true
    }

    func clear(color: SearchMarkColor? = nil) {
        if let color { update([], color: color) }
        else { styles.removeAll(); paintedSpans.removeAll() }
    }

    func prepareEdit(_ range: NSRange, delta: Int) {
        for color in SearchMarkColor.allCases {
            guard let spans = styles[color] else { continue }
            let remaining = spans.compactMap { span -> NSRange? in
                if NSMaxRange(span) <= range.location { return span }
                if span.location >= NSMaxRange(range) { return NSRange(location: span.location + delta, length: span.length) }
                return nil
            }
            update(remaining, color: color)
        }
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var merged: [NSRange] = []
        for span in ranges {
            if let last = merged.last, span.location < NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, span)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    private func update(_ spans: [NSRange], color: SearchMarkColor) {
        styles[color] = spans.isEmpty ? nil : spans
        paintedSpans[color] = spans.isEmpty ? nil : Self.merged(spans)
    }

    func visible(in bounds: NSRange, _ apply: (SearchMarkColor, NSRange) -> Void) {
        guard bounds.length > 0 else { return }
        for color in SearchMarkColor.allCases {
            guard let spans = paintedSpans[color] else { continue }
            var lower = 0, upper = spans.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if NSMaxRange(spans[middle]) <= bounds.location { lower = middle + 1 }
                else { upper = middle }
            }
            for range in spans[lower...] {
                if range.location >= NSMaxRange(bounds) { break }
                let match = NSIntersectionRange(bounds, range)
                if match.length > 0 { apply(color, match) }
            }
        }
    }

    func copyableRanges() -> [NSRange] {
        Self.merged(styles.values.joined().sorted { $0.location < $1.location })
    }

    func next(from selection: NSRange, backwards: Bool) -> NSRange? {
        let spans = Set(styles.values.joined()).filter { $0 != selection }
            .sorted { ($0.location, $0.length) < ($1.location, $1.length) }
        if backwards { return spans.last { NSMaxRange($0) <= selection.location } ?? spans.last }
        return spans.first { $0.location >= NSMaxRange(selection) } ?? spans.first
    }
}
