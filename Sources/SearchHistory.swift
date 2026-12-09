import AppKit

enum SearchHistory {
    private static let key = "PrismSearchHistory.v1"

    static func entries(in defaults: UserDefaults = .standard) -> [String] {
        Array((defaults.stringArray(forKey: key) ?? []).filter { !$0.isEmpty && $0.utf16.count <= 512 }.prefix(20))
    }

    static func record(_ query: String, in defaults: UserDefaults = .standard) {
        guard !query.isEmpty, query.utf16.count <= 512 else { return }
        let other = entries(in: defaults).filter { !$0.utf8.elementsEqual(query.utf8) }
        defaults.set(Array(([query] + other).prefix(20)), forKey: key)
    }

    static func clear(in defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}

final class SearchHistoryButton: NSPopUpButton, NSMenuDelegate {
    private let choose: (String) -> Void

    init(choose: @escaping (String) -> Void) {
        self.choose = choose
        super.init(frame: .zero, pullsDown: true)
        controlSize = .small
        toolTip = "Недавние запросы в этом документе и в поиске по файлам"
        setAccessibilityLabel("История запросов")
        menu?.delegate = self
        if let menu { menuNeedsUpdate(menu) }
    }

    required init?(coder: NSCoder) { nil }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: "Недавние", action: nil, keyEquivalent: ""))
        let history = SearchHistory.entries()
        if history.isEmpty {
            menu.addItem(NSMenuItem(title: "Пока нет запросов", action: nil, keyEquivalent: ""))
            return
        }
        for query in history {
            let display = query.replacingOccurrences(of: "\n", with: " ↵ ").replacingOccurrences(of: "\r", with: " ↵ ")
            let title = String(display.prefix(64)) + (display.count > 64 ? "…" : "")
            let item = menu.addItem(withTitle: title, action: #selector(useQuery(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = query
        }
        menu.addItem(.separator())
        let clear = menu.addItem(withTitle: "Очистить историю", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
    }

    @objc private func useQuery(_ item: NSMenuItem) {
        if let query = item.representedObject as? String { choose(query) }
    }

    @objc private func clearHistory() { SearchHistory.clear() }
}
