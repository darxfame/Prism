import AppKit
import Darwin
import UniformTypeIdentifiers

struct ClassicPlugin {
    struct Command {
        let index: Int
        let label: String
    }

    struct Snapshot {
        let source: String
        let range: NSRange
        let input: String
    }

    enum Failure: LocalizedError {
        case noHost, unavailable, invalidOutput, timeout, tooLarge, changed, nativeFailure
        var errorDescription: String? {
            switch self {
            case .noHost: return "Сборка Prism не содержит обработчик плагинов Classic."
            case .unavailable: return "Плагин недоступен. Выберите локальную библиотеку .dylib."
            case .invalidOutput: return "Плагин вернул результат неподдерживаемого формата."
            case .timeout: return "Плагин не завершил команду вовремя. Текст не изменён."
            case .tooLarge: return "Команда плагина принимает не больше 1 МБ текста. Выделите меньший фрагмент."
            case .changed: return "Документ изменился, пока работал плагин. Результат не применён."
            case .nativeFailure: return "Плагин не запустился или использует API Classic, которое Prism пока не поддерживает."
            }
        }
    }

    static let maxInput = 1 << 20
    private static let maxOutput = 4 << 20
    let library: URL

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
        let result = try run(mode: "--run", command: command.index, input: Data(value.utf8))
        guard let output = String(data: result, encoding: .utf8),
              !output.unicodeScalars.contains(where: { $0.value == 0 }) else { throw Failure.invalidOutput }
        return output
    }

    private func run(mode: String, command: Int? = nil, input: Data? = nil) throws -> Data {
        guard library.isFileURL, library.pathExtension.lowercased() == "dylib",
              (try? library.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw Failure.unavailable }
        guard let host = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PrismClassicPluginHost"),
              FileManager.default.isExecutableFile(atPath: host.path) else { throw Failure.noHost }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PrismClassic-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        if let input { try input.write(to: directory.appendingPathComponent("input"), options: .withoutOverwriting) }

        let process = Process()
        process.executableURL = host
        process.currentDirectoryURL = directory
        process.arguments = [library.path, mode, directory.path] + (command.map { [String($0)] } ?? [])
        // Do not leak inherited dynamic-loader settings or credentials to a manually enabled native plugin.
        process.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": directory.path, "HOME": directory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + 8) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
            throw Failure.timeout
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.nativeFailure }
        return try LocalEditorFile.read(directory.appendingPathComponent("output"), limit: mode == "--list" ? 64 * 1024 : Self.maxOutput)
    }
}
