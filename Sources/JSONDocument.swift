import Foundation

struct JSONDocument: Sendable {
    struct Token: Sendable {
        let start: Int
        let end: Int
        var next: Int
        var count = 0
    }

    struct SyntaxError: LocalizedError {
        let location: Int
        let line: Int
        let column: Int
        let reason: String

        var errorDescription: String? { "Строка \(line), столбец \(column). \(reason)" }
    }

    let bytes: [UInt8]
    let tokens: [Token]
    private let checkpoints: [Position]

    private struct Position: Sendable {
        var byte = 0
        var utf16 = 0

        mutating func advance(in bytes: [UInt8]) {
            let first = bytes[byte]
            byte += first < 0x80 ? 1 : first < 0xe0 ? 2 : first < 0xf0 ? 3 : 4
            utf16 += first < 0xf0 ? 1 : 2
        }
    }

    private static let checkpointSpacing = 4096

    init(_ text: String) throws {
        var parser = Parser(bytes: Array(text.utf8))
        try parser.value(depth: 0)
        parser.skipWhitespace()
        guard parser.mark == parser.bytes.count else { throw parser.error("Лишний текст после значения JSON.") }
        bytes = parser.bytes
        tokens = parser.tokens
        var positions = [Position()]
        var position = Position()
        var next = Self.checkpointSpacing
        while position.byte < bytes.count {
            position.advance(in: bytes)
            if position.byte >= next {
                try Task.checkCancellation()
                positions.append(position)
                next = position.byte + Self.checkpointSpacing
            }
        }
        checkpoints = positions
    }

    func kind(_ token: Int) -> UInt8 { bytes[tokens[token].start] }

    func children(of token: Int) -> [Int] {
        let container = tokens[token]
        guard container.count > 0 else { return [] }
        let object = kind(token) == 123
        var children: [Int] = []
        children.reserveCapacity(container.count)
        var at = token + 1
        for _ in 0..<container.count {
            children.append(at)
            if object { at += 2 }
            at = tokens[at].next + 1
        }
        return children
    }

    func valuePreview(at index: Int) -> String {
        switch kind(index) {
        case 123: return "Объект · \(tokens[index].count)"
        case 91: return "Массив · \(tokens[index].count)"
        default: return spelling(at: index, limit: 150)
        }
    }

    func key(at index: Int) -> String {
        let token = tokens[index]
        guard token.end - token.start <= 1024 else { return spelling(at: index, limit: 150) }
        let data = Data(bytes[token.start..<token.end])
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? String
            ?? spelling(at: index, limit: 150)
    }

    func sourceLocation(of token: Int) -> Int {
        let target = tokens[token].start
        var position = checkpoint(at: target, using: \.byte)
        while position.byte < target { position.advance(in: bytes) }
        return position.utf16
    }

    func byteOffset(atSourceLocation location: Int) -> Int {
        var position = checkpoint(at: location, using: \.utf16)
        while position.utf16 < location, position.byte < bytes.count {
            let previous = position.byte
            position.advance(in: bytes)
            if position.utf16 > location { return previous }
        }
        return position.byte
    }

    private func checkpoint(at offset: Int, using coordinate: KeyPath<Position, Int>) -> Position {
        var lower = 0
        var upper = checkpoints.count
        while upper - lower > 1 {
            let mid = (lower + upper) / 2
            if checkpoints[mid][keyPath: coordinate] <= offset { lower = mid }
            else { upper = mid }
        }
        return checkpoints[lower]
    }

    private func spelling(at index: Int, limit: Int) -> String {
        let token = tokens[index]
        let end = min(token.end, token.start + limit)
        let text = String(decoding: bytes[token.start..<end], as: UTF8.self)
        return end < token.end ? text + "…" : text
    }

    func formatted(pretty: Bool, newline: String = "\n") -> String {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var depth = 0
        let lineBreak = Array(newline.utf8)

        for (index, token) in tokens.enumerated() {
            let byte = bytes[token.start]
            let previous: UInt8 = index > 0 ? kind(index - 1) : 0
            let closing = byte == 125 || byte == 93
            let opening = byte == 123 || byte == 91
            if closing { depth -= 1 }
            if pretty {
                let afterOpening = previous == 123 || previous == 91
                if previous == 44 || afterOpening != closing {
                    out.append(contentsOf: lineBreak)
                    out.append(contentsOf: repeatElement(UInt8(32), count: depth * 2))
                } else if previous == 58 {
                    out.append(32)
                }
            }
            out.append(contentsOf: bytes[token.start..<token.end])
            if opening { depth += 1 }
        }
        if pretty { out.append(contentsOf: lineBreak) }
        return String(decoding: out, as: UTF8.self)
    }

