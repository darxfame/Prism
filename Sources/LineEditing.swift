import Foundation

struct SourceLine {
    let range: NSRange
    let content: String
    let ending: String

    init(_ number: Int, in index: LineIndex, source: NSString) {
        let start = index.starts[number]
        let end = number + 1 < index.starts.count ? index.starts[number + 1] : source.length
        var bodyEnd = end
        if bodyEnd > start && source.character(at: bodyEnd - 1) == 10 { bodyEnd -= 1 }
        if bodyEnd > start && source.character(at: bodyEnd - 1) == 13 { bodyEnd -= 1 }
        range = NSRange(location: start, length: end - start)
        content = source.substring(with: NSRange(location: start, length: bodyEnd - start))
        ending = source.substring(with: NSRange(location: bodyEnd, length: end - bodyEnd))
    }

    static func newline(at offset: Int, in lines: LineIndex, source: NSString, inheritIndent: Bool,
                        language: String = "", tabWidth: Int = 4) -> String {
        let row = lines.line(containing: offset)
        let start = lines.starts[row]
        // The next line start includes this line's terminator. On the final line, use the preceding terminator.
        let boundary = row + 1 < lines.starts.count ? lines.starts[row + 1] : start
        let last = boundary > 0 ? source.character(at: boundary - 1) : 0
        let separator = last == 10 && boundary >= 2 && source.character(at: boundary - 2) == 13 ? "\r\n"
            : last == 13 ? "\r" : "\n"
        guard inheritIndent else { return separator }
        var end = start
        while end < min(offset, source.length) {
            let code = source.character(at: end)
            guard code == 32 || code == 9 else { break }
            end += 1
        }
        let indent = source.substring(with: NSRange(location: start, length: end - start))
        let length = offset - end
        let prefix = length > 0 && length <= 8192
            ? source.substring(with: NSRange(location: end, length: length)) : ""
        let extra = opensIndent(after: prefix, language: language)
            ? (indent.last == "\t" ? "\t" : String(repeating: " ", count: tabWidth)) : ""
        return separator + indent + extra
    }

    private static func opensIndent(after prefix: String, language: String) -> Bool {
        let openers: String
        switch language {
        case "py": openers = "([:"
        case "yaml", "yml": openers = ":"
        case "json", "jsonrpc", "json-rpc", "swift", "js", "jsx", "mjs", "ts", "tsx",
             "kt", "kts", "java", "c", "h", "cpp", "hpp", "cs", "go", "rs", "css":
            openers = "{[("
        default: return false
        }
        let visible = NSMutableString(string: prefix)
        let matches = BracketCheck.ignoredText(for: language)?.matches(
            in: prefix, range: NSRange(location: 0, length: visible.length)) ?? []
        for match in matches.reversed() {
            let masked = visible.substring(with: match.range).trimmingCharacters(in: .whitespaces)
            let comment = masked.hasPrefix("//") || masked.hasPrefix("/*") ||
                ((language == "py" || language == "yaml" || language == "yml") && masked.hasPrefix("#"))
            // A literal is still a token: don't mistake an opener before it for a trailing one.
            visible.replaceCharacters(in: match.range, with: comment ? " " : "_")
        }
        let code = (visible as String).trimmingCharacters(in: .whitespaces)
        guard let last = code.last, openers.contains(last) else { return false }
        if language == "py", last == ":" {
            let words = code.split { !$0.isLetter }
            guard let keyword = words.first else { return false }
            return ["if", "elif", "else", "for", "while", "def", "class", "try", "except", "finally",
                    "with", "match", "case"].contains(keyword) ||
                (keyword == "async" && words.count > 1 && ["for", "def", "with"].contains(words[1]))
        }
        return true
    }

    var text: String { content + ending }
    var isBlank: Bool { content.trimmingCharacters(in: .whitespaces).isEmpty }
}

