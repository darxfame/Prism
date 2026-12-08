import AppKit
import Darwin

final class TextDocumentController: NSDocumentController {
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

struct TextFile {
    var text = ""
    var encoding = String.Encoding.utf8
    var prefix = Data()

    init() {}

    init(data: Data) throws {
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

        init?(_ url: URL) {
            var info = stat()
            let result = url.withUnsafeFileSystemRepresentation { path in
                path.map { fstatat(AT_FDCWD, $0, &info, 0) } ?? -1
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
    private var savedBytes: Data?
    private var diskStamp: DiskStamp?
    private weak var editor: EditorController?
    private weak var windowToJoin: NSWindow?

    var text: String { contents.text }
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
                (editor.view.window as? DocumentWindow)?.refreshWorkspaceControls()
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
        contents = try TextFile(data: data)
        savedBytes = data
        editor?.reloadDocument()
    }

    override func data(ofType typeName: String) throws -> Data {
        try contents.data()
    }

    override func writeSafely(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) throws {
        let writesOriginal = saveOperation == .saveOperation || saveOperation == .autosaveInPlaceOperation
        if writesOriginal, fileURL?.standardizedFileURL == url.standardizedFileURL,
           let savedBytes, (try? Data(contentsOf: url)) != savedBytes {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
                NSURLErrorKey: url,
                NSLocalizedDescriptionKey: "Файл изменился на диске",
                NSLocalizedRecoverySuggestionErrorKey: "Сохраните правки в копию или сравните исходный файл с открытым текстом."
            ])
        }
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
        if [.saveOperation, .saveAsOperation, .autosaveInPlaceOperation].contains(saveOperation) {
            savedBytes = try contents.data()
            storeVersion(of: url)
        }
    }

    private var hasLocalEdits: Bool { isDocumentEdited || hasUnautosavedChanges }

    func checkForDiskChanges() {
        guard !hasLocalEdits, let url = fileURL, let stamp = DiskStamp(url), stamp != diskStamp else { return }
        try? reloadFromDisk()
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
        guard let stamp = DiskStamp(url) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: url])
        }
        let bytes = try Data(contentsOf: url)
        let documentURL = url as NSURL
        documentURL.removeAllCachedResourceValues()
        let metadata = try documentURL.resourceValues(forKeys: [.contentModificationDateKey])
        let modificationDate = metadata[.contentModificationDateKey] as? Date
        guard DiskStamp(url) == stamp else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSURLErrorKey: url,
                NSLocalizedDescriptionKey: "Файл изменился во время чтения. Повторите попытку."
            ])
        }
        if bytes == savedBytes && !hasLocalEdits {
            if stamp != diskStamp { fileModificationDate = modificationDate }
            diskStamp = stamp
            return
        }
        diskStamp = stamp
        contents = try TextFile(data: bytes)
        savedBytes = bytes
        fileModificationDate = modificationDate
        storeVersion(of: url)
        undoManager?.removeAllActions()
        updateChangeCount(.changeCleared)
        editor?.reloadDocument(preservingSelection: true)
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
    }

    override func makeWindowControllers() {
        windowToJoin = NSApp.keyWindow.flatMap { $0.windowController?.document is TextDocument ? $0 : nil }
        let controller = EditorController(document: self)
        editor = controller
        let window = DocumentWindow(contentViewController: controller)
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

    override func showWindows() {
        if let parent = windowToJoin, let window = windowControllers.first?.window,
           parent !== window, parent.isVisible, !window.isVisible,
           parent.tabGroup?.windows.contains(window) != true {
            parent.addTabbedWindow(window, ordered: .above)
        }
        windowToJoin = nil
        super.showWindows()
        if let fileURL { LastDocument().remember(fileURL) }
    }
}
