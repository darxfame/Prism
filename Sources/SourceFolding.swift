import AppKit

struct SourceFold: Equatable, Sendable {
    let header: Int
    let body: NSRange

    func shifted(by delta: Int) -> SourceFold {
        SourceFold(header: header + delta, body: NSRange(location: body.location + delta, length: body.length))
    }

    static func regions(in text: String, lines: LineIndex, extension ext: String, brackets: BracketCheck) throws -> [Int: SourceFold] {
        let source = text as NSString
        let starts = lines.starts
        var regions: [Int: SourceFold] = [:]
        func add(header: Int, end: Int) {
            guard header + 1 < starts.count, end > header + 1 else { return }
            let start = starts[header + 1]
            let stop = end < starts.count ? starts[end] : source.length
            guard start < stop else { return }
            let anchor = starts[header]
            if let old = regions[anchor], NSMaxRange(old.body) >= stop { return }
            regions[anchor] = SourceFold(header: anchor, body: NSRange(location: start, length: stop - start))
        }

        if ["md", "markdown"].contains(ext) {
            var headings: [(row: Int, depth: Int)] = []
            var fence: (row: Int, marker: Character, width: Int)?
            var possibleSetext: Int?
            for row in starts.indices {
                if row.isMultiple(of: 512) { try Task.checkCancellation() }
                let line = SourceLine(row, in: lines, source: source).content
                let trimmed = line.drop(while: { $0 == " " })
                let indent = line.count - trimmed.count
                let marker = trimmed.first
                let count = trimmed.prefix { $0 == marker }.count
                let tail = trimmed.dropFirst(count)
                if let open = fence {
                    if indent <= 3, marker == open.marker, count >= open.width,
                       tail.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        add(header: open.row, end: row)
                        fence = nil
                    }
                    possibleSetext = nil
                    continue
                }
                if indent <= 3, marker == "\u{60}" || marker == "~", count >= 3 {
                    fence = (row, marker!, count)
                    possibleSetext = nil
                    continue
                }
                let heading: (row: Int, depth: Int, end: Int)?
                if indent <= 3, marker == "#", (1...6).contains(count),
                   tail.isEmpty || tail.first == " " || tail.first == "\t" {
                    heading = (row, count, row)
                } else if indent <= 3, let previous = possibleSetext,
                          marker == "=" || marker == "-", tail.allSatisfy({ $0 == " " || $0 == "\t" }) {
                    heading = (previous, marker == "=" ? 1 : 2, row)
                } else {
                    heading = nil
                }
                if let heading {
                    while let last = headings.last, last.depth >= heading.depth {
                        add(header: last.row, end: heading.row)
                        headings.removeLast()
                    }
                    // Anchor Setext headings at the underline so their title stays visible.
                    headings.append((heading.end, heading.depth))
                    possibleSetext = nil
                } else {
                    possibleSetext = indent <= 3 && !trimmed.isEmpty &&
                        !["-", "+", "*", ">", "#", "<", "|", "\t"].contains(marker ?? "\0") ? row : nil
                }
            }
            if let fence { add(header: fence.row, end: starts.count) }
            for heading in headings { add(header: heading.row, end: starts.count) }
            return regions
        }

        let languages: Set<String> = ["json", "jsonc", "jsonrpc", "json-rpc", "swift", "js", "ts", "tsx", "jsx", "mjs", "cjs",
                                      "java", "kt", "kts", "c", "cc", "cpp", "h", "hh", "hpp", "cs", "go", "rs", "css", "scss", "less", "php"]
        guard languages.contains(ext) else { return regions }
        for (index, pair) in brackets.pairs.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let (open, close) = pair
            guard open < close, [91, 123].contains(source.character(at: open)) else { continue }
            add(header: lines.line(containing: open), end: lines.line(containing: close))
        }
        return regions
    }
}

