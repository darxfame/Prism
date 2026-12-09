import Foundation

struct EditorSession: Codable {
    struct Tab: Codable {
        let path: String
        let caret: Int
        let scrollY: Double
    }

    let name: String
    let tabs: [Tab]
    let selectedPath: String?

    private static let key = "EditorSavedSessions.v1"

    static func read(from defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: key), data.count < 2 * 1024 * 1024,
              let sessions = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return sessions.filter { $0.valid }.prefix(24).map { $0 }
    }

    func store(in defaults: UserDefaults = .standard) throws {
        guard valid else { throw EditorExtensionError.invalid }
        var sessions = Self.read(from: defaults).filter { $0.name != name }
        sessions.insert(self, at: 0)
        defaults.set(try JSONEncoder().encode(Array(sessions.prefix(24))), forKey: Self.key)
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
            && name.rangeOfCharacter(from: .controlCharacters) == nil
            && (1...80).contains(tabs.count) && Set(tabs.map(\.path)).count == tabs.count
            && tabs.allSatisfy { $0.path.hasPrefix("/") && $0.path.utf8.count < 4096
                && $0.caret >= 0 && $0.scrollY.isFinite && $0.scrollY >= 0 }
            && (selectedPath == nil || tabs.contains { $0.path == selectedPath })
    }
}