enum LineCommand: String, CaseIterable {
    case duplicate, moveUp, moveDown, delete, insertAbove, insertBelow, split, join
    case sortUp, sortDown, sortCaseInsensitive, sortShortest, sortLongest, shuffle, reverse
    case sortIntegerUp, sortIntegerDown, sortCommaUp, sortCommaDown, sortDotUp, sortDotDown
    case removeDuplicates, removeConsecutiveDuplicates
    case trimTrailingSpace, trimLeadingSpace, trimBoth, eolToSpace, trimAndJoin, cleanEnd
    case tabsToSpaces, spacesToTabs, indentToTabs, increaseIndent, decreaseIndent, removeBlank, mergeBlank

    static let basic: [Self] = [.duplicate, .delete, .moveUp, .moveDown, .insertAbove, .insertBelow, .split, .join]
    static let sorting: [Self] = [.sortUp, .sortDown, .sortCaseInsensitive, .sortShortest, .sortLongest, .shuffle,
                                 .reverse, .sortIntegerUp, .sortIntegerDown, .sortCommaUp, .sortCommaDown,
                                 .sortDotUp, .sortDotDown]
    static let whitespace: [Self] = [.trimTrailingSpace, .trimLeadingSpace, .trimBoth, .eolToSpace, .trimAndJoin,
                                    .tabsToSpaces, .spacesToTabs, .indentToTabs, .increaseIndent, .decreaseIndent,
                                    .cleanEnd, .removeBlank, .mergeBlank]

    var title: String {
        switch self {
        case .duplicate: "Дублировать строки"
        case .moveUp: "Переместить выше"
        case .moveDown: "Переместить ниже"
        case .delete: "Удалить строки"
        case .insertAbove: "Вставить пустую строку выше"
        case .insertBelow: "Вставить пустую строку ниже"
        case .split: "Разбить строки по видимому переносу"
        case .join: "Объединить строки"
        case .sortUp: "По возрастанию"
        case .sortDown: "По убыванию"
        case .sortCaseInsensitive: "Без учёта регистра"
        case .sortShortest: "От коротких к длинным"
        case .sortLongest: "От длинных к коротким"
        case .shuffle: "Перемешать"
        case .reverse: "В обратном порядке"
        case .sortIntegerUp: "Целые числа ↑"
        case .sortIntegerDown: "Целые числа ↓"
        case .sortCommaUp: "Десятичные с запятой ↑"
        case .sortCommaDown: "Десятичные с запятой ↓"
        case .sortDotUp: "Десятичные с точкой ↑"
        case .sortDotDown: "Десятичные с точкой ↓"
        case .removeDuplicates: "Удалить повторяющиеся строки"
        case .removeConsecutiveDuplicates: "Удалить только соседние повторы"
        case .trimTrailingSpace: "Убрать пробелы в конце строк"
        case .trimLeadingSpace: "Убрать пробелы в начале строк"
        case .trimBoth: "Убрать пробелы с обоих краёв"
        case .eolToSpace: "Заменить переносы пробелами"
        case .trimAndJoin: "Обрезать пробелы и объединить"
        case .cleanEnd: "Убрать хвостовые пробелы и переносы в конце"
        case .tabsToSpaces: "Заменить табуляции пробелами"
        case .spacesToTabs: "Заменить пробелы табуляциями"
        case .indentToTabs: "Заменить пробелы табуляциями только в отступах"
        case .increaseIndent: "Увеличить отступ"
        case .decreaseIndent: "Уменьшить отступ"
        case .removeBlank: "Удалить пустые строки"
        case .mergeBlank: "Слить последовательные пустые строки"
        }
    }

    struct Edit {
        let range: NSRange
        let text: String
        let selection: NSRange
    }

    private var usesWholeDocumentWithoutSelection: Bool {
        switch self {
        case .duplicate, .moveUp, .moveDown, .delete, .insertAbove, .insertBelow, .split, .increaseIndent, .decreaseIndent:
            false
        default: true
        }
    }

