import Foundation

struct BracketCheck: Sendable {
    struct Issue: Sendable {
        let offset: Int
        let message: String
    }

    let pairs: [Int: Int]
    let issue: Issue?

    init(_ text: String, fileExtension: String) throws {
        let source = text as NSString
        let ignored = Self.ignoredText(for: fileExtension)?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? []
        let units = Array(text.utf16)
        var span = 0
        var position = 0
        var stack: [(offset: Int, expected: UInt16)] = []
        var matches: [Int: Int] = [:]
        var error: Issue?
        while position < units.count {
            if position.isMultiple(of: 4096) { try Task.checkCancellation() }
            while span < ignored.count && NSMaxRange(ignored[span].range) <= position { span += 1 }
            if span < ignored.count && ignored[span].range.location <= position {
                position = NSMaxRange(ignored[span].range)
                continue
            }
            switch units[position] {
            case 40: stack.append((position, 41))
            case 91: stack.append((position, 93))
            case 123: stack.append((position, 125))
            case 41, 93, 125:
                if let open = stack.last, open.expected == units[position] {
                    stack.removeLast()
                    matches[open.offset] = position
                    matches[position] = open.offset
                } else if error == nil {
                    let actual = String(decoding: [units[position]], as: UTF16.self)
                    let message: String
                    if let open = stack.last {
                        let expected = String(decoding: [open.expected], as: UTF16.self)
                        message = "Ожидалась «\(expected)», встретилась «\(actual)»."
                    } else {
                        message = "У «\(actual)» нет открывающей скобки."
                    }
                    error = Issue(offset: position, message: message)
                }
            default: break
            }
            position += 1
        }
        if error == nil, let open = stack.last {
            let expected = String(decoding: [open.expected], as: UTF16.self)
            error = Issue(offset: open.offset, message: "Требуется закрывающая скобка «\(expected)».")
        }
        pairs = matches
        issue = error
    }

    private static let json = try! NSRegularExpression(pattern: #""(?:\\.|[^"\\\r\n])*"?"#)
    private static let sql = try! NSRegularExpression(pattern:
        #"--[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)|(\$(?:[a-zA-Z_]\w*)?\$)[\s\S]*?\1|'(?:''|[^'])*'|[\x60][^\x60]*[\x60]|"(?:""|[^"])*""#
    )
    private static let markdown = try! NSRegularExpression(pattern:
        #"(?m)^[ \t]{0,3}([\x60]{3,}|~{3,})[^\r\n]*(?:\r\n|\r|\n|\z)[\s\S]*?(?:^[ \t]{0,3}\1[\x60~]*[ \t]*(?=\r?$)|\z)|(?<![\x60])([\x60]+)(?![\x60])[^\r\n]*?\2(?![\x60])|\\[()\[\]{}]"#
    )
    private static let hashLanguage = try! NSRegularExpression(pattern:
        #"[#][^\r\n]*|"""[\s\S]*?(?:"""|\z)|'''[\s\S]*?(?:'''|\z)|"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'|[\x60][^\x60]*[\x60]|\\[()\[\]{}]"#
    )
    private static let config = try! NSRegularExpression(pattern:
        #"(?m)(?:^|[ \t])[#;][^\r\n]*|"(?:\\.|[^"\\\r\n])*"|'(?:''|[^'\r\n])*'"#
    )
    private static let code = try! NSRegularExpression(pattern:
        #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)|"""[\s\S]*?(?:"""|\z)|"(?:\\.|[^"\\\r\n])*"|'(?:\\.|[^'\\\r\n])*'"#
    )
    private static let csv = try! NSRegularExpression(pattern: #""(?:""|[^"])*""#)
    private static let markup = try! NSRegularExpression(pattern: #"<!--[\s\S]*?(?:-->|\z)|<!\[CDATA\[[\s\S]*?(?:\]\]>|\z)|(?<==)\s*(?:"[^"]*"|'[^']*')"#)

    private static func ignoredText(for fileExtension: String) -> NSRegularExpression? {
        switch fileExtension {
        case "json", "jsonrpc", "json-rpc": return json
        case "sql": return sql
        case "md", "markdown": return markdown
        case "py", "rb", "sh", "zsh": return hashLanguage
        case "yaml", "yml", "ini", "toml": return config
        case "csv", "tsv": return csv
        case "html", "xml", "svg": return markup
        case "swift", "js", "jsx", "mjs", "ts", "tsx", "kt", "kts", "java", "c", "h", "cpp", "hpp",
             "cs", "go", "rs", "css": return code
        default: return nil
        }
    }
}
