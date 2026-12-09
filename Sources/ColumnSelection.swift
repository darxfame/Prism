import Foundation

enum ColumnSelection {
    static let maximumRows = 512

    struct Position {
        var row: Int
        var column: Int
    }

    static func position(at offset: Int, in lines: LineIndex, source: NSString, tabWidth: Int) -> Position {
        let clamped = min(max(0, offset), lines.length)
        let row = lines.line(containing: clamped)
        let line = SourceLine(row, in: lines, source: source)
        var column = 0, index = line.range.location
        for character in line.content {
            index += character.utf16.count
            if index > clamped { break }
            column = SourceTabWidth.advance(column, by: character, width: tabWidth)
        }
        return Position(row: row, column: column)
    }

    struct Segment {
        let range: NSRange
        let lineEnd: Int
        let padding: Int
        let virtualWidth: Int

        var hasVirtualPart: Bool { padding > 0 || virtualWidth > 0 }
    }

    static func ranges(from anchor: Position, to end: Position, in lines: LineIndex, source: NSString,
                       tabWidth: Int, includesRow: (Int) -> Bool = { _ in true }) -> [NSRange] {
        segments(from: anchor, to: end, in: lines, source: source, tabWidth: tabWidth,
                 includesRow: includesRow).map(\.range)
    }

    static func segments(from anchor: Position, to end: Position, in lines: LineIndex, source: NSString,
                         tabWidth: Int, includesRow: (Int) -> Bool = { _ in true }) -> [Segment] {
        let endRow = min(anchor.row + maximumRows - 1, max(anchor.row - maximumRows + 1, end.row))
        let left = min(anchor.column, end.column), right = max(anchor.column, end.column)
        return (min(anchor.row, endRow)...max(anchor.row, endRow)).compactMap { row in
            guard lines.starts.indices.contains(row), includesRow(lines.starts[row]) else { return nil }
            let line = SourceLine(row, in: lines, source: source)
            func boundary(_ goal: Int, trailing: Bool) -> (offset: Int, column: Int) {
                var column = 0, offset = line.range.location
                for character in line.content {
                    if column >= goal { break }
                    let next = SourceTabWidth.advance(column, by: character, width: tabWidth)
                    if next > goal && !trailing { break }
                    column = next
                    offset += character.utf16.count
                }
                return (offset, column)
            }
            let a = boundary(left, trailing: false)
            let b = left == right ? a : boundary(right, trailing: true)
            let lineEnd = line.range.location + line.content.utf16.count
            let padding = a.offset == lineEnd ? max(0, left - a.column) : 0
            let width = b.offset == lineEnd ? max(0, right - max(left, b.column)) : 0
            return Segment(range: NSRange(location: a.offset, length: b.offset - a.offset),
                           lineEnd: lineEnd, padding: padding, virtualWidth: width)
        }
    }

    static func pasteValues(_ text: String, count: Int) -> [String]? {
        let index = LineIndex(text)
        let source = text as NSString
        var fragments = index.starts.indices.map { SourceLine($0, in: index, source: source).content }
        if fragments.count == 1 { return Array(repeating: text, count: count) }
        if fragments.count == count + 1, index.starts.last == index.length { fragments.removeLast() }
        return fragments.count == count ? fragments : nil
    }
}
