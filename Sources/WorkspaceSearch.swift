import Foundation

struct WorkspaceMatch {
    let range: NSRange
    let replacement: String?
}

enum WorkspaceSearchError: LocalizedError {
    case tooManyMatches
    case changed

    var errorDescription: String? {
        switch self {
        case .tooManyMatches: "Найдено больше 20 000 совпадений. Уточните запрос или фильтр."
        case .changed: "Файл изменился после поиска. Повторите поиск."
        }
    }
}

struct WorkspaceSearch {
    struct Tab {
        let id: ObjectIdentifier
        let url: URL?
        let name: String
        let text: String
    }

    struct File {
        let tabID: ObjectIdentifier?
        let url: URL?
        let name: String
        let original: String
        let originalBytes: Data?
        let matches: [WorkspaceMatch]
        let lines: LineIndex

        func updatedText() -> String {
            let source = original as NSString
            let changed = NSMutableString(capacity: source.length)
            var offset = 0
            for match in matches {
                guard let replacement = match.replacement else { continue }
                changed.append(source.substring(with: NSRange(location: offset, length: match.range.location - offset)))
                changed.append(replacement)
                offset = NSMaxRange(match.range)
            }
            changed.append(source.substring(from: offset))
            return changed as String
        }

        func writeClosedFile(_ updated: String) throws {
            guard let url, let originalBytes else { throw WorkspaceSearchError.changed }
            var file = try TextFile(data: originalBytes)
            file.text = updated
            let bytes = try file.data()
            let coordinator = NSFileCoordinator()
            var coordinationError: NSError?
            var writeError: Error?
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
                do {
                    let currentURL = URL(fileURLWithPath: coordinatedURL.path)
                    let metadata = try currentURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
                          currentURL.resolvingSymlinksInPath().standardizedFileURL == url,
                          FileManager.default.isWritableFile(atPath: currentURL.path),
                          try Data(contentsOf: currentURL) == originalBytes else {
                        throw WorkspaceSearchError.changed
                    }
                    try bytes.write(to: currentURL, options: .atomic)
                } catch { writeError = error }
            }
            if let error = coordinationError ?? writeError { throw error }
            try? VersionHistory.shared.record(original, for: url)
            try? VersionHistory.shared.record(updated, for: url)
        }
    }

    private(set) var files: [File] = []
    private(set) var matchCount = 0
    private(set) var skipped = 0

    init(search: DocumentSearch, replacement: String?, tabs: [Tab], folder: URL?, extensions: Set<String>) throws {
        func includes(_ url: URL?) -> Bool {
            extensions.isEmpty || extensions.contains(url?.pathExtension.lowercased() ?? "")
        }
        func append(tab: Tab?, url: URL?, name: String, text: String, bytes: Data?) throws {
            // ponytail: keep a bounded preview in memory; narrow the query before a larger replacement.
            let matches = try search.matches(in: text, replacingWith: replacement, limit: 20_000 - matchCount)
            guard !matches.isEmpty else { return }
            matchCount += matches.count
            files.append(File(tabID: tab?.id, url: url, name: name, original: text,
                              originalBytes: bytes, matches: matches, lines: LineIndex(text)))
        }
        guard let folder else {
            for tab in tabs where includes(tab.url) {
                try append(tab: tab, url: tab.url, name: tab.name, text: tab.text, bytes: nil)
            }
            return
        }

        var openByPath: [URL: Tab] = [:]
        for tab in tabs {
            if let url = tab.url { openByPath[url] = tab }
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        var inaccessible = 0
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in inaccessible += 1; return true }
        ) else { throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: folder]) }
        var urls: [URL] = []
        for case let url as URL in entries {
            try Task.checkCancellation()
            guard includes(url) else { continue }
            guard let metadata = try? url.resourceValues(forKeys: Set(keys)) else { skipped += 1; continue }
            if metadata.isRegularFile == true, metadata.isSymbolicLink != true { urls.append(url.standardizedFileURL) }
        }
        for url in urls.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let name = String(url.path.dropFirst(folder.path.count + (folder.path.hasSuffix("/") ? 0 : 1)))
            if let tab = openByPath[url] {
                try append(tab: tab, url: url, name: name, text: tab.text, bytes: nil)
            } else if let bytes = try? Data(contentsOf: url), let file = try? TextFile(data: bytes) {
                try append(tab: nil, url: url, name: name, text: file.text, bytes: bytes)
            } else {
                skipped += 1
            }
        }
        skipped += inaccessible
    }

    static func extensions(from filter: String) -> Set<String> {
        Set(filter.lowercased().split { $0.isWhitespace || $0 == "," || $0 == ";" }
            .map { $0.drop(while: { $0 == "*" || $0 == "." }) }.filter { !$0.isEmpty }.map(String.init))
    }
}
