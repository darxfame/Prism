import AppKit
import Darwin
import UniformTypeIdentifiers

struct ClassicPlugin {
    struct Command {
        let index: Int
        let label: String
        var formatsJSON: Bool {
            (index == 1 && label == "Pretty-print current JSON file") ||
                (index == 2 && label == "Compress current JSON file")
        }
        var usesWholeDocument: Bool { formatsJSON || label == "Document" }

        var displayName: String {
            switch label {
            case "Encode URL": "Кодировать URL"
            case "Decode URL": "Декодировать URL"
            case "Selection", "Document": "Обратить порядок строк"
            case "Pretty-print current JSON file": "Форматировать JSON"
            case "Compress current JSON file": "Сжать JSON"
            default: label
            }
        }
    }

    struct Snapshot {
        let source: String
        let range: NSRange
        let input: String
        let isSelection: Bool

        func target(for command: Command) -> Snapshot {
            guard command.usesWholeDocument else { return self }
            return Snapshot(source: source, range: NSRange(location: 0, length: source.utf16.count),
                            input: source, isSelection: false)
        }

        func actionTitle(for command: Command) -> String {
            // Keep the distinction between the two Reverse Lines commands even without a selection.
            let scope = command.usesWholeDocument || !isSelection
                ? (command.label == "Selection" ? "без выделения: весь документ" : "весь документ")
                : "выделение"
            return "\(command.displayName) · \(scope)"
        }
    }

    enum Failure: LocalizedError, Equatable {
        case noHost, unavailable, invalidOutput, timeout, tooLarge, changed, nativeFailure
        case cannotLoad, incompatibleABI, unsupportedPlugin, mixedLineEndings, invalidURLEscape
        case unsupportedMessage, invalidInput, unsupportedCommand, outputTooLarge, scratchError, isolationFailed, invalidJSON, changedJSON

        var errorDescription: String? {
            switch self {
            case .noHost: "Сборка Prism не содержит обработчик плагинов Classic."
            case .unavailable: "Библиотека недоступна. Выберите локальный файл .dylib."
            case .invalidOutput: "Плагин вернул результат неподдерживаемого формата. Текст не изменён."
            case .timeout: "Плагин не завершил команду вовремя. Текст не изменён."
            case .tooLarge: "Команда плагина принимает не больше 1 МБ текста. Выделите меньший фрагмент."
            case .changed: "Документ изменился, пока работал плагин. Результат не применён."
            case .nativeFailure: "Обработчик плагина завершился с ошибкой. Текст не изменён."
            case .cannotLoad: "macOS не загрузила библиотеку. Возможные причины: подпись, требования к версии macOS или отсутствующие зависимости."
            case .incompatibleABI: "В библиотеке отсутствуют обязательные функции плагина Classic для macOS."
            case .unsupportedPlugin: "Обработчик Prism пока не поддерживает команды этой библиотеки."
            case .mixedLineEndings: "Reverse Lines требует одинаковых окончаний строк. Проверьте LF, CRLF и CR в исходнике."
            case .invalidURLEscape: "В тексте есть неполная последовательность %XX или %00. Decode URL не меняет такой текст."
            case .unsupportedMessage: "Команда запросила функцию Classic, которую Prism пока не поддерживает. Текст не изменён."
            case .invalidInput: "Обработчик не смог прочитать исходный текст. Проверьте, нет ли нулевых символов."
            case .unsupportedCommand: "Эта команда или список команд не поддерживается обработчиком Prism."
            case .outputTooLarge: "Результат плагина превышает 4 МБ. Выделите меньший фрагмент."
            case .invalidJSON: "Эта команда JsonTools принимает только корректный JSON, без комментариев и JSON Lines."
            case .changedJSON: "JsonTools изменил бы не только пробелы и переносы строк. Правка отклонена, чтобы сохранить данные."
            case .isolationFailed: "Не удалось ограничить доступ плагина. Библиотека не запускалась."
            case .scratchError: "Обработчик не смог записать временные данные. Текст не изменён."
            }
        }

