import Foundation
import JavaScriptCore

private final class EditorToolsCheckDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
}

func runEditorToolsCheck() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = EditorToolsCheckDelegate()
    app.delegate = delegate
    let documents = TextDocumentController()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RW-EditorTools-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let keys = ["MarkdownLayout", LastDocument.preferenceKey]
    let defaults = UserDefaults.standard
    let original = keys.map { defaults.object(forKey: $0) }
    defaults.set(2, forKey: "MarkdownLayout")

    func finish(_ failure: String? = nil) -> Never {
        try? FileManager.default.removeItem(at: folder)
        for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
        if let failure {
            FileHandle.standardError.write(Data((failure + "\n").utf8))
            exit(EXIT_FAILURE)
        }
        print("Markdown templates, open-file comparison, large JSON tree, and JSON-RPC formatting and undo passed.")
        exit(EXIT_SUCCESS)
    }

    func open(_ name: String, _ text: String) throws -> TextDocument {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let type = try documents.typeForContents(of: url)
        let document = try documents.makeDocument(withContentsOf: url, ofType: type) as! TextDocument
        documents.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        return document
    }

    func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    func checkDiskReload() throws {
        let document = try open("Reload.txt", "Original")
        guard let url = document.fileURL,
              let controller = document.windowControllers.first?.window?.contentViewController,
              let editor = views(DocumentEditor.self, in: controller.view).first else {
            finish("Could not open a native text editor for the disk reload check")
        }
        try "Updated".write(to: url, atomically: true, encoding: .utf8)
        document.checkForDiskChanges()
        guard editor.string == "Updated", !document.isDocumentEdited else {
            finish("The native editor did not show the external replacement")
        }
        try "Updated".write(to: url, atomically: true, encoding: .utf8)
        document.checkForDiskChanges()
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) {
            editor.insertText("!", replacementRange: NSRange(location: 7, length: 0))
            document.autosave(withImplicitCancellability: false) { error in
                guard error == nil, (try? String(contentsOf: url, encoding: .utf8)) == "Updated!" else {
                    finish("Autosave after reload failed: \(String(describing: error))")
                }
                document.close()
                do { try checkFindReplace() } catch { finish(error.localizedDescription) }
            }
        }
    }

    func checkFindReplace() throws {
        let document = try open("FindReplace.txt", "Updated!")
        guard let parent = document.windowControllers.first?.window,
              let controller = parent.contentViewController as? EditorController,
              let editor = views(DocumentEditor.self, in: controller.view).first else {
            finish("Missing editor window for find and replace")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) {
            controller.showFindReplace()
            guard let sheet = parent.attachedSheet, let content = sheet.contentView,
                  let find = views(NSTextField.self, in: content).first(where: { $0.accessibilityLabel() == "Найти" }),
                  let replace = views(NSTextField.self, in: content).first(where: { $0.accessibilityLabel() == "Заменить на" }),
                  let regex = views(NSButton.self, in: content).first(where: { $0.title == "Регулярное выражение" }),
                  let all = views(NSButton.self, in: content).first(where: { $0.title == "Заменить всё" }) else {
                finish("Missing find and replace controls")
            }
            find.stringValue = "(Updated)!"
            replace.stringValue = "$1?"
            regex.state = .on
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) {
                all.performClick(nil)
                guard editor.string == "Updated?", document.text == "Updated?" else {
                    finish("Replacing all must update the editor and document")
                }
                parent.endSheet(sheet)
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) {
                    editor.undoManager?.undo()
                    guard editor.string == "Updated!", document.text == "Updated!" else {
                        finish("One undo must restore the source before mass replacement (got \(editor.string))")
                    }
                    do { try checkWorkspaceSearch() } catch { finish(error.localizedDescription) }
                }
            }
        }
    }

    func checkWorkspaceSearch() throws {
        let first = try open("Workspace-First.md", "workspace-check-11")
        let second = try open("Workspace-Second.md", "workspace-check-12")
        _ = try open("Workspace-Skipped.txt", "workspace-check-13")
        first.replaceText(with: "workspace-check-14")
        let panel = WorkspaceSearchWindow(initialQuery: "workspace-check-")
        panel.showWindow(nil)
        guard let window = panel.window, let content = window.contentView,
              let filter = views(NSTextField.self, in: content).first(where: {
                  $0.accessibilityLabel() == "Расширения, например md, txt, json"
              }),
              let replacement = views(NSTextField.self, in: content).first(where: { $0.accessibilityLabel() == "Заменить на" }),
              let preview = views(NSButton.self, in: content).first(where: { $0.title == "Предпросмотр замены" }),
              let apply = views(NSButton.self, in: content).first(where: { $0.title == "Применить замены…" }),
              let list = views(NSTableView.self, in: content).first else {
            finish("Missing workspace search controls")
        }
        filter.stringValue = ".md"
        replacement.stringValue = "preview-check-"
        preview.performClick(nil)
        func checkPreview(_ remaining: Int) {
            guard apply.isEnabled else {
                guard remaining > 0 else { finish("Workspace replacement preview did not become available") }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { checkPreview(remaining - 1) }
                return
            }
            guard list.numberOfRows == 2,
                  views(NSTextView.self, in: content).contains(where: { $0.string.hasPrefix("preview-check-") }),
                  first.text == "workspace-check-14", second.text == "workspace-check-12" else {
                finish("Workspace replacement must show the filtered results without changing the open buffers")
            }
            apply.performClick(nil)
            guard let confirmation = window.attachedSheet?.contentView,
                  let button = views(NSButton.self, in: confirmation).first(where: { $0.title == "Применить" }) else {
                finish("Replacing across files must require confirmation")
            }
            button.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
                withExtendedLifetime(panel) {
                    guard first.text == "preview-check-14", second.text == "preview-check-12" else {
                        finish("Workspace replacement must preserve and update the live tab buffers")
                    }
                    finish()
                }
            }
        }
        checkPreview(30)
    }

    func checkJSONTools() throws {
        let input = #"{"jsonrpc":"2.0","id":9007199254740993123,"params":[1,2],"method":"demo.echo"}"#
        let rpc = try open("Request.jsonrpc", input)
        guard rpc.isJSONRPC, rpc.fileType == "local.readwrite.jsonrpc",
              let parent = rpc.windowControllers.first?.window,
              let controller = parent.contentViewController as? EditorController,
              let editor = views(DocumentEditor.self, in: controller.view).first else {
            finish("JSON-RPC should open in a native text document")
        }
        let key = (input as NSString).range(of: "\"jsonrpc\"").location
        let value = (input as NSString).range(of: "\"2.0\"").location
        let manager = editor.layoutManager
        let keyColor = manager?.temporaryAttribute(.foregroundColor, atCharacterIndex: key, effectiveRange: nil) as? NSColor
        let valueColor = manager?.temporaryAttribute(.foregroundColor, atCharacterIndex: value, effectiveRange: nil) as? NSColor
        guard let keyColor, let valueColor, keyColor != valueColor,
              EditorController.JSONCommand.allCases.allSatisfy({ command in
                  views(NSButton.self, in: controller.view).contains {
                      $0.accessibilityLabel() == command.title && $0.imagePosition == .imageOnly
                          && $0.image?.isValid == true && $0.toolTip?.contains(command.title) == true
                  }
              }) else {
            finish("JSON-RPC must show visible JSON actions and distinct key and string colors")
        }
        controller.setLayout(2)
        guard controller.layout == 1, let window = parent as? DocumentWindow else {
            finish("JSON-RPC must keep its source editor when a Markdown layout is requested")
        }
        let items = window.toolbar?.items ?? []
        guard let modes = items.first(where: { $0.label == "Режим просмотра" })?.view as? NSSegmentedControl,
              modes.selectedSegment == 1, (0..<modes.segmentCount).allSatisfy({
                  modes.isEnabled(forSegment: $0) == ($0 == 1)
              }),
              (items.first(where: { $0.label == "Оглавление" })?.view as? NSButton)?.isEnabled == false,
              (items.first(where: { $0.label == "Линейки" })?.view as? NSButton)?.isEnabled == false,
              (items.first(where: { $0.label == "Разделить рабочую область" })?.view as? NSButton)?.isEnabled == true else {
            finish("JSON-RPC must retain the toolbar slots, with only source mode and non-Markdown actions enabled")
        }
        guard let treeButton = views(NSButton.self, in: controller.view).first(where: {
            $0.accessibilityLabel() == "Дерево объектов"
        }) else { finish("Missing JSON tree icon") }
        treeButton.performClick(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
            guard parent.attachedSheet == nil, let split = views(NSSplitView.self, in: controller.view).first,
                  split.isVertical, split.arrangedSubviews.count == 2,
                  let pane = split.arrangedSubviews.first as? JSONTree,
                  let outline = views(NSOutlineView.self, in: pane).first, outline.numberOfRows == 5,
                  let go = views(NSButton.self, in: pane).first(where: { $0.accessibilityLabel() == "К исходнику" }) else {
                finish("JSON-RPC tree should be a pane beside the editable source")
            }
            controller.view.layoutSubtreeIfNeeded()
            let width = pane.frame.width
            let remaining = split.bounds.width - split.dividerThickness - width
            let target = remaining > 170 ? width + 45 : width - 45
            split.setPosition(target, ofDividerAt: 0)
            guard abs(pane.frame.width - width) > 15 else { finish("The JSON split divider must resize the tree") }
            let key = (input as NSString).range(of: "\"method\"")
            editor.setSelectedRange(NSRange(location: key.location + 3, length: 0))
            guard outline.selectedRow == 4 else {
                finish("Selecting a property name in the editor must select its tree row")
            }
            outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            go.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) {
                guard editor.selectedRange().location == (input as NSString).range(of: "9007199254740993123").location else {
                    finish("Jump from the JSON tree must select the original value")
                }
                let opening = (input as NSString).range(of: "[").location
                let closing = (input as NSString).range(of: "]").location
                editor.setSelectedRange(NSRange(location: opening, length: 0))
                guard editor.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: closing, effectiveRange: nil) != nil else {
                    finish("Putting the caret on a JSON-RPC bracket must highlight its partner")
                }
                controller.runJSON(.format)
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) {
                    guard rpc.text.contains("\n  \"id\": 9007199254740993123,") else {
                        finish("Formatting must preserve the exact JSON-RPC ID")
                    }
                    guard split.arrangedSubviews.first === pane else {
                        finish("Formatting must leave the tree open beside the source")
                    }
                    let expanded = rpc.text
                    controller.runJSON(.compact)
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) {
                        guard rpc.text == input else { finish("Editor minification should preserve lexical values") }
                        editor.undoManager?.undo()
                        guard rpc.text == expanded else { finish("Minification should undo in one step") }
                        do { try checkLargeJSON() } catch { finish(error.localizedDescription) }
                    }
                }
            }
        }
    }

    func checkLargeJSON() throws {
        let count = 18_000
        let entry = #"{"method":"demo.echo","emoji":"👋","params":["ёж",1,true]}"#
        let input = "[" + Array(repeating: entry, count: count).joined(separator: ",") + "]"
        let json = try open("Large.json", input)
        guard let parent = json.windowControllers.first?.window,
              let controller = parent.contentViewController as? EditorController,
              let editor = views(DocumentEditor.self, in: controller.view).first,
              editor.enclosingScrollView?.hasHorizontalScroller == true,
              editor.textContainer?.widthTracksTextView == false else {
            finish("Large minified JSON should open with horizontal scrolling")
        }
        controller.runJSON(.tree)
        func checkTree(_ remaining: Int) {
            if parent.attachedSheet == nil, let outline = views(NSOutlineView.self, in: controller.view).first,
               outline.numberOfRows > 0 {
                guard let root = outline.item(atRow: 0),
                      outline.dataSource?.outlineView?(outline, numberOfChildrenOfItem: root) == count / 200 else {
                    finish("Large array should be browsable in pages")
                }
                let ordinal = 12_037
                let offset = 1 + ordinal * (entry.utf16.count + 1) + (entry as NSString).range(of: "ж").location
                editor.setSelectedRange(NSRange(location: offset, length: 0))
                func title(of item: Any?) -> String? {
                    guard let item else { return nil }
                    return (outline.view(atColumn: 0, row: outline.row(forItem: item), makeIfNecessary: true) as? NSTextField)?.stringValue
                }
                let selected = outline.item(atRow: outline.selectedRow)
                let parent = selected.flatMap { outline.parent(forItem: $0) }
                let record = parent.flatMap { outline.parent(forItem: $0) }
                let page = record.flatMap { outline.parent(forItem: $0) }
                guard title(of: selected) == "[0]", title(of: parent) == "params",
                      title(of: record) == "[12037]", title(of: page) == "12001–12200",
                      editor.selectedRange().location == offset else {
                    finish("The caret in a large Unicode JSON array must select the right nested item and expand its page")
                }
                do { try checkSQLTrial() } catch { finish(error.localizedDescription) }
            }
            guard remaining > 0 else { finish("Large JSON tree could not be opened") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { checkTree(remaining - 1) }
        }
        checkTree(30)
    }

    func checkSQLTrial() throws {
        let script = "CREATE TABLE example(value TEXT);\nINSERT INTO example VALUES ('trial-ok');\nSELECT value FROM example;"
        let sql = try open("Trial.sql", script)
        guard let parent = sql.windowControllers.first?.window,
              let controller = parent.contentViewController as? EditorController,
              let editor = views(DocumentEditor.self, in: controller.view).first,
              controller.textView(editor, completions: [], forPartialWordRange: (script as NSString).range(of: "SEL"),
                                  indexOfSelectedItem: nil).contains("SELECT") else {
            finish("The SQL editor must offer SQL keyword completions")
        }
        controller.runSQLTrial()
        func checkResult(_ remaining: Int) {
            if let sheet = parent.attachedSheet, sheet.title == "Пробный запуск SQL", let content = sheet.contentView,
               views(NSTextView.self, in: content).contains(where: { $0.string.contains("trial-ok") }) {
                parent.endSheet(sheet)
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) {
                    do { try checkDiskReload() } catch { finish(error.localizedDescription) }
                }
                return
            }
            guard remaining > 0 else { finish("Trial execution must display the SQLite query result") }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { checkResult(remaining - 1) }
        }
        checkResult(30)
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(25)) { finish("Editor tools timed out") }
    DispatchQueue.main.async {
        do {
            let sample = "# Test\n\n" + (1...72).map { "Line \($0)" }.joined(separator: "\n") + "\n"
            let base = try open("Base.md", sample)
            let same = try open("Same.md", sample.replacingOccurrences(of: "\n", with: "\r\n"))
            let json = try open("anticensority-revived-import.json", "{\n  \"value\": [")
            guard json.fileType == "public.json", json.text.hasSuffix("["), !json.isMarkdown,
                  let parent = base.windowControllers.first?.window,
                  let controller = parent.contentViewController as? EditorController,
                  let editor = views(DocumentEditor.self, in: controller.view).first else {
                finish("Could not open the incomplete JSON and both Markdown files")
            }
            parent.makeKeyAndOrderFront(nil)
            editor.setSelectedRange(NSRange(location: sample.utf16.count, length: 0))
            controller.showTemplates()
            guard let palette = parent.attachedSheet?.contentView,
                  let search = views(NSSearchField.self, in: palette).first,
                  let insert = views(NSButton.self, in: palette).first(where: { $0.title == "Вставить" }) else {
                finish("Could not open the Markdown template palette")
            }
            search.stringValue = "таблица"
            search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
            insert.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
                guard base.text.contains("| Столбец 1 | Столбец 2 |"),
                      (editor.string as NSString).substring(with: editor.selectedRange()) == "Столбец 1" else {
                    finish("Table insertion did not select its first field")
                }
                editor.undoManager?.undo()
                guard base.text == sample else { finish("One undo must remove the entire template") }

                controller.compareOpenDocuments()
                guard parent.attachedSheet == nil,
                      let bar = views(TabComparisonBar.self, in: controller.view).first, !bar.isHidden,
                      let second = views(NSButton.self, in: bar).first(where: { $0.title == "Same.md" }),
                      let third = views(NSButton.self, in: bar).first(where: { $0.title == "anticensority-revived-import.json" }),
                      second.state == .off, third.state == .off else {
                    finish("Compare must offer an inline selection with the current tab as the base")
                }
                second.performClick(nil)
                third.performClick(nil)
                guard let confirm = views(NSButton.self, in: bar).first(where: { $0.title == "Сравнить (3)" }) else {
                    finish("The action must show the number of selected documents")
                }
                confirm.performClick(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
                    guard let comparison = parent.attachedSheet?.contentView else { finish("No comparison sheet") }
                    let menus = views(NSPopUpButton.self, in: comparison)
                    guard menus.count == 2, menus[1].numberOfItems == 2,
                          let sameIndex = menus[1].itemArray.firstIndex(where: { ($0.representedObject as? TextDocument) === same }),
                          let jsonIndex = menus[1].itemArray.firstIndex(where: { ($0.representedObject as? TextDocument) === json }) else {
                        finish("Comparison must offer the two other open documents: \(menus.map { $0.itemTitles }), \(documents.documents.map { $0.displayName ?? "untitled" })")
                    }
                    func select(_ index: Int) {
                        menus[1].selectItem(at: index)
                        _ = menus[1].sendAction(menus[1].action, to: menus[1].target)
                    }
                    select(sameIndex)
                    guard views(NSTextField.self, in: comparison).contains(where: { $0.stringValue == "Нет отличий" }),
                          views(NSScrollView.self, in: comparison).filter({ $0.rulersVisible }).count == 2 else {
                        finish("Comparison should ignore CRLF versus LF and show both line-number gutters")
                    }
                    json.replaceText(with: json.text + " UNSAVED")
                    select(jsonIndex)
                    let texts = views(NSTextView.self, in: comparison)
                    guard texts.contains(where: { $0.string.contains("UNSAVED") && $0.isSelectable && !$0.isEditable }),
                          (menus[0].selectedItem?.representedObject as? TextDocument) === base,
                          views(NSButton.self, in: comparison).contains(where: { $0.toolTip == "Следующее изменение" && $0.isEnabled }) else {
                        finish("Switching comparisons must retain the base and show unsaved edits")
                    }
                    if let sheet = parent.attachedSheet { parent.endSheet(sheet) }
                    print("Inline tab comparison, three-file pair switching and unsaved content passed.")
                    do { try checkJSONTools() } catch { finish(error.localizedDescription) }
                }
            }
        } catch { finish(error.localizedDescription) }
    }
    withExtendedLifetime(delegate) { app.run() }
}

