import AppKit

struct ThemePalette {
    let start: NSColor
    let end: NSColor
    let accent: NSColor

    enum Preset: String, CaseIterable {
        case forest = "Лес"
        case graphite = "Графит"
        case ocean = "Океан"
        case paper = "Тёплая бумага"
        case lilac = "Сирень"
        case dawn = "Рассвет"

        func palette(dark: Bool) -> ThemePalette {
            let colors: [String]
            switch (self, dark) {
            case (.forest, false): colors = ["E6EEE4", "F6F7F0", "AA4814"]
            case (.forest, true): colors = ["2D3D34", "161F1A", "FF9555"]
            case (.graphite, false): colors = ["E9EBF0", "FAFAFC", "4C60AA"]
            case (.graphite, true): colors = ["2F3340", "191B22", "A8B6F9"]
            case (.ocean, false): colors = ["E0EDF1", "F3FAFC", "126A87"]
            case (.ocean, true): colors = ["213A46", "111E2B", "77D3F0"]
            case (.paper, false): colors = ["F2E8D6", "FFF8E8", "884822"]
            case (.paper, true): colors = ["41362B", "241C18", "F5BA79"]
            case (.lilac, false): colors = ["EBE6F3", "FBF7FD", "69418E"]
            case (.lilac, true): colors = ["392F48", "211C2C", "D6ABF5"]
            case (.dawn, false): colors = ["F3E4E7", "FFF7F5", "963C56"]
            case (.dawn, true): colors = ["412F37", "261B25", "F2A9BA"]
            }
            return ThemePalette(colors: colors)
        }
    }

    private static let defaults = UserDefaults.standard
    static let didChange = Notification.Name("ReadWriteThemeDidChange")

    static func modeKey(dark: Bool) -> String { dark ? "ThemeDarkPalette" : "ThemeLightPalette" }

    static func palette(dark: Bool) -> ThemePalette {
        guard let values = defaults.stringArray(forKey: modeKey(dark: dark)), values.count == 3 else {
            return Preset.forest.palette(dark: dark)
        }
        return ThemePalette(colors: values)
    }

