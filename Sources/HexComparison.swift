import AppKit

// One bit per unequal offset. Skipping entire words keeps navigation bounded even
// when a long run differs or a file contains millions of single-byte differences.
struct HexComparison: Sendable {
    let left: Data
    let right: Data
    let count: Int
    let differentCount: Int
    private let words: [UInt64]

    init(left: Data, right: Data) {
        self.left = left
        self.right = right
        count = max(left.count, right.count)
        let shared = min(left.count, right.count)
        let length = count
        var bits = [UInt64](repeating: 0, count: (length + 63) / 64)
        var differences = 0
        left.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
            right.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                for block in bits.indices {
                    let start = block * 64
                    let end = min(start + 64, length)
                    let pairedEnd = max(start, min(end, shared))
                    let pairedCount = pairedEnd - start
                    var word = UInt64(0)
                    if pairedCount > 0,
                       memcmp(a.baseAddress!.advanced(by: start), b.baseAddress!.advanced(by: start), pairedCount) != 0 {
                        for i in start..<pairedEnd where a[i] != b[i] {
                            word |= 1 << (i - start)
                        }
                    }
                    if pairedEnd < end {
                        word |= (UInt64.max >> (64 - (end - pairedEnd))) << (pairedEnd - start)
                    }
                    bits[block] = word
                    differences += word.nonzeroBitCount
                }
            }
        }
        words = bits
        differentCount = differences
    }

    func differs(at offset: Int) -> Bool {
        offset >= 0 && offset < count && (words[offset / 64] & (1 << (offset % 64))) != 0
    }

    func next(after range: Range<Int>? = nil) -> Range<Int>? {
        guard let start = find(true, from: range?.upperBound ?? 0, forward: true) else { return nil }
        return start..<(find(false, from: start, forward: true) ?? count)
    }

    func previous(before range: Range<Int>) -> Range<Int>? {
        guard let end = find(true, from: range.lowerBound - 1, forward: false) else { return nil }
        return ((find(false, from: end, forward: false) ?? -1) + 1)..<(end + 1)
    }

    private func find(_ different: Bool, from offset: Int, forward: Bool) -> Int? {
        guard offset >= 0, offset < count else { return nil }
        var block = offset / 64
        let bit = offset % 64
        var mask = forward ? UInt64.max << bit : UInt64.max >> (63 - bit)
        while words.indices.contains(block) {
            let value = (different ? words[block] : ~words[block]) & mask
            if value != 0 {
                let match = block * 64 + (forward ? value.trailingZeroBitCount : 63 - value.leadingZeroBitCount)
                return match < count ? match : nil
            }
            block += forward ? 1 : -1
            mask = .max
        }
        return nil
    }
}

final class HexComparisonView: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static let width = 16
    private let comparison: HexComparison
    private let leftName: String
    private let rightName: String
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let previousButton = NSButton(title: "Предыдущее", target: nil, action: nil)
    private let nextButton = NSButton(title: "Следующее", target: nil, action: nil)
    private(set) var difference: Range<Int>?
    private var previousDifference: Range<Int>?
    private var nextDifference: Range<Int>?
    var onClose: (() -> Void)?

    init(comparison: HexComparison, leftName: String, rightName: String) {
        self.comparison = comparison
        self.leftName = leftName
        self.rightName = rightName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        let files = NSTextField(wrappingLabelWithString: "A  \(leftName) (\(comparison.left.count.formatted()) байт)\nB  \(rightName) (\(comparison.right.count.formatted()) байт)")
        files.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        files.maximumNumberOfLines = 4
        previousButton.target = self
        previousButton.action = #selector(previous)
        previousButton.toolTip = "Предыдущее отличие"
        nextButton.target = self
        nextButton.action = #selector(next)
        nextButton.toolTip = "Следующее отличие"
        let buttons = NSStackView(views: [previousButton, nextButton])
        buttons.spacing = 6

        table.setAccessibilityLabel("Побайтовое сравнение")
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = 19
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let width = ceil(("0" as NSString).size(withAttributes: [.font: font]).width * CGFloat(Self.width * 3 - 1)) + 18
        for (id, name, size) in [("offset", "Смещение", 100.0), ("A", "A · HEX", width), ("B", "B · HEX", width)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            column.width = size
            column.minWidth = size
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder

        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [files, buttons, scroll, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            files.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        reveal(comparison.next())
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        (comparison.count + Self.width - 1) / Self.width
    }

    func selectionShouldChange(in tableView: NSTableView) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let id = column?.identifier, row >= 0, row < numberOfRows(in: table) else { return nil }
        let start = row * Self.width
        let end = min(start + Self.width, comparison.count)
        let label = table.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        label.alignment = .left
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        if id.rawValue == "offset" {
            label.font = font
            label.textColor = .secondaryLabelColor
            label.stringValue = String(format: "%08X", start)
            return label
        }

        let bytes = id.rawValue == "A" ? comparison.left : comparison.right
        let present = max(0, min(end, bytes.count) - start)
        let missing = end - start - present
        var text = present > 0 ? HexByteLayout.hex(bytes[(bytes.startIndex + start)..<(bytes.startIndex + start + present)]) : ""
        if missing > 0 {
            text += (present > 0 ? " " : "") + String(repeating: "-- ", count: missing).dropLast()
        }
        let rendered = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        for offset in start..<end where comparison.differs(at: offset) {
            let current = difference?.contains(offset) == true
            rendered.addAttributes([
                .backgroundColor: current ? NSColor.selectedTextBackgroundColor : NSColor.systemYellow.withAlphaComponent(0.27),
                .foregroundColor: current ? NSColor.selectedTextColor : NSColor.labelColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: NSRange(location: (offset - start) * 3, length: 2))
        }
        label.attributedStringValue = rendered
        return label
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if let rowToReveal {
            self.rowToReveal = nil
            table.scrollRowToVisible(rowToReveal)
        }
    }

    private var rowToReveal: Int?

    private func reveal(_ range: Range<Int>?) {
        difference = range
        previousDifference = range.flatMap { comparison.previous(before: $0) }
        nextDifference = range.flatMap { comparison.next(after: $0) }
        previousButton.isEnabled = previousDifference != nil
        nextButton.isEnabled = nextDifference != nil
        if let range {
            status.stringValue = String(format: "Отличаются байты: %@   ·   0x%08X–0x%08X",
                                        comparison.differentCount.formatted(), range.lowerBound, range.upperBound - 1)
            rowToReveal = range.lowerBound / Self.width
        } else { status.stringValue = "Файлы совпадают" }
        table.reloadData()
        view.needsLayout = true
    }

    @objc private func previous() { if let previousDifference { reveal(previousDifference) } }
    @objc private func next() { if let nextDifference { reveal(nextDifference) } }

    func markSourceChanged() {
        view.window?.subtitle = "Документ A изменён · Показан снимок"
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}
