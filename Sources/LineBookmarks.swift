import Foundation

enum LineBookmarks {
    static func afterEdit(_ bookmarks: Set<Int>, range: NSRange, replacement: String, lines: LineIndex) -> Set<Int> {
        let end = NSMaxRange(range)
        let length = replacement.utf16.count
        let delta = length - range.length
        return Set(bookmarks.compactMap { offset in
            if offset < range.location { return offset }
            if offset >= end { return offset + delta }

            let row = lines.line(containing: offset)
            let rowEnd = row + 1 < lines.starts.count ? lines.starts[row + 1] : lines.length
            // Retain a line if its suffix remains, or if the edit gives its first line replacement content.
            if end < rowEnd { return range.location + length }
            if offset == range.location, length > 0 { return range.location }
            return nil
        })
    }

    static func reorderedRows(_ marked: Set<Int>, before: String, after: String, command: LineCommand) -> Set<Int> {
        guard !marked.isEmpty else { return [] }
        func contents(_ value: String, limit: Int? = nil) -> [Data] {
            let index = LineIndex(value)
            let source = value as NSString
            let count = limit ?? (index.starts.last == index.length ? index.starts.count - 1 : index.starts.count)
            return index.starts.indices.prefix(count).map {
                Data(SourceLine($0, in: index, source: source).content.utf8)
            }
        }
        let old = contents(before), new = contents(after, limit: old.count)
        guard old.count == new.count, !old.isEmpty else { return [] }
        switch command {
        case .moveUp: return Set(marked.map { ($0 + old.count - 1) % old.count })
        case .moveDown: return Set(marked.map { ($0 + 1) % old.count })
        case .reverse: return Set(marked.map { old.count - 1 - $0 })
        default:
            var occurrences: [Data: [Int]] = [:]
            for (row, value) in old.enumerated().reversed() { occurrences[value, default: []].append(row) }
            return Set(new.enumerated().compactMap { row, value in
                guard let original = occurrences[value]?.popLast(), marked.contains(original) else { return nil }
                return row
            })
        }
    }
}