func runChecks() throws {
    try checkMarkdownSafety()
    let search = try DocumentSearch(#"id=(\d+)"#, regex: true, caseSensitive: false)
    let input = "🌿 ID=12 id=34"
    let firstMatch = NSRange(location: 3, length: 5)
    let secondMatch = NSRange(location: 9, length: 5)
    let (replaced, count) = search.replaceAll(in: input, with: "item-$1")
    let literal = try DocumentSearch("a.b", regex: false, caseSensitive: true)
    let (literalResult, literalCount) = literal.replaceAll(in: "a.b axb A.B", with: "$1")
    let zeroWidth = try DocumentSearch("(?=a)", regex: true, caseSensitive: true)
    guard search.next(in: input, from: 0, skipping: nil) == firstMatch,
          search.next(in: input, from: 14, skipping: secondMatch) == firstMatch,
          search.replacement(in: input, at: secondMatch, with: "item-$1") == "item-34",
          replaced == "🌿 item-12 item-34", count == 2,
          literalResult == "$1 axb A.B", literalCount == 1,
          zeroWidth.next(in: "aa", from: 0, skipping: NSRange(location: 0, length: 0)) == NSRange(location: 1, length: 0) else {
        throw CheckError.failed("Find and replace must preserve UTF-16 offsets, support capture groups and handle empty matches")
    }
    let update = try JSONDecoder().decode(ProjectLinks.Release.self, from: Data(
        #"{"tag_name":"v0.10.0","draft":false,"prerelease":false,"assets":[{"name":"Prism-macOS-arm64.zip"},{"name":"Prism-macOS-x86_64.zip"},{"name":"Prism-macOS-arm64.zip.sig"},{"name":"Prism-macOS-x86_64.zip.sig"}]}"#.utf8
    ))
    guard update.isSignedUpdate, ProjectLinks.availableRelease(update, installed: "0.9.9"),
          !ProjectLinks.availableRelease(update, installed: "0.10.1"),
          update.page.absoluteString == "https://github.com/darxfame/Prism/releases/tag/v0.10.0" else {
        throw CheckError.failed("Update checks must compare numeric versions and open the project release URL")
    }
    let sql = SQLWorkbench.run("CREATE TABLE sample(id INTEGER); INSERT INTO sample VALUES (42); SELECT id FROM sample;")
    let missingTable = SQLWorkbench.run("SELECT id FROM sample;")
    let invalidSQL = SQLWorkbench.run("SELECT FROM;")
    let forbiddenAttachment = SQLWorkbench.run("ATTACH DATABASE ':memory:' AS forbidden;")
    let forbiddenExtension = SQLWorkbench.run("SELECT load_extension('unavailable');")
    let diskExport = SQLWorkbench.run("VACUUM INTO ':memory:';")
    let limited = SQLWorkbench.run("WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<60) SELECT i FROM n;")
    guard sql.succeeded, sql.report.contains("42"), !missingTable.succeeded, !invalidSQL.succeeded,
          !forbiddenAttachment.succeeded, !forbiddenExtension.succeeded, !diskExport.succeeded,
          limited.succeeded, limited.report.contains("Показана часть результата.") else {
        throw CheckError.failed("SQL trials must report results and errors, use a fresh database and deny attachments")
    }
    let bracketFixtures = [
        ("md", "Ссылка [текст](url) и \u{60}a[ъ\u{60}\n\n\u{60}\u{60}\u{60}swift\nunclosed(\n\u{60}\u{60}\u{60}\n"),
        ("sql", "SELECT ('[', $$ } $$) /* ] */ -- {\n"),
        ("jsonrpc", #"{"params":[{"message":"]"}]}"#),
        ("swift", #"let list = ["{", ")"] // ]"#),
        ("py", "values = [1, \"}\"] # )\n"),
        ("yaml", "values: [1, '{'] # }\n"),
        ("csv", "\"(\",(field)\n"),
        ("xml", "<item marker=\"[\">(text)</item><!-- } -->"),
        ("txt", "Text (follow [one] example)")
    ]
    for (ext, fixture) in bracketFixtures {
        let scan = try BracketCheck(fixture, fileExtension: ext)
        guard scan.issue == nil, !scan.pairs.isEmpty else {
            throw CheckError.failed("Bracket matching failed to recognize \(ext): \(String(describing: scan.issue))")
        }
    }
    let mismatch = try BracketCheck("👋\nkey: [)", fileExtension: "yaml")
    let unmatched = try BracketCheck("select (", fileExtension: "sql")
    guard mismatch.issue?.offset == ("👋\nkey: [" as NSString).length,
          unmatched.issue?.offset == "select ".count else {
        throw CheckError.failed("Mismatched or missing closer must report the original UTF-16 position")
    }
    let jsonWithDuplicates = #" { "a" : "🙌", "a" : 9007199254740993123456789, "array" : [{}, [], 1e1000], "esc" : "\u0061\n" } "#
    let parsed = try JSONDocument(jsonWithDuplicates)
    let keys = parsed.children(of: 0)
    let minified = #"{"a":"🙌","a":9007199254740993123456789,"array":[{},[],1e1000],"esc":"\u0061\n"}"#
    let formatted = parsed.formatted(pretty: true, newline: "\r\n")
    let reformatted = try JSONDocument(formatted)
    let tail = "{\"payload\":\"" + String(repeating: "я👋", count: 6000) + "\",\"last\":42}"
    let tailDocument = try JSONDocument(tail)
    let tailValue = (tail as NSString).range(of: "42").location
    let finalToken = tailDocument.children(of: 0)[1] + 2
    let byteOffset = UInt8(ascii: "4")
    guard tailDocument.sourceLocation(of: finalToken) == tailValue,
          tailDocument.bytes[tailDocument.byteOffset(atSourceLocation: tailValue)] == byteOffset else {
        throw CheckError.failed("Tree navigation must map UTF-16 caret positions to UTF-8 token offsets after a long Unicode string")
    }
    guard keys.map(parsed.key(at:)) == ["a", "a", "array", "esc"],
          parsed.children(of: keys[2] + 2).count == 3,
          parsed.formatted(pretty: false) == minified,
          formatted.contains("\r\n  \"a\": \"🙌\""),
          reformatted.formatted(pretty: false) == minified else {
        throw CheckError.failed("Formatting JSON must preserve duplicate keys, numeric spelling, escapes, order and line endings")
    }
    for (number, string) in zip(["-0", "1.2300", "2E+999", "9007199254740993123456789"],
                                [#""\u0061""#, #""a\nb""#, #""\t\\\"""#, #""🙌""#]) {
        let tokens = [#""z":"# + number, #""a":"# + string, #""z":null"#]
        for order in [tokens, Array(tokens.reversed())] {
            let compact = "{" + order.joined(separator: ",") + "}"
            let source = try JSONDocument("{\n " + order.joined(separator: ",\n ") + "\n}")
            let pretty = try JSONDocument(source.formatted(pretty: true, newline: "\r\n"))
            guard pretty.formatted(pretty: false) == compact else {
                throw CheckError.failed("JSON format/minify must round-trip ordered tokens")
            }
        }
    }
    let invalidJSON = "{\r\n\"🙌\": [1,]\r\n}"
    do {
        _ = try JSONDocument(invalidJSON)
        throw CheckError.failed("JSON with a trailing comma must be rejected")
    } catch let error as JSONDocument.SyntaxError {
        let location = (invalidJSON as NSString).range(of: "]").location
        guard error.line == 2, error.location == location else {
            throw CheckError.failed("JSON syntax diagnostic must point to the invalid token using UTF-16 offsets")
        }
    }
    let records = 30_000
    let row = #"{"method":"demo.echo","params":["ёж",1,true]}"#
    let large = "[" + Array(repeating: row, count: records).joined(separator: ",") + "]"
    let largeDocument = try JSONDocument(large)
    guard largeDocument.tokens[0].count == records, largeDocument.formatted(pretty: false) == large else {
        throw CheckError.failed("Large minified JSON did not round-trip")
    }
    let text = "Заголовок 👋\r\nВторая строка\n"
    let bytes = Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
    let document = try TextFile(data: bytes)
    guard try document.data() == bytes else {
        throw CheckError.failed("UTF-8 BOM, emoji and line endings must round-trip")
    }
    let lines = LineIndex(text)
    let expectedSecondLine = ("Заголовок 👋\r\n" as NSString).length
    guard lines.starts == [0, expectedSecondLine, (text as NSString).length],
          lines.line(containing: expectedSecondLine - 1) == 0,
          lines.line(containing: expectedSecondLine) == 1 else {
        throw CheckError.failed("Source mapping must use UTF-16 offsets and count CRLF once")
    }
    let taskText = "До задачи 👋\r\n> - [ ] Проверить\r\n"
    let taskStart = ("До задачи 👋\r\n" as NSString).length
    guard let taskRange = MarkdownTask.marker(in: taskText, start: taskStart),
          (taskText as NSString).substring(with: taskRange) == " " else {
        throw CheckError.failed("Nested task marker should be mapped to the source checkbox")
    }
    guard Bundle.main.url(forResource: "Preview", withExtension: "html") != nil else {
        throw CheckError.failed("Preview resources are missing from the app bundle")
    }
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("RW-Checks-" + UUID().uuidString)
    let project = temporary.appendingPathComponent("project")
    let diagrams = project.appendingPathComponent("diagrams")
    try FileManager.default.createDirectory(at: diagrams, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let workspaceFolder = project.resolvingSymlinksInPath().standardizedFileURL
    let openURL = workspaceFolder.appendingPathComponent("Open.md")
    let closedURL = workspaceFolder.appendingPathComponent("diagrams/Closed.txt")
    let filteredURL = workspaceFolder.appendingPathComponent("Excluded.sql")
    let staleURL = workspaceFolder.appendingPathComponent("Stale.txt")
    try Data("id=10".utf8).write(to: openURL)
    try Data("id=20".utf8).write(to: filteredURL)
    try Data("id=30".utf8).write(to: staleURL)
    let bom = Data([0xFF, 0xFE])
    let originalBytes = bom + "id=40\r\n".data(using: .utf16LittleEndian)!
    try originalBytes.write(to: closedURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: closedURL.path)
    let tab = NSObject()
    let openTab = WorkspaceSearch.Tab(id: ObjectIdentifier(tab), url: openURL, name: "Open.md", text: "id=50")
    let workspace = try WorkspaceSearch(search: search, replacement: "tag-$1", tabs: [openTab], folder: workspaceFolder,
                                        extensions: WorkspaceSearch.extensions(from: "*.MD, .txt"))
    guard workspace.matchCount == 3, workspace.files.contains(where: {
        $0.tabID == openTab.id && $0.updatedText() == "tag-50"
    }), let closed = workspace.files.first(where: { $0.url == closedURL }),
          let stale = workspace.files.first(where: { $0.url == staleURL }),
          try Data(contentsOf: closedURL) == originalBytes else {
        throw CheckError.failed("Folder search must preview live tab buffers and filter closed files without writing")
    }
    try closed.writeClosedFile(closed.updatedText())
    let expectedBytes = bom + "tag-40\r\n".data(using: .utf16LittleEndian)!
    let permissions = try FileManager.default.attributesOfItem(atPath: closedURL.path)[.posixPermissions] as? Int
    guard try Data(contentsOf: closedURL) == expectedBytes, permissions == 0o640 else {
        throw CheckError.failed("Folder replacement must preserve encoding, line endings and file permissions")
    }
    try Data("External edits".utf8).write(to: staleURL, options: .atomic)
    do {
        try stale.writeClosedFile(stale.updatedText())
        throw CheckError.failed("Folder replacement must not apply a stale preview")
    } catch WorkspaceSearchError.changed {}
    let markdown = project.appendingPathComponent("Read.md")
    try "Original text\n".write(to: markdown, atomically: true, encoding: .utf8)
    let formats = TextDocumentController()
    let config = project.appendingPathComponent("incomplete.json")
    let draft = Data([0xEF, 0xBB, 0xBF]) + Data("{\r\n  \"ключ\": [\r\n".utf8)
    try draft.write(to: config)
    let jsonType = try formats.typeForContents(of: config)
    let json = try formats.makeDocument(withContentsOf: config, ofType: jsonType) as! TextDocument
    guard jsonType == "public.json", !json.isMarkdown, try json.data(ofType: jsonType) == draft else {
        throw CheckError.failed("Incomplete JSON must round-trip with its BOM and CRLF")
    }
    let extensionless = project.appendingPathComponent("Makefile")
    try "all:\n\tpwd\n".write(to: extensionless, atomically: true, encoding: .utf8)
    let plainType = try formats.typeForContents(of: extensionless)
    guard let plain = try formats.makeDocument(withContentsOf: extensionless, ofType: plainType) as? TextDocument,
          plain.text.hasPrefix("all:"), !plain.isMarkdown else {
        throw CheckError.failed("Extensionless text must open in the source editor")
    }
    let attachment = project.appendingPathComponent("Binary")
    try Data([0x41, 0x01, 0x42]).write(to: attachment)
    let attachmentType = try formats.typeForContents(of: attachment)
    guard (try? formats.makeDocument(withContentsOf: attachment, ofType: attachmentType)) == nil else {
        throw CheckError.failed("Binary data must not be opened as editable text")
    }
    guard let template = MarkdownTemplate.all.first(where: { $0.title == "Ссылка" }) else {
        throw CheckError.failed("Missing link template")
    }
    let link = template.insertion(in: "👋[a]" as NSString, replacing: NSRange(location: 2, length: 3))
    guard link.text == "[\\[a\\]](https://example.com)",
          (("👋" + link.text) as NSString).substring(with: link.field) == "https://example.com" else {
        throw CheckError.failed("Link templates must preserve Unicode offsets and escape selected labels")
    }
    let active = TextDocument()
    active.fileURL = markdown
    try active.read(from: Data(contentsOf: markdown), ofType: "net.daringfireball.markdown")
    active.replaceText(with: "Local edits\n")
    try "External edits\n".write(to: markdown, atomically: true, encoding: .utf8)
    do {
        try active.writeSafely(to: markdown, ofType: "net.daringfireball.markdown", for: .autosaveInPlaceOperation)
        throw CheckError.failed("Autosave silently overwrote an external edit")
    } catch let error as NSError where error.code == NSFileWriteUnknownError {
        guard try String(contentsOf: markdown, encoding: .utf8) == "External edits\n" else {
            throw CheckError.failed("The external version must survive an autosave conflict")
        }
    }
    active.checkForDiskChanges()
    guard active.text == "Local edits\n", active.isDocumentEdited else {
        throw CheckError.failed("Automatic reload must preserve unsaved edits")
    }
    try active.reloadFromDisk(discardLocalEdits: true)
    guard active.text == "External edits\n", !active.isDocumentEdited else {
        throw CheckError.failed("Confirmed reload must restore disk contents and clear the edited flag")
    }
    try "External edit!\n".write(to: markdown, atomically: true, encoding: .utf8)
    active.checkForDiskChanges()
    guard active.text == "External edit!\n", !active.isDocumentEdited else {
        throw CheckError.failed("Clean documents must pick up same-size atomic replacements")
    }
    active.replaceText(with: "Another local edit\n")
    try active.reloadFromDisk(discardLocalEdits: true)
    guard active.text == "External edit!\n", !active.isDocumentEdited else {
        throw CheckError.failed("Confirmed reload must discard local edits even if the disk copy did not change")
    }
    try Data([0xFF]).write(to: markdown, options: .atomic)
    active.checkForDiskChanges()
    guard active.text == "External edit!\n" else {
        throw CheckError.failed("An unreadable replacement must leave the last readable text open")
    }
    try "Recovered text\n".write(to: markdown, atomically: true, encoding: .utf8)
    active.checkForDiskChanges()
    guard active.text == "Recovered text\n" else {
        throw CheckError.failed("Automatic reload must resume when the replacement becomes readable")
    }

    let history = VersionHistory(root: temporary.appendingPathComponent("versions"))
    let now = Date()
    try history.record("past retention", for: markdown, now: now.addingTimeInterval(-86_500))
    try history.record("version one", for: markdown, now: now.addingTimeInterval(-120))
    try history.record("version two", for: markdown, now: now)
    try history.record("version two", for: markdown, now: now)
    guard try history.versions(for: markdown, now: now).map(\.text) == ["version two", "version one"] else {
        throw CheckError.failed("Version history must deduplicate identical saves and expire old snapshots")
    }
    let suite = "PrismChecks." + UUID().uuidString
    let historyPrefs = UserDefaults(suiteName: suite)!
    defer { historyPrefs.removePersistentDomain(forName: suite) }
    let boundedHistory = VersionHistory(root: temporary.appendingPathComponent("bounded"), defaults: historyPrefs)
    for version in 0..<14 {
        try boundedHistory.record("version \(version)", for: markdown, now: now.addingTimeInterval(Double(version)))
    }
    boundedHistory.recordingEnabled = false
    try boundedHistory.record("globally disabled", for: markdown, now: now)
    boundedHistory.recordingEnabled = true
    boundedHistory.toggleExclusion(markdown)
    try boundedHistory.record("file excluded", for: markdown, now: now)
    boundedHistory.toggleExclusion(markdown)
    try boundedHistory.record(String(repeating: "x", count: 4 * 1024 * 1024 + 1), for: markdown, now: now)
    guard try boundedHistory.versions(for: markdown, now: now).map(\.text) == (2..<14).reversed().map({ "version \($0)" }) else {
        throw CheckError.failed("History must cap snapshots, respect exclusions and skip oversized text")
    }

    try "!include participant.puml\n".write(to: diagrams.appendingPathComponent("include.puml"), atomically: true, encoding: .utf8)
    try "participant NestedInclude\n".write(to: diagrams.appendingPathComponent("participant.puml"), atomically: true, encoding: .utf8)
    let outside = temporary.appendingPathComponent("outside.puml")
    try "participant Outside\n".write(to: outside, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("linked.puml"), withDestinationURL: outside)
    for directive in ["!include ../outside.puml", "!include linked.puml", "!includeurl https://example.invalid", "!import archive.zip"] {
        guard (try? PlantUML.expandIncludes(directive, document: markdown)) == nil else {
            throw CheckError.failed("PlantUML accepted a forbidden include or import")
        }
    }
    let svg = try PlantUML.svg("!include diagrams/include.puml\nNestedInclude -> Bob: Local include", document: markdown)
    guard String(decoding: svg, as: UTF8.self).contains("Local include") else {
        throw CheckError.failed("PlantUML did not render the nested local include")
    }
    print("Document encoding, external edit protection, 24-hour history and bundled PlantUML with nested local includes passed.")
}

private func checkMarkdownSafety() throws {
    let resources = Bundle.main.resourceURL!
    guard let context = JSContext() else { throw CheckError.failed("JavaScriptCore unavailable") }
    context.evaluateScript("""
        var window = this;
        var document = {querySelector: () => ({addEventListener() {}})};
        window.addEventListener = () => {};
        window.matchMedia = () => ({addEventListener() {}});
        """)
    for script in ["Vendor/markdown-it.min.js", "Vendor/markdown-it-footnote.min.js", "Preview.js"] {
        let url = resources.appendingPathComponent(script)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8), withSourceURL: url)
        if let error = context.exception { throw CheckError.failed(error.toString()) }
    }
    let output = context.evaluateScript("""
        markdownRenderer.render('<script>plain text</script>\\n\\n[label](javascript:void(0))')
        """)?.toString() ?? ""
    guard output.contains("&lt;script&gt;"), !output.contains("<script"), !output.contains("<a ") else {
        throw CheckError.failed("Preview must escape script tags and reject javascript links")
    }
}

private enum CheckError: Error {
    case failed(String)
}

import AppKit

func runCheckCommand() throws {
    switch CommandLine.arguments.dropFirst().first {
    case "--check-preview": runPreviewCheck()
    case "--check-document": try runDocumentCheck()
    case "--check-editor-tools": try runEditorToolsCheck()
    case "--benchmark":
        guard CommandLine.arguments.count == 3 else { throw CheckError.failed("Expected a JSON benchmark path") }
        try measureJSON(at: URL(fileURLWithPath: CommandLine.arguments[2]))
    default: try runChecks()
    }
}

private func measureJSON(at url: URL) throws {
    let started = ProcessInfo.processInfo.systemUptime
    let bytes = try Data(contentsOf: url)
    let file = try TextFile(data: bytes)
    let opened = ProcessInfo.processInfo.systemUptime
    let tree = try JSONDocument(file.text)
    let count = tree.children(of: 0).count
    let parsed = ProcessInfo.processInfo.systemUptime
    let openTime = opened - started
    let parseTime = parsed - opened
    print(String(format: "JSON %.1f MB, decode %.2f s, parse and index %.2f s, %d items",
                 Double(bytes.count) / 1_000_000, openTime, parseTime, count))
    guard count == 50_000, openTime < 5, parseTime < 12 else {
        throw CheckError.failed("The 50 MB JSON benchmark exceeded its decoding or parsing budget")
    }
}
import WebKit

func runPreviewCheck() {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let check = PreviewCheck()
    check.run()
    withExtendedLifetime(check) { application.run() }
}

private final class PreviewCheck: NSObject, WKNavigationDelegate {
    private let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 500))
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
        styleMask: [.titled, .closable], backing: .buffered, defer: false
    )

    func run() {
        window.contentView = webView
        window.orderFront(nil)
        webView.navigationDelegate = self
        guard let page = Bundle.main.url(forResource: "Preview", withExtension: "html") else {
            fail("Missing preview HTML")
        }
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(15)) {
            self.fail("WebKit preview timed out")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let middle = Array(repeating: "Строка, которая переносится при узкой панели.", count: 25).joined(separator: "\n\n")
        let fixture = "## Первый заголовок\n\n" + middle + "\n\n## 14 Закрытый сейл"
        let extensions = """
        - [x] Готово

        Формула: $x^2$ и сноска[^check].

        [^check]: Примечание.

        $$
        x^2 + y^2 = z^2
        $$

        ```swift
        let value = 42
        ```

        ```mermaid
        flowchart LR
          A[Start] --> B[End]
        ```
        """
        let script = """
        return await (async () => {
            const headings = () => [...document.querySelectorAll('h2')];
            const marker = document.querySelector('#cursor');
            const readings = [];
            for (const [index, y] of [[1, 108], [0, 310], [1, 220]]) {
                const anchor = {line: index ? text.split('\\n').length - 1 : 0, column: 7, y};
                updatePreview(text, true, anchor);
                await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
                const heading = headings()[index];
                const rect = heading.getBoundingClientRect();
                const cursor = marker.getBoundingClientRect();
                readings.push({
                    title: heading.textContent,
                    actual: cursor.top + cursor.height / 2,
                    expected: y,
                    headingCenter: rect.top + rect.height / 2
                });
            }
            const inline = 'A **bold** and [link](https://example.com) tail.';
            const column = inline.indexOf('bold') + 2;
            updatePreview(inline, true, {line: 0, column, y: 170});
            await new Promise(resolve => requestAnimationFrame(resolve));
            const bold = document.querySelector('strong').firstChild;
            const glyph = document.createRange();
            glyph.setStart(bold, 2);
            glyph.setEnd(bold, 3);
            if (Math.abs(glyph.getBoundingClientRect().left - marker.getBoundingClientRect().left) > 2) {
                throw new Error('The preview caret did not match the glyph inside bold text.');
            }
            const relative = '[WhiteListService.kt:235](../../src/' + 'nested/'.repeat(40) + 'Service.kt:235) tail';
            updatePreview(relative, true, {line: 0, column: relative.indexOf('nested') + 50, y: 170});
            const label = document.querySelector('#document a').getClientRects();
            if (Math.abs(label[label.length - 1].right - marker.getBoundingClientRect().left) > 2) {
                throw new Error('A caret in a hidden link destination must stay at the end of the label.');
            }
            const long = 'Long paragraph ' + 'with wrapping '.repeat(24) + '\\nends with **marker**.\\n\\n'
                + '| Name | Value |\\n| --- | --- |\\n| A | **table marker** |';
            for (const [line, word] of [[1, 'marker'], [5, 'table marker']]) {
                const column = long.split('\\n')[line].indexOf(word) + 2;
                updatePreview(long, true, {line, column, y: 170});
                const node = [...document.querySelectorAll('strong')].find(item => item.textContent === word).firstChild;
                glyph.setStart(node, 2);
                glyph.setEnd(node, 3);
                if (Math.abs(glyph.getBoundingClientRect().left - marker.getBoundingClientRect().left) > 2) {
                    throw new Error('The preview caret did not match the glyph in ' + word);
                }
            }
            const tableFixture = '| Задача | Период | Подробное описание процесса |\\n| --- | --- | --- |\\n| План | 10 с | Длинное описание |';
            updatePreview(tableFixture, true, null);
            const table = document.querySelector('.table-scroll table');
            const period = table.tHead.rows[0].cells[1];
            const handle = period.querySelector('.column-resize');
            const startWidth = period.getBoundingClientRect().width;
            handle.dispatchEvent(new KeyboardEvent('keydown', {key: 'ArrowRight'}));
            const wider = period.getBoundingClientRect().width;
            updatePreview(tableFixture + '\\n\\nОбновление.', true, null);
            const restored = document.querySelector('.table-scroll th:nth-child(2)').getBoundingClientRect().width;
            if (startWidth < 70 || wider < startWidth + 8 || Math.abs(restored - wider) > 2) {
                throw new Error('Markdown table widths must remain readable, resize, and survive preview updates.');
            }
            updatePreview(extensions, true, null);
            await diagramQueue;
            const missing = ['.task-list-item input:checked', '.footnotes', '.katex', '.katex-display',
                '.hljs-keyword', '[data-diagram="mermaid"] img'].filter(selector => !document.querySelector(selector));
            if (missing.length) {
                throw new Error('Missing output: ' + missing.join(', ') + ' ' + document.querySelector('.diagram-error')?.textContent);
            }
            const blocked = new Promise((resolve, reject) => {
                document.addEventListener('securitypolicyviolation', event => {
                    if (event.effectiveDirective === 'connect-src') resolve(true);
                }, {once: true});
                setTimeout(() => reject(new Error('Preview CSP did not block a fetch.')), 1000);
            });
            await Promise.all([blocked, fetch('data:text/plain,probe').then(
                () => { throw new Error('The preview allowed a fetch.'); },
                () => {}
            )]);
            const largeMarkdown = 'Строка для проверки прокрутки.\\n\\n'.repeat(5000);
            const started = performance.now();
            updatePreview(largeMarkdown, true, null);
            const scrollHeight = document.scrollingElement.scrollHeight;
            const renderMS = performance.now() - started;
            const frameTimes = [];
            let previous = await new Promise(resolve => requestAnimationFrame(resolve));
            for (let frame = 1; frame <= 30; frame++) {
                window.scrollTo(0, scrollHeight * frame / 30);
                const timestamp = await new Promise(resolve => requestAnimationFrame(resolve));
                frameTimes.push(timestamp - previous);
                previous = timestamp;
            }
            frameTimes.sort((first, second) => first - second);
            return {readings, renderMS, frameP90: frameTimes[26]};
        })();
        """
        webView.callAsyncJavaScript(script, arguments: ["text": fixture, "extensions": extensions], in: nil, in: .page) { result in
            switch result {
            case let .success(value):
                guard let metrics = value as? [String: Any],
                      let readings = metrics["readings"] as? [[String: Any]], readings.count == 3,
                      let render = metrics["renderMS"] as? Double, let frame = metrics["frameP90"] as? Double else {
                    self.fail("Could not measure preview: \(value)")
                }
                guard render < 2500, frame < 50 else {
                    self.fail("10,000-line preview exceeded its budget: render \(render) ms, frame p90 \(frame) ms")
                }
                print("10,000-line Markdown preview: render \(render) ms, frame p90 \(frame) ms")
                for reading in readings {
                    guard let actual = reading["actual"] as? Double,
                          let expected = reading["expected"] as? Double,
                          let heading = reading["headingCenter"] as? Double,
                          abs(actual - expected) <= 2, abs(actual - heading) <= 4 else {
                        self.fail("Preview heading is off the cursor's horizontal line: \(reading)")
                    }
                    print("\(reading["title"] ?? ""): marker at \(actual) pt, editor target \(expected) pt")
                }
                exit(EXIT_SUCCESS)
            case let .failure(error):
                self.fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}

private final class FileDragCheck: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 0
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(_ url: URL, window: NSWindow) {
        draggingDestinationWindow = window
        draggingPasteboard.writeObjects([url as NSURL])
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

func runDocumentCheck() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = ApplicationDelegate()
    app.delegate = delegate
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReadWrite-" + UUID().uuidString)
    let prefs = UserDefaults.standard
    let rulerKeys = ["ShowPreviewRulers", "PreviewReadingWidth", "PreviewReadingHeight",
                     "PreviewLeftMargin", "PreviewRightMargin", "PreviewTextAlignment", "EditorOnRight",
                     "OutlineVisible", "MarkdownLayout", "ToolbarVisible", "ThemeAppearance", "ThemeLightPalette", "ThemeDarkPalette",
                     LastDocument.preferenceKey]
    let oldPrefs = rulerKeys.map { prefs.object(forKey: $0) }
    rulerKeys.forEach { prefs.removeObject(forKey: $0) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let first = folder.appendingPathComponent("Первый.md")
    let second = folder.appendingPathComponent("Второй.md")
    let initial = "# Начало\n\n"
        + Array(repeating: "Абзац для проверки прокрутки.", count: 25).joined(separator: "\n\n")
        + "\n\n## 14 Закрытый сейл\n"
    try initial.write(to: first, atomically: true, encoding: .utf8)
    let outlineSections = (1...30).map { "## Раздел \($0)\n\n### Подраздел \($0)\n" }.joined(separator: "\n")
    try ("# Второй\n\n- [ ] Проверка задачи\n\n" + outlineSections).write(to: second, atomically: true, encoding: .utf8)

    func cleanup() {
        try? FileManager.default.removeItem(at: folder)
        for (key, value) in zip(rulerKeys, oldPrefs) { prefs.set(value, forKey: key) }
    }

    func finish(_ failure: String) -> Never {
        cleanup()
        FileHandle.standardError.write(Data((failure + "\n").utf8))
        exit(EXIT_FAILURE)
    }

    func subview<T: NSView>(of type: T.Type, in view: NSView, matching: (T) -> Bool = { _ in true }) -> T? {
        if let match = view as? T, matching(match) { return match }
        for child in view.subviews {
            if let match = subview(of: type, in: child, matching: matching) { return match }
        }
        return nil
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(15)) { finish("Document window test timed out") }
    DispatchQueue.main.async {
        NSDocumentController.shared.openDocument(withContentsOf: first, display: true) { opened, _, error in
            guard let doc = opened as? TextDocument, let window = doc.windowControllers.first?.window as? DocumentWindow,
                  let controller = window.contentViewController as? EditorController else {
                finish("Could not open Markdown as a native document: \(String(describing: error))")
            }
            let content = controller.view
            window.makeKeyAndOrderFront(nil)
            if let background = content as? WorkspaceBackground,
               let move = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: window.frame.width / 2, y: 120),
                                             modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                background.mouseMoved(with: move)
            }
            guard controller.layout == 2, window.toolbar?.isVisible == true else {
                finish("Markdown must start in split mode with its toolbar visible")
            }
            guard window.toolbar?.items.contains(where: { $0.label == "История" }) == true else {
                finish("History must keep its permanent toolbar slot")
            }
            let reloadItem = window.toolbar?.items.first(where: { $0.label == "Обновить с диска" })
            let reloadCommand = NSApp.mainMenu?.items.compactMap(\.submenu)
                .first(where: { $0.title == "Файл" })?.items.first(where: { $0.title == "Обновить с диска" })
            guard let reloadButton = reloadItem?.view as? NSButton, reloadButton.isEnabled,
                  reloadButton.action == #selector(EditorController.reloadFile),
                  reloadButton.imagePosition == .imageOnly, let reloadCommand,
                  ShortcutHelp.keys(for: reloadCommand) == "⌥⌘R" else {
                finish("The disk reload icon and shortcut must be available in a saved document")
            }
            guard let close = window.standardWindowButton(.closeButton),
                  close.target as? ApplicationDelegate === delegate,
                  close.action == #selector(ApplicationDelegate.quitApplication(_:)),
                  window.standardWindowButton(.miniaturizeButton) != nil,
                  window.standardWindowButton(.zoomButton) != nil,
                  let available = window.screen?.visibleFrame else {
                finish("Native window controls are missing")
            }
            guard LastDocument().resolve()?.standardizedFileURL == first.standardizedFileURL else {
                finish("Opening a file did not record it for the next launch")
            }
            guard let help = NSApp.helpMenu?.items.first(where: { $0.keyEquivalent == "/" }),
                  ShortcutHelp.keys(for: help) == "⌘/" else {
                finish("Missing keyboard-shortcut help menu")
            }
            let commands = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
            let shortcuts = commands.filter { !$0.keyEquivalent.isEmpty }.map(ShortcutHelp.keys(for:))
            guard Set(shortcuts).count == shortcuts.count else {
                finish("Two application menu actions share a keyboard shortcut")
            }
            for item in window.toolbar?.items ?? [] {
                guard let button = item.view as? NSButton, button.image != nil else { continue }
                guard button.accessibilityLabel()?.isEmpty == false else {
                    finish("Missing accessibility label for \(item.label)")
                }
            }
            guard window.toolbar?.items.contains(where: {
                $0.label == "Настройки" && $0.action == #selector(ApplicationDelegate.openSettings)
            }) == true else {
                finish("Missing permanent appearance settings control")
            }
            let outlineButtons = window.toolbar?.items.compactMap { $0.view as? NSButton } ?? []
            guard let sidebarButton = outlineButtons.first(where: { $0.accessibilityLabel() == "Оглавление" }),
                  sidebarButton.title.isEmpty,
                  sidebarButton.toolTip == "Оглавление (⌘⇧O)",
                  sidebarButton.action == #selector(EditorController.showOutline) else {
                finish("Outline must be an icon with a tooltip in the toolbar")
            }
            let originalFrame = window.frame
            let top = close.convert(close.bounds, to: nil).midY
            let doubleClick = NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: originalFrame.width / 2, y: top),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 2, pressure: 1
            )!
            window.sendEvent(doubleClick)
            guard abs(window.frame.width - available.width) < 2, abs(window.frame.height - available.height) < 2 else {
                finish("Double-click on the title bar did not expand to the available screen")
            }
            let expandClick = NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: originalFrame.width / 2, y: close.convert(close.bounds, to: nil).midY),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 2, pressure: 1
            )!
            window.sendEvent(expandClick)
            guard window.frame.equalTo(originalFrame) else {
                finish("Second double-click did not restore the window size")
            }
            window.makeKeyAndOrderFront(nil)
            guard let zoom = NSApp.windowsMenu?.items.first(where: { $0.title == "Развернуть или восстановить" }),
                  let action = zoom.action else {
                finish("Missing zoom command in the Window menu")
            }
            close.isHidden = true
            guard NSApp.sendAction(action, to: zoom.target, from: zoom),
                  abs(window.frame.width - available.width) < 2, abs(window.frame.height - available.height) < 2 else {
                finish("Window menu must expand the window with the close button hidden: \(window.frame), expected \(available)")
            }
            guard NSApp.sendAction(action, to: zoom.target, from: zoom), window.frame.equalTo(originalFrame) else {
                finish("Window menu must restore the window with the close button hidden")
            }
            close.isHidden = false
            let shortcut = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Вид" })?.submenu?.items
                .first(where: { $0.keyEquivalent == "3" })
            guard let shortcut, let action = shortcut.action,
                  NSApp.sendAction(action, to: shortcut.target, from: shortcut), controller.layout == 2 else {
                finish("Shortcut ⌘3 did not open the side by side layout")
            }
            guard let editor = subview(of: NSTextView.self, in: content),
                  let webView = subview(of: WKWebView.self, in: content) else {
                finish("Editor or preview is missing in split mode")
            }
            controller.swapPanes()
            content.layoutSubtreeIfNeeded()
            if let divider = subview(of: NSSplitView.self, in: content), let firstPane = divider.arrangedSubviews.first,
               let background = content as? WorkspaceBackground, let swap = subview(of: NSButton.self, in: content, matching: {
                   $0.accessibilityLabel() == "Поменять панели местами (⌘⇧3)"
               }) {
                let center = divider.convert(NSPoint(x: firstPane.frame.maxX, y: divider.bounds.midY), to: nil)
                func hover(_ position: NSPoint) {
                    if let event = NSEvent.mouseEvent(with: .mouseMoved, location: position, modifierFlags: [],
                                                      timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                        background.mouseMoved(with: event)
                    }
                }
                hover(center)
                guard !swap.isHidden else { finish("Hovering the divider did not reveal its swap button") }
                hover(NSPoint(x: center.x + 55, y: center.y))
                guard swap.isHidden else { finish("Swap button remained visible away from the divider") }
                let top = content.convert(NSPoint(x: divider.frame.midX, y: divider.frame.maxY - 5), to: nil)
                let beforeHover = divider.frame
                let identifiers = window.toolbar?.items.map(\.itemIdentifier)
                hover(top)
                content.layoutSubtreeIfNeeded()
                let labels = Set(window.toolbar?.items.map(\.label) ?? [])
                guard divider.frame == beforeHover, identifiers == window.toolbar?.items.map(\.itemIdentifier),
                      Set(["Режим просмотра", "Поиск", "Линейки", "История", "Клавиши",
                           "Разделить рабочую область"]).isSubset(of: labels),
                      let directModes = window.toolbar?.items.compactMap({ $0.view as? NSSegmentedControl }).first else {
                    finish("Top hover must not move editor or toolbar commands")
                }
                let buttons = window.toolbar?.items.compactMap { $0.view as? NSButton } ?? []
                guard buttons.count >= 6,
                      buttons.allSatisfy({ $0.title.isEmpty && $0.image != nil && $0.toolTip?.isEmpty == false }),
                      (0..<directModes.segmentCount).allSatisfy({
                        directModes.label(forSegment: $0)?.isEmpty != false
                            && directModes.image(forSegment: $0) != nil
                            && directModes.toolTip(forSegment: $0)?.isEmpty == false
                      }) else {
                    finish("Title-bar commands must use icons with hover tooltips and no permanent labels")
                }
                directModes.selectedSegment = 1
                _ = directModes.sendAction(directModes.action, to: directModes.target)
                guard controller.layout == 1 else { finish("Selecting Source did not open the editor directly") }
                directModes.selectedSegment = 2
                _ = directModes.sendAction(directModes.action, to: directModes.target)
                hover(NSPoint(x: center.x + 55, y: center.y))
                guard identifiers == window.toolbar?.items.map(\.itemIdentifier) else {
                    finish("Toolbar item order changed when the pointer moved away")
                }
            } else {
                finish("Missing hover control on the native divider")
            }
            guard editor.convert(editor.bounds, to: nil).midX > webView.convert(webView.bounds, to: nil).midX else {
                finish("Swapping panes did not place the editor on the right")
            }
            controller.swapPanes()
            content.layoutSubtreeIfNeeded()
            let source = editor.string as NSString
            let heading = source.range(of: "14 Закрытый сейл")
            guard heading.location != NSNotFound else { finish("Opened document is empty") }
            let selected = NSRange(location: heading.location + 2, length: 0)
            editor.setSelectedRange(selected)
            editor.scrollRangeToVisible(selected)
            let caret = editor.firstRect(forCharacterRange: selected, actualRange: nil)

            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1)) {
                webView.evaluateJavaScript("(() => { const r = document.querySelector('#cursor').getBoundingClientRect(); return r.top + r.height / 2; })()") { value, _ in
                    let preview = window.convertToScreen(webView.convert(webView.bounds, to: nil))
                    guard let marker = value as? Double, abs((preview.maxY - marker) - caret.midY) <= 3 else {
                        finish("Native editor and preview are misaligned: caret \(caret.midY), marker \(String(describing: value))")
                    }
                    editor.insertText("!", replacementRange: selected)
                    editor.breakUndoCoalescing()
                    DispatchQueue.main.async {
                        guard doc.isDocumentEdited else {
                            finish("Editing did not mark the document as changed (editor: \(editor.string.contains("14!")), model: \(doc.text.contains("14!")))")
                        }
                        doc.autosave(withImplicitCancellability: false) { error in
                            guard error == nil, (try? String(contentsOf: first, encoding: .utf8))?.contains("14! Закрытый сейл") == true else {
                                finish("Autosave failed: \(String(describing: error))")
                            }
                            let versions = try? VersionHistory.shared.versions(for: first)
                            guard versions?.count == 2, versions?.last?.text == initial else {
                                finish("Autosave did not persist both file versions")
                            }
                            let editorController = window.contentViewController as? EditorController
                            editorController?.showHistory()
                            guard let sheetContent = window.attachedSheet?.contentView,
                                  let oldVersions = subview(of: NSPopUpButton.self, in: sheetContent),
                                  oldVersions.numberOfItems == 2,
                                  let pane = subview(of: NSTextView.self, in: sheetContent),
                                  pane.isSelectable else {
                                finish("History did not open with a selectable diff")
                            }
                            guard let older = subview(of: NSButton.self, in: sheetContent, matching: {
                                $0.toolTip == "Предыдущая версия"
                            }), older.isEnabled else { finish("Previous version button is missing") }
                            older.performClick(nil)
                            guard pane.string == initial else { finish("Selectable diff did not display the old version") }
                            guard let nextChange = subview(of: NSButton.self, in: sheetContent, matching: {
                                $0.toolTip == "Следующее изменение"
                            }), nextChange.isEnabled else { finish("Change navigation is missing") }
                            nextChange.performClick(nil)
                            guard subview(of: NSTextField.self, in: sheetContent, matching: {
                                $0.stringValue == "1 из 1"
                            }) != nil else { finish("Change navigation did not select the difference") }
                            guard let restore = subview(of: NSButton.self, in: sheetContent, matching: {
                                $0.title == "Восстановить версию слева"
                            }) else {
                                finish("Restore button is missing")
                            }
                            restore.performClick(nil)
                            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
                                guard (try? String(contentsOf: first, encoding: .utf8)) == initial else {
                                    finish("Whole-file restore did not reach disk")
                                }
                                let fileDrop = FileDragCheck(second, window: window)
                                guard let source = editor as? DocumentEditor,
                                      source.draggingEntered(fileDrop) == .copy, source.prepareForDragOperation(fileDrop),
                                      source.performDragOperation(fileDrop) else {
                                    finish("The editor did not accept a dropped file URL")
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) {
                                    let next = NSDocumentController.shared.document(for: second)
                                    guard let tab = next?.windowControllers.first?.window,
                                          let tabGroup = tab.tabGroup, tabGroup.windows.contains(window), tabGroup.isTabBarVisible,
                                          let tabContent = tab.contentViewController?.view,
                                          let web = subview(of: WKWebView.self, in: tabContent),
                                          editor.string == initial else {
                                        finish("A dropped file must open in the same tab group and preserve the original text")
                                    }
                                    tab.contentViewController?.view.layoutSubtreeIfNeeded()
                                    guard web.convert(web.bounds, to: nil).maxY <= tab.contentLayoutRect.maxY + 1 else {
                                        finish("Preview extends into the native tab strip")
                                    }
                                    let openTabs = tabGroup.windows.count
                                    let previewDrop = FileDragCheck(second, window: tab)
                                    let operation = web.draggingEntered(previewDrop)
                                    let prepared = web.prepareForDragOperation(previewDrop)
                                    let accepted = operation == .copy && prepared && web.performDragOperation(previewDrop)
                                    guard accepted, tabGroup.windows.count == openTabs, tabGroup.selectedWindow === tab else {
                                        finish("Preview drop was not routed to the existing tab")
                                    }
                                    guard let nativeTab = tab as? DocumentWindow,
                                          let group = nativeTab.accessibilityChildren()?.compactMap({ $0 as? NSAccessibilityProtocol })
                                            .first(where: { $0.accessibilityRole() == .tabGroup }),
                                          let otherButton = group.accessibilityChildren()?.compactMap({ $0 as? NSAccessibilityProtocol })
                                            .first(where: { $0.accessibilityRole() == .radioButton && $0.accessibilityTitle() == window.title }) else {
                                        finish("Missing accessible AppKit tab for modifier-click checks")
                                    }
                                    let tabFrame = otherButton.accessibilityFrame()
                                    let location = nativeTab.convertPoint(fromScreen: NSPoint(x: tabFrame.midX, y: tabFrame.midY))
                                    for modifier in [NSEvent.ModifierFlags.shift, .command] {
                                        if modifier == .command { TabComparison.shared.clear() }
                                        let event = NSEvent.mouseEvent(
                                            with: .leftMouseDown, location: location, modifierFlags: modifier,
                                            timestamp: 0, windowNumber: nativeTab.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                                        )!
                                        nativeTab.sendEvent(event)
                                        guard TabComparison.shared.selection.chosen == [ObjectIdentifier(next!), ObjectIdentifier(doc)],
                                              tabGroup.selectedWindow === nativeTab else {
                                            finish("Modifier-click must select native tabs without changing the active document")
                                        }
                                    }
                                    let contextEvent = NSEvent.mouseEvent(
                                        with: .rightMouseDown, location: location, modifierFlags: [],
                                        timestamp: 0, windowNumber: nativeTab.windowNumber,
                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                                    )!
                                    guard let (menu, _) = nativeTab.comparisonMenu(for: contextEvent),
                                          menu.items.contains(where: { $0.title == "Добавить к Diff" }),
                                          menu.items.contains(where: { $0.title.hasPrefix("Сравнить с «") }),
                                          menu.items.filter({ !$0.isSeparatorItem }).count > 2 else {
                                        finish("The native tab context menu must keep its window commands and offer comparison")
                                    }
                                    TabComparison.shared.clear()
                                    let expectedHeight = 250.0
                                    tab.contentViewController?.view.layoutSubtreeIfNeeded()
                                    guard let secondEditor = tab.contentViewController as? EditorController,
                                          let secondDocument = next as? TextDocument else {
                                        finish("Missing editor controller for tab")
                                    }
                                    secondEditor.showOutline()
                                    secondEditor.setLayout(2)
                                    secondEditor.view.layoutSubtreeIfNeeded()
                                    guard let taskEditor = subview(of: NSTextView.self, in: secondEditor.view),
                                          let layoutManager = taskEditor.layoutManager,
                                          let container = taskEditor.textContainer,
                                          let marker = MarkdownTask.marker(in: taskEditor.string, start: LineIndex(taskEditor.string).starts[2]) else {
                                        finish("Missing task in the editor pane")
                                    }
                                    let glyph = layoutManager.glyphRange(forCharacterRange: marker, actualCharacterRange: nil)
                                    let rect = layoutManager.boundingRect(forGlyphRange: glyph, in: container)
                                    let origin = taskEditor.textContainerOrigin
                                    let click = NSEvent.mouseEvent(
                                        with: .leftMouseDown,
                                        location: taskEditor.convert(NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y), to: nil),
                                        modifierFlags: [], timestamp: 0, windowNumber: tab.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                                    )!
                                    guard secondEditor.toggleSourceTask(at: click), secondDocument.text.contains("- [x]") else {
                                        finish("Clicking the source task glyph did not change the Markdown")
                                    }
                                    secondEditor.setLayout(0)
                                    let settings = ThemeSettings()
                                    settings.open(.appearance)
                                    guard let settingsView = settings.window?.contentView,
                                          let mode = subview(of: NSSegmentedControl.self, in: settingsView, matching: {
                                              $0.accessibilityLabel() == "Тема приложения"
                                          }), let ocean = subview(of: NSButton.self, in: settingsView, matching: {
                                              $0.title == ThemePalette.Preset.ocean.rawValue
                                          }), let graphite = subview(of: NSButton.self, in: settingsView, matching: {
                                              $0.title == ThemePalette.Preset.graphite.rawValue
                                          }), let apply = subview(of: NSButton.self, in: settingsView, matching: {
                                              $0.title == "Применить"
                                          }) else {
                                        finish("Appearance window is missing mode, preset, or Apply")
                                    }
                                    let originalTheme = ThemeConfiguration()
                                    mode.selectedSegment = ThemeConfiguration.Appearance.light.rawValue
                                    _ = mode.sendAction(mode.action, to: mode.target)
                                    ocean.performClick(nil)
                                    guard apply.isEnabled, ThemeConfiguration() == originalTheme else {
                                        finish("Editing the draft changed the applied theme before Apply")
                                    }
                                    _ = apply.sendAction(apply.action, to: apply.target)
                                    guard tab.appearance?.name == .aqua,
                                          ThemePalette.palette(dark: false).identifier == ThemePalette.Preset.ocean.palette(dark: false).identifier,
                                          ThemePalette.palette(dark: true).identifier == ThemePalette.Preset.ocean.palette(dark: true).identifier else {
                                        finish("Apply did not update an open window to the light theme")
                                    }
                                    mode.selectedSegment = ThemeConfiguration.Appearance.dark.rawValue
                                    _ = mode.sendAction(mode.action, to: mode.target)
                                    graphite.performClick(nil)
                                    _ = apply.sendAction(apply.action, to: apply.target)
                                    let palette = ThemePalette.Preset.graphite.palette(dark: true)
                                    guard tab.appearance?.name == .darkAqua,
                                          ThemePalette.palette(dark: false).identifier == ThemePalette.Preset.graphite.palette(dark: false).identifier,
                                          ThemePalette.palette(dark: true).identifier == palette.identifier else {
                                        finish("Apply did not update both variants of the selected theme")
                                    }
                                    settings.close()
                                    secondEditor.toggleRulers()
                                    secondEditor.view.layoutSubtreeIfNeeded()
                                    guard let pane = subview(of: PreviewPane.self, in: secondEditor.view) else {
                                        finish("Missing preview with rulers")
                                    }
                                    pane.layoutSubtreeIfNeeded()
                                    guard let ruler = subview(of: ReadingRuler.self, in: pane),
                                          let alignment = subview(of: NSSegmentedControl.self, in: pane, matching: {
                                        $0.accessibilityLabel() == "Выравнивание текста"
                                    }), let height = subview(of: HeightRuler.self, in: pane, matching: {
                                        $0.accessibilityLabel() == "Высота области чтения"
                                    }), !ruler.isHidden, !height.isHidden else {
                                        finish("Rulers are inaccessible")
                                    }
                                    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
                                        NSEvent.mouseEvent(with: type, location: ruler.convert(NSPoint(x: x, y: 12), to: nil),
                                                           modifierFlags: [], timestamp: 0, windowNumber: tab.windowNumber,
                                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                                    }
                                    func drag(_ start: CGFloat, _ end: CGFloat) {
                                        ruler.mouseDown(with: mouse(.leftMouseDown, start))
                                        ruler.mouseDragged(with: mouse(.leftMouseDragged, end))
                                        ruler.mouseUp(with: mouse(.leftMouseUp, end))
                                    }
                                    let first = ruler.margins
                                    drag(first.left, first.left + 24)
                                    guard ruler.margins == ReadingMargins(left: first.left + 24, right: first.right) else {
                                        finish("The left handle did not move independently")
                                    }
                                    let rightEdge = ruler.bounds.width - first.right
                                    drag(rightEdge, rightEdge - 36)
                                    guard ruler.margins == ReadingMargins(left: first.left + 24, right: first.right + 36) else {
                                        finish("The right handle did not move independently")
                                    }
                                    drag(ruler.bounds.midX, ruler.bounds.midX + 18)
                                    let shifted = ruler.margins
                                    guard shifted == ReadingMargins(left: first.left + 42, right: first.right + 18) else {
                                        finish("Moving the reading area changed its width")
                                    }
                                    guard let area = ruler.menu(for: mouse(.rightMouseDown, ruler.bounds.midX))?.items.last,
                                          let action = area.action, NSApp.sendAction(action, to: area.target, from: area),
                                          ruler.margins == ReadingMargins(left: shifted.left + shifted.right, right: 0) else {
                                        finish("The text area could not be docked to the right")
                                    }
                                    let expectedLeft = ruler.margins.left
                                    let expectedWidth = ruler.bounds.width - expectedLeft
                                    alignment.selectedSegment = 2
                                    _ = alignment.sendAction(alignment.action, to: alignment.target)
                                    let heightClick = NSEvent.mouseEvent(
                                        with: .leftMouseDown, location: height.convert(NSPoint(x: 12, y: expectedHeight), to: nil),
                                        modifierFlags: [], timestamp: 0, windowNumber: tab.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                                    )!
                                    height.mouseDown(with: heightClick)
                                    pane.layoutSubtreeIfNeeded()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
                                        let measure = """
                                        (() => {
                                            const main = document.querySelector('main');
                                            const rect = main.getBoundingClientRect();
                                            const theme = getComputedStyle(document.documentElement);
                                            return { width: rect.width, left: rect.left, alignment: getComputedStyle(main).textAlign,
                                                background: theme.getPropertyValue('--background'), colorScheme: theme.colorScheme };
                                        })()
                                        """
                                        pane.webView.evaluateJavaScript(measure) { value, _ in
                                            guard let values = value as? [String: Any], let measured = values["width"] as? Double,
                                                  let left = values["left"] as? Double, abs(left - expectedLeft) <= 1,
                                                  abs(measured - expectedWidth) <= 2, values["alignment"] as? String == "right",
                                                  values["background"] as? String == palette.css["--background"],
                                                  values["colorScheme"] as? String == "dark",
                                                  abs(pane.webView.bounds.height - expectedHeight) <= 1 else {
                                                finish("Web preview measured \(String(describing: value)), wanted width \(expectedWidth) and left \(expectedLeft), height \(pane.webView.bounds.height)")
                                            }
                                            secondEditor.toggleRulers()
                                            pane.layoutSubtreeIfNeeded()
                                            guard ruler.isHidden, height.isHidden, prefs.double(forKey: "PreviewLeftMargin") == expectedLeft,
                                                  prefs.double(forKey: "PreviewRightMargin") == 0,
                                                  prefs.string(forKey: "PreviewTextAlignment") == "right",
                                                  prefs.double(forKey: "PreviewReadingHeight") == expectedHeight else {
                                                finish("Hiding rulers must preserve the reading dimensions")
                                            }
                                            guard let outline = subview(of: DocumentOutline.self, in: secondEditor.view),
                                                  !outline.isHidden,
                                                  let outlineTable = subview(of: NSTableView.self, in: outline),
                                                  let outlineSearch = subview(of: NSSearchField.self, in: outline),
                                                  outlineTable.numberOfRows == 61 else {
                                                finish("The outline sidebar did not show the actual document headings")
                                            }
                                            let normalFrame = tab.frame
                                            tab.setContentSize(NSSize(width: 560, height: secondEditor.view.bounds.height))
                                            secondEditor.view.layoutSubtreeIfNeeded()
                                            outlineSearch.stringValue = "Подраздел 30"
                                            outline.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: outlineSearch))
                                            guard outlineTable.numberOfRows == 1,
                                                  outline.convert(outline.bounds, to: nil).maxX <= pane.convert(pane.bounds, to: nil).minX + 1 else {
                                                finish("Nested outline search or narrow window layout failed")
                                            }
                                            tab.setFrame(normalFrame, display: false)
                                            pane.webView.evaluateJavaScript("document.querySelector('input[data-task-line]').click()") { _, error in
                                                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) {
                                                    guard error == nil, secondDocument.text.contains("- [ ]") else {
                                                        finish("Clicking a preview task did not update the source")
                                                    }
                                                    secondEditor.setLayout(2)
                                                    secondEditor.swapPanes()
                                                    secondEditor.toggleRulers()
                                                    guard prefs.integer(forKey: "MarkdownLayout") == 2,
                                                          prefs.bool(forKey: "EditorOnRight"), prefs.bool(forKey: "OutlineVisible"),
                                                          prefs.bool(forKey: "ShowPreviewRulers") else {
                                                        finish("Layout choices were not saved")
                                                    }
                                                    let freshDocument = TextDocument()
                                                    let fresh = EditorController(document: freshDocument)
                                                    let freshView = fresh.view
                                                    guard fresh.layout == 2,
                                                          let split = subview(of: NSSplitView.self, in: freshView),
                                                          split.arrangedSubviews.first is PreviewPane,
                                                          let restoredPreview = split.arrangedSubviews.first as? PreviewPane,
                                                          restoredPreview.showsRulers,
                                                          subview(of: DocumentOutline.self, in: freshView)?.isHidden == false else {
                                                        finish("A newly created document window did not restore the layout")
                                                    }
                                                    secondDocument.autosave(withImplicitCancellability: false) { error in
                                                        guard error == nil, let red = tab.standardWindowButton(.closeButton) else {
                                                            finish("Cannot test application termination after autosave")
                                                        }
                                                        _ = NotificationCenter.default.addObserver(
                                                            forName: NSApplication.willTerminateNotification, object: NSApp, queue: nil
                                                        ) { _ in
                                                            cleanup()
                                                            print("Last document, shortcut help, saved workspace, stable toolbar, red-button quit and editable tasks passed.")
                                                        }
                                                        red.performClick(nil)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    withExtendedLifetime(delegate) { app.run() }
}
