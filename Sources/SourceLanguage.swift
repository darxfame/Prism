import Foundation

// These are Prism's source profiles, not full Scintilla lexers.
enum SourceLanguage: String {
    case automatic, plain
    case markdown = "md", json, sql
    case yaml, toml, ini, html, xml
    case swift, javascript = "js", typescript = "ts", python = "py", ruby = "rb", shell = "sh"
    case kotlin = "kt", java, c, cpp, csharp = "cs", go, rust = "rs", css

    var title: String {
        switch self {
        case .automatic: "Автоматически (по расширению)"
        case .plain: "Обычный текст"
        case .markdown: "Markdown"
        case .json: "JSON"
        case .sql: "SQL"
        case .yaml: "YAML"
        case .toml: "TOML"
        case .ini: "INI"
        case .html: "HTML"
        case .xml: "XML"
        case .swift: "Swift"
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .python: "Python"
        case .ruby: "Ruby"
        case .shell: "Shell"
        case .kotlin: "Kotlin"
        case .java: "Java"
        case .c: "C"
        case .cpp: "C++"
        case .csharp: "C#"
        case .go: "Go"
        case .rust: "Rust"
        case .css: "CSS"
        }
    }

    var usesAutomaticExtension: Bool { self == .automatic }

    func extensionForSource(_ detected: String) -> String {
        switch self {
        case .automatic: detected
        case .plain: ""
        default: rawValue
        }
    }
}
