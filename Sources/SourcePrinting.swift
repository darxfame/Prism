import AppKit

struct SourcePrintOptions: Codable {
    struct Margins: Codable {
        var top = 20
        var left = 20
        var right = 20
        var bottom = 20

        static let millimeters = [5, 8, 10, 12, 15, 18, 20, 25, 30, 35, 40, 45, 50]
        var valid: Bool { [top, left, right, bottom].allSatisfy(Self.millimeters.contains) }
    }

    private static let key = "PrismSourcePrintOptions.v1"
    var numbers = false
    var title = false
    var pages = false
    var margins: Margins?

    static func read(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key), data.count < 4096,
              var options = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if options.margins?.valid == false { options.margins = nil }
        return options
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    func apply(to info: NSPrintInfo) {
        if let margins {
            // Reserve a usable body even on unusual custom paper sizes.
            func fit(_ first: Int, _ second: Int, paper: CGFloat) -> (CGFloat, CGFloat) {
                let left = CGFloat(first) * 72 / 25.4
                let right = CGFloat(second) * 72 / 25.4
                let factor = min(1, max(0, paper - 72) / (left + right))
                return (left * factor, right * factor)
            }
            (info.leftMargin, info.rightMargin) = fit(margins.left, margins.right, paper: info.paperSize.width)
            (info.topMargin, info.bottomMargin) = fit(margins.top, margins.bottom, paper: info.paperSize.height)
        }
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = title || pages
        info.horizontalPagination = .clip
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
    }
}

final class SourcePrintView: NSTextView {
    private let printStorage: NSTextStorage
    private let lineIndex: LineIndex
    private let options: SourcePrintOptions
    private let fileTitle: String
    private let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
    private let gutter: CGFloat

    init(text: String, title: String, options: SourcePrintOptions, info: NSPrintInfo) {
        lineIndex = LineIndex(text)
        self.options = options
        fileTitle = String(title.components(separatedBy: .controlCharacters).joined(separator: " ").prefix(160))
        gutter = options.numbers ? CGFloat(max(2, String(lineIndex.starts.count).count)) * 6 + 12 : 0
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let paragraph = SourceTabWidth.paragraphStyle(font: font)
        printStorage = NSTextStorage(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.black, .paragraphStyle: paragraph
        ])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        printStorage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 100), textContainer: container)
        isEditable = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
        drawsBackground = false
        textContainer?.widthTracksTextView = false
        textContainer?.heightTracksTextView = false
        textContainerInset = NSSize(width: gutter, height: 0)
        prepareWidth(info)
    }

    required init?(coder: NSCoder) { nil }

    private func prepareWidth(_ info: NSPrintInfo) {
        guard let layout = layoutManager, let container = textContainer else { return }
        let pageWidth = info.paperSize.width - info.leftMargin - info.rightMargin
        let width = max(gutter * 2 + 20, pageWidth / max(0.1, info.scalingFactor))
        let size = NSSize(width: width - gutter * 2, height: CGFloat.greatestFiniteMagnitude)
        if container.size != size { container.size = size }
        layout.ensureLayout(for: container)
        let body = layout.usedRect(for: container).maxY
        let extra = layout.extraLineFragmentUsedRect.maxY
        setFrameSize(NSSize(width: width, height: max(16, ceil(max(body, extra)))))
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo { prepareWidth(info) }
        return super.knowsPageRange(range)
    }

    override var printJobTitle: String { fileTitle.isEmpty ? "Исходник Prism" : fileTitle }

    override var pageHeader: NSAttributedString {
        caption(options.title ? fileTitle : "")
    }

    override var pageFooter: NSAttributedString {
        let page = max(1, NSPrintOperation.current?.currentPage ?? 1)
        return caption(options.pages ? "Страница \(page)" : "")
    }

    private func caption(_ title: String) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.black])
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard options.numbers, let layout = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let area = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
        // Use the entire container width even for a redraw clipped to the number gutter.
        let visible = NSRect(x: 0, y: area.minY, width: container.size.width, height: area.height)
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container)
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.darkGray]
        func drawNumber(_ row: Int, in fragment: NSRect) {
            let number = String(row + 1) as NSString
            let size = number.size(withAttributes: attributes)
            number.draw(at: NSPoint(x: origin.x - 6 - size.width, y: origin.y + fragment.midY - size.height / 2),
                        withAttributes: attributes)
        }
        if glyphs.length > 0 {
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, glyphRange, _ in
                guard glyphRange.length > 0 else { return }
                let index = layout.characterIndexForGlyph(at: glyphRange.location)
                let row = self.lineIndex.line(containing: index)
                if self.lineIndex.starts[row] == index { drawNumber(row, in: used) }
            }
        }
        let extra = layout.extraLineFragmentUsedRect
        if lineIndex.starts.last == lineIndex.length, extra.height > 0,
           extra.maxY > visible.minY, extra.minY < visible.maxY {
            drawNumber(lineIndex.starts.count - 1, in: extra)
        }
    }
}

