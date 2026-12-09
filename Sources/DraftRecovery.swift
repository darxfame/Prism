import AppKit
import Darwin

struct RecoveryDraft: Codable {
    let id: UUID
    let updated: Date
    let title: String
    let markdown: Bool
    let text: String
}

// This opt-in store supplements AppKit's own autosave. It never uses an
// original file URL to restore a document and stores no such URL.
final class DraftRecovery {
    static let shared = DraftRecovery(root: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Read & Write/Drafts", isDirectory: true))

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "LocalDraftRecovery") }
        set { UserDefaults.standard.set(newValue, forKey: "LocalDraftRecovery") }
    }

    private let root: URL
    private let queue = DispatchQueue(label: "Prism.DraftRecovery", qos: .utility)
    private let lifetime = 24 * 60 * 60.0
    private let maxBytes = 2 * 1024 * 1024
    private let maxCount = 24

    init(root: URL) { self.root = root.standardizedFileURL }

    func record(_ draft: RecoveryDraft) {
        queue.async {
            guard draft.text.utf8.count <= self.maxBytes,
                  let bytes = try? JSONEncoder().encode(draft), bytes.count <= self.maxBytes,
                  self.safeDirectory(create: true) else { return }
            let url = self.file(for: draft.id)
            if let info = try? FileManager.default.attributesOfItem(atPath: url.path),
               info[.type] as? FileAttributeType != .typeRegular { return }
            do {
                try bytes.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                _ = self.prune()
            } catch {
                NSLog("Prism could not record a recovery draft.")
            }
        }
    }

    func list() -> [RecoveryDraft] {
        queue.sync {
            prune().compactMap { url in
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                      let bytes = try? LocalEditorFile.read(url, limit: maxBytes),
                      let draft = try? JSONDecoder().decode(RecoveryDraft.self, from: bytes),
                      draft.id == id else { return nil }
                return draft
            }
        }
    }

    func discardAfterSave(_ id: UUID) { queue.async { _ = self.removeFiles([id]) } }

    @discardableResult
    func remove(_ ids: [UUID]) -> Int { queue.sync { removeFiles(ids) } }

    private func removeFiles(_ ids: [UUID]) -> Int {
        guard safeDirectory() else { return 0 }
        return Set(ids).reduce(0) { count, id in
            let url = file(for: id)
            let fm = FileManager.default
            guard let info = try? fm.attributesOfItem(atPath: url.path),
                  info[.type] as? FileAttributeType == .typeRegular else { return count }
            do { try fm.removeItem(at: url); return count + 1 }
            catch { return count }
        }
    }

    func collectExpired() { queue.async { _ = self.prune() } }
    func flush() { queue.sync {} }

    private func file(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private func safeDirectory(create: Bool = false) -> Bool {
        let fm = FileManager.default
        let parent = root.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.path else { return false }
        if create, !fm.fileExists(atPath: root.path) {
            try? fm.createDirectory(at: root, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        }
        guard root.resolvingSymlinksInPath().standardizedFileURL.path == root.path,
              let info = try? fm.attributesOfItem(atPath: root.path),
              info[.type] as? FileAttributeType == .typeDirectory,
              (info[.ownerAccountID] as? NSNumber)?.uint32Value == UInt32(geteuid()),
              let permissions = info[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o077 == 0 else { return false }
        return true
    }

    private func prune() -> [URL] {
        guard safeDirectory() else { return [] }
        let fm = FileManager.default
        let now = Date()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let candidates = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                       options: [.skipsHiddenFiles])) ?? []
        let recent = candidates.compactMap { url -> (url: URL, date: Date)? in
            guard url.pathExtension == "json",
                  UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let metadata = try? url.resourceValues(forKeys: keys),
                  metadata.isRegularFile == true, metadata.isSymbolicLink != true,
                  let date = metadata.contentModificationDate else { return nil }
            guard now.timeIntervalSince(date) < lifetime else {
                try? fm.removeItem(at: url)
                return nil
            }
            return (url, date)
        }.sorted { $0.date > $1.date }
        for item in recent.dropFirst(maxCount) { try? fm.removeItem(at: item.url) }
        return recent.prefix(maxCount).map { $0.url }
    }
}
