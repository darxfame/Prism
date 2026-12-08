import AppKit
import SQLite3

struct SQLTrial: Sendable {
    let succeeded: Bool
    let report: String
}

enum SQLWorkbench {
    static let keywords = """
        SELECT FROM WHERE JOIN INNER LEFT RIGHT FULL OUTER CROSS ON AS BY GROUP HAVING ORDER ASC DESC
        LIMIT OFFSET DISTINCT UNION ALL INTERSECT EXCEPT WITH RECURSIVE INSERT INTO VALUES UPDATE SET DELETE
        CREATE ALTER DROP TRUNCATE TABLE INDEX VIEW PRIMARY FOREIGN KEY REFERENCES DEFAULT NOT AND OR IS IN
        LIKE BETWEEN EXISTS CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK RETURNING COUNT SUM AVG MIN MAX
        COALESCE ROW_NUMBER OVER PARTITION
        """.split(whereSeparator: \.isWhitespace).map(String.init)

    static func run(_ script: String) -> SQLTrial {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SQLTrial(succeeded: false, report: "В файле или выделении нет запроса.")
        }
        guard !script.utf8.contains(0), script.utf8.count <= 1_048_576 else {
            return SQLTrial(succeeded: false, report: "Для пробного запуска выберите SQL размером до 1 МБ.")
        }
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(":memory:", &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { sqlite3_close(database) }
        guard opened == SQLITE_OK, let database else {
            return SQLTrial(succeeded: false, report: "Не удалось создать временную базу SQLite.")
        }

        guard sqlite3_exec(database, "PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK else {
            return SQLTrial(succeeded: false, report: "Не удалось настроить изолированный запуск SQLite.")
        }
        sqlite3_limit(database, SQLITE_LIMIT_ATTACHED, 0)
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 1_048_576)
        sqlite3_limit(database, SQLITE_LIMIT_COLUMN, 100)
        sqlite3_limit(database, SQLITE_LIMIT_EXPR_DEPTH, 100)
        let configured = sqlite3_set_authorizer(database, { _, action, _, argument, _, _ in
            switch action {
            case SQLITE_ATTACH, SQLITE_DETACH, SQLITE_PRAGMA, SQLITE_CREATE_VTABLE, SQLITE_DROP_VTABLE:
                return SQLITE_DENY
            case SQLITE_FUNCTION:
                let name = argument.map { String(cString: $0).lowercased() } ?? ""
                if ["load_extension", "readfile", "writefile", "fts3_tokenizer", "edit"].contains(name) { return SQLITE_DENY }
                return SQLITE_OK
            default: return SQLITE_OK
            }
        }, nil)
        guard configured == SQLITE_OK else {
            return SQLTrial(succeeded: false, report: "Не удалось ограничить доступ SQLite к внешним ресурсам.")
        }
        var deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        return withUnsafeMutablePointer(to: &deadline) { clock in
            sqlite3_progress_handler(database, 500, { context in
                guard let context else { return 1 }
                let deadline = context.assumingMemoryBound(to: UInt64.self).pointee
                return DispatchTime.now().uptimeNanoseconds >= deadline || Task<Never, Never>.isCancelled ? 1 : 0
            }, clock)
            defer { sqlite3_progress_handler(database, 0, nil, nil) }
            return execute(script, in: database, deadline: clock.pointee)
        }
    }

    private static func execute(_ script: String, in database: OpaquePointer, deadline: UInt64) -> SQLTrial {
        script.withCString { start in
            var cursor = start
            var statements = 0
            var report: [String] = []
            var availableRows = 50
            while cursor.pointee != 0 {
                guard DispatchTime.now().uptimeNanoseconds < deadline, statements < 200, !Task<Never, Never>.isCancelled else {
                    return SQLTrial(succeeded: false, report: "Достигнут предел пробного запуска. Попробуйте меньший фрагмент.")
                }
                let origin = cursor
                var tail: UnsafePointer<CChar>?
                var statement: OpaquePointer?
                let prepared = sqlite3_prepare_v2(database, origin, -1, &statement, &tail)
                guard prepared == SQLITE_OK else {
                    let offset = max(0, Int(sqlite3_error_offset(database)))
                    return failure(prepared, database: database, line: lineNumber(at: start.distance(to: origin) + offset, in: script))
                }
                guard let tail, tail > origin else { break }
                cursor = tail
                guard let statement else { continue }
                defer { sqlite3_finalize(statement) }

                statements += 1
                let before = sqlite3_total_changes64(database)
                let columns = sqlite3_column_count(statement)
                let names = (0..<columns).map { index in
                    sqlite3_column_name(statement, index).map { String(cString: $0) } ?? "Колонка \(index + 1)"
                }
                var rows = 0
                var output: [String] = []
                while true {
                    let result = sqlite3_step(statement)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW else {
                        return failure(result, database: database, line: lineNumber(at: start.distance(to: origin), in: script))
                    }
                    rows += 1
                    if availableRows > 0 {
                        output.append((0..<min(columns, 12)).map { value(of: statement, column: $0) }.joined(separator: "  ·  "))
                        availableRows -= 1
                    }
                }
                if columns > 0 {
                    var lines = ["Запрос \(statements) · строк: \(rows)", names.prefix(12).joined(separator: "  ·  ")]
                    lines.append(contentsOf: output)
                    if columns > 12 || rows > output.count { lines.append("Показана часть результата.") }
                    report.append(lines.joined(separator: "\n"))
                } else {
                    let changed = sqlite3_total_changes64(database) - before
                    report.append("Команда \(statements) выполнена" + (changed > 0 ? " · изменений: \(changed)" : ""))
                }
            }
            guard statements > 0 else { return SQLTrial(succeeded: false, report: "В файле или выделении нет запроса.") }
            return SQLTrial(succeeded: true, report: report.joined(separator: "\n\n"))
        }
    }

    private static func lineNumber(at byteOffset: Int, in script: String) -> Int {
        let prefix = String(decoding: script.utf8.prefix(byteOffset), as: UTF8.self)
        return max(1, prefix.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
    }

    private static func failure(_ code: Int32, database: OpaquePointer, line: Int) -> SQLTrial {
        let message = code == SQLITE_INTERRUPT ? "Достигнут предел времени пробного запуска." : String(cString: sqlite3_errmsg(database))
        return SQLTrial(succeeded: false, report: "Строка \(line)\n\(message)")
    }

    private static func value(of statement: OpaquePointer, column: Int32) -> String {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: return "NULL"
        case SQLITE_BLOB: return "BLOB (\(sqlite3_column_bytes(statement, column)) байт)"
        default:
            guard let text = sqlite3_column_text(statement, column) else { return "" }
            let length = Int(sqlite3_column_bytes(statement, column))
            let prefix = UnsafeBufferPointer(start: text, count: min(length, 128))
            let value = String(decoding: prefix, as: UTF8.self).replacingOccurrences(of: "\n", with: " ↵ ")
            return length > 128 ? value + "…" : value
        }
    }
}

final class SQLResult: NSWindowController {
    init(trial: SQLTrial) {
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 360),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false))
        window?.title = "Пробный запуск SQL"
        let heading = NSTextField(labelWithString: trial.succeeded ? "Запрос выполнен" : "Запрос не выполнен")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let scroll = NSTextView.scrollableTextView()
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        if let text = scroll.documentView as? NSTextView {
            text.string = trial.report
            text.isEditable = false
            text.isSelectable = true
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.setAccessibilityLabel("Результат пробного запуска")
        }
        let close = NSButton(title: "Готово", target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1B}"
        let stack = NSStackView(views: [heading, scroll, close])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window?.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    @objc private func closeSheet() {
        if let window { window.sheetParent?.endSheet(window) }
    }
}