    func edit(_ text: String, selection: NSRange, tabWidth: Int = 4, softBreaks: [Int] = []) -> Edit? {
        let source = text as NSString
        guard selection.location <= source.length, NSMaxRange(selection) <= source.length else { return nil }
        let lines = LineIndex(text)
        let starts = lines.starts
        let whole = selection.length == 0 && usesWholeDocumentWithoutSelection
        let first = whole ? 0 : lines.line(containing: selection.location)
        let last = lines.line(containing: whole ? max(0, source.length - 1)
                              : selection.length == 0 ? selection.location : NSMaxRange(selection) - 1)
        func line(_ number: Int) -> SourceLine { SourceLine(number, in: lines, source: source) }
        let firstLine = line(first), lastLine = line(last)
        let affected = NSRange(location: firstLine.range.location,
                               length: NSMaxRange(lastLine.range) - firstLine.range.location)
        let adjacentEnding = last > 0 ? line(last - 1).ending : firstLine.ending
        let separator = !lastLine.ending.isEmpty ? lastLine.ending : (adjacentEnding.isEmpty ? "\n" : adjacentEnding)

        func result(_ replacement: String, replacing range: NSRange, position: Int? = nil) -> Edit {
            let count = replacement.utf16.count
            let after = position.map { NSRange(location: $0, length: 0) }
                ?? (selection.length == 0
                    ? NSRange(location: range.location + max(0, min(count, selection.location - range.location)), length: 0)
                    : NSRange(location: range.location, length: count))
            return Edit(range: range, text: replacement, selection: after)
        }

        switch self {
        case .duplicate:
            let prefix = lastLine.ending.isEmpty ? separator : ""
            let insertion = NSMaxRange(affected)
            return Edit(range: NSRange(location: insertion, length: 0),
                        text: prefix + source.substring(with: affected),
                        selection: NSRange(location: insertion + prefix.utf16.count + selection.location - affected.location,
                                           length: selection.length))
        case .delete:
            return result("", replacing: affected, position: affected.location)
        case .insertAbove, .insertBelow:
            let current = line(lines.line(containing: selection.location))
            let insertion = self == .insertAbove ? current.range.location
                : NSMaxRange(current.range) - current.ending.utf16.count
            return result(current.ending.isEmpty ? separator : current.ending,
                          replacing: NSRange(location: insertion, length: 0),
                          position: self == .insertAbove ? insertion : NSMaxRange(current.range)
                              + (current.ending.isEmpty ? separator.utf16.count : 0))
        case .moveUp, .moveDown:
            guard self == .moveUp ? first > 0 : last + 1 < starts.count && starts[last + 1] < source.length else { return nil }
            let lower = self == .moveUp ? first - 1 : first
            let upper = self == .moveDown ? last + 1 : last
            let slots = (lower...upper).map(line)
            let content = slots.map(\.content)
            let order = self == .moveUp ? Array(content.dropFirst()) + [content[0]]
                : [content[content.count - 1]] + Array(content.dropLast())
            let movedLines = zip(order, slots).map { $0 + $1.ending }
            let moved = movedLines.joined()
            let range = NSRange(location: starts[lower], length: NSMaxRange(slots[slots.count - 1].range) - starts[lower])
            let start = range.location + (self == .moveUp ? 0 : movedLines[0].utf16.count)
            let end = self == .moveUp ? range.location + moved.utf16.count - (movedLines.last?.utf16.count ?? 0)
                : range.location + moved.utf16.count
            let movedSelection = selection.length == 0
                ? NSRange(location: min(end, start + selection.location - affected.location), length: 0)
                : NSRange(location: start, length: end - start)
            return Edit(range: range, text: moved, selection: movedSelection)
        case .split:
            let offsets = softBreaks.filter { $0 > affected.location && $0 < NSMaxRange(affected) }
            guard !offsets.isEmpty else { return nil }
            let replacement = NSMutableString(string: source.substring(with: affected))
            for offset in offsets.reversed() {
                let row = line(lines.line(containing: offset))
                guard offset > row.range.location, offset < NSMaxRange(row.range) - row.ending.utf16.count else { continue }
                replacement.insert(row.ending.isEmpty ? separator : row.ending, at: offset - affected.location)
            }
            return result(replacement as String, replacing: affected)
        case .join, .eolToSpace:
            let range = whole ? affected : selection
            guard range.length > 0 else { return nil }
            let substring = source.substring(with: range)
            var joined = ""
            var hasTrailingSpace = range.location > 0 && source.character(at: range.location - 1) == 32
            for character in substring {
                if character == "\r\n" || character == "\n" || character == "\r" {
                    if !hasTrailingSpace { joined.append(" ") }
                    hasTrailingSpace = true
                } else {
                    joined.append(character)
                    hasTrailingSpace = character == " "
                }
            }
            return result(joined, replacing: range)
        default:
            break
        }

        let slots = (first...last).map(line)
        let contents = slots.map(\.content)
        let horizontal = CharacterSet(charactersIn: " \t")
        let updated: [String]
        switch self {
        case .sortUp: updated = contents.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        case .sortDown: updated = contents.sorted { $1.utf8.lexicographicallyPrecedes($0.utf8) }
        case .sortCaseInsensitive: updated = contents.sorted { $0.caseInsensitiveCompare($1) == .orderedAscending }
        case .sortShortest: updated = contents.sorted { $0.count < $1.count }
        case .sortLongest: updated = contents.sorted { $0.count > $1.count }
        case .shuffle: updated = contents.shuffled()
        case .reverse: updated = Array(contents.reversed())
        case .sortIntegerUp, .sortIntegerDown:
            let values = contents.map { (line: $0, key: ($0 as NSString).longLongValue) }
            updated = values.sorted { self == .sortIntegerUp ? $0.key < $1.key : $0.key > $1.key }.map(\.line)
        case .sortCommaUp, .sortCommaDown, .sortDotUp, .sortDotDown:
            let comma = self == .sortCommaUp || self == .sortCommaDown
            let ascending = self == .sortCommaUp || self == .sortDotUp
            let values = contents.map { line -> (line: String, key: Double) in
                let normalized = comma ? line.replacingOccurrences(of: ",", with: ".") : line
                let key = (normalized as NSString).doubleValue
                return (line, key.isNaN ? 0 : key)
            }
            updated = values.sorted { ascending ? $0.key < $1.key : $0.key > $1.key }.map(\.line)
        case .removeDuplicates:
            var seen = Set<Data>()
            updated = contents.filter { seen.insert(Data($0.utf8)).inserted }
        case .removeConsecutiveDuplicates:
            updated = contents.enumerated().compactMap { offset, item in
                offset > 0 && item.utf8.elementsEqual(contents[offset - 1].utf8) ? nil : item
            }
        case .trimTrailingSpace, .cleanEnd:
            let trimmed = contents.map { String($0.reversed().drop(while: Self.isHorizontal).reversed()) }
            if self == .cleanEnd && NSMaxRange(affected) == source.length {
                let end = trimmed.lastIndex { !$0.isEmpty }.map { $0 + 1 } ?? 0
                let joined = trimmed.prefix(end).enumerated().map { $0.element + ($0.offset + 1 < end ? slots[$0.offset].ending : "") }.joined()
                return result(joined, replacing: affected)
            }
            updated = trimmed
        case .trimLeadingSpace: updated = contents.map { String($0.drop(while: Self.isHorizontal)) }
        case .trimBoth: updated = contents.map { $0.trimmingCharacters(in: horizontal) }
        case .trimAndJoin:
            return result(contents.map { $0.trimmingCharacters(in: horizontal) }.joined(separator: " ") + lastLine.ending,
                          replacing: affected)
        case .tabsToSpaces, .spacesToTabs, .indentToTabs, .increaseIndent, .decreaseIndent:
            updated = contents.map { adjustIndent($0, width: max(1, tabWidth)) }
        case .removeBlank: updated = slots.filter { !$0.isBlank }.map(\.content)
        case .mergeBlank:
            updated = slots.enumerated().compactMap { offset, item in
                offset > 0 && item.isBlank && slots[offset - 1].isBlank ? nil : item.content
            }
        default: return nil
        }
        let replacement = updated.enumerated().map { index, line in
            line + (index == updated.count - 1 ? lastLine.ending : slots[index].ending)
        }.joined()
        return result(replacement, replacing: affected)
    }

