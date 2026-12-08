import AppKit

if CommandLine.arguments.dropFirst().first == AppUpdate.helperArgument {
    do {
        try AppUpdate.install(arguments: CommandLine.arguments)
    } catch {
        NSLog("Prism update was not installed: %@", error.localizedDescription)
        exit(EXIT_FAILURE)
    }
} else if CommandLine.arguments.contains("--check") {
    try runChecks()
} else if CommandLine.arguments.contains("--check-preview") {
    runPreviewCheck()
} else if CommandLine.arguments.contains("--check-document") {
    try runDocumentCheck()
} else if CommandLine.arguments.contains("--check-editor-tools") {
    try runEditorToolsCheck()
} else {
    let application = NSApplication.shared
    let delegate = ApplicationDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}

final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var editor: EditorController? {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return window.contentViewController as? EditorController
        }
        return NSApp.orderedWindows.lazy.compactMap { $0.contentViewController as? EditorController }.first
    }
    private var historyCleanup: Timer?
    private var diskRefresh: Timer?
    private var themeSettings: ThemeSettings?
    private var shortcutHelp: ShortcutHelp?
    private var workspaceSearch: WorkspaceSearchWindow?
    private weak var jsonMenuItem: NSMenuItem?
    private weak var sqlMenuItem: NSMenuItem?
    private weak var closingDocument: TextDocument?
    private var checkingForUpdates = false
    private var pendingUpdate: AppUpdate.Pending?
    private var updateTimer: Timer?
    private let lastDocument = LastDocument()
    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = TextDocumentController()
        let documents = NSDocumentController.shared
        let menu = NSMenu()
        @discardableResult
        func addMenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            items.forEach(submenu.addItem)
            menu.addItem(item)
            return submenu
        }
        func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        func command(_ title: String, _ action: Selector, _ key: String, shift: Bool = false,
                     option: Bool = false) -> NSMenuItem {
            let menuItem = item(title, action, key)
            menuItem.target = self
            menuItem.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
            if option { menuItem.keyEquivalentModifierMask.insert(.option) }
            return menuItem
        }

        addMenu("Prism", [
            item("О программе Prism", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            command("Открыть проект на GitHub", #selector(openProject), ""),
            command("Проверить обновления…", #selector(checkForUpdates), ""),
            command("Настройки…", #selector(openSettings), ","),
            .separator(),
            command("Завершить Prism", #selector(quitApplication(_:)), "q")
        ])
        let new = item("Новый документ", #selector(NSDocumentController.newDocument(_:)), "n")
        let open = item("Открыть…", #selector(NSDocumentController.openDocument(_:)), "o")
        new.target = documents
        open.target = documents
        addMenu("Файл", [
            new, open, .separator(),
            item("Сохранить", #selector(NSDocument.save(_:)), "s"),
            item("Сохранить как…", #selector(NSDocument.saveAs(_:)), "S"),
            command("Обновить с диска", #selector(reloadFile), "r", option: true),
            command("Сравнить открытые файлы…", #selector(compareDocuments), "d", shift: true),
            item("Закрыть вкладку", #selector(NSWindow.performClose(_:)), "w")
        ])
        addMenu("Правка", [
            item("Отменить", Selector(("undo:")), "z"),
            item("Повторить", Selector(("redo:")), "Z"),
            .separator(),
            item("Вырезать", #selector(NSText.cut(_:)), "x"),
            item("Копировать", #selector(NSText.copy(_:)), "c"),
            item("Вставить", #selector(NSText.paste(_:)), "v"),
            item("Выбрать всё", #selector(NSText.selectAll(_:)), "a"),
            command("Вставить шаблон Markdown…", #selector(templates), "m", shift: true),
            command("Проверить скобки…", #selector(checkBrackets), "b", shift: true),
            command("Найти…", #selector(findText), "f"),
            command("Найти и заменить…", #selector(findAndReplace), "f", option: true),
            command("Поиск и замена в файлах…", #selector(findInFiles), "f", shift: true, option: true),
            command("Следующее совпадение", #selector(nextResult), "g"),
            command("Предыдущее совпадение", #selector(previousResult), "g", shift: true)
        ])
        addMenu("Вид", [
            command("Чтение", #selector(readMode), "1"),
            command("Исходник", #selector(sourceMode), "2"),
            command("Редактор и предпросмотр рядом", #selector(sideMode), "3"),
            command("Предпросмотр снизу", #selector(bottomMode), "4"),
            command("Поменять панели местами", #selector(swapPanes), "3", shift: true),
            command("Закрепить или скрыть панель инструментов", #selector(toolbar), "t", shift: true),
            .separator(),
            command("Оглавление", #selector(outline), "o", shift: true),
            command("История версий", #selector(history), "h", shift: true),
            command("Подсветка исходника", #selector(highlighting), "l", shift: true),
            command("Линейки предпросмотра", #selector(rulers), "u", shift: true),
            command("Обновить предпросмотр", #selector(refresh), "r"),
            command("Цвета и оформление…", #selector(openSettings), ""),
            .separator(),
            command("Увеличить текст", #selector(zoomIn), "="),
            command("Уменьшить текст", #selector(zoomOut), "-"),
            command("Исходный масштаб", #selector(resetZoom), "0")
        ])
        addMenu("JSON", [
            command("Дерево объектов…", #selector(jsonTree), "j", shift: true),
            command("Форматировать JSON", #selector(jsonFormat), ""),
            command("Минифицировать JSON", #selector(jsonCompact), ""),
            command("Проверить синтаксис", #selector(jsonValidate), ""),
            .separator(),
            command("Подсветка JSON", #selector(highlighting), "")
        ])
        jsonMenuItem = menu.items.last
        addMenu("SQL", [
            command("Дополнить ключевое слово", #selector(sqlComplete), "k", shift: true),
            command("Примеры синтаксиса…", #selector(sqlExamples), ""),
            command("Пробный запуск в SQLite…", #selector(sqlTrial), "r", shift: true),
            .separator(),
            command("Подсветка SQL", #selector(highlighting), ""),
            command("Проверить скобки…", #selector(checkBrackets), ""),
            command("Найти в запросе…", #selector(findText), "")
        ])
        sqlMenuItem = menu.items.last
        let fullScreen = item("На весь экран", #selector(NSWindow.toggleFullScreen(_:)), "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        let windows = addMenu("Окно", [
            item("Свернуть", #selector(NSWindow.miniaturize(_:)), "m"),
            command("Развернуть или восстановить", #selector(zoomWorkspaceWindow(_:)), ""),
            fullScreen,
            .separator(),
            item("Объединить окна", #selector(NSWindow.mergeAllWindows(_:))),
            item("Вкладку в новое окно", #selector(NSWindow.moveTabToNewWindow(_:)))
        ])
        NSApp.windowsMenu = windows
        NSApp.helpMenu = addMenu("Справка", [
            command("Горячие клавиши", #selector(showShortcuts), "/")
        ])
        NSApp.mainMenu = menu
        updateDocumentMenus()
        NotificationCenter.default.addObserver(self, selector: #selector(rememberMainDocument(_:)),
                                               name: NSWindow.didBecomeMainNotification, object: nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemePalette.applyAppearance()
        VersionHistory.shared.purge()
        historyCleanup = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in
            VersionHistory.shared.purge()
        }
        diskRefresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            for case let document as TextDocument in NSDocumentController.shared.documents {
                document.checkForDiskChanges()
            }
        }
        diskRefresh?.tolerance = 0.2
        if AppUpdate.canUpdate() {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(8)) { [weak self] in
                self?.refreshUpdates(interactive: false)
            }
            updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
                self?.refreshUpdates(interactive: false)
            }
            updateTimer?.tolerance = 15 * 60
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        let documents = NSDocumentController.shared
        guard documents.documents.isEmpty else { return false }
        guard let file = lastDocument.resolve() else { return true }
        DispatchQueue.main.async {
            guard documents.documents.isEmpty else { return }
            documents.openDocument(withContentsOf: file, display: true) { document, _, _ in
                if document == nil, documents.documents.isEmpty { documents.newDocument(nil) }
            }
        }
        return false
    }

    @objc private func rememberMainDocument(_ notification: Notification) {
        updateDocumentMenus()
        guard let window = notification.object as? NSWindow,
              let document = window.windowController?.document as? TextDocument,
              let url = document.fileURL else { return }
        lastDocument.remember(url)
    }

    private var markdownCommands: [Selector] {
        [#selector(templates), #selector(readMode), #selector(sideMode), #selector(bottomMode), #selector(swapPanes),
         #selector(outline), #selector(rulers), #selector(refresh)]
    }

    private func updateDocumentMenus() {
        let current = editor
        jsonMenuItem?.isHidden = current?.isJSONDocument != true
        sqlMenuItem?.isHidden = current?.isSQLDocument != true
        for item in NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? [] {
            if let action = item.action, markdownCommands.contains(action) {
                item.isHidden = current?.isMarkdownDocument != true
            }
        }
    }

    @objc func quitApplication(_ sender: Any?) {
        let window = (sender as? NSWindow) ?? (sender as? NSButton)?.window ?? NSApp.mainWindow ?? NSApp.keyWindow
        let active = window?.contentViewController as? EditorController ?? editor
        active?.persistWorkspace()
        closingDocument = window?.windowController?.document as? TextDocument
        if let url = closingDocument?.fileURL { lastDocument.remember(url) }
        NSApp.terminate(sender)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let url = closingDocument?.fileURL { lastDocument.remember(url) }
        do {
            try pendingUpdate?.scheduleAfterQuit()
        } catch {
            NSLog("Could not start the Prism update installer: %@", error.localizedDescription)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(zoomWorkspaceWindow(_:)) {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
            return window.styleMask.contains(.resizable) && !window.styleMask.contains(.fullScreen) && !window.isSheet
        }
        if item.action == #selector(findInFiles) { return true }
        if item.action == #selector(reloadFile) { return editor?.hasFileOnDisk == true }
        if item.action == #selector(openProject) { return true }
        if item.action == #selector(checkForUpdates) { return !checkingForUpdates }
        if let action = item.action, markdownCommands.contains(action) { return editor?.isMarkdownDocument == true }
        if item.action == #selector(highlighting) {
            item.state = editor?.syntaxHighlightingEnabled == true ? .on : .off
        }
        if [#selector(jsonTree), #selector(jsonFormat), #selector(jsonCompact), #selector(jsonValidate)].contains(item.action) {
            return editor?.isJSONDocument == true
        }
        if [#selector(sqlComplete), #selector(sqlExamples), #selector(sqlTrial)].contains(item.action) {
            return editor?.isSQLDocument == true
        }
        if item.action == #selector(compareDocuments) {
            return editor != nil && NSDocumentController.shared.documents.filter {
                $0 is TextDocument && !$0.windowControllers.isEmpty
            }.count > 1
        }
        return [#selector(openSettings), #selector(showShortcuts), #selector(quitApplication(_:))].contains(item.action)
            || editor != nil
    }

    @objc func showShortcuts() {
        guard let menu = NSApp.mainMenu else { return }
        if shortcutHelp == nil { shortcutHelp = ShortcutHelp(menu: menu) }
        shortcutHelp?.showWindow(nil)
        shortcutHelp?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openProject() {
        NSWorkspace.shared.open(ProjectLinks.repository)
    }

    @objc private func checkForUpdates() { refreshUpdates(interactive: true) }

    private func refreshUpdates(interactive: Bool) {
        guard !checkingForUpdates else { return }
        guard interactive || pendingUpdate == nil else { return }
        checkingForUpdates = true
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.checkingForUpdates = false }
            let alert = NSAlert()
            var releasePage: URL?
            do {
                if let pendingUpdate = self.pendingUpdate {
                    alert.messageText = "Prism \(pendingUpdate.version) готов к установке"
                    alert.informativeText = "Обновление установится при завершении Prism."
                } else if let release = try await ProjectLinks.latestRelease(),
                          ProjectLinks.availableRelease(release, installed: current) {
                    if AppUpdate.canUpdate(), release.isSignedUpdate {
                        let pending = try await AppUpdate.download(release)
                        self.pendingUpdate = pending
                        alert.messageText = "Prism \(pending.version) готов к установке"
                        alert.informativeText = "Обновление установится при завершении Prism."
                    } else {
                        alert.messageText = "Доступно обновление \(release.tag_name)"
                        alert.informativeText = "Установленная версия \(current). Новая сборка доступна на GitHub."
                        alert.addButton(withTitle: "Открыть выпуск")
                        alert.addButton(withTitle: "Позже")
                        releasePage = release.page
                    }
                } else {
                    alert.messageText = "Нет более нового выпуска для этого Mac"
                }
            } catch {
                alert.messageText = "Не удалось подготовить обновление"
                alert.informativeText = error.localizedDescription
            }
            guard interactive else { return }
            if let parent = NSApp.keyWindow, parent.attachedSheet == nil {
                alert.beginSheetModal(for: parent) { response in
                    if response == .alertFirstButtonReturn, let releasePage { NSWorkspace.shared.open(releasePage) }
                }
            } else if alert.runModal() == .alertFirstButtonReturn, let releasePage {
                NSWorkspace.shared.open(releasePage)
            }
        }
    }

    @objc func openSettings() {
        if themeSettings == nil { themeSettings = ThemeSettings() }
        themeSettings?.open()
    }

    @objc private func readMode() { editor?.setLayout(0) }
    @objc private func sourceMode() { editor?.setLayout(1) }
    @objc private func sideMode() { editor?.setLayout(2) }
    @objc private func bottomMode() { editor?.setLayout(3) }
    @objc private func swapPanes() { editor?.swapPanes() }
    @objc private func toolbar() { editor?.toggleToolbar() }
    @objc private func findText() { editor?.startFind() }
    @objc private func findAndReplace() { editor?.showFindReplace() }
    @objc private func findInFiles() {
        if workspaceSearch == nil { workspaceSearch = WorkspaceSearchWindow(initialQuery: editor?.search.stringValue ?? "") }
        workspaceSearch?.showWindow(nil)
        workspaceSearch?.window?.makeKeyAndOrderFront(nil)
    }
    @objc private func zoomWorkspaceWindow(_ sender: Any?) {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.toggleWorkspaceZoom(sender)
    }
    @objc private func nextResult() { editor?.findNext() }
    @objc private func previousResult() { editor?.findPrevious() }
    @objc private func outline() { editor?.showOutline() }
    @objc private func history() { editor?.showHistory() }
    @objc private func templates() { editor?.showTemplates() }
    @objc private func jsonTree() { editor?.runJSON(.tree) }
    @objc private func jsonFormat() { editor?.runJSON(.format) }
    @objc private func jsonCompact() { editor?.runJSON(.compact) }
    @objc private func jsonValidate() { editor?.runJSON(.validate) }
    @objc private func sqlComplete() { editor?.showSQLCompletions() }
    @objc private func sqlExamples() { editor?.showSQLExamples() }
    @objc private func sqlTrial() { editor?.runSQLTrial() }
    @objc private func checkBrackets() { editor?.checkBrackets() }
    @objc private func compareDocuments() { editor?.compareOpenDocuments() }
    @objc private func highlighting() { editor?.toggleHighlighting() }
    @objc private func rulers() { editor?.toggleRulers() }
    @objc private func refresh() { editor?.refreshPreview() }
    @objc private func reloadFile() { editor?.reloadFile() }
    @objc private func zoomIn() { editor?.changeZoom(0.1) }
    @objc private func zoomOut() { editor?.changeZoom(-0.1) }
    @objc private func resetZoom() { editor?.changeZoom(0) }
}
