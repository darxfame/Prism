import AppKit
import Darwin

final class TextDocumentController: NSDocumentController {
    private var closedFiles: [URL] = []

    var recentlyClosedFile: URL? {
        closedFiles.first { document(for: $0) == nil && FileManager.default.fileExists(atPath: $0.path) }
    }

    override func removeDocument(_ document: NSDocument) {
        if document is TextDocument, documents.contains(where: { $0 === document }),
           let url = document.fileURL?.standardizedFileURL, url.isFileURL {
            closedFiles.removeAll { $0 == url }
            closedFiles.insert(url, at: 0)
            if closedFiles.count > 20 { closedFiles.removeLast() }
        }
        super.removeDocument(document)
    }

    func reopenClosedFile() {
        guard let url = recentlyClosedFile else { return }
        openDocument(withContentsOf: url, display: true) { [weak self] document, _, error in
            if document != nil { self?.closedFiles.removeAll { $0 == url } }
            else if let error { NSApp.presentError(error) }
        }
    }

    override func typeForContents(of url: URL) throws -> String {
        guard try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSURLErrorKey: url])
        }
        if ["md", "markdown"].contains(url.pathExtension.lowercased()) { return "net.daringfireball.markdown" }
        if url.pathExtension.lowercased() == "json" { return "public.json" }
        if ["jsonrpc", "json-rpc"].contains(url.pathExtension.lowercased()) { return "local.readwrite.jsonrpc" }
        if let type = try? super.typeForContents(of: url), documentClass(forType: type) != nil { return type }
        return "public.plain-text"
    }

    override func beginOpenPanel(_ panel: NSOpenPanel, forTypes types: [String]?,
                                 completionHandler: @escaping (Int) -> Void) {
        super.beginOpenPanel(panel, forTypes: nil, completionHandler: completionHandler)
    }
}

enum EditorEncoding: String, CaseIterable {
    case utf8, utf8BOM, utf16LE, utf16BE, windows1251

    var name: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf8BOM: return "UTF-8 BOM"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        case .windows1251: return "Windows-1251"
        }
    }

    var encoding: String.Encoding {
        switch self {
        case .utf8, .utf8BOM: return .utf8
        case .utf16LE: return .utf16LittleEndian
        case .utf16BE: return .utf16BigEndian
        case .windows1251: return .windowsCP1251
        }
    }

    func encode(_ text: String) throws -> Data {
        guard let data = text.data(using: encoding, allowLossyConversion: false) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding, userInfo: [
                NSLocalizedDescriptionKey: "Текст нельзя сохранить в кодировке «\(name)» без потери символов."
            ])
        }
        let prefix: Data
        switch self {
        case .utf8BOM: prefix = Data([0xEF, 0xBB, 0xBF])
        case .utf16LE: prefix = Data([0xFF, 0xFE])
        case .utf16BE: prefix = Data([0xFE, 0xFF])
        default: prefix = Data()
        }
        return prefix + data
    }
}

struct TextFile {
    var text = ""
    var encoding = String.Encoding.utf8
    var prefix = Data()

    init() {}

    init(data: Data, readingAs requested: EditorEncoding? = nil) throws {
        let signatures: [(Data, String.Encoding)] = [
            (Data([0x00, 0x00, 0xFE, 0xFF]), .utf32BigEndian),
            (Data([0xFF, 0xFE, 0x00, 0x00]), .utf32LittleEndian),
            (Data([0xEF, 0xBB, 0xBF]), .utf8),
            (Data([0xFE, 0xFF]), .utf16BigEndian),
            (Data([0xFF, 0xFE]), .utf16LittleEndian)
        ]
        if let (bytes, format) = signatures.first(where: { data.starts(with: $0.0) }) {
            prefix = bytes
            encoding = format
        }
        if let requested {
            guard prefix.isEmpty || encoding == requested.encoding else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            encoding = requested.encoding
        }
        guard let decoded = String(data: data.dropFirst(prefix.count), encoding: encoding),
              !decoded.unicodeScalars.contains(where: { $0.value < 32 && !(9...13).contains($0.value) && $0.value != 27 }) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        text = decoded
    }

