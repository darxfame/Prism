import AppKit

struct MarkdownTemplate {
    let title: String
    let pattern: String
    var block = true
    var usesSelectedText = false

    static let all: [Self] = [
        .init(title: "Заголовок", pattern: "## ‹Заголовок›", usesSelectedText: true),
        .init(title: "Маркированный список", pattern: "- ‹Первый пункт›\n- Второй пункт", usesSelectedText: true),
        .init(title: "Нумерованный список", pattern: "1. ‹Первый пункт›\n2. Второй пункт", usesSelectedText: true),
        .init(title: "Список задач · чекбоксы", pattern: "- [ ] ‹Первая задача›\n- [ ] Вторая задача", usesSelectedText: true),
        .init(title: "Таблица", pattern: "| ‹Столбец 1› | Столбец 2 |\n| --- | --- |\n| Значение 1 | Значение 2 |"),
        .init(title: "Ссылка", pattern: "[{{text}}](‹https://example.com›)", block: false),
        .init(title: "Изображение", pattern: "![{{text}}](‹images/photo.png›)", block: false),
        .init(title: "Цитата", pattern: "> ‹Текст цитаты›", usesSelectedText: true),
        .init(title: "Блок кода", pattern: "```‹text›\nКод\n```"),
        .init(title: "Сноска", pattern: "Текст[^{{note}}]\n\n[^{{note}}]: ‹Примечание›"),
        .init(title: "Формула KaTeX", pattern: "$$\n‹a^2 + b^2 = c^2›\n$$"),
        .init(title: "Диаграмма Mermaid", pattern: "```mermaid\nflowchart LR\n    A[‹Начало›] --> B[Конец]\n```"),
        .init(title: "Диаграмма PlantUML", pattern: "```plantuml\n@startuml\n‹Alice› -> Bob: Привет\n@enduml\n```")
    ]

    func insertion(in source: NSString, replacing selection: NSRange) -> (text: String, field: NSRange) {
        let lineIndex = LineIndex(source as String)
        let first = lineIndex.starts.count > 1 ? lineIndex.starts[1] : 0
        let firstLine = source.substring(to: first)
        let newline = firstLine.hasSuffix("\r\n") ? "\r\n" : firstLine.hasSuffix("\r") ? "\r" : "\n"
        let previous = source.substring(to: selection.location)
        let following = source.substring(from: NSMaxRange(selection))
        let selected = source.substring(with: selection).split(whereSeparator: \.isNewline).joined(separator: " ")
        let label = (selected.isEmpty ? "Текст" : selected)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        var template = pattern
        if template.contains("{{note}}") {
            var note = "note"
            var index = 2
            while source.range(of: "[^\(note)]", options: .caseInsensitive).location != NSNotFound {
                note = "note-\(index)"
                index += 1
            }
            template = template.replacingOccurrences(of: "{{note}}", with: note)
        }
        let start = template.firstIndex(of: "‹")!
        let end = template.firstIndex(of: "›")!
        var prefix = String(template[..<start]).replacingOccurrences(of: "{{text}}", with: label)
        let value = usesSelectedText && !selected.isEmpty ? selected : String(template[template.index(after: start)..<end])
        var suffix = String(template[template.index(after: end)...])
        prefix = prefix.replacingOccurrences(of: "\n", with: newline)
        suffix = suffix.replacingOccurrences(of: "\n", with: newline)
        if block {
            if !previous.isEmpty, !previous.hasSuffix(newline + newline) {
                prefix = (previous.hasSuffix(newline) ? newline : newline + newline) + prefix
            }
            if !following.hasPrefix(newline + newline) {
                suffix += following.isEmpty || following.hasPrefix(newline) ? newline : newline + newline
            }
        }
        return (prefix + value + suffix, NSRange(location: selection.location + prefix.utf16.count, length: value.utf16.count))
    }
}