        static func hostResponse(_ bytes: Data) -> Self {
            // The helper and the plugin run in the same process, so its output is untrusted.
            // Never put this data (including unexpected errors, paths or stdout) into the UI.
            guard let code = String(data: bytes, encoding: .utf8) else { return .nativeFailure }
            switch code {
            case "sandbox_failed": return .isolationFailed
            case "invalid_library": return .unavailable
            case "load_failed": return .cannotLoad
            case "not_classic_abi": return .incompatibleABI
            case "unsupported_plugin": return .unsupportedPlugin
            case "mixed_line_endings": return .mixedLineEndings
            case "invalid_url_escape": return .invalidURLEscape
            case "invalid_input": return .invalidInput
            case "invalid_command_list", "invalid_command": return .unsupportedCommand
            case "output_too_large": return .outputTooLarge
            case "config_failed", "output_failed": return .scratchError
            default:
                if code.hasPrefix("unsupported_message:"),
                   UInt32(code.dropFirst("unsupported_message:".count)) != nil { return .unsupportedMessage }
                return .nativeFailure
            }
        }
    }

    static let maxInput = 1 << 20
    private static let maxOutput = 4 << 20
    let library: URL
    let approvedBinary: ClassicPluginBinary.Identity

    func commands() throws -> [Command] {
        let result = try run(mode: "--list")
        guard let output = String(data: result, encoding: .utf8) else { throw Failure.invalidOutput }
        var seen = Set<Int>()
        let commands = try output.split(separator: "\n").map { line in
            let fields = line.split(separator: "\t", maxSplits: 1)
            guard fields.count == 2, let index = Int(fields[0]), (0..<256).contains(index), seen.insert(index).inserted,
                  fields[1].utf8.count <= 256, !fields[1].unicodeScalars.contains(where: {
                      CharacterSet.controlCharacters.contains($0)
                  }) else { throw Failure.invalidOutput }
            return Command(index: index, label: String(fields[1]))
        }
        guard !commands.isEmpty else { throw Failure.invalidOutput }
        return commands
    }

    func apply(_ command: Command, to value: String) throws -> String {
        guard value.utf8.count <= Self.maxInput else { throw Failure.tooLarge }
        let original: JSONDocument?
        if command.formatsJSON {
            guard let json = try? JSONDocument(value) else { throw Failure.invalidJSON }
            original = json
        } else { original = nil }
        let result = try run(mode: "--run", command: command.index, input: Data(value.utf8))
        guard let output = String(data: result, encoding: .utf8),
              !output.unicodeScalars.contains(where: { $0.value == 0 }) else { throw Failure.invalidOutput }
        if let original {
            guard let formatted = try? JSONDocument(output),
                  original.formatted(pretty: false).utf8.elementsEqual(formatted.formatted(pretty: false).utf8) else {
                throw Failure.changedJSON
            }
        }
        return output
    }

    private func run(mode: String, command: Int? = nil, input: Data? = nil) throws -> Data {
        guard library.pathExtension.lowercased() == "dylib" else { throw Failure.unavailable }
        guard let host = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PrismClassicPluginHost"),
              FileManager.default.isExecutableFile(atPath: host.path) else { throw Failure.noHost }
        // Foundation may preserve Darwin's /var alias; the sandbox matches kernel paths.
        guard let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation({ path in
            path.flatMap { realpath($0, nil) }
        }) else { throw Failure.scratchError }
        defer { free(resolved) }
        let directory = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("PrismClassic-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        if let input { try input.write(to: directory.appendingPathComponent("input"), options: .withoutOverwriting) }

        let staged = directory.appendingPathComponent("plugin.dylib")
        try ClassicPluginBinary.stage(library, matching: approvedBinary, at: staged)
        let process = Process()
        process.executableURL = host
        process.currentDirectoryURL = directory
        process.arguments = [staged.path, mode, directory.path] + (command.map { [String($0)] } ?? [])
        // Do not leak inherited dynamic-loader settings or credentials to a manually enabled native plugin.
        process.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": directory.path, "HOME": directory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() }
        catch { throw Failure.nativeFailure }
        if done.wait(timeout: .now() + 8) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
            throw Failure.timeout
        }
        guard process.terminationReason == .exit else {
            throw process.terminationStatus == SIGALRM ? Failure.timeout : Failure.nativeFailure
        }
        if process.terminationStatus != 0 {
            let code = try? LocalEditorFile.read(directory.appendingPathComponent("error"), limit: 128)
            throw code.map(Failure.hostResponse) ?? .nativeFailure
        }
        do {
            return try LocalEditorFile.read(directory.appendingPathComponent("output"),
                                            limit: mode == "--list" ? 64 * 1024 : Self.maxOutput)
        } catch EditorExtensionError.size {
            throw mode == "--list" ? Failure.invalidOutput : Failure.outputTooLarge
        } catch { throw Failure.invalidOutput }
    }
}