    private static func isHorizontal(_ character: Character) -> Bool { character == " " || character == "\t" }

    private func adjustIndent(_ line: String, width: Int) -> String {
        if self == .increaseIndent { return "\t" + line }
        if self == .decreaseIndent {
            if line.first == "\t" { return String(line.dropFirst()) }
            return String(line.dropFirst(line.prefix(width).prefix { $0 == " " }.count))
        }
        var result = ""
        var column = 0
        var pending = 0
        var leading = true
        for char in line {
            if char == " " && self != .tabsToSpaces && (self != .indentToTabs || leading) {
                pending += 1
                column += 1
                if column % width == 0, pending > 1 { result += "\t"; pending = 0 }
                continue
            }
            if pending > 0 { result += String(repeating: " ", count: pending); pending = 0 }
            if char == "\t" {
                let count = width - column % width
                result += self == .tabsToSpaces ? String(repeating: " ", count: count) : "\t"
                column += count
            } else {
                result.append(char)
                if char != " " { leading = false }
                column += 1
            }
        }
        if pending > 0 { result += String(repeating: " ", count: pending) }
        return result
    }
}


enum LineComment: String, CaseIterable {
    case toggle, add, remove, wrap, unwrap

    var title: String {
        switch self {
        case .toggle: "Переключить комментарий строки"
        case .add: "Закомментировать строки"
        case .remove: "Раскомментировать строки"
        case .wrap: "Закомментировать блок"
        case .unwrap: "Раскомментировать блок"
        }
    }

