import AppKit
import Darwin

enum EditorExtensionError: LocalizedError {
    case invalid
    case duplicate
    case size
    case noSelection

    var errorDescription: String? {
        switch self {
        case .invalid: return "Формат расширения не поддерживается."
        case .duplicate: return "Расширение с таким идентификатором уже установлено."
        case .size: return "Текст или размер расширения превышает допустимый предел."
        case .noSelection: return "Для этой команды выделите текст в редакторе."
        }
    }
}

struct EditorExtension: Codable {
    static let maxManifestBytes = 64 * 1024
    static let maxTextBytes = 2 * 1024 * 1024
    let version: Int
    let id: String
    let name: String
    let commands: [Command]

    struct Command: Codable {
        enum Scope: String, Codable { case selection, document }
        let title: String
        let scope: Scope
        let steps: [Step]

        func apply(to source: String) throws -> String {
            guard source.utf8.count <= EditorExtension.maxTextBytes else { throw EditorExtensionError.size }
            var output = source
            for step in steps {
                output = try step.apply(to: output)
                guard output.utf8.count <= EditorExtension.maxTextBytes else { throw EditorExtensionError.size }
            }
            return output
        }
    }

    struct Step: Codable {
        enum Operation: String, Codable { case prefix, suffix, replaceLiteral, uppercase, lowercase, trim }
        let operation: Operation
        let text: String?
        let find: String?

        func validate() -> Bool {
            guard (text?.utf8.count ?? 0) <= 8192, (find?.utf8.count ?? 0) <= 8192 else { return false }
            switch operation {
            case .prefix, .suffix: return text != nil && find == nil
            case .replaceLiteral: return find?.isEmpty == false && text != nil
            case .uppercase, .lowercase, .trim: return text == nil && find == nil
            }
        }

        func apply(to input: String) throws -> String {
            guard validate() else { throw EditorExtensionError.invalid }
            switch operation {
            case .prefix: return (text ?? "") + input
            case .suffix: return input + (text ?? "")
            case .uppercase: return input.uppercased()
            case .lowercase: return input.lowercased()
            case .trim: return input.trimmingCharacters(in: .whitespacesAndNewlines)
            case .replaceLiteral:
                guard let find, let text else { throw EditorExtensionError.invalid }
                // Bound expansion before allocating. A byte-count upper bound is
                // deliberately conservative for multi-byte and overlapping matches.
                if text.utf8.count > find.utf8.count {
                    let maximumMatches = input.utf8.count / find.utf8.count
                    let maximumBytes = input.utf8.count + maximumMatches * (text.utf8.count - find.utf8.count)
                    guard maximumBytes <= EditorExtension.maxTextBytes else { throw EditorExtensionError.size }
                }
                return input.replacingOccurrences(of: find, with: text, options: .literal)
            }
        }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxManifestBytes else { throw EditorExtensionError.size }
        let item = try JSONDecoder().decode(Self.self, from: data)
        let allowedID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard item.version == 1, (3...80).contains(item.id.utf8.count),
              item.id.unicodeScalars.allSatisfy(allowedID.contains),
              validLabel(item.name), (1...24).contains(item.commands.count),
              Set(item.commands.map(\.title)).count == item.commands.count,
              item.commands.allSatisfy({ validLabel($0.title) && (1...16).contains($0.steps.count)
                  && $0.steps.allSatisfy { $0.validate() } }) else { throw EditorExtensionError.invalid }
        return item
    }

    private static func validLabel(_ label: String) -> Bool {
        !label.trimmingCharacters(in: .whitespaces).isEmpty && label.count <= 100
            && label.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

struct EditorExtensionStore {
    let directory: URL
    private let files = FileManager.default

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
         .appendingPathComponent("Prism/EditorExtensions", isDirectory: true)) {
        self.directory = directory
    }

    func list() -> [EditorExtension] {
        let paths = (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return paths.filter { $0.pathExtension == "prismplugin" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(64).compactMap { path in
                guard let manifest = try? read(path), file(for: manifest).lastPathComponent == path.lastPathComponent
                else { return nil }
                return manifest
            }
    }

    func read(_ source: URL) throws -> EditorExtension {
        let data = try LocalEditorFile.read(source, limit: EditorExtension.maxManifestBytes)
        return try EditorExtension.decode(data)
    }

    func install(_ source: URL) throws -> EditorExtension {
        let manifest = try read(source)
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = file(for: manifest)
        guard !files.fileExists(atPath: target.path) else { throw EditorExtensionError.duplicate }
        let bytes = try JSONEncoder().encode(manifest)
        guard bytes.count <= EditorExtension.maxManifestBytes else { throw EditorExtensionError.size }
        try bytes.write(to: target, options: .withoutOverwriting)
        return manifest
    }

    func remove(_ manifest: EditorExtension) throws {
        try files.removeItem(at: file(for: manifest))
    }

    private func file(for manifest: EditorExtension) -> URL {
        directory.appendingPathComponent(manifest.id).appendingPathExtension("prismplugin")
    }
}

enum LocalEditorFile {
    static func read(_ file: URL, limit: Int) throws -> Data {
        // Only accept regular local files; never follow a replaced symlink.
        guard file.isFileURL else { throw EditorExtensionError.invalid }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG else { throw EditorExtensionError.invalid }
        guard attrs.st_size <= limit else { throw EditorExtensionError.size }
        var payload = Data()
        while let block = try stream.read(upToCount: min(64 * 1024, limit + 1 - payload.count)), !block.isEmpty {
            payload.append(block)
            guard payload.count <= limit else { throw EditorExtensionError.size }
        }
        return payload
    }
}
