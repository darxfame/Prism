import Foundation

struct WorkspaceMatch {
    let range: NSRange
    let replacement: String?
}

enum WorkspaceSearchError: LocalizedError {
    case tooManyMatches
    case changed, badFilter

    var errorDescription: String? {
        switch self {
        case .tooManyMatches: "Найдено больше 20 000 совпадений. Уточните запрос или фильтр."
        case .changed: "Файл изменился после поиска. Повторите поиск."
        case .badFilter: "Проверьте маски файлов. Укажите до 32 масок; после ! нужна непустая маска."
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

    struct PathFilter {
        private struct Rule {
            let excludes: Bool
            let usesPath: Bool
            let expression: NSRegularExpression
        }

        private let rules: [Rule]
        private let hasIncludes: Bool

        init(_ value: String) throws {
            let tokens = value.split { $0.isWhitespace || $0 == "," || $0 == ";" }
            guard tokens.count <= 32 else { throw WorkspaceSearchError.badFilter }
            rules = try tokens.map { token in
                let excludes = token.hasPrefix("!")
                let spec = excludes ? token.dropFirst() : token
                guard !spec.isEmpty, spec.utf16.count <= 256, spec.filter({ $0 == "*" || $0 == "?" }).count <= 16
                else { throw WorkspaceSearchError.badFilter }
                let usesPath = spec.contains("/")
                let pattern: String
                if !usesPath, !spec.contains("*"), !spec.contains("?"), !spec.dropFirst().contains(".") {
                    let ext = spec.drop(while: { $0 == "." })
                    guard !ext.isEmpty else { throw WorkspaceSearchError.badFilter }
                    pattern = "[^/]*\\." + NSRegularExpression.escapedPattern(for: String(ext))
                } else {
                    var glob = ""
                    var position = spec.startIndex
                    while position < spec.endIndex {
                        let character = spec[position]
                        position = spec.index(after: position)
                        if character == "*", position < spec.endIndex, spec[position] == "*" {
                            position = spec.index(after: position)
                            if position < spec.endIndex, spec[position] == "/" {
                                position = spec.index(after: position)
                                glob += "(?:.*/)?"
                            } else { glob += ".*" }
                        } else if character == "*" { glob += "[^/]*" }
                        else if character == "?" { glob += "[^/]" }
                        else { glob += NSRegularExpression.escapedPattern(for: String(character)) }
                    }
                    pattern = glob
                }
                let expression = try NSRegularExpression(pattern: "\\A(?:" + pattern + ")\\z",
                                                         options: [.caseInsensitive, .dotMatchesLineSeparators])
                return Rule(excludes: excludes, usesPath: usesPath, expression: expression)
            }
            hasIncludes = rules.contains { !$0.excludes }
        }

        func includes(name: String, relativePath: String) -> Bool {
            var included = !hasIncludes
            for rule in rules {
                let target = rule.usesPath ? relativePath : name
                let range = NSRange(location: 0, length: target.utf16.count)
                guard rule.expression.firstMatch(in: target, range: range) != nil else { continue }
                if rule.excludes { return false }
                included = true
            }
            return included
        }
    }

    private(set) var files: [File] = []
    private(set) var matchCount = 0
    private(set) var skipped = 0

    init(search: DocumentSearch, replacement: String?, tabs: [Tab], folder: URL?, extensions: Set<String>,
         includeSubfolders: Bool = true, pathFilter: PathFilter? = nil) throws {
        let rootPath = folder?.standardizedFileURL.path
        let prefix = rootPath.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        func relativePath(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            guard let prefix, path.hasPrefix(prefix) else { return url.lastPathComponent }
            return String(path.dropFirst(prefix.count))
        }
        func includes(_ url: URL?, name: String) -> Bool {
            guard extensions.isEmpty || extensions.contains(url?.pathExtension.lowercased() ?? "") else { return false }
            guard let pathFilter else { return true }
            return pathFilter.includes(name: url?.lastPathComponent ?? name, relativePath: url.map(relativePath) ?? name)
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
            for tab in tabs where includes(tab.url, name: tab.name) {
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
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !includeSubfolders { options.insert(.skipsSubdirectoryDescendants) }
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: options,
            errorHandler: { _, _ in inaccessible += 1; return true }
        ) else { throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: folder]) }
        var urls: [URL] = []
        for case let url as URL in entries {
            try Task.checkCancellation()
            guard includes(url, name: url.lastPathComponent) else { continue }
            guard let metadata = try? url.resourceValues(forKeys: Set(keys)) else { skipped += 1; continue }
            if metadata.isRegularFile == true, metadata.isSymbolicLink != true { urls.append(url.standardizedFileURL) }
        }
        for url in urls.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let name = relativePath(url)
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