final class SourceFolding: NSObject, NSLayoutManagerDelegate {
    private(set) var regions: [Int: SourceFold] = [:]
    private(set) var collapsed: [Int: SourceFold] = [:]
    private(set) var hidden: [NSRange] = []
    private(set) var manuallyHidden: [NSRange] = []

    var markers: [Int: Bool] {
        regions.merging(collapsed, uniquingKeysWith: { $1 }).mapValues { collapsed[$0.header] != nil }
    }

    func updateRegions(_ regions: [Int: SourceFold]) -> NSRange? {
        self.regions = regions
        var valid: [Int: SourceFold] = [:]
        for location in collapsed.keys {
            if let region = regions[location] { valid[location] = region }
        }
        return updateCollapsed(valid)
    }

    func toggle(header: Int) -> NSRange? {
        var next = collapsed
        if next.removeValue(forKey: header) == nil {
            guard let region = regions[header] else { return nil }
            next[header] = region
        }
        return updateCollapsed(next)
    }

    func reset(keepingMarkers: Bool = false) -> NSRange? {
        if !keepingMarkers { regions.removeAll() }
        return updateCollapsed([:], manual: keepingMarkers ? manuallyHidden : [])
    }

    func hideLines(_ range: NSRange) -> NSRange? {
        guard range.length > 0 else { return nil }
        return updateCollapsed(collapsed, manual: Self.merged(manuallyHidden + [range]))
    }

    func showHiddenLines() -> NSRange? { updateCollapsed(collapsed, manual: []) }

    func collapseAll() -> NSRange? { updateCollapsed(regions) }

    func setLevel(_ level: Int, collapsed: Bool) -> NSRange? {
        var next = self.collapsed
        var parents: [SourceFold] = []
        for fold in regions.values.sorted(by: { $0.header < $1.header }) {
            while let parent = parents.last,
                  !NSLocationInRange(fold.header, parent.body) || NSMaxRange(fold.body) > NSMaxRange(parent.body) {
                parents.removeLast()
            }
            parents.append(fold)
            guard parents.count == level else { continue }
            if collapsed { next[fold.header] = fold }
            else { next.removeValue(forKey: fold.header) }
        }
        return updateCollapsed(next)
    }

    func reveal(_ offset: Int) -> NSRange? {
        guard contains(offset) else { return nil }
        return updateCollapsed(collapsed.filter { !NSLocationInRange(offset, $0.value.body) },
                               manual: manuallyHidden.filter { !NSLocationInRange(offset, $0) })
    }

    func closest(at offset: Int, line: Int) -> SourceFold? {
        regions[line] ?? regions.values.filter { NSLocationInRange(offset, $0.body) }.max { $0.header < $1.header }
    }

    func prepareEdit(_ range: NSRange, delta: Int) -> NSRange? {
        let end = NSMaxRange(range)
        func adjust(_ folds: [Int: SourceFold], allowBodyEdit: Bool) -> [Int: SourceFold] {
            var adjusted: [Int: SourceFold] = [:]
            for fold in folds.values {
                if end <= fold.header {
                    let shifted = fold.shifted(by: delta)
                    adjusted[shifted.header] = shifted
                } else if range.location >= NSMaxRange(fold.body) {
                    adjusted[fold.header] = fold
                } else if allowBodyEdit, range.location >= fold.body.location,
                          end <= NSMaxRange(fold.body), fold.body.length + delta > 0 {
                    adjusted[fold.header] = SourceFold(header: fold.header,
                        body: NSRange(location: fold.body.location, length: fold.body.length + delta))
                }
            }
            return adjusted
        }
        regions = adjust(regions, allowBodyEdit: true)
        // When an edit touches hidden lines or their boundaries, show them rather than hiding a changed paragraph.
        let manual = manuallyHidden.compactMap { body -> NSRange? in
            if end < body.location { return NSRange(location: body.location + delta, length: body.length) }
            return range.location > NSMaxRange(body) ? body : nil
        }
        return updateCollapsed(adjust(collapsed, allowBodyEdit: false), manual: manual)
    }