final class SourcePrintSettings: NSWindowController {
    private let numbers = NSButton(checkboxWithTitle: "Печатать номера строк", target: nil, action: nil)
    private let fileTitle = NSButton(checkboxWithTitle: "Имя файла вверху страницы", target: nil, action: nil)
    private let pages = NSButton(checkboxWithTitle: "Номер страницы внизу", target: nil, action: nil)
    private let custom = NSButton(checkboxWithTitle: "Свои поля (мм)", target: nil, action: nil)
    private let edges = [NSPopUpButton(), NSPopUpButton(), NSPopUpButton(), NSPopUpButton()]

    init() {
        super.init(window: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 252),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false))
        window?.title = "Печать исходника"
        window?.isReleasedWhenClosed = false
        custom.target = self
        custom.action = #selector(updateControls)
        let fields = NSStackView()
        fields.spacing = 12
        for (name, picker) in zip(["Верх", "Слева", "Справа", "Низ"], edges) {
            picker.addItems(withTitles: SourcePrintOptions.Margins.millimeters.map(String.init))
            picker.setAccessibilityLabel(name + ", миллиметры")
            let field = NSStackView(views: [NSTextField(labelWithString: name), picker])
            field.orientation = .vertical
            field.alignment = .leading
            fields.addArrangedSubview(field)
        }
        let apply = NSButton(title: "Сохранить настройки", target: self, action: #selector(save))
        apply.keyEquivalent = "\r"
        let defaults = NSButton(title: "По умолчанию", target: self, action: #selector(reset))
        let body = NSStackView(views: [numbers, fileTitle, pages, custom, fields, NSStackView(views: [defaults, apply])])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window?.contentView else { return }
        root.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            body.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16)
        ])
        applyControls(SourcePrintOptions.read())
        window?.center()
    }

    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true { applyControls(SourcePrintOptions.read()) }
        super.showWindow(sender)
    }

    private func applyControls(_ options: SourcePrintOptions) {
        numbers.state = options.numbers ? .on : .off
        fileTitle.state = options.title ? .on : .off
        pages.state = options.pages ? .on : .off
        custom.state = options.margins == nil ? .off : .on
        let margins = options.margins ?? .init()
        for (value, picker) in zip([margins.top, margins.left, margins.right, margins.bottom], edges) {
            picker.selectItem(withTitle: String(value))
        }
        updateControls()
    }

    @objc private func updateControls() {
        edges.forEach { $0.isEnabled = custom.state == .on }
    }

    @objc private func reset() { applyControls(.init()) }

    @objc private func save() {
        var options = SourcePrintOptions(numbers: numbers.state == .on, title: fileTitle.state == .on,
                                         pages: pages.state == .on)
        if custom.state == .on {
            let values = edges.map { Int($0.titleOfSelectedItem ?? "") ?? 20 }
            options.margins = .init(top: values[0], left: values[1], right: values[2], bottom: values[3])
        }
        options.save()
        close()
    }
}