    struct Syntax {
        var line: String? = nil
        var block: (open: String, close: String)? = nil

        static func forExtension(_ ext: String) -> Self {
            switch ext {
            case "md", "markdown", "mdx", "html", "htm", "xml", "svg": return Syntax(block: ("<!--", "-->"))
            case "sql": return Syntax(line: "--", block: ("/*", "*/"))
            case "lua": return Syntax(line: "--", block: ("--[[", "]]"))
            case "py", "pyw", "rb", "sh", "bash", "zsh", "fish", "yaml", "yml", "toml", "pl", "r": return Syntax(line: "#")
            case "ini", "asm": return Syntax(line: ";")
            case "tex": return Syntax(line: "%")
            case "vim": return Syntax(line: "\"")
            case "swift", "js", "ts", "tsx", "jsx", "mjs", "cjs", "java", "kt", "kts", "c", "cc", "cpp",
                 "h", "hh", "hpp", "cs", "go", "rs", "php", "jsonc", "scss", "less":
                return Syntax(line: "//", block: ("/*", "*/"))
            case "css": return Syntax(block: ("/*", "*/"))
            default: return Syntax()
            }
        }
    }

    func available(for syntax: Syntax) -> Bool {
        switch self {
        case .add, .remove: syntax.line != nil
        case .toggle: syntax.line != nil || syntax.block != nil
        case .wrap, .unwrap: syntax.block != nil
        }
    }

