import Foundation

enum PlantUML {
    private static let queue = DispatchQueue(label: "ReadWrite.PlantUML")
    private static let jar = Bundle.main.resourceURL!.appendingPathComponent("Vendor/plantuml-lgpl.jar")
    private static let java = Bundle.main.resourceURL!.appendingPathComponent("Java/bin/java")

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
        guard source.utf8.count <= 256 * 1024 else { throw Failure("Диаграмма слишком велика для предпросмотра.") }
        guard FileManager.default.isExecutableFile(atPath: java.path) else {
            throw Failure("В сборке отсутствует встроенный модуль PlantUML.")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ReadWrite-UML-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }

        let input = temp.appendingPathComponent("input")
        let output = temp.appendingPathComponent("output")
        let diagnostics = temp.appendingPathComponent("diagnostics")
        let diagram = source.contains("@start") ? source : "@startuml\n" + source + "\n@enduml\n"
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

        let root = document?.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let folder = root ?? temp
        guard !folder.path.contains(":") else {
            throw Failure("Папка локальных включений не должна содержать двоеточие в пути.")
        }
        let process = Process()
        process.executableURL = java
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.arguments = [
            "-Djava.awt.headless=true", "-Djava.io.tmpdir=" + temp.path,
            "-DPLANTUML_SECURITY_PROFILE=" + (root == nil ? "SANDBOX" : "ALLOWLIST"),
            "-Dplantuml.allowlist.path=" + folder.path, "-Dplantuml.include.path=" + folder.path,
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

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}
