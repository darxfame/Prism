import Foundation

struct LastDocument {
    static let preferenceKey = "LastOpenedDocument"
    var defaults = UserDefaults.standard

    func remember(_ url: URL) {
        guard url.isFileURL, isAvailable(url) else { return }
        var record: [String: Any] = ["path": url.path]
        if let bookmark = try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil) {
            record["bookmark"] = bookmark
        }
        defaults.set(record, forKey: Self.preferenceKey)
    }

    func resolve() -> URL? {
        guard let record = defaults.dictionary(forKey: Self.preferenceKey) else { return nil }
        if let bookmark = record["bookmark"] as? Data {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale), isAvailable(url) {
                if stale { remember(url) }
                return url
            }
        }
        guard let path = record["path"] as? String else { return nil }
        let url = URL(fileURLWithPath: path)
        return isAvailable(url) ? url : nil
    }

    private func isAvailable(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: url.path)
    }
}
