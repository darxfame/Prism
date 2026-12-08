import AppKit
import WebKit

final class PreviewPane: NSView {
    let webView: WKWebView
    private let ruler = ReadingRuler()
    private let height = HeightRuler()
    private let heightLabel = NSTextField(labelWithString: "")
    private let reset = NSButton()
    private let alignment = NSSegmentedControl()
    private let defaults = UserDefaults.standard
    private var readingHeight: Double
    private var customMargins: ReadingMargins?
    private var automaticWidth: Double
    private var textAlignment: ReadingAlignment
    var onReadingLayout: ((ReadingMargins, ReadingAlignment) -> Void)?
    var onResize: (() -> Void)?

    var showsRulers: Bool {
        didSet {
            defaults.set(showsRulers, forKey: "ShowPreviewRulers")
            setRulerVisibility()
            needsLayout = true
        }
    }

    init(webView: WKWebView) {
        self.webView = webView
        let storedWidth = defaults.double(forKey: "PreviewReadingWidth")
        automaticWidth = storedWidth > 0 ? storedWidth : 760
        readingHeight = defaults.double(forKey: "PreviewReadingHeight")
        if defaults.object(forKey: "PreviewLeftMargin") != nil, defaults.object(forKey: "PreviewRightMargin") != nil {
            customMargins = ReadingMargins(left: defaults.double(forKey: "PreviewLeftMargin"),
                                           right: defaults.double(forKey: "PreviewRightMargin"))
        }
        textAlignment = ReadingAlignment(rawValue: defaults.string(forKey: "PreviewTextAlignment") ?? "") ?? .left
        showsRulers = defaults.bool(forKey: "ShowPreviewRulers")
        super.init(frame: .zero)
        addSubview(webView)
        ruler.onChange = { [weak self] value in
            guard let self else { return }
            self.customMargins = value
            self.defaults.set(value.left, forKey: "PreviewLeftMargin")
            self.defaults.set(value.right, forKey: "PreviewRightMargin")
            self.applyReadingLayout()
        }
        height.onChange = { [weak self] value in
            guard let self else { return }
            self.readingHeight = value
            self.defaults.set(value, forKey: "PreviewReadingHeight")
            self.needsLayout = true
        }
        heightLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        heightLabel.textColor = .secondaryLabelColor

        alignment.segmentCount = ReadingAlignment.allCases.count
        alignment.target = self
        alignment.action = #selector(changeAlignment)
        alignment.trackingMode = .selectOne
        alignment.controlSize = .small
        alignment.segmentStyle = .roundRect
        alignment.setAccessibilityLabel("Выравнивание текста")
        for (index, value) in ReadingAlignment.allCases.enumerated() {
            let image = NSImage(systemSymbolName: value.symbol, accessibilityDescription: value.title)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular, scale: .small))
            alignment.setImage(image, forSegment: index)
            alignment.setToolTip(value.title, forSegment: index)
        }
        alignment.selectedSegment = ReadingAlignment.allCases.firstIndex(of: textAlignment) ?? 0

        reset.target = self
        reset.action = #selector(resetRulers)
        reset.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "Сбросить линейки")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular, scale: .small))
        reset.imagePosition = .imageOnly
        reset.toolTip = "Сбросить поля, высоту и выравнивание"
        reset.setAccessibilityLabel("Сбросить линейки")
        reset.isBordered = false
        reset.controlSize = .small
        [ruler, height, heightLabel, alignment, reset].forEach(addSubview)
        setRulerVisibility()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let bar: CGFloat = showsRulers ? 46 : 0
        let gutter: CGFloat = showsRulers ? 32 : 0
        let availableHeight = max(0, bounds.height - bar)
        let visibleHeight = readingHeight > 0 ? min(readingHeight, availableHeight) : availableHeight
        let nextFrame = NSRect(x: gutter, y: availableHeight - visibleHeight,
                               width: max(0, bounds.width - gutter), height: visibleHeight)
        if webView.frame != nextFrame {
            webView.frame = nextFrame
            applyReadingLayout()
            onResize?()
        }
        guard showsRulers else { return }
        ruler.frame = NSRect(x: gutter, y: availableHeight, width: nextFrame.width, height: 22)
        updateRuler()
        alignment.frame = NSRect(x: gutter + 4, y: availableHeight + 24, width: min(81, max(0, bounds.width - gutter - 36)), height: 18)
        heightLabel.stringValue = "\(Int(visibleHeight)) пт"
        heightLabel.isHidden = readingHeight <= 0 || bounds.width < 190
        heightLabel.frame = NSRect(x: bounds.width - 79, y: availableHeight + 26, width: 48, height: 15)
        reset.frame = NSRect(x: bounds.width - 26, y: availableHeight + 23, width: 22, height: 21)
        height.frame = NSRect(x: 2, y: 0, width: gutter - 3, height: availableHeight)
        height.visibleHeight = visibleHeight
    }

    func applyReadingLayout() {
        updateRuler()
        onReadingLayout?(ruler.margins, textAlignment)
    }

    private func updateRuler() {
        let width = webView.bounds.width
        ruler.margins = customMargins?.fitted(to: width)
            ?? .automatic(in: width, maximum: automaticWidth * webView.pageZoom)
    }

    private func setRulerVisibility() {
        [ruler, height, heightLabel, alignment, reset].forEach { $0.isHidden = !showsRulers }
    }

    @objc private func changeAlignment() {
        guard ReadingAlignment.allCases.indices.contains(alignment.selectedSegment) else { return }
        textAlignment = ReadingAlignment.allCases[alignment.selectedSegment]
        defaults.set(textAlignment.rawValue, forKey: "PreviewTextAlignment")
        applyReadingLayout()
    }

    @objc private func resetRulers() {
        automaticWidth = 760
        readingHeight = 0
        customMargins = nil
        textAlignment = .left
        alignment.selectedSegment = 0
        defaults.removeObject(forKey: "PreviewReadingWidth")
        defaults.removeObject(forKey: "PreviewReadingHeight")
        defaults.removeObject(forKey: "PreviewLeftMargin")
        defaults.removeObject(forKey: "PreviewRightMargin")
        defaults.removeObject(forKey: "PreviewTextAlignment")
        applyReadingLayout()
        needsLayout = true
    }
}