    func edit(_ text: String, selection: NSRange, syntax: Syntax) -> LineCommand.Edit? {
        let source = text as NSString
        let index = LineIndex(text)
        let first = index.line(containing: selection.location)
        let last = index.line(containing: max(selection.location, NSMaxRange(selection) - 1))
        let lines = (first...last).map { SourceLine($0, in: index, source: source) }
        guard let beginning = lines.first, let ending = lines.last else { return nil }

        if let prefix = syntax.line, self == .toggle || self == .add || self == .remove {
            let remove = self == .remove || (self == .toggle && lines.filter { !$0.isBlank }.allSatisfy {
                $0.content.drop(while: Self.isIndent).hasPrefix(prefix)
            } && lines.contains { !$0.isBlank })
            let replacement = lines.map { line -> String in
                let indent = line.content.prefix(while: Self.isIndent)
                let rest = line.content.dropFirst(indent.count)
                if remove {
                    guard rest.hasPrefix(prefix) else { return line.text }
                    let uncommented = rest.dropFirst(prefix.count)
                    return String(indent) + String(uncommented.first == " " ? uncommented.dropFirst() : uncommented) + line.ending
                }
                if rest.hasPrefix(prefix) || (line.isBlank && lines.count > 1) { return line.text }
                return String(indent) + prefix + (rest.isEmpty ? "" : " ") + rest + line.ending
            }.joined()
            let range = NSRange(location: beginning.range.location, length: NSMaxRange(ending.range) - beginning.range.location)
            return LineCommand.Edit(range: range, text: replacement, selection: NSRange(location: range.location,
                length: selection.length == 0 ? 0 : replacement.utf16.count))
        }

        guard let delimiters = syntax.block else { return nil }
        var range = selection
        if range.length == 0 {
            let indent = beginning.content.prefix(while: Self.isIndent).utf16.count
            range = NSRange(location: beginning.range.location + indent, length: beginning.content.utf16.count - indent)
        }
        let body = source.substring(with: range)
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasWrapper = trimmed.hasPrefix(delimiters.open) && trimmed.hasSuffix(delimiters.close)
            && trimmed.utf16.count >= delimiters.open.utf16.count + delimiters.close.utf16.count
        let replacement: String
        if self == .unwrap || (self == .toggle && hasWrapper) {
            guard hasWrapper else { return nil }
            let inside = trimmed.dropFirst(delimiters.open.count).dropLast(delimiters.close.count)
            let prefix = body.prefix { $0.isWhitespace }
            let suffix = body.reversed().prefix { $0.isWhitespace }.reversed()
            replacement = String(prefix) + inside + String(suffix)
        } else {
            // A closing delimiter in the body would terminate the new comment early.
            guard !body.contains(delimiters.close), delimiters.open != "<!--" || !body.contains("--") else { return nil }
            replacement = delimiters.open + body + delimiters.close
        }
        return LineCommand.Edit(range: range, text: replacement,
                                selection: NSRange(location: range.location, length: replacement.utf16.count))
    }

    private static func isIndent(_ character: Character) -> Bool { character == " " || character == "\t" }
}

enum SelectionCase: String, CaseIterable {
    case upper, lower, proper, properBlend, sentence, sentenceBlend, invert, random

    var title: String {
        switch self {
        case .upper: "ВЕРХНИЙ РЕГИСТР"
        case .lower: "нижний регистр"
        case .proper: "Каждое Слово С Заглавной"
        case .properBlend: "Заглавные в словах, остальное без изменений"
        case .sentence: "Первое слово в предложении с заглавной"
        case .sentenceBlend: "Заглавные в предложениях, остальное без изменений"
        case .invert: "Инвертировать регистр"
        case .random: "Случайный регистр"
        }
    }

    func apply(_ value: String) -> String {
        switch self {
        case .upper: return value.uppercased()
        case .lower: return value.lowercased()
        case .invert:
            return value.map { $0.isUppercase ? $0.lowercased() : $0.uppercased() }.joined()
        case .random:
            return value.map { Bool.random() ? $0.lowercased() : $0.uppercased() }.joined()
        default:
            let perWord = self == .proper || self == .properBlend
            let blend = self == .properBlend || self == .sentenceBlend
            var capitalize = true
            return value.map { character -> String in
                if character.isLetter {
                    defer { capitalize = false }
                    return capitalize ? character.uppercased() : (blend ? String(character) : character.lowercased())
                }
                if perWord { capitalize = !character.isNumber && character != "'" && character != "’" }
                else if ".!?…".contains(character) || character.isNewline { capitalize = true }
                return String(character)
            }.joined()
        }
    }
}

enum BookmarkLines: String, CaseIterable {
    case cut, copy, paste, removeMarked, removeUnmarked, invert

    var title: String {
        switch self {
        case .cut: "Вырезать отмеченные строки"
        case .copy: "Копировать отмеченные строки"
        case .paste: "Заменить отмеченные строки из буфера"
        case .removeMarked: "Удалить отмеченные строки"
        case .removeUnmarked: "Удалить строки без закладок"
        case .invert: "Инвертировать закладки"
        }
    }
}
