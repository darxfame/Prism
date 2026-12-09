import Foundation
import Darwin

enum PlantUML {
    private static let queue = DispatchQueue(label: "ReadWrite.PlantUML")
    private static let jar = Bundle.main.resourceURL!.appendingPathComponent("Vendor/plantuml-lgpl.jar")
    private static let java = Bundle.main.resourceURL!.appendingPathComponent("Java/bin/java")
    private static let maxSourceBytes = 256 * 1024

    static func render(_ source: String, document: URL?, reply: @escaping (Any?, String?) -> Void) {
        queue.async {
            let response: [String: String]
            do {
                response = ["svg": try svg(source, document: document).base64EncodedString()]
            } catch {
                response = ["error": error.localizedDescription]
            }
            DispatchQueue.main.async { reply(response, nil) }
        }
    }

    static func svg(_ source: String, document: URL?) throws -> Data {
        let expanded = try expandIncludes(source, document: document)
        guard FileManager.default.isExecutableFile(atPath: java.path) else {
            throw Failure("В сборке отсутствует встроенный модуль PlantUML.")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ReadWrite-UML-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }

        let input = temp.appendingPathComponent("input")
        let output = temp.appendingPathComponent("output")
        let diagnostics = temp.appendingPathComponent("diagnostics")
        let diagram = expanded.contains("@start") ? expanded : "@startuml\n" + expanded + "\n@enduml\n"
        try Data(diagram.utf8).write(to: input)
        try Data().write(to: output)
        try Data().write(to: diagnostics)
        let inputHandle = try FileHandle(forReadingFrom: input)
        let outputHandle = try FileHandle(forWritingTo: output)
        let diagnosticsHandle = try FileHandle(forWritingTo: diagnostics)
        defer {
            try? inputHandle.close()
            try? outputHandle.close()
            try? diagnosticsHandle.close()
        }

        let process = Process()
        process.executableURL = java
        process.currentDirectoryURL = temp
        process.environment = [:]
        process.arguments = [
            "-Djava.awt.headless=true", "-Djava.io.tmpdir=" + temp.path,
            "-DPLANTUML_SECURITY_PROFILE=SANDBOX",
            "-jar", jar.path, "-charset", "UTF-8", "-tsvg", "-pipe", "-failfast2", "-Playout=smetana"
        ]
        process.standardInput = inputHandle
        process.standardOutput = outputHandle
        process.standardError = diagnosticsHandle
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(15), execute: timeout)
        process.waitUntilExit()
        timeout.cancel()

        let result = try FileHandle(forReadingFrom: output).read(upToCount: 4 * 1024 * 1024 + 1) ?? Data()
        guard result.count <= 4 * 1024 * 1024 else { throw Failure("Результат PlantUML превышает 4 МБ.") }
        guard process.terminationStatus == 0, String(decoding: result.prefix(512), as: UTF8.self).contains("<svg") else {
            let error = try FileHandle(forReadingFrom: diagnostics).read(upToCount: 768) ?? Data()
            let detail = String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(detail.isEmpty ? "Проверьте синтаксис PlantUML и локальные включения." : detail)
        }
        return result
    }

    // Resolve literal local includes before invoking Java. SANDBOX keeps PlantUML's
    // own preprocessor from reading files or URLs, including dynamically computed paths.
    static func expandIncludes(_ source: String, document: URL?) throws -> String {
        var remaining = maxSourceBytes
        var active = Set<[String]>()
        var included = Set<[String]>()
        let rejected = Failure("Недоступное локальное включение PlantUML.")

        func expand(_ text: String, directory: [String]) throws -> String {
            remaining -= text.utf8.count
            guard remaining >= 0, active.count <= 16 else { throw Failure("Слишком много включений PlantUML.") }
            return try text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
                let words = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard let directive = words.first?.lowercased() else { return String(line) }
                if directive == "!import" || directive == "!includeurl" { throw rejected }
                guard ["!include", "!include_once", "!include_many"].contains(directive) else { return String(line) }
                guard words.count == 2, let root = document?.deletingLastPathComponent() else { throw rejected }
                var name = String(words[1])
                if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
                guard !name.isEmpty, !name.hasPrefix("/"), !name.contains(":"), !name.utf8.contains(0) else { throw rejected }
                var path = directory
                for component in name.split(separator: "/") {
                    switch component {
                    case ".": continue
                    case "..":
                        guard path.popLast() != nil else { throw rejected }
                    default: path.append(String(component))
                    }
                }
                guard !path.isEmpty, path.count <= 64, active.insert(path).inserted else { throw rejected }
                defer { active.remove(path) }
                if !included.insert(path).inserted, directive != "!include_many" { return "" }
                let text = try readInclude(path[...], from: root, limit: remaining)
                return try expand(text, directory: Array(path.dropLast()))
            }.joined(separator: "\n")
        }

        return try expand(source, directory: [])
    }

    private static func readInclude(_ path: ArraySlice<String>, from root: URL, limit: Int) throws -> String {
        let rejected = Failure("Не удалось прочитать локальное включение PlantUML.")
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw rejected }
        defer { close(directory) }

        // openat with O_NOFOLLOW prevents a symlink substitution between validation and read.
        func read(_ path: ArraySlice<String>, at directory: Int32) throws -> String {
            guard let name = path.first else { throw rejected }
            let directoryFlag = path.count == 1 ? 0 : O_DIRECTORY
            let descriptor = openat(directory, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW | directoryFlag)
            guard descriptor >= 0 else { throw rejected }
            defer { close(descriptor) }
            if path.count > 1 { return try read(path.dropFirst(), at: descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw rejected }
            let data = try FileHandle(fileDescriptor: descriptor).read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit, let text = String(data: data, encoding: .utf8) else { throw rejected }
            return text
        }

        return try read(path, at: directory)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}
