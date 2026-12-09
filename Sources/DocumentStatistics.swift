import Foundation

struct DocumentStatistics: Sendable {
    let lineCount: Int
    let wordCount: Int
    let characterCount: Int
    let byteCount: Int?
    let selectedCharacters: Int
    let selectedBytes: Int?
    let selectedRanges: Int

    init(text: String, selections: [NSRange], encoding: String.Encoding, bomBytes: Int = 0) {
        lineCount = LineIndex(text).starts.count
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            words += 1
        }
        wordCount = words
        characterCount = text.reduce(0) { $0 + ($1.isNewline ? 0 : 1) }
        byteCount = Self.byteLength(text, encoding).map { $0 + bomBytes }

        let source = text as NSString
        let valid = selections.filter {
            $0.location >= 0 && $0.location <= source.length && $0.length > 0 && $0.length <= source.length - $0.location
        }
        var ranges: [NSRange] = []
        for range in valid.sorted(by: { $0.location < $1.location }) {
            if let last = ranges.last, range.location < NSMaxRange(last) {
                ranges[ranges.count - 1] = NSUnionRange(last, range)
            } else {
                ranges.append(range)
            }
        }
        var characters = 0
        var bytes: Int? = 0
        for range in ranges {
            let fragment = source.substring(with: range)
            characters += fragment.count
            if let previous = bytes, let current = Self.byteLength(fragment, encoding) { bytes = previous + current }
            else { bytes = nil }
        }
        selectedCharacters = characters
        selectedBytes = bytes
        selectedRanges = ranges.count
    }

    private static func byteLength(_ text: String, _ encoding: String.Encoding) -> Int? {
        if encoding == .utf8 { return text.utf8.count }
        let count = text.lengthOfBytes(using: encoding)
        return count == 0 && !text.isEmpty ? nil : count
    }
}