    func contains(_ offset: Int) -> Bool {
        let index = firstRange(endingAfter: offset)
        return hidden.indices.contains(index) && NSLocationInRange(offset, hidden[index])
    }

    func firstRange(endingAfter offset: Int) -> Int {
        var lower = 0, upper = hidden.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(hidden[middle]) <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private static func merged(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for body in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = result.last, body.location <= NSMaxRange(last) {
                result[result.count - 1] = NSUnionRange(last, body)
            } else {
                result.append(body)
            }
        }
        return result
    }

    private func updateCollapsed(_ next: [Int: SourceFold], manual: [NSRange]? = nil) -> NSRange? {
        let manual = manual ?? manuallyHidden
        guard collapsed != next || manuallyHidden != manual else { return nil }
        let previous = hidden
        collapsed = next
        manuallyHidden = manual
        hidden = Self.merged(next.values.map(\.body) + manual)
        let changed = Set(previous.map(NSValue.init(range:))).symmetricDifference(hidden.map(NSValue.init(range:)))
        return changed.map(\.rangeValue).reduce(nil as NSRange?) { current, value in
            current.map { NSUnionRange($0, value) } ?? value
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset baseline: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard !hidden.isEmpty, range.length > 0,
              contains(layoutManager.characterIndexForGlyph(at: range.location)) else { return false }
        rect.pointee.size.height = 0
        used.pointee.size.height = 0
        baseline.pointee = 0
        return true
    }
}

final class FoldingLayoutManager: NSLayoutManager {
    private weak var folding: SourceFolding?
    private weak var marks: SearchMarks?
    var decorations: SourceDecorations = []
    var syntaxHighlightRange: NSRange?

    init(folding: SourceFolding, marks: SearchMarks? = nil) {
        self.folding = folding
        self.marks = marks
        super.init()
        delegate = folding
    }

    required init?(coder: NSCoder) { nil }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        for range in visibleGlyphs(in: glyphsToShow) {
            super.drawGlyphs(forGlyphRange: range, at: origin)
            decorations.draw(with: self, glyphs: range, origin: origin)
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        for range in visibleGlyphs(in: glyphsToShow) {
            drawSearchMarks(in: range, at: origin)
            super.drawBackground(forGlyphRange: range, at: origin)
        }
    }

    private func drawSearchMarks(in range: NSRange, at origin: NSPoint) {
        guard let marks, !marks.isEmpty, range.length > 0,
              let container = textContainer(forGlyphAt: range.location, effectiveRange: nil) else { return }
        let characters = characterRange(forGlyphRange: range, actualGlyphRange: nil)
        marks.visible(in: characters) { color, marked in
            let glyphs = NSIntersectionRange(range, glyphRange(forCharacterRange: marked, actualCharacterRange: nil))
            guard glyphs.length > 0 else { return }
            color.tint.withAlphaComponent(0.30).setFill()
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                    in: container) { rect, _ in
                rect.offsetBy(dx: origin.x, dy: origin.y).fill()
            }
        }
    }

    private func visibleGlyphs(in range: NSRange) -> [NSRange] {
        guard let folding, !folding.hidden.isEmpty, range.length > 0 else { return [range] }
        let chars = characterRange(forGlyphRange: range, actualGlyphRange: nil)
        let end = NSMaxRange(range)
        var start = range.location
        var pieces: [NSRange] = []
        var index = folding.firstRange(endingAfter: chars.location)
        while index < folding.hidden.count {
            let body = folding.hidden[index]
            guard body.location < NSMaxRange(chars) else { break }
            let glyphs = glyphRange(forCharacterRange: NSIntersectionRange(body, chars), actualCharacterRange: nil)
            if glyphs.location > start {
                pieces.append(NSRange(location: start, length: min(end, glyphs.location) - start))
            }
            start = max(start, NSMaxRange(glyphs))
            index += 1
        }
        if start < end { pieces.append(NSRange(location: start, length: end - start)) }
        return pieces
    }
}
