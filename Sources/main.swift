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
        if let contextSource, let owner = contextSource.contextCommandOwner { return owner }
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
    private var shortcutBindings: ShortcutBindings?
    private weak var contextSource: DocumentEditor?
    private let sourceMenuPreferences = SourceContextMenu()
    private var sourceMenuSettings: SourceContextMenuSettings?
    private var sourcePrintSettings: SourcePrintSettings?
    private var shortcutSettings: ShortcutSettings?
    private var shortcutHelp: ShortcutHelp?
    private var commandPalette: EditorActionPalette?
    private var workspaceSearch: WorkspaceSearchWindow?
    private var workspaceFiles: WorkspaceFilesWindow?
    private let projectStore = WorkspaceProjectStore()
    private var projectsWindow: WorkspaceProjectsWindow?
    private weak var jsonMenuItem: NSMenuItem?
    private weak var sqlMenuItem: NSMenuItem?
    private weak var closingDocument: TextDocument?
    private var checkingForUpdates = false
    private var pendingUpdate: AppUpdate.Pending?
    private var updateTimer: Timer?
    private let lastDocument = LastDocument()
    private let editorExtensions = EditorExtensionStore()
    private let classicLibraries = ClassicPluginRegistry()
    private var runningClassicPlugin = false
    private var restoringEditorSession = false
    private weak var extensionsMenu: NSMenu?
    private weak var macrosMenu: NSMenu?
    private weak var restoreSessionMenu: NSMenu?
    private weak var tabListMenu: NSMenu?
    private var documentWindow: DocumentWindow? {
        (contextSource?.window ?? NSApp.keyWindow ?? NSApp.mainWindow) as? DocumentWindow
    }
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
            command("Сравнить с диском…", #selector(compareWithDisk), ""),
            command("Открыть рабочую папку…", #selector(openWorkspaceFiles), ""),
            command("Проекты…", #selector(showWorkspaceProjects), ""),
            command("Восстановить черновики…", #selector(restoreRecoveryDrafts), ""),
            command("Сохранить набор открытых файлов…", #selector(saveEditorSession), ""),
            command("Добавить текущую вкладку к Diff", #selector(markTabForComparison), ""),
            command("Сравнить открытые файлы…", #selector(compareDocuments), "d", shift: true),
            command("Экспортировать Markdown в HTML…", #selector(exportHTML), ""),
            command("Печать…", #selector(printInWorkspace(_:)), "p"),
            command("Настройки печати исходника…", #selector(openSourcePrintSettings), ""),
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
        let colorMarks = NSMenuItem(title: "Цветные метки", action: nil, keyEquivalent: "")
        let marksMenu = NSMenu(title: colorMarks.title)
        let markSelected = NSMenuItem(title: "Отметить выделение", action: nil, keyEquivalent: "")
        let markSelectedMenu = NSMenu(title: markSelected.title)
        for color in SearchMarkColor.allCases {
            let item = command(color.title, #selector(markSelectedText(_:)), "")
            item.tag = color.rawValue
            markSelectedMenu.addItem(item)
        }
        markSelected.submenu = markSelectedMenu
        marksMenu.addItem(markSelected)
        marksMenu.addItem(command("Копировать отмеченный текст", #selector(copySearchMarks), ""))
        marksMenu.addItem(command("Следующая метка", #selector(nextSearchMark), ""))
        marksMenu.addItem(command("Предыдущая метка", #selector(previousSearchMark), ""))
        marksMenu.addItem(.separator())
        for color in SearchMarkColor.allCases {
            let entry = command("Очистить: " + color.title.lowercased(), #selector(clearSearchMarkColor(_:)), "")
            entry.tag = color.rawValue
            marksMenu.addItem(entry)
        }
        marksMenu.addItem(command("Очистить все цветные метки", #selector(clearAllSearchMarks), ""))
        colorMarks.submenu = marksMenu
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
            comments, bookmarks, colorMarks,
            command("Перейти к парной скобке", #selector(jumpToBracket), "]", shift: true, option: true),
            command("Выделить содержимое скобок", #selector(selectInsideBrackets), ""),
            command("Перейти к строке…", #selector(goToLine), "l"),
            command("Преобразовать окончания строк в LF", #selector(convertToLF), ""),
            command("Преобразовать окончания строк в CRLF", #selector(convertToCRLF), ""),
            command("Преобразовать окончания строк в CR (старые Mac)", #selector(convertToCR), ""),
            selections,
            command("Отметить начало выделения", #selector(selectBetweenPoints), "b", option: true),
            command("Отметить начало прямоугольника", #selector(selectColumnBetweenPoints), "b", shift: true, option: true),
            command("Преобразовать выделение в столбец", #selector(selectColumn), ""),
            command("Редактор столбца…", #selector(columnEditor), ""),
            cases,
            command("Найти…", #selector(findText), "f"),
            command("Найти и заменить…", #selector(findAndReplace), "f", option: true),
            command("Поиск по диапазону символов…", #selector(findInCharacterRange), ""),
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
        let sourceSymbols = NSMenu(title: "Служебные символы")
        sourceSymbols.addItem(command("Пробелы, табуляция и концы строк", #selector(toggleInvisibleCharacters), ""))
        sourceSymbols.addItem(command("Пробелы и табуляция", #selector(toggleWhitespaceMarkers), ""))
        sourceSymbols.addItem(command("Концы строк (LF, CRLF, CR)", #selector(toggleLineEndingMarkers), ""))
        sourceSymbols.addItem(command("Метки мягкого переноса", #selector(toggleSoftWrapMarkers), ""))
        let symbols = NSMenuItem(title: sourceSymbols.title, action: nil, keyEquivalent: "")
        symbols.submenu = sourceSymbols
        addMenu("Вид", [
            command("Палитра команд…", #selector(showCommandPalette), "p", shift: true),
            .separator(),
            command("Чтение", #selector(readMode), "1"),
            command("Исходник", #selector(sourceMode), "2"),
            command("Редактор и предпросмотр рядом", #selector(sideMode), "3"),
            command("Предпросмотр снизу", #selector(bottomMode), "4"),
            command("Поменять панели местами", #selector(swapPanes), "3", shift: true),
            command("Разделить рабочую область", #selector(toggleWorkspaceSplit), ""),
            command("Связать вертикальную прокрутку исходников", #selector(toggleVerticalScrollSync), ""),
            command("Связать горизонтальную прокрутку исходников", #selector(toggleHorizontalScrollSync), ""),
            command("Переносить длинные строки", #selector(toggleSourceWrap), ""),
            command("Две панели одного файла", #selector(toggleSourceSplit), ""),
            command("Показать панель инструментов", #selector(toolbar), "t", shift: true),
            .separator(),
            command("Оглавление", #selector(outline), "o", shift: true),
            command("Сводка документа…", #selector(showDocumentStatistics), ""),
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
            symbols,
            command("Направляющие отступов", #selector(toggleIndentGuides), ""),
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
        func languageItem(_ language: SourceLanguage) -> NSMenuItem {
            let item = command(language.title, #selector(chooseSourceLanguage(_:)), "")
            item.representedObject = language.rawValue
            return item
        }
        func languageGroup(_ title: String, _ languages: [SourceLanguage]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let group = NSMenu(title: title)
            languages.map(languageItem).forEach(group.addItem)
            item.submenu = group
            return item
        }
        addMenu("Язык", [
            languageItem(.automatic), languageItem(.plain), .separator(),
            languageItem(.markdown), languageItem(.json), languageItem(.sql),
            languageGroup("Разметка и конфигурация", [.html, .xml, .css, .yaml, .toml, .ini]),
            languageGroup("Программирование", [.swift, .javascript, .typescript, .python, .ruby, .shell,
                                                .kotlin, .java, .c, .cpp, .csharp, .go, .rust]),
            .separator(), command("Проверять правописание", #selector(toggleSourceSpelling), "")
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
        addMenu("Настройки", [preferences, styles,
                              command("Сочетания клавиш…", #selector(openShortcutSettings), ""),
                              command("Контекстное меню исходника…", #selector(openSourceMenuSettings), "")])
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
        let sortTabs = NSMenuItem(title: "Сортировать вкладки", action: nil, keyEquivalent: "")
        let sortTabsMenu = NSMenu(title: sortTabs.title)
        for criterion in TabSort.allCases {
            let item = NSMenuItem(title: criterion.title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: criterion.title)
            for (direction, multiplier) in [("По возрастанию", 1), ("По убыванию", -1)] {
                let action = command(direction, #selector(sortCurrentTabs(_:)), "")
                action.tag = criterion.rawValue * multiplier
                submenu.addItem(action)
            }
            item.submenu = submenu
            sortTabsMenu.addItem(item)
        }
        sortTabs.submenu = sortTabsMenu
        let windows = addMenu("Окно", [
            item("Свернуть", #selector(NSWindow.miniaturize(_:)), "m"),
            command("Развернуть или восстановить", #selector(zoomWorkspaceWindow(_:)), ""),
            fullScreen,
            .separator(),
            item("Объединить окна", #selector(NSWindow.mergeAllWindows(_:))),
            command("Вкладку в новое окно", #selector(detachCurrentTab), ""),
            command("Плавные вкладки", #selector(togglePrismTabs), ""),
            tabsItem, sortTabs,
            command("Перенести вкладку в другую группу", #selector(moveTabToOtherGroup), ""),
            closeTabs, .separator(),
            command("Поверх других окон", #selector(toggleAlwaysOnTop), ""),
            postIt
        ])
        NSApp.windowsMenu = windows
        NSApp.helpMenu = addMenu("Справка", [
            command("Горячие клавиши", #selector(showShortcuts), "/")
        ])
        NSApp.mainMenu = menu
        shortcutBindings = ShortcutBindings(menu: menu)
        updateDocumentMenus()
        NotificationCenter.default.addObserver(self, selector: #selector(rememberMainDocument(_:)),
                                               name: NSWindow.didBecomeMainNotification, object: nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemePalette.applyAppearance()
        VersionHistory.shared.purge()
        DraftRecovery.shared.collectExpired()
        historyCleanup = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in
            VersionHistory.shared.purge()
            DraftRecovery.shared.collectExpired()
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
        for case let document as TextDocument in NSDocumentController.shared.documents { document.flushRecoveryDraft() }
        DraftRecovery.shared.flush()
        if let url = closingDocument?.fileURL { lastDocument.remember(url) }
        do {
            try pendingUpdate?.scheduleAfterQuit()
        } catch {
            NSLog("Could not start the Prism update installer: %@", error.localizedDescription)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(openSourcePrintSettings) { return true }
        if [#selector(openShortcutSettings), #selector(openSourceMenuSettings)].contains(item.action) {
            return shortcutBindings != nil
        }
        if item.action == #selector(showCommandPalette) {
            return documentWindow != nil && documentWindow?.attachedSheet == nil
        }
        if item.action == #selector(markSelectedText(_:)) { return editor?.hasSourceSelection == true }
        if [#selector(nextSearchMark), #selector(previousSearchMark), #selector(copySearchMarks),
            #selector(clearAllSearchMarks), #selector(clearSearchMarkColor(_:))].contains(item.action) {
            return editor?.hasSearchMarks == true
        }
        if item.action == #selector(selectBetweenPoints) {
            item.title = editor?.isSelectionAnchorSet(column: false) == true
                ? "Отметить конец выделения" : "Отметить начало выделения"
        }
        if item.action == #selector(selectColumnBetweenPoints) {
            item.title = editor?.isSelectionAnchorSet(column: true) == true
                ? "Отметить конец прямоугольника" : "Отметить начало прямоугольника"
        }
        if [#selector(openHex), #selector(openNotepadPluginCatalog), #selector(openClassicPluginCatalog),
            #selector(inspectClassicPlugin), #selector(showClassicPluginCompatibility),
            #selector(addClassicLibrary), #selector(removeClassicLibrary(_:)), #selector(inspectListedClassicLibrary(_:))].contains(item.action) {
            return true
        }
        if item.action == #selector(findText), (NSApp.keyWindow ?? NSApp.mainWindow) is HexWindow { return true }
        if [#selector(runClassicPlugin), #selector(runListedClassicLibrary(_:))].contains(item.action) {
            return !runningClassicPlugin && editor?.isSourceEditable == true && documentWindow?.attachedSheet == nil
        }
        if [#selector(newInWorkspace(_:)), #selector(openInWorkspace(_:))].contains(item.action) { return true }
        if [#selector(saveInWorkspace(_:)), #selector(saveAsInWorkspace(_:)), #selector(printInWorkspace(_:))].contains(item.action) {
            return focusedDocument != nil && (documentWindow?.splitWorkspace?.rightHasFocus != true || editor != nil)
        }
        if item.action == #selector(toggleVerticalScrollSync) || item.action == #selector(toggleHorizontalScrollSync) {
            let vertical = item.action == #selector(toggleVerticalScrollSync)
            guard let workspace = documentWindow?.splitWorkspace else { item.state = .off; return false }
            item.state = (vertical ? workspace.syncVertical : workspace.syncHorizontal) ? .on : .off
            return workspace.canSyncScroll(vertical: vertical)
        }
        if item.action == #selector(toggleSourceWrap) {
            item.state = editor?.wrapsSourceLines == true ? .on : .off
            return editor?.workspaceSource != nil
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
        if item.action == #selector(sortCurrentTabs(_:)) {
            guard let host = documentWindow, host.attachedSheet == nil, let tabs = host.prismTabs else { return false }
            if let split = host.splitWorkspace, split.rightHasFocus { return split.rightWindows.count > 1 }
            return tabs.windows.count > 1
        }
        if item.action == #selector(moveTabToOtherGroup) {
            guard let host = documentWindow, let split = host.splitWorkspace else { return false }
            item.title = split.rightHasFocus ? "Перенести вкладку в левую группу" : "Перенести вкладку в правую группу"
            return split.canMoveTab(host.focusedDocumentWindow)
        }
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
        if let action = item.action, let group = sourceDecoration(for: action) {
            guard let editor else { return false }
            let enabled = editor.sourceDecorations.intersection(group)
            item.state = enabled.isEmpty ? .off : enabled == group ? .on : .mixed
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
        if item.action == #selector(openWorkspaceFiles) || item.action == #selector(showWorkspaceProjects) { return true }
        if item.action == #selector(restoreRecoveryDrafts) { return documentWindow?.attachedSheet == nil }
        if item.action == #selector(restoreEditorSession(_:)) { return true }
        if [#selector(reloadFile), #selector(compareWithDisk)].contains(item.action) {
            return editor?.hasFileOnDisk == true
        }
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
        if item.action == #selector(chooseSourceLanguage(_:)) {
            guard let editor, let value = item.representedObject as? String else { return false }
            item.state = editor.sourceLanguage.rawValue == value ? .on : .off
            return true
        }
        if item.action == #selector(toggleSourceSpelling) {
            guard let editor else { return false }
            item.state = editor.sourceSpellChecking ? .on : .off
            return true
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
        add("Запустить плагин Classic для macOS…", #selector(runClassicPlugin), to: menu)
        let local = NSMenu(title: "Мои библиотеки Classic")
        add("Добавить библиотеку в список…", #selector(addClassicLibrary), to: local)
        let libraries = classicLibraries.libraries()
        if !libraries.isEmpty { local.addItem(.separator()) }
        for library in libraries {
            let entry = NSMenuItem(title: library.lastPathComponent, action: nil, keyEquivalent: "")
            entry.toolTip = library.path
            let commands = NSMenu(title: entry.title)
            add("Запустить…", #selector(runListedClassicLibrary(_:)), value: library, to: commands)
            add("Проверить без запуска", #selector(inspectListedClassicLibrary(_:)), value: library, to: commands)
            commands.addItem(.separator())
            add("Убрать из списка", #selector(removeClassicLibrary(_:)), value: library, to: commands)
            entry.submenu = commands
            local.addItem(entry)
        }
        let libraryMenu = NSMenuItem(title: local.title, action: nil, keyEquivalent: "")
        libraryMenu.submenu = local
        menu.addItem(libraryMenu)
        add("Проверить библиотеку без запуска…", #selector(inspectClassicPlugin), to: menu)
        menu.addItem(.separator())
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
        menu.addItem(.separator())
        add("Совместимость плагинов…", #selector(showClassicPluginCompatibility), to: menu)
        let catalogs = NSMenu(title: "Каталоги плагинов")
        add("Nextpad++ для macOS", #selector(openClassicPluginCatalog), to: catalogs)
        add("Notepad++ для Windows", #selector(openNotepadPluginCatalog), to: catalogs)
        let catalogMenu = NSMenuItem(title: catalogs.title, action: nil, keyEquivalent: "")
        catalogMenu.submenu = catalogs
        menu.addItem(catalogMenu)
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

    private func showPluginInformation(_ alert: NSAlert) {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { _ in }
        } else {
            alert.runModal()
        }
    }

    private func chooseLocalClassicBinary(_ message: String, librariesOnly: Bool,
                                          completion: @escaping (URL) -> Void) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        if librariesOnly { picker.allowedContentTypes = [.init(filenameExtension: "dylib") ?? .data] }
        picker.message = message
        let finished: (NSApplication.ModalResponse) -> Void = { result in
            guard result == .OK, let url = picker.url?.standardizedFileURL else { return }
            DispatchQueue.main.async { completion(url) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil {
            picker.beginSheetModal(for: window, completionHandler: finished)
        } else {
            picker.begin(completionHandler: finished)
        }
    }

    @objc private func inspectClassicPlugin() {
        chooseLocalClassicBinary("Prism прочитает только заголовок. Код библиотеки не будет выполнен.",
                                 librariesOnly: false) { [weak self] url in self?.showClassicInspection(of: url) }
    }

    @objc private func inspectListedClassicLibrary(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        showClassicInspection(of: url)
    }

    private func showClassicInspection(of url: URL) {
        Task { @MainActor in
            let alert = NSAlert()
            do {
                let report = try await Task.detached(priority: .userInitiated) { try ClassicPluginBinary.inspect(url) }.value
                alert.messageText = url.lastPathComponent
                let extensionNote = url.pathExtension.lowercased() == "dylib" ? "" : " Для запуска Prism принимает файлы .dylib."
                alert.informativeText = report.description + extensionNote
            } catch {
                alert.messageText = "Формат плагина не подходит"
                alert.informativeText = error.localizedDescription
            }
            showPluginInformation(alert)
        }
    }

    @objc private func addClassicLibrary() {
        chooseLocalClassicBinary("Prism сохранит только ссылку на локальную библиотеку. Она не будет загружена.",
                                 librariesOnly: true) { [weak self] url in
            guard let self else { return }
            do {
                let added = try self.classicLibraries.add(url)
                let alert = NSAlert()
                alert.messageText = added ? "Ссылка добавлена" : "Библиотека уже в списке"
                alert.informativeText = "Найдёте её в «Плагины → Мои библиотеки Classic». Библиотека не запускалась."
                self.showPluginInformation(alert)
            } catch { self.showPluginInformation(NSAlert(error: error)) }
        }
    }

    @objc private func removeClassicLibrary(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        classicLibraries.remove(url)
    }

    @objc private func showClassicPluginCompatibility() {
        let alert = NSAlert()
        alert.messageText = "Какие плагины поддерживает Prism"
        alert.informativeText = """
            • Расширения Prism: декларативные .prismplugin.
            • Notepad++ Classic для macOS: экспериментальный запуск отдельных текстовых команд из .dylib. Проверены URL Encode/Decode, Reverse Lines (Document и Selection), форматирование и сжатие JSON в JsonTools. Другие команды и панели не поддерживаются.
            • Официальные плагины Notepad++ для Windows: .dll не поддерживаются.

            Каталог не является списком совместимости. Проверка заголовка не запускает код и не проверяет подпись или ABI. Запуск требует отдельного доверия. Prism ограничивает доступ плагина к файлам и сети.
            """
        showPluginInformation(alert)
    }

    @objc private func runClassicPlugin() {
        guard !runningClassicPlugin, let editor, let window = documentWindow, window.attachedSheet == nil else { return }
        chooseLocalClassicBinary("Выберите доверенную библиотеку Notepad++ Classic для macOS.",
                                 librariesOnly: true) { [weak self, weak editor, weak window] url in
            guard let editor, let window else { return }
            self?.requestClassicPluginRun(url, editor: editor, window: window)
        }
    }

    @objc private func runListedClassicLibrary(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL, let editor, let window = documentWindow else { return }
        requestClassicPluginRun(url, editor: editor, window: window)
    }

    private func requestClassicPluginRun(_ url: URL, editor: EditorController, window: NSWindow) {
        guard !runningClassicPlugin, window.attachedSheet == nil else { return }
        let snapshot: ClassicPlugin.Snapshot
        do { snapshot = try editor.classicPluginSnapshot() }
        catch { showPluginInformation(NSAlert(error: error)); return }
        runningClassicPlugin = true
        Task { @MainActor [weak self, weak editor, weak window] in
            guard let self else { return }
            defer { self.runningClassicPlugin = false }
            do {
                let checked = try await Task.detached(priority: .userInitiated) { try ClassicPluginBinary.inspect(url) }.value
                guard let editor, let window, window.isVisible, window.attachedSheet == nil else { return }
                let trust = NSAlert()
                trust.alertStyle = .warning
                trust.messageText = "Разрешить запуск «\(url.lastPathComponent)»?"
                trust.informativeText = "Prism загрузит библиотеку, чтобы показать команды. До выбора команды текст не передаётся. Библиотека работает в отдельном процессе без доступа к сети и вашим файлам вне временной папки."
                trust.addButton(withTitle: "Отмена")
                trust.addButton(withTitle: "Разрешить")
                let decision = await trust.beginSheetModal(for: window)
                guard decision == .alertSecondButtonReturn, window.isVisible else { return }
                let plugin = ClassicPlugin(library: url, approvedBinary: checked.identity)
                try await self.chooseClassicCommand(in: plugin, snapshot: snapshot, editor: editor, window: window)
            } catch {
                guard let window, window.isVisible else { return }
                if window.attachedSheet == nil { NSAlert(error: error).beginSheetModal(for: window) { _ in } }
                else { self.showPluginInformation(NSAlert(error: error)) }
            }
        }
    }

    @MainActor private func chooseClassicCommand(in plugin: ClassicPlugin, snapshot: ClassicPlugin.Snapshot,
                                                editor: EditorController, window: NSWindow) async throws {
        let commands = try await Task.detached(priority: .userInitiated) { try plugin.commands() }.value
        guard window.isVisible, window.attachedSheet == nil else { return }
        try editor.validateClassicPluginSnapshot(snapshot)
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 365, height: 27))
        picker.addItems(withTitles: commands.map { snapshot.actionTitle(for: $0) })
        let alert = NSAlert()
        alert.messageText = "Действие плагина «\(plugin.library.deletingPathExtension().lastPathComponent)»"
        alert.accessoryView = picker
        alert.addButton(withTitle: "Выполнить")
        alert.addButton(withTitle: "Отмена")
        let response = await alert.beginSheetModal(for: window)
        guard response == .alertFirstButtonReturn, commands.indices.contains(picker.indexOfSelectedItem) else { return }
        let command = commands[picker.indexOfSelectedItem]
        let target = snapshot.target(for: command)
        try editor.validateClassicPluginSnapshot(target)
        let result = try await Task.detached(priority: .userInitiated) { try plugin.apply(command, to: target.input) }.value
        guard window.isVisible, window.windowController?.document != nil else { return }
        try editor.applyClassicPlugin(result, to: target)
    }

    @objc private func openNotepadPluginCatalog() {
        NSWorkspace.shared.open(URL(string: "https://github.com/notepad-plus-plus/nppPluginList")!)
    }

    @objc private func openClassicPluginCatalog() {
        NSWorkspace.shared.open(URL(string: "https://github.com/nextpad-plus-plus/nppPluginList/blob/main/pl.macos-arm64.json")!)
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

    @objc private func showWorkspaceProjects() {
        if projectsWindow == nil {
            projectsWindow = WorkspaceProjectsWindow(store: projectStore) { [weak self] id in
                self?.showWorkspaceSearch(project: id)
            }
            projectStore.didChange = { [weak self] in
                guard let self else { return }
                self.workspaceSearch?.setProjects(self.projectStore.projects)
            }
        }
        projectsWindow?.showWindow(nil)
        projectsWindow?.window?.makeKeyAndOrderFront(nil)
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

    @objc private func restoreRecoveryDrafts() {
        let documents = NSDocumentController.shared
        let live = Set(documents.documents.compactMap { ($0 as? TextDocument)?.recoveryDraftID })
        let drafts = DraftRecovery.shared.list().filter { !live.contains($0.id) }
        let alert = NSAlert()
        alert.messageText = drafts.isEmpty ? "Нет черновиков для восстановления" : "Восстановить черновики"
        if drafts.isEmpty {
            alert.informativeText = DraftRecovery.enabled
                ? "Копии уже открытых вкладок не показываются в списке."
                : "Новые копии можно включить в «Настройки → История версий»."
            alert.runModal()
            return
        }
        alert.informativeText = "Prism откроет новые несохранённые вкладки. Исходные и уже открытые файлы не изменятся."
        alert.addButton(withTitle: "Восстановить")
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Удалить копию…")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        picker.addItem(withTitle: "Все доступные черновики (\(drafts.count))")
        for (index, draft) in drafts.enumerated() {
            let when = draft.updated.formatted(.dateTime.day().month().hour().minute().second())
            picker.addItem(withTitle: "\(index + 1) · \(draft.title) · \(when)")
        }
        picker.setAccessibilityLabel("Черновики для восстановления")
        alert.accessoryView = picker
        let action = alert.runModal()
        let selection = picker.indexOfSelectedItem
        let chosen = selection == 0 ? drafts : drafts.indices.contains(selection - 1) ? [drafts[selection - 1]] : []
        guard !chosen.isEmpty else { return }
        if action == .alertFirstButtonReturn {
            for draft in chosen {
                let recovered = TextDocument.recover(draft)
                documents.addDocument(recovered)
                recovered.makeWindowControllers()
                recovered.showWindows()
            }
        } else if action == .alertThirdButtonReturn {
            let confirm = NSAlert()
            confirm.messageText = "Удалить копии черновиков: \(chosen.count)?"
            confirm.informativeText = "Это удалит только резервные копии Prism."
            confirm.addButton(withTitle: "Отмена")
            confirm.addButton(withTitle: "Удалить")
            if confirm.runModal() == .alertSecondButtonReturn {
                let removed = DraftRecovery.shared.remove(chosen.map(\.id))
                if removed != chosen.count {
                    let failure = NSAlert()
                    failure.messageText = "Не все копии удалось удалить"
                    failure.informativeText = "Удалено: \(removed) из \(chosen.count)."
                    failure.runModal()
                }
            }
        }
    }

    @objc private func saveEditorSession() {
        guard let window = documentWindow else { NSSound.beep(); return }
        let snapshot = EditorSession.capture(name: "", from: window)
        guard !snapshot.tabs.isEmpty else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "Сохранить набор открытых файлов"
        alert.informativeText = "Сохранятся вкладки текущего окна, их раскладка и позиции исходников. Текст и вкладки без имени в набор не входят."
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Отмена")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Название набора"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try EditorSession(name: name, tabs: snapshot.tabs, selectedPath: snapshot.selectedPath,
                              split: snapshot.split).store()
        } catch { showExtensionError(error) }
    }

    @objc private func restoreEditorSession(_ item: NSMenuItem) {
        guard let session = item.representedObject as? EditorSession, !restoringEditorSession else { return }
        restoringEditorSession = true
        session.restore(using: NSDocumentController.shared) { [weak self] unavailable, alreadyOpen in
            self?.restoringEditorSession = false
            guard unavailable > 0 || alreadyOpen > 0 else { return }
            let alert = NSAlert()
            alert.messageText = "Набор восстановлен не полностью"
            var details: [String] = []
            if unavailable > 0 { details.append("Недоступно файлов: \(unavailable).") }
            if alreadyOpen > 0 {
                details.append("Уже открыто файлов: \(alreadyOpen). Вкладки и их позиции не изменены.")
            }
            alert.informativeText = details.joined(separator: " ")
            alert.runModal()
        }
    }

    @objc private func selectNextOccurrence() { editor?.selectNextOccurrence() }
    @objc private func selectOccurrences(_ item: NSMenuItem) {
        editor?.selectOccurrences(all: item.tag & 4 != 0, matchCase: item.tag & 1 != 0, wholeWord: item.tag & 2 != 0)
    }
    @objc private func skipOccurrence() { editor?.selectOccurrences(all: false, matchCase: true, wholeWord: false, skip: true) }
    @objc private func undoOccurrence() { editor?.undoOccurrenceSelection() }
    @objc private func selectColumn() { editor?.selectColumn() }
    @objc private func selectBetweenPoints() { editor?.selectBetweenPoints(column: false) }
    @objc private func selectColumnBetweenPoints() { editor?.selectBetweenPoints(column: true) }
    @objc private func showDocumentStatistics() { editor?.showDocumentStatistics() }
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

    private func sourceDecoration(for action: Selector) -> SourceDecorations? {
        switch action {
        case #selector(toggleInvisibleCharacters): .invisible
        case #selector(toggleWhitespaceMarkers): .whitespace
        case #selector(toggleLineEndingMarkers): .endings
        case #selector(toggleIndentGuides): .guides
        case #selector(toggleSoftWrapMarkers): .softWraps
        default: nil
        }
    }

    @objc private func toggleInvisibleCharacters() { editor?.toggleSourceDecoration(.invisible) }
    @objc private func toggleWhitespaceMarkers() { editor?.toggleSourceDecoration(.whitespace) }
    @objc private func toggleLineEndingMarkers() { editor?.toggleSourceDecoration(.endings) }
    @objc private func toggleIndentGuides() { editor?.toggleSourceDecoration(.guides) }
    @objc private func toggleSoftWrapMarkers() { editor?.toggleSourceDecoration(.softWraps) }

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


    private func withSourceContext<T>(_ source: DocumentEditor, _ perform: () -> T) -> T? {
        guard let owner = source.contextCommandOwner,
              let host = source.window as? DocumentWindow, host.attachedSheet == nil,
              source.isDescendant(of: owner.view) else { return nil }
        let previous = contextSource
        contextSource = source
        defer { contextSource = previous }
        return owner.inSourceContext(source, perform)
    }

    func sourceContextMenu(_ native: NSMenu?, for source: DocumentEditor) -> NSMenu? {
        guard let shortcutBindings else { return native }
        return withSourceContext(source) {
            sourceMenuPreferences.appending(to: native, entries: shortcutBindings.entries, source: source) {
                CommandPalette.availableTarget(for: $0) != nil
            }
        } ?? native
    }

    func runContextCommand(_ original: NSMenuItem, from source: DocumentEditor) {
        guard let shortcutBindings,
              sourceMenuPreferences.ordered(in: shortcutBindings.entries).contains(where: { $0.item === original }) else { return }
        _ = withSourceContext(source) {
            guard let action = original.action, let target = CommandPalette.availableTarget(for: original) else { return }
            _ = source.window?.makeFirstResponder(source)
            NSApp.sendAction(action, to: target, from: original)
        }
    }

    @objc private func openSourcePrintSettings() {
        if sourcePrintSettings == nil { sourcePrintSettings = SourcePrintSettings() }
        sourcePrintSettings?.showWindow(nil)
        sourcePrintSettings?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openSourceMenuSettings() {
        guard let shortcutBindings else { return }
        if sourceMenuSettings == nil {
            sourceMenuSettings = SourceContextMenuSettings(model: sourceMenuPreferences, entries: shortcutBindings.entries)
        }
        sourceMenuSettings?.showWindow(nil)
        sourceMenuSettings?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openShortcutSettings() {
        guard let shortcutBindings else { return }
        if shortcutSettings == nil {
            shortcutSettings = ShortcutSettings(bindings: shortcutBindings) { [weak self] in
                if let menu = NSApp.mainMenu { self?.shortcutHelp?.refresh(menu: menu) }
                self?.sourceMenuSettings?.refreshShortcuts()
            }
        }
        shortcutSettings?.showWindow(nil)
        shortcutSettings?.window?.makeKeyAndOrderFront(nil)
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

    @objc private func sortCurrentTabs(_ item: NSMenuItem) {
        guard let host = documentWindow, host.attachedSheet == nil,
              let order = TabSort(rawValue: abs(item.tag)) else { return }
        if let split = host.splitWorkspace, split.rightHasFocus {
            split.sortRight(by: order, ascending: item.tag > 0)
        } else {
            host.prismTabs?.sort(by: order, ascending: item.tag > 0)
        }
    }

    @objc private func moveTabToOtherGroup() {
        guard let host = documentWindow else { return }
        host.splitWorkspace?.moveTab(host.focusedDocumentWindow)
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
        guard let window = documentWindow, window.attachedSheet == nil else { return [] }
        if let split = window.splitWorkspace, split.rightHasFocus {
            guard let selected = split.selectedRight else { return [] }
            return Self.closableSavedTabs(in: split.rightWindows, relativeTo: selected, position: position)
        }
        return Self.closableSavedTabs(in: window.workspaceTabs, relativeTo: window, position: position)
    }

    static func closableSavedTabs(in tabs: [NSWindow], relativeTo active: NSWindow, position: Int) -> [NSWindow] {
        guard let current = tabs.firstIndex(where: { $0 === active }) else { return [] }
        return tabs.enumerated().compactMap { index, candidate in
            guard index != current, position != 0 || index < current, position != 1 || index > current,
                  canCloseSavedTab(candidate) else { return nil }
            return candidate
        }
    }

    private static func canCloseSavedTab(_ window: NSWindow) -> Bool {
        guard (window as? DocumentWindow)?.protectsFromBulkClose != true, window.attachedSheet == nil,
              let doc = window.windowController?.document as? TextDocument else { return false }
        return doc.fileURL != nil && !doc.isDocumentEdited && !doc.hasUnautosavedChanges
    }

    @objc private func closeSavedTabs(_ item: NSMenuItem) {
        let active = documentWindow?.focusedDocumentWindow
        for tab in closableTabs(in: item.tag) where Self.canCloseSavedTab(tab) {
            (tab.windowController?.document as? TextDocument)?.close()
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
    @objc private func showCommandPalette() {
        guard let host = documentWindow, host.attachedSheet == nil, let menu = NSApp.mainMenu else { return }
        for dynamicMenu in [macrosMenu, extensionsMenu, restoreSessionMenu, tabListMenu].compactMap({ $0 }) {
            menuNeedsUpdate(dynamicMenu)
        }
        let entries = CommandPalette.entries(in: menu, excluding: #selector(showCommandPalette))
        let palette = EditorActionPalette(title: "Палитра команд", prompt: "Команда или раздел меню",
                                          button: "Выполнить", choices: entries.map(\.label), width: 610)
        guard let sheet = palette.window else { return }
        commandPalette = palette
        host.beginSheet(sheet) { [weak self, weak host] _ in
            guard let self else { return }
            let chosen = self.commandPalette?.chosen
            self.commandPalette = nil
            guard let chosen else { return }
            let item = entries[chosen].item
            DispatchQueue.main.async { [weak self, weak host] in
                guard let host, self?.documentWindow === host, host.attachedSheet == nil,
                      let action = item.action, let target = CommandPalette.availableTarget(for: item) else { return }
                NSApp.sendAction(action, to: target, from: item)
            }
        }
    }

    @objc private func toggleSourceWrap() { editor?.toggleSourceWrap() }
    @objc private func toggleVerticalScrollSync() { documentWindow?.splitWorkspace?.toggleScrollSync(vertical: true) }
    @objc private func toggleHorizontalScrollSync() { documentWindow?.splitWorkspace?.toggleScrollSync(vertical: false) }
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
    @objc private func findInCharacterRange() { editor?.showCharacterRangeSearch() }
    @objc private func nextSearchMark() { editor?.navigateSearchMarks(backwards: false) }
    @objc private func previousSearchMark() { editor?.navigateSearchMarks(backwards: true) }
    @objc private func clearAllSearchMarks() { editor?.clearSearchMarks() }
    @objc private func copySearchMarks() { editor?.copySearchMarks() }
    @objc private func markSelectedText(_ item: NSMenuItem) {
        if let color = SearchMarkColor(rawValue: item.tag) { editor?.markSelectedText(color) }
    }
    @objc private func clearSearchMarkColor(_ item: NSMenuItem) {
        if let color = SearchMarkColor(rawValue: item.tag) { editor?.clearSearchMarks(color) }
    }
    @objc private func nextSearchFileResult() { workspaceSearch?.navigateResult(backwards: false) }
    @objc private func previousSearchFileResult() { workspaceSearch?.navigateResult(backwards: true) }

    @objc private func findInFiles() { showWorkspaceSearch() }

    private func showWorkspaceSearch(project: UUID? = nil) {
        if workspaceSearch == nil { workspaceSearch = WorkspaceSearchWindow(initialQuery: editor?.search.stringValue ?? "") }
        workspaceSearch?.setProjects(projectStore.projects, selecting: project)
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
    @objc private func chooseSourceLanguage(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let language = SourceLanguage(rawValue: value) else { return }
        editor?.setSourceLanguage(language)
    }

    @objc private func toggleSourceSpelling() {
        guard let editor else { return }
        editor.setSourceSpellChecking(!editor.sourceSpellChecking)
    }

    @objc private func highlighting() { editor?.toggleHighlighting() }
    @objc private func rulers() { editor?.toggleRulers() }
    @objc private func refresh() { editor?.refreshPreview() }
    @objc private func reloadFile() { editor?.reloadFile() }
    @objc private func compareWithDisk() { editor?.compareWithDisk() }
    @objc private func zoomIn() { editor?.changeZoom(0.1) }
    @objc private func zoomOut() { editor?.changeZoom(-0.1) }
    @objc private func resetZoom() { editor?.changeZoom(0) }
}