    func data() throws -> Data {
        guard let body = text.data(using: encoding) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return prefix + body
    }
}

@objc(TextDocument)
final class TextDocument: NSDocument {
    private struct DiskStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: timespec
        let changed: timespec

        init?(_ url: URL, followingLinks: Bool = true) {
            var info = stat()
            let flags = followingLinks ? 0 : AT_SYMLINK_NOFOLLOW
            let result = url.withUnsafeFileSystemRepresentation { path in
                path.map { fstatat(AT_FDCWD, $0, &info, flags) } ?? -1
            }
            guard result == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
            changed = info.st_ctimespec
        }

        static func == (lhs: DiskStamp, rhs: DiskStamp) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
                && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
        }
    }

    private var contents = TextFile()
    private var explicitEncoding: EditorEncoding?
    private var savedBytes: Data?
    private var diskStamp: DiskStamp?
    private var reportedConflict: DiskStamp?
    private var failedAutomaticRead: DiskStamp?
    private weak var editor: EditorController?
    private weak var windowToJoin: NSWindow?

    private(set) var recoveryDraftID = UUID()
    private var recoveryWrite: DispatchWorkItem?
    private var recoveredTitle: String?

    // Explicit recovery always becomes a new, unsaved UTF-8 document.
    static func recover(_ draft: RecoveryDraft) -> TextDocument {
        let document = TextDocument()
        document.recoveryDraftID = draft.id
        document.recoveredTitle = draft.title
        document.fileType = draft.markdown ? "net.daringfireball.markdown" : "public.plain-text"
        document.displayName = "Восстановлено: " + draft.title
        document.contents.text = draft.text
        document.updateChangeCount(.changeDone)
        return document
    }

    func scheduleRecoveryDraft() {
        guard DraftRecovery.enabled, recoveryWrite == nil, hasLocalEdits else { return }
        let write = DispatchWorkItem { [weak self] in self?.flushRecoveryDraft() }
        recoveryWrite = write
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2), execute: write)
    }

    func flushRecoveryDraft() {
        recoveryWrite?.cancel()
        recoveryWrite = nil
        guard DraftRecovery.enabled, hasLocalEdits else { return }
        let name = fileURL?.lastPathComponent ?? recoveredTitle ?? displayName ?? "Без названия"
        let safeName = name.components(separatedBy: .controlCharacters).joined(separator: " ")
        DraftRecovery.shared.record(RecoveryDraft(id: recoveryDraftID, updated: Date(),
                                                  title: String(safeName.prefix(160)), markdown: isMarkdown, text: text))
    }

    override func close() {
        flushRecoveryDraft()
        super.close()
    }

    var workspaceDiskSnapshot: Data? { savedBytes }
    var text: String { contents.text }
    var summaryEncoding: (encoding: String.Encoding, bomBytes: Int) { (contents.encoding, contents.prefix.count) }

    var encodingLabel: String {
        switch contents.encoding {
        case .utf8: return contents.prefix.isEmpty ? "UTF-8" : "UTF-8 BOM"
        case .utf16LittleEndian: return "UTF-16 LE"
        case .utf16BigEndian: return "UTF-16 BE"
        case .utf32LittleEndian: return "UTF-32 LE"
        case .utf32BigEndian: return "UTF-32 BE"
        default: return String.localizedName(of: contents.encoding)
        }
    }
    var fileExtension: String { fileURL?.pathExtension.lowercased() ?? "" }
    var isJSONRPC: Bool { ["jsonrpc", "json-rpc"].contains(fileExtension) }
    var isJSON: Bool { fileExtension == "json" || isJSONRPC }
    var isMarkdown: Bool {
        guard fileURL != nil else { return fileType == nil || fileType == "net.daringfireball.markdown" }
        return ["md", "markdown"].contains(fileExtension)
    }

    override class var autosavesInPlace: Bool { true }
    override class var preservesVersions: Bool { false }

    override var fileURL: URL? {
        didSet {
            if let editor, editor.isViewLoaded {
                if editor.sourceLanguage.usesAutomaticExtension,
                   oldValue?.pathExtension.lowercased() != fileURL?.pathExtension.lowercased() {
                    editor.refreshSourceLanguage()
                }
                (editor.view.window as? DocumentWindow)?.refreshWorkspaceControls()
                (editor.view.window as? DocumentWindow)?.prismTabs?.refresh()
            }
        }
    }

    override func read(from url: URL, ofType typeName: String) throws {
        let stamp = DiskStamp(url)
        try super.read(from: url, ofType: typeName)
        diskStamp = stamp
        storeVersion(of: url)
    }

    override func read(from data: Data, ofType typeName: String) throws {
        contents = try TextFile(data: data, readingAs: explicitEncoding)
        savedBytes = data
        editor?.reloadDocument()
    }

    override func data(ofType typeName: String) throws -> Data {
        try contents.data()
    }

    func readExplicitly(from url: URL, as format: EditorEncoding) throws {
        guard let before = DiskStamp(url) else { throw CocoaError(.fileReadNoSuchFile) }
        let bytes = try LocalEditorFile.read(url, limit: 64 * 1024 * 1024)
        let decoded = try TextFile(data: bytes, readingAs: format)
        guard DiskStamp(url) == before else { throw CocoaError(.fileReadUnknown) }
        explicitEncoding = format
        contents = decoded
        savedBytes = bytes
        diskStamp = before
        fileURL = url
        fileModificationDate = Date(timeIntervalSince1970: Double(before.modified.tv_sec)
                                    + Double(before.modified.tv_nsec) / 1_000_000_000)
        storeVersion(of: url)
    }

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let editor else { throw CocoaError(.featureUnsupported) }
        return try editor.printOperation(settings: printSettings)
    }

    override func writeSafely(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) throws {
        let writesOriginal = saveOperation == .saveOperation || saveOperation == .saveAsOperation
            || saveOperation == .autosaveInPlaceOperation
        if writesOriginal, fileURL?.standardizedFileURL == url.standardizedFileURL,
           let savedBytes, (try? LocalEditorFile.read(url, limit: savedBytes.count)) != savedBytes {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
                NSURLErrorKey: url,
                NSLocalizedDescriptionKey: "Файл изменился на диске",
                NSLocalizedRecoverySuggestionErrorKey: "Сохраните правки в копию или сравните исходный файл с открытым текстом."
            ])
        }
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
        if [.saveOperation, .saveAsOperation, .autosaveInPlaceOperation].contains(saveOperation) {
            savedBytes = try contents.data()
            diskStamp = DiskStamp(url)
            storeVersion(of: url)
            if saveOperation != .autosaveInPlaceOperation || !isDraft {
                recoveryWrite?.cancel()
                recoveryWrite = nil
                DraftRecovery.shared.discardAfterSave(recoveryDraftID)
            }
        }
    }

    func validateWorkspaceReplacement(from original: String, to updated: String, at url: URL?,
                                      previewBytes: Data?) throws {
        guard fileURL?.standardizedFileURL == url, text.utf8.elementsEqual(original.utf8) else {
            throw WorkspaceSearchError.changed
        }
        if let url {
            // A dirty buffer can still match the preview after its backing file changed.
            guard let savedBytes, previewBytes == nil || previewBytes == savedBytes,
                  url.resolvingSymlinksInPath().standardizedFileURL == url,
                  (try? LocalEditorFile.read(url, limit: savedBytes.count)) == savedBytes else {
                throw WorkspaceSearchError.changed
            }
        }
        var encoded = contents
        encoded.text = updated
        _ = try encoded.data()
    }

    private var hasLocalEdits: Bool { isDocumentEdited || hasUnautosavedChanges }

    func checkForDiskChanges() {
        guard let url = fileURL, let stamp = DiskStamp(url, followingLinks: false), stamp != diskStamp else { return }
        guard hasLocalEdits else {
            guard stamp != failedAutomaticRead else { return }
            do { try reloadFromDisk() }
            catch { failedAutomaticRead = stamp }
            return
        }
        guard stamp != reportedConflict, let window = editor?.view.window,
              window.isKeyWindow, window.attachedSheet == nil else { return }
        reportedConflict = stamp
        let alert = NSAlert()
        alert.messageText = "Файл изменился на диске"
        alert.informativeText = "Можно сравнить обе версии без записи, оставить правки, сохранить их в новый файл или перечитать диск со сбросом правок."
        alert.addButton(withTitle: "Оставить правки")
        alert.addButton(withTitle: "Сохранить как…")
        alert.addButton(withTitle: "Сравнить с диском…")
        alert.addButton(withTitle: "Перечитать с диска")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.fileURL == url else { return }
            if response == .alertSecondButtonReturn {
                self.saveAs(nil)
            } else if response == .alertThirdButtonReturn {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.fileURL == url else { return }
                    self.editor?.compareWithDisk()
                }
            } else if response.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3 {
                self.reloadAndPresentError(discardLocalEdits: true)
            }
        }
    }

    func requestDiskReload() {
        guard let url = fileURL, let window = editor?.view.window else { return }
        guard hasLocalEdits else {
            reloadAndPresentError()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Перечитать файл с диска?"
        alert.informativeText = "Несохранённые правки в этой вкладке будут сброшены."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Перечитать")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self, self.fileURL == url else { return }
            self.reloadAndPresentError(discardLocalEdits: true)
        }
    }

    private func reloadAndPresentError(discardLocalEdits: Bool = false) {
        do {
            try reloadFromDisk(discardLocalEdits: discardLocalEdits)
        } catch {
            presentError(error)
        }
    }

    func reloadFromDisk(discardLocalEdits: Bool = false) throws {
        // AppKit runs this document's saves on the main thread as well.
        guard (discardLocalEdits || !hasLocalEdits), let url = fileURL else { return }
        let (bytes, stamp, modificationDate) = try readDiskSnapshot(at: url)
        if bytes == savedBytes && !hasLocalEdits {
            if stamp != diskStamp { fileModificationDate = modificationDate }
            diskStamp = stamp
            failedAutomaticRead = nil
            return
        }
        let decoded = try TextFile(data: bytes, readingAs: explicitEncoding)
        guard DiskStamp(url, followingLinks: false) == stamp else { throw Self.diskReadChanged(url) }
        if discardLocalEdits, hasLocalEdits {
            flushRecoveryDraft()
            recoveryDraftID = UUID()
        }
        diskStamp = stamp
        contents = decoded
        savedBytes = bytes
        failedAutomaticRead = nil
        fileModificationDate = modificationDate
        storeVersion(of: url)
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
        editor?.reloadDocument(preservingSelection: true)
    }

    private static func diskReadChanged(_ url: URL) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [
            NSURLErrorKey: url,
            NSLocalizedDescriptionKey: "Файл изменился во время чтения. Повторите попытку."
        ])
    }

    private func readDiskSnapshot(at url: URL, limit: Int = Int.max - 1) throws -> (Data, DiskStamp, Date) {
        guard let before = DiskStamp(url, followingLinks: false) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError, userInfo: [
                NSURLErrorKey: url,
                NSLocalizedDescriptionKey: "Файл недоступен или заменён ссылкой."
            ])
        }
        let bytes = try LocalEditorFile.read(url, limit: limit)
        let modification = Date(timeIntervalSince1970: Double(before.modified.tv_sec)
                                + Double(before.modified.tv_nsec) / 1_000_000_000)
        guard DiskStamp(url, followingLinks: false) == before else { throw Self.diskReadChanged(url) }
        return (bytes, before, modification)
    }

    func diskComparison() throws -> (disk: String, editor: String) {
        guard let url = fileURL else { throw CocoaError(.fileReadNoSuchFile) }
        let limit = 4 * 1024 * 1024
        let live = text
        guard live.utf8.count <= limit else { throw Self.diskComparisonTooLarge }
        let bytes: Data
        let stamp: DiskStamp
        do {
            (bytes, stamp, _) = try readDiskSnapshot(at: url, limit: limit)
        } catch EditorExtensionError.size {
            throw Self.diskComparisonTooLarge
        }
        let disk = try TextFile(data: bytes, readingAs: explicitEncoding).text
        // The reused line-diff algorithm needs bounded input even if most bytes are newlines.
        guard LineIndex(disk).starts.count + LineIndex(live).starts.count <= 12_000 else {
            throw Self.diskComparisonTooLarge
        }
        guard DiskStamp(url, followingLinks: false) == stamp else { throw Self.diskReadChanged(url) }
        return (disk, live)
    }

    private static var diskComparisonTooLarge: NSError {
        NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError, userInfo: [
            NSLocalizedDescriptionKey: "Сравнение с диском поддерживает до 4 МБ на версию и до 12 000 строк суммарно."
        ])
    }

    private func storeVersion(of url: URL) {
        do {
            try VersionHistory.shared.record(contents.text, for: url)
        } catch {
            NSLog("Could not save version history: %@", error.localizedDescription)
        }
    }

    func replaceText(with text: String) {
        guard !text.utf8.elementsEqual(contents.text.utf8) else { return }
        contents.text = text
        // Autosave can split an undo group, so an undo is also a new on-disk change.
        updateChangeCount(.changeDone)
        scheduleRecoveryDraft()
    }

    override func makeWindowControllers() {
        windowToJoin = NSApp.keyWindow.flatMap { $0.windowController?.document is TextDocument ? $0 : nil }
        let controller = EditorController(document: self)
        editor = controller
        let window = DocumentWindow(contentViewController: controller)
        window.ownEditor = controller
        window.appearance = ThemeConfiguration.savedAppearance.name.flatMap(NSAppearance.init(named:))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.acceptsMouseMovedEvents = true
        window.configureToolbar()
        let close = window.standardWindowButton(.closeButton)
        close?.target = NSApp.delegate
        close?.action = #selector(ApplicationDelegate.quitApplication(_:))
        window.setContentSize(NSSize(width: 1100, height: 730))
        window.minSize = NSSize(width: 460, height: 320)
        window.tabbingIdentifier = "ReadWrite.Documents"
        window.tabbingMode = .preferred
        window.center()
        addWindowController(NSWindowController(window: window))
    }

    func prepareSessionWindow() -> DocumentWindow? {
        if windowControllers.isEmpty { makeWindowControllers() }
        windowToJoin = nil
        return windowControllers.first?.window as? DocumentWindow
    }

    override var windowForSheet: NSWindow? {
        (windowControllers.first?.window as? DocumentWindow)?.rightWorkspace?.host ?? super.windowForSheet
    }

    override func showWindows() {
        let own = windowControllers.first?.window as? DocumentWindow
        if let own, let workspace = own.rightWorkspace {
            workspace.selectRight(own)
            return
        }
        if let window = own, window.prismTabs == nil {
            if let parent = windowToJoin as? DocumentWindow, parent !== window, parent.isVisible,
               !window.isVisible, !parent.isPostIt, let group = parent.prismTabs {
                group.insert(window)
            } else if windowToJoin == nil, !window.isVisible, window.isStandalone,
                      UserDefaults.standard.bool(forKey: "PrismSmoothTabs") {
                PrismWindowTabs().insert(window)
            } else if let parent = windowToJoin, parent !== window, parent.isVisible, !window.isVisible,
                      parent.tabbingMode != .disallowed, parent.tabGroup?.windows.contains(window) != true {
                parent.addTabbedWindow(window, ordered: .above)
            }
        }
        windowToJoin = nil
        super.showWindows()
        if let own, let group = own.prismTabs { group.select(own) }
        if let fileURL { LastDocument().remember(fileURL) }
    }
}
