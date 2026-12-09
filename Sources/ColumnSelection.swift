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

    static func ranges(from anchor: Position, to end: Position, in lines: LineIndex, source: NSString,
                       tabWidth: Int, includesRow: (Int) -> Bool = { _ in true }) -> [NSRange] {
        let endRow = min(anchor.row + maximumRows - 1, max(anchor.row - maximumRows + 1, end.row))
        let left = min(anchor.column, end.column), right = max(anchor.column, end.column)
        return (min(anchor.row, endRow)...max(anchor.row, endRow)).compactMap { row in
            guard includesRow(lines.starts[row]) else { return nil }
            let line = SourceLine(row, in: lines, source: source)
            func boundary(_ goal: Int, trailing: Bool) -> Int {
                var column = 0, offset = line.range.location
                for character in line.content {
                    if column >= goal { break }
                    let next = SourceTabWidth.advance(column, by: character, width: tabWidth)
                    if next > goal && !trailing { break }
                    column = next
                    offset += character.utf16.count
                }
                return offset
            }
            let a = boundary(left, trailing: false)
            let b = left == right ? a : boundary(right, trailing: true)
            return NSRange(location: a, length: b - a)
        }
    }
}
