import Foundation

struct EditorMacro {
    struct Step: Codable {
        let delta: Int
        let removed: Int
        let inserted: String
    }

    private(set) var steps: [Step] = []
    private var anchor = 0

    init() {}

    init?(steps: [Step]) {
        guard (1...256).contains(steps.count), steps.allSatisfy({
            (-2_097_152...2_097_152).contains($0.delta) && (0...2_097_152).contains($0.removed)
                && $0.inserted.utf16.count <= 16_384
        }) else { return nil }
        self.steps = steps
    }

    mutating func start(at position: Int) {
        steps.removeAll()
        anchor = position
    }

    mutating func record(_ range: NSRange, replacement: String) -> Bool {
        guard steps.count < 256, replacement.utf16.count <= 16_384 else { return false }
        steps.append(Step(delta: range.location - anchor, removed: range.length, inserted: replacement))
        anchor = range.location + replacement.utf16.count
        return true
    }

    func apply(to source: String, startingAt location: Int, repetitions: Int = 1) -> (String, Int)? {
        guard !steps.isEmpty, (1...100).contains(repetitions), steps.count * repetitions <= 1024,
              source.utf8.count <= EditorExtension.maxTextBytes else { return nil }
        var result = source
        var position = location
        for index in 0..<(steps.count * repetitions) {
            let step = steps[index % steps.count]
            let start = position + step.delta
            let ns = result as NSString
            guard start >= 0, start <= ns.length, step.removed <= ns.length - start else { return nil }
            let end = start + step.removed
            func boundary(_ offset: Int) -> Bool {
                offset == ns.length || ns.rangeOfComposedCharacterSequence(at: offset).location == offset
            }
            guard boundary(start), boundary(end),
                  let range = Range(NSRange(location: start, length: step.removed), in: result) else { return nil }
            result.replaceSubrange(range, with: step.inserted)
            position = start + step.inserted.utf16.count
            guard result.utf8.count <= EditorExtension.maxTextBytes else { return nil }
        }
        return (result, position)
    }
}

struct SavedEditorMacro: Codable {
    let name: String
    let steps: [EditorMacro.Step]
    private static let key = "EditorSavedMacros.v1"

    var macro: EditorMacro? { EditorMacro(steps: steps) }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
            && name.rangeOfCharacter(from: .controlCharacters) == nil && macro != nil
    }

    static func read(from defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: key), data.count <= 1024 * 1024,
              let items = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return Array(items.filter { $0.valid }.prefix(24))
    }

    func store(in defaults: UserDefaults = .standard) throws {
        guard valid else { throw EditorExtensionError.invalid }
        var items = Self.read(from: defaults).filter { $0.name != name }
        items.insert(self, at: 0)
        let data = try JSONEncoder().encode(Array(items.prefix(24)))
        guard data.count <= 1024 * 1024 else { throw EditorExtensionError.size }
        defaults.set(data, forKey: Self.key)
    }

    func remove(in defaults: UserDefaults = .standard) throws {
        let items = Self.read(from: defaults).filter { $0.name != name }
        defaults.set(try JSONEncoder().encode(items), forKey: Self.key)
    }
}
