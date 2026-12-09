import Foundation

// Local references only. Being on this list is never approval to load a library.
struct ClassicPluginRegistry {
    private static let key = "ClassicPluginLibraries.v1"
    private static let limit = 24
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func libraries() -> [URL] {
        let saved = defaults.stringArray(forKey: Self.key) ?? []
        var seen = Set<String>()
        return saved.prefix(Self.limit).compactMap { path in
            guard path.hasPrefix("/"), path.utf8.count <= 4096,
                  !path.contains(where: \.isNewline), !path.contains("\0") else { return nil }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.pathExtension.lowercased() == "dylib", seen.insert(url.path).inserted else { return nil }
            return url
        }
    }

    @discardableResult
    func add(_ file: URL) throws -> Bool {
        guard file.isFileURL, file.pathExtension.lowercased() == "dylib", file.path.utf8.count <= 4096,
              !file.path.contains(where: \.isNewline), !file.path.contains("\0") else {
            throw ClassicPlugin.Failure.unavailable
        }
        let url = file.standardizedFileURL
        let saved = libraries()
        if saved.contains(where: { $0.path == url.path }) { return false }
        guard saved.count < Self.limit else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: [
                NSLocalizedDescriptionKey: "В списке уже \(Self.limit) библиотеки. Уберите одну ссылку и повторите."
            ])
        }
        _ = try ClassicPluginBinary.inspect(url)
        defaults.set((saved + [url]).map(\.path), forKey: Self.key)
        return true
    }

    func remove(_ file: URL) {
        defaults.set(libraries().filter { $0.path != file.standardizedFileURL.path }.map(\.path), forKey: Self.key)
    }
}
