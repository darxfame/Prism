import AppKit

#if PRISM_CHECKS
try runCheckCommand()
#else
if CommandLine.arguments.dropFirst().first == AppUpdate.helperArgument {
    do {
        try AppUpdate.install(arguments: CommandLine.arguments)
    } catch {
        NSLog("Prism update was not installed: %@", error.localizedDescription)
        exit(EXIT_FAILURE)
    }
} else {
    let application = NSApplication.shared
    let delegate = ApplicationDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}
#endif

final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var editor: EditorController? {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            if let split = (window as? DocumentWindow)?.splitWorkspace, split.rightHasFocus {
                return split.selectedRight?.ownEditor
            }
            return (window as? DocumentWindow)?.focusedEditor
        }
        return NSApp.orderedWindows.lazy.compactMap { ($0 as? DocumentWindow)?.focusedEditor }.first
    }
    private var historyCleanup: Timer?
    private var diskRefresh: Timer?
    private var themeSettings: ThemeSettings?
    private var shortcutHelp: ShortcutHelp?
    private var workspaceSearch: WorkspaceSearchWindow?
    private var workspaceFiles: WorkspaceFilesWindow?
    private weak var jsonMenuItem: NSMenuItem?
    private weak var sqlMenuItem: NSMenuItem?
    private weak var closingDocument: TextDocument?
    private var checkingForUpdates = false
    private var pendingUpdate: AppUpdate.Pending?
    private var updateTimer: Timer?
    private let lastDocument = LastDocument()
    private let editorExtensions = EditorExtensionStore()
    private var runningClassicPlugin = false
    private weak var extensionsMenu: NSMenu?
    private weak var macrosMenu: NSMenu?
    private weak var restoreSessionMenu: NSMenu?
    private weak var tabListMenu: NSMenu?
    private var documentWindow: DocumentWindow? { (NSApp.keyWindow ?? NSApp.mainWindow) as? DocumentWindow }
    private var focusedDocument: NSDocument? {
        if let documentWindow {
            if let split = documentWindow.splitWorkspace, split.rightHasFocus {
                return split.selectedRight?.windowController?.document as? NSDocument
            }
            return documentWindow.windowController?.document as? NSDocument
        }
        return (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController?.document as? NSDocument
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = TextDocumentController()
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
            command("Красная кнопка завершает Prism", #selector(toggleRedButtonAction), ""),
            .separator(),
            command("Завершить Prism", #selector(quitApplication(_:)), "q")
        ])
        let new = command("Новый документ", #selector(newInWorkspace(_:)), "n")
        let open = command("Открыть…", #selector(openInWorkspace(_:)), "o")
        addMenu("Файл", [
            new, open,
            command("Открыть в Hex‑редакторе…", #selector(openHex), ""),
            .separator(),
            command("Сохранить", #selector(saveInWorkspace(_:)), "s"),
            command("Сохранить как…", #selector(saveAsInWorkspace(_:)), "S"),
            command("Обновить с диска", #selector(reloadFile), "r", option: true),
            command("Открыть рабочую папку…", #selector(openWorkspaceFiles), ""),
            command("Сохранить набор открытых файлов…", #selector(saveEditorSession), ""),
            command("Добавить текущую вкладку к Diff", #selector(markTabForComparison), ""),
            command("Сравнить открытые файлы…", #selector(compareDocuments), "d", shift: true),
            command("Экспортировать Markdown в HTML…", #selector(exportHTML), ""),
            command("Печать…", #selector(printInWorkspace(_:)), "p"),
            command("Закрыть вкладку", #selector(closeMainDocument), "w"),
            command("Открыть последнюю закрытую вкладку", #selector(reopenClosedTab), "t", option: true),
            command("Показать текущий файл в Finder", #selector(revealFileInFinder), "")
        ])
        if let fileMenu = menu.items.last?.submenu {
            let openEncoding = NSMenuItem(title: "Открыть в кодировке", action: nil, keyEquivalent: "")
            let saveEncoding = NSMenuItem(title: "Сохранить копию в кодировке", action: nil, keyEquivalent: "")
            for (parent, action) in [(openEncoding, #selector(openWithEncoding(_:))),
                                    (saveEncoding, #selector(saveCopyWithEncoding(_:)))] {
                let submenu = NSMenu(title: parent.title)
                for format in EditorEncoding.allCases {
                    let child = command(format.name, action, "")
                    child.representedObject = format.rawValue
                    submenu.addItem(child)
                }
                parent.submenu = submenu
                fileMenu.addItem(parent)
            }

            let item = NSMenuItem(title: "Открыть сохранённый набор", action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: item.title)
            item.submenu = submenu
            restoreSessionMenu = submenu
            submenu.delegate = self
            fileMenu.insertItem(item, at: min(fileMenu.numberOfItems, 7))
            menuNeedsUpdate(submenu)
        }
        let lines = NSMenuItem(title: "Строки", action: nil, keyEquivalent: "")
        let insert = NSMenuItem(title: "Вставить", action: nil, keyEquivalent: "")
        let comments = NSMenuItem(title: "Комментарии", action: nil, keyEquivalent: "")
        let cases = NSMenuItem(title: "Изменить регистр", action: nil, keyEquivalent: "")
        let bookmarks = NSMenuItem(title: "Закладки", action: nil, keyEquivalent: "")
        let selections = NSMenuItem(title: "Несколько выделений", action: nil, keyEquivalent: "")
        let searchResultKey = String(UnicodeScalar(NSF4FunctionKey)!)
        let nextFileResult = command("Следующий результат поиска в файлах", #selector(nextSearchFileResult), searchResultKey)
        nextFileResult.keyEquivalentModifierMask = []
        let previousFileResult = command("Предыдущий результат поиска в файлах", #selector(previousSearchFileResult), searchResultKey)
        previousFileResult.keyEquivalentModifierMask = [.shift]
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
            lines, insert,
            comments, bookmarks,
            command("Перейти к парной скобке", #selector(jumpToBracket), "]", shift: true, option: true),
            command("Выделить содержимое скобок", #selector(selectInsideBrackets), ""),
            command("Перейти к строке…", #selector(goToLine), "l"),
            command("Преобразовать окончания строк в LF", #selector(convertToLF), ""),
            command("Преобразовать окончания строк в CRLF", #selector(convertToCRLF), ""),
            command("Преобразовать окончания строк в CR (старые Mac)", #selector(convertToCR), ""),
            selections,
            command("Преобразовать выделение в столбец", #selector(selectColumn), ""),
            command("Редактор столбца…", #selector(columnEditor), ""),
            cases,
            command("Найти…", #selector(findText), "f"),
            command("Найти и заменить…", #selector(findAndReplace), "f", option: true),
            command("Поиск и замена в файлах…", #selector(findInFiles), "f", shift: true, option: true),
            nextFileResult, previousFileResult,
            command("Следующее совпадение", #selector(nextResult), "g"),
            command("Предыдущее совпадение", #selector(previousResult), "g", shift: true)
        ])
        let lineMenu = NSMenu(title: lines.title)
        func addLineCommands(_ operations: [LineCommand], to submenu: NSMenu) {
            for operation in operations {
                let action = command(operation.title, #selector(editLines(_:)), "")
                action.representedObject = operation.rawValue
                switch operation {
                case .duplicate: action.keyEquivalent = "d"
                case .increaseIndent: action.keyEquivalent = "]"
                case .decreaseIndent: action.keyEquivalent = "["
                case .delete: action.keyEquivalent = "k"; action.keyEquivalentModifierMask = [.command, .shift]
                case .moveUp, .moveDown:
                    action.keyEquivalent = String(UnicodeScalar(operation == .moveUp ? NSUpArrowFunctionKey : NSDownArrowFunctionKey)!)
                    action.keyEquivalentModifierMask = [.control, .shift]
                default: break
                }
                submenu.addItem(action)
            }
        }
        addLineCommands(LineCommand.basic, to: lineMenu)
        lineMenu.addItem(.separator())
        let sort = NSMenu(title: "Сортировка строк")
        addLineCommands(LineCommand.sorting, to: sort)
        let sortItem = NSMenuItem(title: sort.title, action: nil, keyEquivalent: "")
        sortItem.submenu = sort
        lineMenu.addItem(sortItem)
        addLineCommands([.removeDuplicates, .removeConsecutiveDuplicates], to: lineMenu)
        let blanks = NSMenu(title: "Пробелы и отступы")
        addLineCommands(LineCommand.whitespace, to: blanks)
        let blankItem = NSMenuItem(title: blanks.title, action: nil, keyEquivalent: "")
        blankItem.submenu = blanks
        lineMenu.addItem(blankItem)
        let commentsMenu = NSMenu(title: comments.title)
        for operation in LineComment.allCases {
            let entry = command(operation.title, #selector(commentLines(_:)), "")
            entry.representedObject = operation.rawValue
            switch operation {
            case .toggle: entry.keyEquivalent = "q"; entry.keyEquivalentModifierMask = [.control]
            case .add: entry.keyEquivalent = "k"; entry.keyEquivalentModifierMask = [.control]
            case .remove: entry.keyEquivalent = "k"; entry.keyEquivalentModifierMask = [.control, .shift]
            case .wrap: entry.keyEquivalent = "q"; entry.keyEquivalentModifierMask = [.control, .shift]
            case .unwrap: break
            }
            commentsMenu.addItem(entry)
        }
        comments.submenu = commentsMenu
        let caseMenu = NSMenu(title: cases.title)
        for mode in SelectionCase.allCases {
            let entry = command(mode.title, #selector(changeSelectionCase(_:)), "")
            entry.representedObject = mode.rawValue
            caseMenu.addItem(entry)
        }
        cases.submenu = caseMenu

        let bookmarksMenu = NSMenu(title: bookmarks.title)
        [
            command("Поставить или снять закладку", #selector(markBookmark), "b", option: true),
            command("Следующая закладка", #selector(nextBookmark), "]", option: true),
            command("Предыдущая закладка", #selector(previousBookmark), "[", option: true),
            command("Снять все закладки", #selector(clearBookmarks), ""),
            .separator()
        ].forEach(bookmarksMenu.addItem)
        for operation in BookmarkLines.allCases {
            let entry = command(operation.title, #selector(editBookmarkedLines(_:)), "")
            entry.representedObject = operation.rawValue
            bookmarksMenu.addItem(entry)
        }
        bookmarks.submenu = bookmarksMenu
        let selectionMenu = NSMenu(title: selections.title)
        selectionMenu.addItem(command("Добавить следующее совпадение", #selector(selectNextOccurrence), "d", option: true))
        for (index, title) in ["Выделить все совпадения", "Добавить следующее совпадение с условиями"].enumerated() {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            for (flags, name) in ["Без условий", "Учитывать регистр", "Только целые слова", "Учитывать регистр и целые слова"].enumerated() {
                let mode = command(name, #selector(selectOccurrences(_:)), "")
                mode.tag = flags + (index == 0 ? 4 : 0)
                submenu.addItem(mode)
            }
            item.submenu = submenu
            selectionMenu.addItem(item)
        }
        selectionMenu.addItem(command("Убрать последнее добавленное выделение", #selector(undoOccurrence), ""))
        selectionMenu.addItem(command("Пропустить текущее и выбрать следующее", #selector(skipOccurrence), ""))
        selections.submenu = selectionMenu
        let insertMenu = NSMenu(title: insert.title)
        insertMenu.addItem(command("Дата и время (кратко)", #selector(insertShortDate), ""))
        insertMenu.addItem(command("Дата и время (подробно)", #selector(insertLongDate), ""))
        insertMenu.addItem(command("Дата и время в своём формате…", #selector(insertCustomDate), ""))
        insertMenu.addItem(.separator())
        addLineCommands([.insertAbove, .insertBelow], to: insertMenu)
        insert.submenu = insertMenu
        lines.submenu = lineMenu
        func foldLevels(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            for level in 1...8 {
                let entry = command("Уровень \(level)", action, "")
                entry.tag = level
                submenu.addItem(entry)
            }
            item.submenu = submenu
            return item
        }
        addMenu("Вид", [
            command("Чтение", #selector(readMode), "1"),
            command("Исходник", #selector(sourceMode), "2"),
            command("Редактор и предпросмотр рядом", #selector(sideMode), "3"),
            command("Предпросмотр снизу", #selector(bottomMode), "4"),
            command("Поменять панели местами", #selector(swapPanes), "3", shift: true),
            command("Разделить рабочую область", #selector(toggleWorkspaceSplit), ""),
            command("Две панели одного файла", #selector(toggleSourceSplit), ""),
            command("Показать панель инструментов", #selector(toolbar), "t", shift: true),
            .separator(),
            command("Оглавление", #selector(outline), "o", shift: true),
            command("История версий", #selector(history), "h", shift: true),
            command("Записывать историю версий", #selector(toggleVersionRecording), ""),
            command("Исключить файл из истории", #selector(toggleHistoryExclusion), ""),
            command("Номера строк", #selector(lineNumbers), ""),
            command("Свернуть или развернуть блок", #selector(toggleSourceFold), ""),
            command("Свернуть все блоки", #selector(foldAllSourceBlocks), ""),
            command("Развернуть все блоки", #selector(unfoldAllSourceBlocks), ""),
            foldLevels("Свернуть уровень", #selector(foldSourceLevel(_:))),
            foldLevels("Развернуть уровень", #selector(unfoldSourceLevel(_:))),
            command("Скрыть выбранные строки", #selector(hideSourceLines), ""),
            command("Показать скрытые строки", #selector(showHiddenSourceLines), ""),
            command("Непечатаемые символы", #selector(toggleInvisibleCharacters), ""),
            command("Только чтение для этой вкладки", #selector(toggleReadOnly), ""),
            command("Наблюдать за файлом (только чтение)", #selector(toggleFollowFile), ""),
            command("Подсветка исходника", #selector(highlighting), "l", shift: true),
            command("Линейки предпросмотра", #selector(rulers), "u", shift: true),
            command("Обновить предпросмотр", #selector(refresh), "r"),
            command("Цвета и оформление…", #selector(openAppearanceSettings), ""),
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
        let conversions = NSMenu(title: "Преобразовать текст")
        for conversion in TextConversion.allCases {
            let item = command(conversion.title, #selector(convertText(_:)), "")
            item.representedObject = conversion.rawValue
            conversions.addItem(item)
        }
        let hashes = NSMenu(title: "Копировать контрольную сумму текста")
        let fileHashes = NSMenu(title: "Контрольные суммы файлов…")
        for algorithm in EditorDigest.allCases {
            let copy = command(algorithm.rawValue, #selector(copyDigest(_:)), "")
            copy.representedObject = algorithm.rawValue
            hashes.addItem(copy)
            let files = command(algorithm.rawValue + "…", #selector(hashFiles(_:)), "")
            files.representedObject = algorithm.rawValue
            fileHashes.addItem(files)
        }
        addMenu("Инструменты", [conversions, hashes, fileHashes].map { submenu in
            let parent = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            parent.submenu = submenu
            return parent
        })
        let preferences = command("Параметры…", #selector(openSettings), "")
        preferences.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        let styles = command("Цвета и оформление…", #selector(openAppearanceSettings), "")
        styles.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        addMenu("Настройки", [preferences, styles])
        let macroMenu = addMenu("Макрос", [])
        macrosMenu = macroMenu
        macroMenu.delegate = self
        menuNeedsUpdate(macroMenu)
        let extensions = addMenu("Плагины", [])
        extensionsMenu = extensions
        extensions.delegate = self
        menuNeedsUpdate(extensions)
        let fullScreen = item("На весь экран", #selector(NSWindow.toggleFullScreen(_:)), "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        let postIt = command("Режим Post‑It", #selector(togglePostIt), String(UnicodeScalar(NSF12FunctionKey)!))
        postIt.keyEquivalentModifierMask = []
        let tabsItem = NSMenuItem(title: "Все вкладки по имени", action: nil, keyEquivalent: "")
        let tabsMenu = NSMenu(title: tabsItem.title)
        tabsMenu.delegate = self
        tabsItem.submenu = tabsMenu
        tabListMenu = tabsMenu
        let closeTabs = NSMenuItem(title: "Закрыть вкладки без правок", action: nil, keyEquivalent: "")
        let closeTabsMenu = NSMenu(title: closeTabs.title)
        for (index, label) in ["Слева от текущей", "Справа от текущей", "Все, кроме текущей"].enumerated() {
            let item = command(label, #selector(closeSavedTabs(_:)), "")
            item.tag = index
            closeTabsMenu.addItem(item)
        }
        closeTabs.submenu = closeTabsMenu
        let windows = addMenu("Окно", [
            item("Свернуть", #selector(NSWindow.miniaturize(_:)), "m"),
            command("Развернуть или восстановить", #selector(zoomWorkspaceWindow(_:)), ""),
            fullScreen,
            .separator(),
            item("Объединить окна", #selector(NSWindow.mergeAllWindows(_:))),
            command("Вкладку в новое окно", #selector(detachCurrentTab), ""),
            command("Плавные вкладки", #selector(togglePrismTabs), ""),
            tabsItem, closeTabs, .separator(),
            command("Поверх других окон", #selector(toggleAlwaysOnTop), ""),
            postIt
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
        if let button = sender as? NSButton, let window = button.window as? DocumentWindow,
           button === window.standardWindowButton(.closeButton), !DocumentWindow.redButtonQuits {
            closeDocument(in: window)
            return
        }
        let window = (sender as? NSWindow) ?? (sender as? NSButton)?.window ?? NSApp.mainWindow ?? NSApp.keyWindow
        let active = (window as? DocumentWindow)?.focusedEditor ?? editor
        active?.persistWorkspace()
        closingDocument = window?.windowController?.document as? TextDocument
        if let url = closingDocument?.fileURL { lastDocument.remember(url) }
        NSApp.terminate(sender)
    }

    @objc private func closeMainDocument() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if let document = window as? DocumentWindow, document.splitWorkspace?.rightHasFocus == true,
           document.splitWorkspace?.selectedRight == nil { return }
        let target = (window as? DocumentWindow)?.focusedDocumentWindow ?? window
        if target.windowController?.document is NSDocument { closeDocument(in: target) }
        else { window.performClose(nil) }
    }

    func closeDocument(in window: NSWindow) {
        guard ((window as? DocumentWindow)?.rightWorkspace?.host ?? window).attachedSheet == nil,
              let document = window.windowController?.document as? NSDocument else { return }
        document.canClose(withDelegate: self, shouldClose: #selector(document(_:shouldClose:contextInfo:)), contextInfo: nil)
    }

    @objc private func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if shouldClose { document.close() }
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
        if [#selector(openHex), #selector(openNotepadPluginCatalog), #selector(openClassicPluginCatalog)].contains(item.action) {
            return true
        }
        if item.action == #selector(findText), (NSApp.keyWindow ?? NSApp.mainWindow) is HexWindow { return true }
        if item.action == #selector(runClassicPlugin) {
            return !runningClassicPlugin && editor?.isSourceEditable == true && documentWindow?.attachedSheet == nil
        }
        if [#selector(newInWorkspace(_:)), #selector(openInWorkspace(_:))].contains(item.action) { return true }
        if [#selector(saveInWorkspace(_:)), #selector(saveAsInWorkspace(_:)), #selector(printInWorkspace(_:))].contains(item.action) {
            return focusedDocument != nil && (documentWindow?.splitWorkspace?.rightHasFocus != true || editor != nil)
        }
        if item.action == #selector(toggleWorkspaceSplit) {
            item.state = documentWindow?.splitWorkspace != nil ? .on : .off
            return documentWindow?.isPostIt == false && documentWindow?.attachedSheet == nil
        }
        if item.action == #selector(closeMainDocument) {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
            return window.attachedSheet == nil && window.styleMask.contains(.closable)
        }
        if item.action == #selector(reopenClosedTab) {
            return (NSDocumentController.shared as? TextDocumentController)?.recentlyClosedFile != nil
        }
        if item.action == #selector(revealFileInFinder) {
            return focusedDocument?.fileURL != nil
        }
        if item.action == #selector(activateListedTab(_:)) { return item.representedObject is DocumentWindow }
        if item.action == #selector(closeSavedTabs(_:)) { return !closableTabs(in: item.tag).isEmpty }
        if item.action == #selector(togglePrismTabs) {
            item.state = documentWindow?.prismTabs != nil ? .on : .off
            return documentWindow?.isPostIt == false && documentWindow?.attachedSheet == nil
                && documentWindow?.splitWorkspace == nil
                && documentWindow?.styleMask.contains(.fullScreen) == false && documentWindow?.level == .normal
        }
        if item.action == #selector(detachCurrentTab) {
            return (documentWindow?.workspaceTabs.count ?? 0) > 1 && documentWindow?.attachedSheet == nil
        }
        if item.action == #selector(togglePostIt) || item.action == #selector(toggleAlwaysOnTop) {
            let postIt = item.action == #selector(togglePostIt)
            let window = documentWindow
            item.state = (postIt ? window?.isPostIt == true : window?.level == .floating) ? .on : .off
            return window?.canToggleFloating == true && (postIt || window?.isPostIt == false)
        }
        if item.action == #selector(installEditorExtension) || item.action == #selector(removeEditorExtension(_:)) {
            return true
        }
        if [#selector(nextBookmark), #selector(previousBookmark), #selector(clearBookmarks)].contains(item.action) {
            return editor?.hasBookmarks == true
        }
        if item.action == #selector(toggleMacro) {
            item.title = editor?.isRecordingMacro == true ? "Остановить запись" : "Начать запись"
        }
        if [#selector(replayMacro), #selector(repeatMacro), #selector(saveMacro)].contains(item.action) {
            return editor?.canReplayMacro == true
        }
        if item.action == #selector(removeMacro(_:)) { return true }
        if item.action == #selector(toggleInvisibleCharacters) {
            item.state = editor?.showsInvisibleCharacters == true ? .on : .off
        }
        if item.action == #selector(toggleReadOnly) {
            item.state = editor?.isSourceReadOnly == true ? .on : .off
        }
        if item.action == #selector(toggleFollowFile) {
            item.state = editor?.followsFile == true ? .on : .off
            return editor?.hasFileOnDisk == true
        }
        if item.action == #selector(zoomWorkspaceWindow(_:)) {
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
            return window.styleMask.contains(.resizable) && !window.styleMask.contains(.fullScreen) && !window.isSheet
        }
        if [#selector(editLines(_:)), #selector(columnEditor), #selector(insertShortDate),
            #selector(insertLongDate), #selector(insertCustomDate)].contains(item.action) {
            return editor?.isSourceEditable == true
        }
        if item.action == #selector(commentLines(_:)), let raw = item.representedObject as? String,
           let operation = LineComment(rawValue: raw) { return editor?.canComment(operation) == true }
        if item.action == #selector(changeSelectionCase(_:)) {
            return editor?.isSourceEditable == true && editor?.hasSourceSelection == true
        }
        if item.action == #selector(editBookmarkedLines(_:)), let raw = item.representedObject as? String,
           let operation = BookmarkLines(rawValue: raw) {
            if operation == .invert { return editor != nil }
            guard editor?.hasBookmarks == true else { return false }
            return operation == .copy || editor?.isSourceEditable == true
        }
        if item.action == #selector(undoOccurrence) { return editor?.hasMultipleSelections == true }
        if item.action == #selector(findInFiles) || item.action == #selector(hashFiles(_:)) { return true }
        if item.action == #selector(convertText(_:)) { return editor?.isSourceEditable == true }
        if item.action == #selector(nextSearchFileResult) || item.action == #selector(previousSearchFileResult) {
            return workspaceSearch?.canNavigateResults == true
        }
        if item.action == #selector(openWithEncoding(_:)) { return true }
        if item.action == #selector(openWorkspaceFiles) { return true }
        if item.action == #selector(restoreEditorSession(_:)) { return true }
        if item.action == #selector(reloadFile) { return editor?.hasFileOnDisk == true }
        if item.action == #selector(exportHTML) { return editor?.isMarkdownDocument == true }
        if item.action == #selector(openProject) { return true }
        if item.action == #selector(checkForUpdates) { return !checkingForUpdates }
        if [#selector(toggleSourceFold), #selector(foldAllSourceBlocks), #selector(foldSourceLevel(_:))].contains(item.action) {
            return editor?.hasFoldableBlocks == true
        }
        if [#selector(unfoldAllSourceBlocks), #selector(unfoldSourceLevel(_:))].contains(item.action) {
            return editor?.hasFoldedBlocks == true
        }
        if item.action == #selector(showHiddenSourceLines) { return editor?.hasManuallyHiddenLines == true }
        if item.action == #selector(toggleSourceSplit) {
            item.state = editor?.showsSecondEditor == true ? .on : .off
        }
        if item.action == #selector(toolbar) {
            item.state = documentWindow?.toolbar?.isVisible == true ? .on : .off
        }
        if item.action == #selector(toggleRedButtonAction) {
            item.state = DocumentWindow.redButtonQuits ? .on : .off
        }
        if item.action == #selector(toggleVersionRecording) {
            item.state = VersionHistory.shared.recordingEnabled ? .on : .off
        }
        if item.action == #selector(toggleHistoryExclusion) {
            guard let file = editor?.textDocument?.fileURL else { return false }
            item.state = VersionHistory.shared.isExcluded(file) ? .on : .off
        }
        if let action = item.action, markdownCommands.contains(action) { return editor?.isMarkdownDocument == true }
        if item.action == #selector(lineNumbers) {
            item.state = editor?.showsLineNumbers == true ? .on : .off
        }
        if item.action == #selector(highlighting) {
            item.state = editor?.syntaxHighlightingEnabled == true ? .on : .off
        }
        if [#selector(jsonTree), #selector(jsonFormat), #selector(jsonCompact), #selector(jsonValidate)].contains(item.action) {
            return editor?.isJSONDocument == true
        }
        if [#selector(sqlComplete), #selector(sqlExamples), #selector(sqlTrial)].contains(item.action) {
            return editor?.isSQLDocument == true
        }
        if item.action == #selector(markTabForComparison) { return editor != nil }
        if item.action == #selector(compareDocuments) {
            return editor != nil && NSDocumentController.shared.documents.filter {
                $0 is TextDocument && !$0.windowControllers.isEmpty
            }.count > 1
        }
        return [#selector(openSettings), #selector(openAppearanceSettings),
                #selector(showShortcuts), #selector(quitApplication(_:))].contains(item.action)
            || editor != nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === tabListMenu {
            menu.removeAllItems()
            let windows = NSDocumentController.shared.documents.compactMap {
                $0.windowControllers.first?.window as? DocumentWindow
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            let duplicates = Dictionary(grouping: windows, by: \.title)
            for window in windows {
                let folder = (window.windowController?.document as? TextDocument)?.fileURL?.deletingLastPathComponent().path
                let label = (duplicates[window.title]?.count ?? 0) > 1
                    ? folder.map { window.title + " · " + $0 } ?? window.title : window.title
                let item = NSMenuItem(title: label, action: #selector(activateListedTab(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = window
                item.state = window === documentWindow ? .on : .off
                menu.addItem(item)
            }
            if windows.isEmpty {
                menu.addItem(NSMenuItem(title: "Нет открытых вкладок", action: nil, keyEquivalent: ""))
            }
            return
        }
        if menu === restoreSessionMenu {
            menu.removeAllItems()
            for session in EditorSession.read() {
                let item = NSMenuItem(title: session.name, action: #selector(restoreEditorSession(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = session
                menu.addItem(item)
            }
            if menu.items.isEmpty {
                menu.addItem(NSMenuItem(title: "Нет сохранённых наборов", action: nil, keyEquivalent: ""))
            }
            return
        }
        guard menu === extensionsMenu || menu === macrosMenu else { return }
        func add(_ title: String, _ action: Selector, value: Any? = nil, to targetMenu: NSMenu) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            targetMenu.addItem(item)
        }

        menu.removeAllItems()
        if menu === macrosMenu {
            add(editor?.isRecordingMacro == true ? "Остановить запись" : "Начать запись", #selector(toggleMacro), to: menu)
            add("Повторить макрос здесь", #selector(replayMacro), to: menu)
            add("Повторить несколько раз…", #selector(repeatMacro), to: menu)
            add("Сохранить макрос…", #selector(saveMacro), to: menu)
            for macro in SavedEditorMacro.read() {
                let item = NSMenuItem(title: macro.name, action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: macro.name)
                add("Выполнить здесь", #selector(replaySavedMacro(_:)), value: macro, to: submenu)
                add("Удалить макрос…", #selector(removeMacro(_:)), value: macro, to: submenu)
                item.submenu = submenu
                menu.addItem(item)
            }
            return
        }
        add("Официальный каталог Notepad++…", #selector(openNotepadPluginCatalog), to: menu)
        add("Каталог сборок Classic для macOS…", #selector(openClassicPluginCatalog), to: menu)
        menu.addItem(.separator())
        add("Запустить плагин Classic для macOS…", #selector(runClassicPlugin), to: menu)
        add("Установить расширение Prism…", #selector(installEditorExtension), to: menu)
        let manifests = editorExtensions.list()
        for manifest in manifests {
            let parent = NSMenuItem(title: manifest.name, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: manifest.name)
            for entry in manifest.commands {
                add(entry.title, #selector(runEditorExtension(_:)), value: entry, to: submenu)
            }
            submenu.addItem(.separator())
            add("Удалить расширение…", #selector(removeEditorExtension(_:)), value: manifest, to: submenu)
            parent.submenu = submenu
            menu.addItem(parent)
        }
    }

    @objc private func convertText(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let conversion = TextConversion(rawValue: raw) else { return }
        do { try editor?.convertText(conversion) }
        catch {
            let alert = NSAlert(error: error)
            alert.messageText = conversion.title
            if let window = NSApp.keyWindow, window.attachedSheet == nil { alert.beginSheetModal(for: window) }
            else { alert.runModal() }
        }
    }

    @objc private func copyDigest(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let algorithm = EditorDigest(rawValue: raw) else { return }
        editor?.copyDigest(algorithm)
    }

    @objc private func hashFiles(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let algorithm = EditorDigest(rawValue: raw) else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.message = "Выберите файлы для расчёта " + algorithm.rawValue
        picker.begin { [weak self] result in
            guard result == .OK, let self else { return }
            let urls = picker.urls
            let job = Task.detached(priority: .userInitiated) {
                urls.map { url in
                    do { return try algorithm.file(url) + "  " + url.lastPathComponent }
                    catch { return url.lastPathComponent + ": " + error.localizedDescription }
                }.joined(separator: "\\n")
            }
            Task { self.showDigests(await job.value, algorithm: algorithm) }
        }
    }

    private func showDigests(_ output: String, algorithm: EditorDigest) {
        let alert = NSAlert()
        alert.messageText = "Контрольные суммы " + algorithm.rawValue
        let scroll = NSTextView.scrollableTextView()
        scroll.frame.size = NSSize(width: 545, height: 140)
        if let text = scroll.documentView as? NSTextView {
            text.string = output
            text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            text.isEditable = false
            text.setAccessibilityLabel("Контрольные суммы файлов")
        }
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Копировать")
        alert.addButton(withTitle: "Готово")
        func finish(_ response: NSApplication.ModalResponse) {
            guard response == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(output, forType: .string)
        }
        if let window = NSApp.keyWindow, window.attachedSheet == nil { alert.beginSheetModal(for: window, completionHandler: finish) }
        else { finish(alert.runModal()) }
    }

    private func showExtensionError(_ error: Error) {
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            NSAlert(error: error).beginSheetModal(for: window)
        } else {
            NSApp.presentError(error)
        }
    }

    @objc private func installEditorExtension() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.message = "Выберите локальный файл .prismplugin. Его команды работают только с текстом."
        picker.begin { [weak self] result in
            guard let self, result == .OK, let url = picker.url, url.pathExtension.lowercased() == "prismplugin" else { return }
            do { _ = try self.editorExtensions.install(url) }
            catch { self.showExtensionError(error) }
        }
    }

    @objc private func removeEditorExtension(_ item: NSMenuItem) {
        guard let manifest = item.representedObject as? EditorExtension else { return }
        let alert = NSAlert()
        alert.messageText = "Удалить расширение «\(manifest.name)» из Prism?"
        alert.informativeText = "Исходный .prismplugin и открытые документы останутся на месте."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Удалить")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try editorExtensions.remove(manifest) }
        catch { showExtensionError(error) }
    }

    @objc private func runEditorExtension(_ item: NSMenuItem) {
        guard let command = item.representedObject as? EditorExtension.Command else { return }
        do { try editor?.runEditorExtension(command) }
        catch { showExtensionError(error) }
    }

    @objc private func runClassicPlugin() {
        guard !runningClassicPlugin, let editor, let window = documentWindow, window.attachedSheet == nil else { return }
        let snapshot: ClassicPlugin.Snapshot
        do { snapshot = try editor.classicPluginSnapshot() }
        catch { showExtensionError(error); return }

        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowedContentTypes = [.init(filenameExtension: "dylib") ?? .data]
        picker.message = "Выберите локальный плагин для Notepad++ Classic на macOS. Библиотеки Windows (.dll) не поддерживаются."
        picker.beginSheetModal(for: window) { [weak self, weak editor, weak window] response in
            guard let self, let editor, let window, response == .OK,
                  let url = picker.url?.resolvingSymlinksInPath(), url.pathExtension.lowercased() == "dylib" else { return }
            DispatchQueue.main.async {
                let trust = NSAlert()
                trust.alertStyle = .warning
                trust.messageText = "Разрешить запуск «\(url.lastPathComponent)»?"
                let scope = editor.hasSourceSelection ? "выделенный текст" : "весь открытый документ"
                trust.informativeText = "Плагин получит \(scope); команда Document обрабатывает весь документ. Это нативный код: отдельный процесс защищает окно Prism от сбоя, но не ограничивает доступ библиотеки к файлам и сети. Продолжайте только для доверенного файла."
                trust.addButton(withTitle: "Отмена")
                trust.addButton(withTitle: "Разрешить")
                trust.beginSheetModal(for: window) { response in
                    guard response == .alertSecondButtonReturn else { return }
                    DispatchQueue.main.async {
                        self.chooseClassicCommand(in: ClassicPlugin(library: url), snapshot: snapshot, editor: editor, window: window)
                    }
                }
            }
        }
    }

    private func chooseClassicCommand(in plugin: ClassicPlugin, snapshot: ClassicPlugin.Snapshot,
                                      editor: EditorController, window: NSWindow) {
        runningClassicPlugin = true
        Task { @MainActor [weak self, weak editor, weak window] in
            guard let self else { return }
            defer { self.runningClassicPlugin = false }
            do {
                let commands = try await Task.detached(priority: .userInitiated) { try plugin.commands() }.value
                guard let editor, let window, window.isVisible, window.attachedSheet == nil else { return }
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 27))
                picker.addItems(withTitles: commands.map(\.label))
                let alert = NSAlert()
                alert.messageText = "Команда плагина Classic"
                alert.accessoryView = picker
                alert.addButton(withTitle: "Выполнить")
                alert.addButton(withTitle: "Отмена")
                let response = await alert.beginSheetModal(for: window)
                guard response == .alertFirstButtonReturn, commands.indices.contains(picker.indexOfSelectedItem) else { return }
                let command = commands[picker.indexOfSelectedItem]
                let target = command.label == "Document"
                    ? ClassicPlugin.Snapshot(source: snapshot.source,
                                             range: NSRange(location: 0, length: snapshot.source.utf16.count),
                                             input: snapshot.source) : snapshot
                let result = try await Task.detached(priority: .userInitiated) { try plugin.apply(command, to: target.input) }.value
                guard window.isVisible, window.windowController?.document != nil else { return }
                try editor.applyClassicPlugin(result, to: target)
            } catch {
                guard let window, window.isVisible else { return }
                if window.attachedSheet == nil { NSAlert(error: error).beginSheetModal(for: window) { _ in } }
                else { self.showExtensionError(error) }
            }
        }
    }

    @objc private func openNotepadPluginCatalog() {
        NSWorkspace.shared.open(URL(string: "https://github.com/notepad-plus-plus/nppPluginList")!)
    }

    @objc private func openClassicPluginCatalog() {
        NSWorkspace.shared.open(URL(string: "https://github.com/nextpad-plus-plus/nppPluginList")!)
    }

    @objc private func openHex() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.message = "Выберите локальный файл для просмотра и редактирования байтов."
        picker.begin { [weak self] result in
            guard let self, result == .OK, let url = picker.url?.resolvingSymlinksInPath() else { return }
            let documents = NSDocumentController.shared
            if let existing = documents.document(for: url) {
                existing.showWindows()
                if !(existing is HexDocument) {
                    let alert = NSAlert()
                    alert.messageText = "Файл уже открыт как текст"
                    alert.informativeText = "Сохраните правки и закройте текстовую вкладку, прежде чем открыть тот же файл в Hex."
                    alert.runModal()
                }
                return
            }
            do {
                let document = try HexDocument(contentsOf: url, ofType: HexDocument.type)
                documents.addDocument(document)
                document.makeWindowControllers()
                document.showWindows()
            } catch { self.showExtensionError(error) }
        }
    }

    @objc private func openWithEncoding(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let format = EditorEncoding(rawValue: raw) else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.begin { [weak self] result in
            guard let self, result == .OK, let url = picker.url?.resolvingSymlinksInPath() else { return }
            let documents = NSDocumentController.shared
            if let existing = documents.document(for: url) {
                existing.showWindows()
                let alert = NSAlert()
                alert.messageText = "Файл уже открыт в Prism"
                alert.informativeText = "Чтобы открыть его в другой кодировке, сначала сохраните правки и закройте вкладку."
                alert.runModal()
                return
            }
            do {
                let type = try documents.typeForContents(of: url)
                guard let document = try documents.makeUntitledDocument(ofType: type) as? TextDocument else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                try document.readExplicitly(from: url, as: format)
                documents.addDocument(document)
                document.makeWindowControllers()
                document.showWindows()
            } catch { self.showExtensionError(error) }
        }
    }

    @objc private func saveCopyWithEncoding(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let format = EditorEncoding(rawValue: raw),
              let document = editor?.textDocument else { return }
        do {
            let bytes = try format.encode(document.text)
            let picker = NSSavePanel()
            let original = document.fileURL?.resolvingSymlinksInPath()
            let name = original?.deletingPathExtension().lastPathComponent ?? "Untitled"
            let ext = document.fileExtension.isEmpty ? "txt" : document.fileExtension
            picker.nameFieldStringValue = name + "-copy." + ext
            picker.directoryURL = original?.deletingLastPathComponent()
            picker.begin { [weak self] result in
                guard let self, result == .OK, let url = picker.url else { return }
                guard url.resolvingSymlinksInPath() != original else {
                    let alert = NSAlert()
                    alert.messageText = "Выберите другой путь для копии."
                    alert.runModal()
                    return
                }
                do { try bytes.write(to: url, options: .atomic) }
                catch { self.showExtensionError(error) }
            }
        } catch { showExtensionError(error) }
    }

    @objc private func openWorkspaceFiles() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = editor?.textDocument?.fileURL?.deletingLastPathComponent()
        picker.begin { [weak self] result in
            guard let self, result == .OK, let url = picker.url?.resolvingSymlinksInPath() else { return }
            self.workspaceFiles?.close()
            self.workspaceFiles = WorkspaceFilesWindow(root: url)
            self.workspaceFiles?.showWindow(nil)
        }
    }

    @objc private func saveEditorSession() {
        let ordered = TabComparison.documents(near: editor?.view.window)
        let savedTabs = ordered.compactMap { document in
            (document.windowControllers.first?.window as? DocumentWindow)?.ownEditor?.captureSessionTab()
        }
        guard !savedTabs.isEmpty else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "Сохранить набор открытых файлов"
        alert.informativeText = "Будут сохранены пути, каретка и прокрутка. Текст файлов и вкладки без имени в набор не входят."
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Отмена")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Название набора"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = editor?.captureSessionTab()?.path
        let active = savedTabs.contains { $0.path == current } ? current : nil
        do { try EditorSession(name: name, tabs: savedTabs, selectedPath: active).store() }
        catch { showExtensionError(error) }
    }

    @objc private func restoreEditorSession(_ item: NSMenuItem) {
        guard let session = item.representedObject as? EditorSession else { return }
        let documents = NSDocumentController.shared
        var selected: NSWindow?
        var missing = 0

        func open(_ index: Int) {
            guard session.tabs.indices.contains(index) else {
                if let selected { selected.makeKeyAndOrderFront(nil) }
                if missing > 0 {
                    let alert = NSAlert()
                    alert.messageText = "Не удалось открыть файлов: \(missing)."
                    alert.informativeText = "Остальные файлы набора восстановлены. Текущие вкладки не закрывались."
                    alert.runModal()
                }
                return
            }
            let tab = session.tabs[index]
            func advance() { DispatchQueue.main.async { open(index + 1) } }
            let url = URL(fileURLWithPath: tab.path)
            guard FileManager.default.fileExists(atPath: tab.path) else { missing += 1; advance(); return }
            documents.openDocument(withContentsOf: url, display: true) { document, _, _ in
                if let window = document?.windowControllers.first?.window,
                   let controller = (window as? DocumentWindow)?.ownEditor {
                    controller.restoreSessionTab(tab)
                    if tab.path == session.selectedPath { selected = window }
                } else { missing += 1 }
                advance()
            }
        }
        open(0)
    }

    @objc private func selectNextOccurrence() { editor?.selectNextOccurrence() }
    @objc private func selectOccurrences(_ item: NSMenuItem) {
        editor?.selectOccurrences(all: item.tag & 4 != 0, matchCase: item.tag & 1 != 0, wholeWord: item.tag & 2 != 0)
    }
    @objc private func skipOccurrence() { editor?.selectOccurrences(all: false, matchCase: true, wholeWord: false, skip: true) }
    @objc private func undoOccurrence() { editor?.undoOccurrenceSelection() }
    @objc private func selectColumn() { editor?.selectColumn() }
    @objc private func columnEditor() { editor?.showColumnEditor() }
    @objc private func changeSelectionCase(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let mode = SelectionCase(rawValue: raw) else { return }
        editor?.changeSelectionCase(mode)
    }

    @objc private func commentLines(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let operation = LineComment(rawValue: raw) else { return }
        editor?.comment(operation)
    }

    @objc private func editBookmarkedLines(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let operation = BookmarkLines(rawValue: raw) else { return }
        editor?.editBookmarkedLines(operation)
    }

    @objc private func toggleInvisibleCharacters() { editor?.toggleInvisibleCharacters() }

    @objc private func toggleReadOnly() { editor?.toggleSourceReadOnly() }
    @objc private func insertShortDate() { editor?.insertDateTime(long: false) }
    @objc private func insertLongDate() { editor?.insertDateTime(long: true) }
    @objc private func insertCustomDate() { editor?.insertCustomDateTime() }
    @objc private func selectInsideBrackets() { editor?.selectInsideBrackets() }

    @objc private func toggleFollowFile() {
        do { try editor?.toggleFollowFile() }
        catch { showExtensionError(error) }
    }

    @objc private func convertToLF() { editor?.normalizeLineEndings(to: "\n") }
    @objc private func convertToCRLF() { editor?.normalizeLineEndings(to: "\r\n") }
    @objc private func convertToCR() { editor?.normalizeLineEndings(to: "\r") }

    @objc private func markBookmark() { editor?.toggleLineBookmark() }
    @objc private func nextBookmark() { editor?.jumpToBookmark() }
    @objc private func previousBookmark() { editor?.jumpToBookmark(backward: true) }
    @objc private func clearBookmarks() { editor?.clearBookmarks() }
    @objc private func jumpToBracket() { editor?.jumpToBracket() }
    @objc private func toggleMacro() { editor?.toggleMacroRecording() }
    @objc private func replayMacro() { editor?.replayMacro() }

    @objc private func replaySavedMacro(_ item: NSMenuItem) {
        guard let macro = (item.representedObject as? SavedEditorMacro)?.macro else { return }
        editor?.replayMacro(macro)
    }

    @objc private func repeatMacro() {
        guard let target = editor, target.canReplayMacro,
              let value = macroInput(title: "Повторить макрос", placeholder: "Число от 1 до 100",
                                     message: "Повторы идут от текущей каретки и отменяются одним действием."),
              let count = Int(value), (1...100).contains(count) else { return }
        target.replayMacro(repetitions: count)
    }

    @objc private func saveMacro() {
        guard let macro = editor?.recordedMacro,
              let name = macroInput(title: "Сохранить макрос", placeholder: "Название",
                                   message: "Записанный текст будет храниться локально вместе с макросом.") else { return }
        if SavedEditorMacro.read().contains(where: { $0.name == name }) {
            let alert = NSAlert()
            alert.messageText = "Заменить макрос «\(name)»?"
            alert.addButton(withTitle: "Отмена")
            alert.addButton(withTitle: "Заменить")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        do { try SavedEditorMacro(name: name, steps: macro.steps).store() }
        catch { showExtensionError(error) }
    }

    @objc private func removeMacro(_ item: NSMenuItem) {
        guard let macro = item.representedObject as? SavedEditorMacro else { return }
        let alert = NSAlert()
        alert.messageText = "Удалить макрос «\(macro.name)»?"
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Удалить")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try macro.remove() }
        catch { showExtensionError(error) }
    }

    private func macroInput(title: String, placeholder: String, message: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Продолжить")
        alert.addButton(withTitle: "Отмена")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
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

    @objc func openSettings() { showSettings() }
    @objc private func openAppearanceSettings() { showSettings(.appearance) }

    private func showSettings(_ page: ThemeSettings.Page? = nil) {
        if themeSettings == nil { themeSettings = ThemeSettings() }
        themeSettings?.open(page)
    }

    @objc private func reopenClosedTab() {
        (NSDocumentController.shared as? TextDocumentController)?.reopenClosedFile()
    }

    @objc private func revealFileInFinder() {
        guard let url = focusedDocument?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func activateListedTab(_ item: NSMenuItem) {
        guard let window = item.representedObject as? DocumentWindow,
              window.windowController?.document != nil else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.tabGroup?.selectedWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePrismTabs() {
        guard let window = documentWindow, !window.isPostIt, window.attachedSheet == nil, window.splitWorkspace == nil,
              !window.styleMask.contains(.fullScreen), window.level == .normal else { return }
        let enabled = window.prismTabs == nil
        UserDefaults.standard.set(enabled, forKey: "PrismSmoothTabs")
        if let group = window.prismTabs { group.disable(keeping: window) }
        else { PrismWindowTabs.enable(for: window) }
    }

    @objc private func detachCurrentTab() {
        guard let window = documentWindow else { return }
        if window.prismTabs != nil { window.detachPrismTab() }
        else { window.moveTabToNewWindow(nil) }
    }

    private func closableTabs(in position: Int) -> [NSWindow] {
        guard let window = documentWindow, window.attachedSheet == nil,
              let current = window.workspaceTabs.firstIndex(where: { $0 === window }) else { return [] }
        let tabs = window.workspaceTabs
        return tabs.enumerated().compactMap { index, candidate in
            guard index != current, position != 0 || index < current, position != 1 || index > current,
                  candidate.attachedSheet == nil, let document = candidate.windowController?.document as? TextDocument,
                  document.fileURL != nil, !document.isDocumentEdited, !document.hasUnautosavedChanges
            else { return nil }
            return candidate
        }
    }

    @objc private func closeSavedTabs(_ item: NSMenuItem) {
        let active = documentWindow
        for tab in closableTabs(in: item.tag) {
            guard let doc = tab.windowController?.document as? TextDocument,
                  doc.fileURL != nil, !doc.isDocumentEdited, !doc.hasUnautosavedChanges else { continue }
            doc.close()
        }
        active?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePostIt() { documentWindow?.togglePostIt() }
    @objc private func toggleAlwaysOnTop() { documentWindow?.toggleAlwaysOnTop() }

    @objc private func readMode() { editor?.setLayout(0) }
    @objc private func sourceMode() { editor?.setLayout(1) }
    @objc private func sideMode() { editor?.setLayout(2) }
    @objc private func bottomMode() { editor?.setLayout(3) }
    @objc private func swapPanes() { editor?.swapPanes() }
    @objc private func toggleSourceSplit() { editor?.toggleSecondEditor() }
    @objc private func toggleWorkspaceSplit() { documentWindow?.toggleWorkspaceSplit() }
    func refreshWorkspaceFocus() { updateDocumentMenus() }

    @objc func newInWorkspace(_ sender: Any?) {
        if let split = documentWindow?.splitWorkspace, split.rightHasFocus { split.newDocument() }
        else { NSDocumentController.shared.newDocument(sender) }
    }

    @objc func openInWorkspace(_ sender: Any?) {
        if let split = documentWindow?.splitWorkspace, split.rightHasFocus { split.openFiles() }
        else { NSDocumentController.shared.openDocument(sender) }
    }

    @objc func saveInWorkspace(_ sender: Any?) { focusedDocument?.save(sender) }
    @objc private func saveAsInWorkspace(_ sender: Any?) { focusedDocument?.saveAs(sender) }
    @objc private func printInWorkspace(_ sender: Any?) { focusedDocument?.printDocument(sender) }
    @objc private func toggleSourceFold() { editor?.toggleCurrentFold() }
    @objc private func foldAllSourceBlocks() { editor?.foldAllBlocks() }
    @objc private func unfoldAllSourceBlocks() { editor?.unfoldAllBlocks() }
    @objc private func foldSourceLevel(_ item: NSMenuItem) { editor?.setFoldLevel(item.tag, collapsed: true) }
    @objc private func unfoldSourceLevel(_ item: NSMenuItem) { editor?.setFoldLevel(item.tag, collapsed: false) }
    @objc private func hideSourceLines() { editor?.hideSourceLines() }
    @objc private func showHiddenSourceLines() { editor?.showHiddenSourceLines() }
    @objc private func toolbar() { editor?.toggleToolbar() }
    @objc private func lineNumbers() { editor?.toggleLineNumbers() }
    @objc private func goToLine() { editor?.showGoToLine() }
    @objc private func editLines(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let operation = LineCommand(rawValue: raw) else { return }
        editor?.editLines(operation)
    }
    @objc private func findText() {
        if let hex = (NSApp.keyWindow ?? NSApp.mainWindow)?.contentViewController as? HexEditor { hex.findBytes() }
        else { editor?.startFind() }
    }
    @objc private func findAndReplace() { editor?.showFindReplace() }
    @objc private func nextSearchFileResult() { workspaceSearch?.navigateResult(backwards: false) }
    @objc private func previousSearchFileResult() { workspaceSearch?.navigateResult(backwards: true) }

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
    @objc private func toggleRedButtonAction() {
        UserDefaults.standard.set(DocumentWindow.redButtonQuits, forKey: "RedButtonClosesTab")
    }
    @objc private func exportHTML() { editor?.exportHTML() }
    @objc private func toggleVersionRecording() { VersionHistory.shared.recordingEnabled.toggle() }
    @objc private func toggleHistoryExclusion() {
        guard let file = editor?.textDocument?.fileURL else { return }
        VersionHistory.shared.toggleExclusion(file)
    }
    @objc private func templates() { editor?.showTemplates() }
    @objc private func jsonTree() { editor?.runJSON(.tree) }
    @objc private func jsonFormat() { editor?.runJSON(.format) }
    @objc private func jsonCompact() { editor?.runJSON(.compact) }
    @objc private func jsonValidate() { editor?.runJSON(.validate) }
    @objc private func sqlComplete() { editor?.showSQLCompletions() }
    @objc private func sqlExamples() { editor?.showSQLExamples() }
    @objc private func sqlTrial() { editor?.runSQLTrial() }
    @objc private func checkBrackets() { editor?.checkBrackets() }
    @objc private func markTabForComparison() { editor?.markTabForComparison() }
    @objc private func compareDocuments() { editor?.compareOpenDocuments() }
    @objc private func highlighting() { editor?.toggleHighlighting() }
    @objc private func rulers() { editor?.toggleRulers() }
    @objc private func refresh() { editor?.refreshPreview() }
    @objc private func reloadFile() { editor?.reloadFile() }
    @objc private func zoomIn() { editor?.changeZoom(0.1) }
    @objc private func zoomOut() { editor?.changeZoom(-0.1) }
    @objc private func resetZoom() { editor?.changeZoom(0) }
}