    private struct Parser {
        let bytes: [UInt8]
        var tokens: [Token] = []
        var mark = 0
        var byte: UInt8 { mark < bytes.count ? bytes[mark] : 0 }

        mutating func skipWhitespace() {
            while byte == 32 || byte == 9 || byte == 10 || byte == 13 { mark += 1 }
        }

        func error(_ reason: String) -> SyntaxError {
            let prefix = String(decoding: bytes[..<mark], as: UTF8.self)
            let lines = prefix.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let column = (lines.last?.count ?? 0) + 1
            return SyntaxError(location: prefix.utf16.count, line: max(1, lines.count), column: column, reason: reason)
        }

        mutating func add(start: Int) {
            tokens.append(Token(start: start, end: mark, next: tokens.count + 1))
        }

        mutating func punctuation(_ expected: UInt8, _ message: String) throws {
            guard byte == expected else { throw error(message) }
            let start = mark
            mark += 1
            add(start: start)
        }

        mutating func value(depth: Int) throws {
            if tokens.count.isMultiple(of: 1024) { try Task.checkCancellation() }
            skipWhitespace()
            guard depth <= 512 else { throw error("Поддерживается до 512 уровней вложенности.") }
            let start = mark
            switch byte {
            case 123, 91:
                try container(depth: depth, object: byte == 123)
                return
            case 34: try string()
            case 45, 48...57: try number()
            case 116: try literal("true")
            case 102: try literal("false")
            case 110: try literal("null")
            default: throw error("Ожидалось значение JSON.")
            }
            add(start: start)
        }

        mutating func container(depth: Int, object: Bool) throws {
            let index = tokens.count
            let closing: UInt8 = object ? 125 : 93
            try punctuation(object ? 123 : 91, "Ожидалось начало объекта или массива.")
            skipWhitespace()
            var count = 0
            if byte != closing {
                while true {
                    if object {
                        let start = mark
                        try string()
                        add(start: start)
                        skipWhitespace()
                        try punctuation(58, "После имени свойства требуется двоеточие.")
                    }
                    try value(depth: depth + 1)
                    count += 1
                    skipWhitespace()
                    if byte != 44 { break }
                    try punctuation(44, "Ожидалась запятая.")
                    skipWhitespace()
                }
            }
            try punctuation(closing, object ? "Ожидалась «}» или запятая." : "Ожидалась «]» или запятая.")
            tokens[index].count = count
            tokens[index].next = tokens.count
        }

        mutating func string() throws {
            guard byte == 34 else { throw error("Ожидалась строка в двойных кавычках.") }
            mark += 1
            while byte != 34 {
                if mark.isMultiple(of: 65_536) { try Task.checkCancellation() }
                if byte < 32 { throw error("Строка не закрыта или содержит управляющий символ.") }
                if byte == 92 {
                    mark += 1
                    switch byte {
                    case 34, 47, 92, 98, 102, 110, 114, 116: break
                    case 117:
                        for _ in 0..<4 {
                            mark += 1
                            guard (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte) else {
                                throw error("После \\u требуется четыре шестнадцатеричные цифры.")
                            }
                        }
                    default: throw error("Недопустимая escape-последовательность.")
                    }
                }
                mark += 1
            }
            mark += 1
        }

        mutating func literal(_ text: String) throws {
            for expected in text.utf8 {
                guard byte == expected else { throw error("Ожидалось значение \(text).") }
                mark += 1
            }
        }

        mutating func number() throws {
            if byte == 45 { mark += 1 }
            if byte == 48 { mark += 1 } else { try digits() }
            if byte == 46 {
                mark += 1
                try digits()
            }
            if byte == 69 || byte == 101 {
                mark += 1
                if byte == 43 || byte == 45 { mark += 1 }
                try digits()
            }
        }

        mutating func digits() throws {
            guard (48...57).contains(byte) else { throw error("В числе ожидалась цифра.") }
            repeat { mark += 1 } while (48...57).contains(byte)
        }
    }
}