    static func current(for appearance: NSAppearance) -> ThemePalette {
        palette(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }

    init(start: NSColor, end: NSColor, accent: NSColor) {
        self.start = start
        self.end = end
        self.accent = accent
    }

    private init(colors: [String]) {
        start = Self.color(colors[0])
        end = Self.color(colors[1])
        accent = Self.color(colors[2])
    }

    var colors: [NSColor] { [start, end, accent] }

    fileprivate func store(dark: Bool) {
        Self.defaults.set(colors.map(Self.hex), forKey: Self.modeKey(dark: dark))
    }

    var identifier: [String] { colors.map(Self.hex) }

    var ink: NSColor? {
        let middle = start.blended(withFraction: 0.5, of: end) ?? start
        let luminance = Self.luminance(middle)
        return luminance > 0.18 ? NSColor(srgbRed: 0.075, green: 0.11, blue: 0.09, alpha: 1)
            : NSColor(srgbRed: 0.94, green: 0.96, blue: 0.95, alpha: 1)
    }

    var css: [String: String] {
        let middle = start.blended(withFraction: 0.5, of: end) ?? start
        let ink = self.ink ?? .labelColor
        let muted = ink.blended(withFraction: 0.25, of: middle) ?? ink
        let code = middle.blended(withFraction: 0.10, of: ink) ?? middle
        let link = Self.contrast(accent, middle) >= 4.5 ? accent : ink
        return ["--background": "#" + Self.hex(start), "--end": "#" + Self.hex(end),
                "--marker": "#" + Self.hex(accent), "--text": "#" + Self.hex(ink),
                "--muted": "#" + Self.hex(muted), "--code": "#" + Self.hex(code),
                "--link": "#" + Self.hex(link), "--edge": "#" + Self.hex(ink) + "42"]
    }

    private static func color(_ hex: String) -> NSColor {
        let number = UInt32(hex, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((number >> 16) & 255) / 255,
                       green: CGFloat((number >> 8) & 255) / 255,
                       blue: CGFloat(number & 255) / 255, alpha: 1)
    }

    private static func hex(_ color: NSColor) -> String {
        guard let color = color.usingColorSpace(.sRGB) else { return "000000" }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    private static func contrast(_ first: NSColor, _ second: NSColor) -> CGFloat {
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func applyAppearance() {
        let selection = ThemeConfiguration.savedAppearance
        let appearance = selection.name.flatMap(NSAppearance.init(named:))
        NSApp.appearance = appearance
        for window in NSApp.windows where window.contentView is WorkspaceBackground {
            window.appearance = appearance
        }
    }
}

struct ThemeConfiguration: Equatable {
    enum Appearance: Int, CaseIterable {
        case system, light, dark

        var label: String {
            switch self {
            case .system: return "Система"
            case .light: return "Светлая"
            case .dark: return "Тёмная"
            }
        }

        var name: NSAppearance.Name? {
            switch self {
            case .system: return nil
            case .light: return .aqua
            case .dark: return .darkAqua
            }
        }
    }

    static var savedAppearance: Appearance {
        Appearance(rawValue: UserDefaults.standard.integer(forKey: "ThemeAppearance")) ?? .system
    }

    var appearance = savedAppearance
    var light = ThemePalette.palette(dark: false)
    var dark = ThemePalette.palette(dark: true)

    subscript(dark useDark: Bool) -> ThemePalette {
        get { useDark ? dark : light }
        set {
            if useDark { dark = newValue } else { light = newValue }
        }
    }

    func apply() {
        UserDefaults.standard.set(appearance.rawValue, forKey: "ThemeAppearance")
        light.store(dark: false)
        dark.store(dark: true)
        ThemePalette.applyAppearance()
        NotificationCenter.default.post(name: ThemePalette.didChange, object: nil)
    }

    static func == (left: Self, right: Self) -> Bool {
        left.appearance == right.appearance && left.light.identifier == right.light.identifier
            && left.dark.identifier == right.dark.identifier
    }
}

enum SourceLineNumbersPreference {
    static let didChange = Notification.Name("PrismSourceLineNumbersDidChange")
    private static let key = "ShowSourceLineNumbers"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }

    static func set(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        UserDefaults.standard.set(enabled, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

enum SourceAutoIndent {
    private static let key = "SourceAutoIndent"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

enum SourceTabWidth {
    static let didChange = Notification.Name("PrismSourceTabWidthDidChange")
    static let options = 1...16
    private static let key = "SourceTabWidth"

    static var value: Int {
        let saved = UserDefaults.standard.integer(forKey: key)
        return options.contains(saved) ? saved : 4
    }

    static func set(_ width: Int) {
        guard options.contains(width), value != width else { return }
        UserDefaults.standard.set(width, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func paragraphStyle(font: NSFont, width: Int = value) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = ("0" as NSString).size(withAttributes: [.font: font]).width * CGFloat(width)
        return style
    }

    static func advance(_ column: Int, by character: Character, width: Int) -> Int {
        character == "\t" ? column + width - column % width : column + 1
    }
}

final class ThemeSettings: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Page: Int, CaseIterable {
        case general, editor, appearance, history

        var title: String {
            switch self {
            case .general: return "Общие"
            case .editor: return "Редактор"
            case .appearance: return "Оформление"
            case .history: return "История версий"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .editor: return "list.number"
            case .appearance: return "paintpalette"
            case .history: return "clock.arrow.circlepath"
            }
        }
    }

    private let sidebar = NSTableView()
    private let pages = NSTabView()
    private lazy var closeTab = NSButton(checkboxWithTitle: "Красная кнопка закрывает только вкладку", target: self,
                                         action: #selector(changeCloseButton))
    private lazy var history = NSButton(checkboxWithTitle: "Записывать историю версий", target: self,
                                        action: #selector(changeHistory))
    private lazy var recoverDrafts = NSButton(checkboxWithTitle: "Хранить локальные копии несохранённых вкладок",
                                               target: self, action: #selector(changeDraftRecovery))
    private let appearance = NSSegmentedControl()
    private let mode = NSSegmentedControl()
    private var presetButtons: [NSButton] = []
    private let wells = [NSColorWell(), NSColorWell(), NSColorWell()]
    private let sample = ThemeSample()
    private let apply = NSButton(title: "Применить", target: nil, action: nil)
    private lazy var lineNumbers = NSButton(checkboxWithTitle: "Номера строк в редакторе", target: self,
                                            action: #selector(changeLineNumbers))

    private lazy var autoIndent = NSButton(checkboxWithTitle: "Сохранять отступ при Enter", target: self,
                                           action: #selector(changeAutoIndent))

    private lazy var tabWidth: NSPopUpButton = {
        let control = NSPopUpButton()
        control.addItems(withTitles: SourceTabWidth.options.map(String.init))
        control.setAccessibilityLabel("Ширина табуляции в столбцах")
        control.target = self
        control.action = #selector(changeTabWidth)
        return control
    }()

    private var applied = ThemeConfiguration()
    private var draft = ThemeConfiguration()
    private var dark: Bool { mode.selectedSegment == 1 }

    init() {
        let size = NSSize(width: 640, height: 418)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "Настройки Prism"
        panel.isReleasedWhenClosed = false
        // Settings are application-wide, not a document tab or a window in a different Space.
        panel.tabbingMode = .disallowed
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.delegate = self

        let root = NSView(frame: NSRect(origin: .zero, size: size))
        panel.contentView = root
        panel.contentMinSize = size
        sidebar.style = .sourceList
        sidebar.headerView = nil
        sidebar.rowHeight = 28
        sidebar.allowsEmptySelection = false
        sidebar.setAccessibilityLabel("Разделы настроек")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SettingsPage"))
        column.resizingMask = .autoresizingMask
        sidebar.addTableColumn(column)
        sidebar.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let navigation = NSScrollView()
        navigation.documentView = sidebar
        navigation.hasVerticalScroller = true
        navigation.autohidesScrollers = true
        let divider = NSBox()
        // A system separator has a fixed one-point height, not a vertical rule.
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = .separatorColor
        pages.tabViewType = .noTabsNoBorder
        for column in [navigation, divider, pages] as [NSView] {
            column.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(column)
            NSLayoutConstraint.activate([
                column.topAnchor.constraint(equalTo: root.topAnchor),
                column.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            navigation.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navigation.widthAnchor.constraint(equalToConstant: 168),
            divider.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            pages.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            pages.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])

        addPage(.general, controls: [closeTab, detail("Если выключено, красная кнопка завершает Prism.")])
        addPage(.editor, controls: [
            lineNumbers,
            autoIndent,
            row("Ширина табуляции", tabWidth),
            detail("В столбцах, для всех вкладок.")
        ])
        addPage(.appearance, controls: [makeAppearanceControls()])
        addPage(.history, controls: [
            history, detail("Сохранённые версии останутся после отключения."),
            recoverDrafts, detail("До 24 черновиков на 24 часа, только на этом Mac. Отключение их не удаляет.")
        ])
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.reloadData()
        sidebar.selectRowIndexes(IndexSet(integer: Page.general.rawValue), byExtendingSelection: false)
        window?.initialFirstResponder = sidebar

        NotificationCenter.default.addObserver(self, selector: #selector(updateLineNumbersControl),
                                               name: SourceLineNumbersPreference.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateTabWidthControl),
                                               name: SourceTabWidth.didChange, object: nil)
        loadAppliedSettings()
        window?.center()
    }

    required init?(coder: NSCoder) { nil }

    private func makeAppearanceControls() -> NSStackView {
        let settings = NSStackView()
        settings.orientation = .vertical
        settings.alignment = .leading
        settings.spacing = 8

        appearance.segmentCount = ThemeConfiguration.Appearance.allCases.count
        for appearanceMode in ThemeConfiguration.Appearance.allCases {
            appearance.setLabel(appearanceMode.label, forSegment: appearanceMode.rawValue)
        }
        appearance.setAccessibilityLabel("Тема приложения")
        appearance.target = self
        appearance.action = #selector(changeAppearance)
        settings.addArrangedSubview(row("Тема приложения", appearance))

        let themeLabel = NSTextField(labelWithString: "Готовые темы")
        themeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        settings.addArrangedSubview(themeLabel)
        presetButtons = ThemePalette.Preset.allCases.enumerated().map { index, theme in
            let button = NSButton(title: theme.rawValue, image: swatch(for: theme), target: self, action: #selector(choosePreset(_:)))
            button.tag = index
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel(theme.rawValue)
            return button
        }
        for start in stride(from: 0, to: presetButtons.count, by: 3) {
            let end = min(start + 3, presetButtons.count)
            let themes = NSStackView(views: Array(presetButtons[start..<end]))
            themes.distribution = .fillEqually
            settings.addArrangedSubview(themes)
            themes.widthAnchor.constraint(equalTo: settings.widthAnchor).isActive = true
        }

        mode.segmentCount = 2
        mode.setLabel("Светлая", forSegment: 0)
        mode.setLabel("Тёмная", forSegment: 1)
        mode.setAccessibilityLabel("Редактируемая палитра")
        mode.target = self
        mode.action = #selector(changePaletteVariant)
        settings.addArrangedSubview(row("Цвета палитры", mode))

        let swatches = NSStackView(views: zip(["Начало градиента", "Конец градиента", "Акцент и каретка"], wells).map { title, well in
            well.setAccessibilityLabel(title)
            well.toolTip = title
            well.target = self
            well.action = #selector(changeColors)
            well.widthAnchor.constraint(equalToConstant: 56).isActive = true
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 10, weight: .medium)
            label.textColor = .secondaryLabelColor
            let column = NSStackView(views: [well, label])
            column.orientation = .vertical
            column.alignment = .centerX
            column.spacing = 4
            return column
        })
        swatches.distribution = .fillEqually
        settings.addArrangedSubview(swatches)
        settings.addArrangedSubview(sample)
        sample.heightAnchor.constraint(equalToConstant: 80).isActive = true

        let separator = NSBox()
        separator.boxType = .separator
        settings.addArrangedSubview(separator)
        let cancel = NSButton(title: "Отмена", target: self, action: #selector(cancelChanges))
        cancel.keyEquivalent = "\u{1B}"
        apply.target = self
        apply.action = #selector(applyChanges)
        apply.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = NSStackView(views: [spacer, cancel, apply])
        footer.spacing = 8
        settings.addArrangedSubview(footer)

        NSLayoutConstraint.activate([
            swatches.widthAnchor.constraint(equalTo: settings.widthAnchor),
            sample.widthAnchor.constraint(equalTo: settings.widthAnchor),
            separator.widthAnchor.constraint(equalTo: settings.widthAnchor),
            footer.widthAnchor.constraint(equalTo: settings.widthAnchor)
        ])
        return settings
    }

    private func addPage(_ page: Page, controls: [NSView]) {
        let heading = NSTextField(labelWithString: page.title)
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let content = NSStackView(views: [heading] + controls)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        let panel = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: panel.topAnchor, constant: 24),
            content.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -24)
        ])
        if page == .appearance, let form = controls.first {
            form.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        let item = NSTabViewItem(identifier: page.rawValue)
        item.label = page.title
        item.view = panel
        pages.addTabViewItem(item)
    }

    private func detail(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .secondaryLabelColor
        return label
    }

    func numberOfRows(in tableView: NSTableView) -> Int { Page.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let page = Page.allCases[row]
        let label = NSTextField(labelWithString: page.title)
        label.lineBreakMode = .byTruncatingTail
        let image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        image?.isTemplate = true
        let icon = NSImageView(image: image ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let rowView = NSStackView(views: [icon, label])
        rowView.alignment = .centerY
        rowView.spacing = 8
        rowView.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 4)
        return rowView
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let page = Page(rawValue: sidebar.selectedRow) else { return }
        wells.forEach { $0.deactivate() }
        pages.selectTabViewItem(at: page.rawValue)
        refreshPreferences()
    }

    func open(_ page: Page? = nil) {
        guard let window else { return }
        if !window.isVisible { loadAppliedSettings() }
        if let page { sidebar.selectRowIndexes(IndexSet(integer: page.rawValue), byExtendingSelection: false) }
        refreshPreferences()
        if !NSApp.isActive { NSApp.activate() }
        window.makeKeyAndOrderFront(nil)
    }

    private func refreshPreferences() {
        closeTab.state = DocumentWindow.redButtonQuits ? .off : .on
        history.state = VersionHistory.shared.recordingEnabled ? .on : .off
        recoverDrafts.state = DraftRecovery.enabled ? .on : .off
        updateLineNumbersControl()
        updateTabWidthControl()
        autoIndent.state = SourceAutoIndent.enabled ? .on : .off
    }

    @objc private func changeCloseButton() {
        UserDefaults.standard.set(closeTab.state == .on, forKey: "RedButtonClosesTab")
    }

    @objc private func changeDraftRecovery() {
        DraftRecovery.enabled = recoverDrafts.state == .on
        if DraftRecovery.enabled {
            for case let document as TextDocument in NSDocumentController.shared.documents { document.scheduleRecoveryDraft() }
        }
    }

    @objc private func changeHistory() {
        VersionHistory.shared.recordingEnabled = history.state == .on
    }

    func windowWillClose(_ notification: Notification) {
        wells.forEach { $0.deactivate() }
        loadAppliedSettings()
    }

    private func loadAppliedSettings() {
        applied = ThemeConfiguration()
        draft = applied
        appearance.selectedSegment = applied.appearance.rawValue
        mode.selectedSegment = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0
        updateControls()
        updateWindowBackground()
    }

    private func updateWindowBackground() {
        guard let window else { return }
        window.appearance = ThemeConfiguration.savedAppearance.name.flatMap(NSAppearance.init(named:))
    }

    private func row(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 140).isActive = true
        let stack = NSStackView(views: [label, control])
        stack.alignment = .centerY
        stack.spacing = 12
        return stack
    }

    private func swatch(for theme: ThemePalette.Preset) -> NSImage {
        NSImage(size: NSSize(width: 26, height: 13), flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
            let light = theme.palette(dark: false)
            let dark = theme.palette(dark: true)
            NSGradient(starting: light.start, ending: light.end)?.draw(in: NSRect(x: 0, y: 0, width: 13, height: 13), angle: 45)
            NSGradient(starting: dark.start, ending: dark.end)?.draw(in: NSRect(x: 13, y: 0, width: 13, height: 13), angle: 45)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.secondaryLabelColor.withAlphaComponent(0.35).setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5).stroke()
            return true
        }
    }

    @objc private func changeAppearance() {
        guard let selection = ThemeConfiguration.Appearance(rawValue: appearance.selectedSegment) else { return }
        draft.appearance = selection
        if selection != .system { mode.selectedSegment = selection == .dark ? 1 : 0 }
        changePaletteVariant()
    }

    @objc private func changePaletteVariant() {
        wells.forEach { $0.deactivate() }
        updateControls()
    }

    @objc private func updateControls() {
        let palette = draft[dark: dark]
        for (well, color) in zip(wells, palette.colors) { well.color = color }
        for (button, theme) in zip(presetButtons, ThemePalette.Preset.allCases) {
            let matches = draft.light.identifier == theme.palette(dark: false).identifier
                && draft.dark.identifier == theme.palette(dark: true).identifier
            button.state = matches ? .on : .off
        }
        updateSample()
    }

    @objc private func choosePreset(_ sender: NSButton) {
        let theme = ThemePalette.Preset.allCases[sender.tag]
        draft.light = theme.palette(dark: false)
        draft.dark = theme.palette(dark: true)
        updateControls()
    }

    @objc private func changeColors() {
        draft[dark: dark] = ThemePalette(start: wells[0].color, end: wells[1].color, accent: wells[2].color)
        updateControls()
    }

    private func updateSample() {
        sample.palette = draft[dark: dark]
        apply.isEnabled = draft != applied
    }

    @objc private func changeLineNumbers() {
        SourceLineNumbersPreference.set(lineNumbers.state == .on)
    }

    @objc private func updateLineNumbersControl() {
        lineNumbers.state = SourceLineNumbersPreference.enabled ? .on : .off
    }

    @objc private func changeAutoIndent() {
        SourceAutoIndent.enabled = autoIndent.state == .on
    }

    @objc private func changeTabWidth() {
        if let title = tabWidth.titleOfSelectedItem, let width = Int(title) { SourceTabWidth.set(width) }
    }

    @objc private func updateTabWidthControl() {
        tabWidth.selectItem(withTitle: String(SourceTabWidth.value))
    }

    @objc private func cancelChanges() { close() }

    @objc private func applyChanges() {
        draft.apply()
        applied = draft
        updateWindowBackground()
        updateSample()
    }
}

private final class ThemeSample: NSView {
    var palette = ThemePalette.Preset.forest.palette(dark: false) {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityLabel("Образец выбранной палитры")
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSGradient(starting: palette.start, ending: palette.end)?.draw(in: path, angle: -22)
        (palette.ink ?? .labelColor).withAlphaComponent(0.18).setStroke()
        path.stroke()
        palette.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 17, y: 44, width: 2, height: 19), xRadius: 1, yRadius: 1).fill()
        ("Заголовок документа" as NSString).draw(at: NSPoint(x: 27, y: 41), withAttributes: [
            .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
            .foregroundColor: palette.ink ?? NSColor.labelColor
        ])
        ("Текст, фон и акцент каретки" as NSString).draw(at: NSPoint(x: 27, y: 19), withAttributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: palette.ink ?? NSColor.labelColor
        ])
    }
}
