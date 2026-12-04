import AppKit
import CodeForgeKit

/// The docked panel under the editor: Output, Error List and Terminal tabs.
final class BottomPanel: NSView {
    enum Tab: Int, CaseIterable {
        case output, errors, taskList, references, findResults, queryResults, debug, terminal
        var title: String { ["Output", "Error List", "Task List", "References", "Find Results", "Query Results", "Debug", "Terminal"][rawValue] }
    }

    let output = ConsoleView()
    let errors = ErrorListView()
    let taskList = ReferencesView(placeholder: "Comments with TODO, FIXME, HACK, UNDONE, BUG or XXX in the project are listed here.")
    let references = ReferencesView()
    let findResults = ReferencesView(placeholder: "Use Find in Files (⇧⌘F) to search the whole project.")
    let queryResults = QueryResultsView()
    let debug = DebugPanel()
    let terminal = TerminalView()
    var onHide: (() -> Void)?
    private(set) var selected: Tab = .output
    private var tabButtons: [NSButton] = []
    private let content = NSView()
    private let tabs = NSStackView()
    private var overflow = NSButton()

    /// Shows as many tabs as fit, in order. The rest stay reachable through the » menu.
    override func layout() {
        super.layout()
        guard let header = tabs.superview as? NSStackView else { return }
        let others = header.arrangedSubviews.filter { $0 !== tabs && $0 !== overflow }
        let room = header.frame.width - header.edgeInsets.left - header.edgeInsets.right
            - others.reduce(0) { $0 + $1.fittingSize.width + header.spacing }
        let widths = tabButtons.map(\.fittingSize.width)
        let everything = widths.reduce(0, +) + tabs.spacing * CGFloat(max(widths.count - 1, 0))
        var left = everything <= room ? room : room - overflow.fittingSize.width - header.spacing
        // The open tab always stays visible.
        if let index = tabButtons.firstIndex(where: { $0.tag == selected.rawValue }) { left -= widths[index] + tabs.spacing }
        var hiding = false
        for (button, width) in zip(tabButtons, widths) {
            let isOpen = button.tag == selected.rawValue
            if !isOpen, width > left { hiding = true }
            if button.isHidden != (hiding && !isOpen) { button.isHidden = hiding && !isOpen }
            if !isOpen { left -= width + tabs.spacing }
        }
        if overflow.isHidden == hiding { overflow.isHidden = !hiding }
        needsDisplay = true   // the underline follows its tab
    }

    @objc private func showOverflowMenu(_ sender: NSButton) {
        overflowMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    #if DEBUG
    var debugHiddenTabs: [String] { tabButtons.filter(\.isHidden).compactMap { Tab(rawValue: $0.tag)?.title } }
    #endif

    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        for tab in Tab.allCases {
            let item = ActionItem(title: tab.title) { [weak self] in self?.show(tab) }
            item.state = tab == selected ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for tab in Tab.allCases {
            let button = NSButton(title: tab.title, target: self, action: #selector(tabClicked(_:)))
            button.tag = tab.rawValue
            button.isBordered = false
            button.font = .systemFont(ofSize: 11, weight: .medium)
            tabButtons.append(button)
        }
        let clear = FileTreeView.iconButton("trash", "Clear", #selector(clearCurrent), self)
        let hide = FileTreeView.iconButton("xmark", "Hide Panel", #selector(hideClicked), self)
        // In a narrow window the tabs that don't fit move to the » menu.
        tabs.setViews(tabButtons, in: .leading)
        tabs.spacing = 14
        tabs.setClippingResistancePriority(.defaultLow, for: .horizontal)
        tabs.setContentHuggingPriority(.defaultLow, for: .horizontal)
        overflow = FileTreeView.iconButton("chevron.right.2", "More tabs", #selector(showOverflowMenu(_:)), self)
        let header = NSStackView(views: [tabs, overflow, clear, hide])
        header.spacing = 10
        header.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)

        for view in [header, content] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 28),
            content.topAnchor.constraint(equalTo: header.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        show(.output)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ tab: Tab) {
        selected = tab
        content.subviews.forEach { $0.removeFromSuperview() }
        let view: NSView = [output, errors, taskList, references, findResults, queryResults, debug, terminal][tab.rawValue]
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        if tab == .terminal { terminal.startIfNeeded() }
        updateTabTitles()
        needsDisplay = true
    }

    func updateTabTitles() {
        for button in tabButtons {
            let tab = Tab(rawValue: button.tag)!
            var title = tab.title
            if tab == .errors, errors.count > 0 { title += "  \(errors.count)" }
            if tab == .taskList, taskList.count > 0 { title += "  \(taskList.count)" }
            if tab == .references, references.count > 0 { title += "  \(references.count)" }
            if tab == .findResults, findResults.count > 0 { title += "  \(findResults.count)" }
            button.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: tab == selected ? .semibold : .regular),
                .foregroundColor: tab == selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ])
        }
        needsLayout = true   // titles and the open tab decide which tabs fit
    }

    @objc private func tabClicked(_ sender: NSButton) { show(Tab(rawValue: sender.tag)!) }
    @objc private func hideClicked() { onHide?() }

    @objc private func clearCurrent() {
        switch selected {
        case .output: output.clear(nil)
        case .errors: errors.set([], folder: nil)
        case .taskList: taskList.set(summary: nil, matches: [])
        case .references: references.set(title: "", [])
        case .findResults: findResults.set(summary: nil, matches: [])
        case .queryResults: queryResults.clear()
        case .debug: debug.clear()
        case .terminal: terminal.clear()
        }
        updateTabTitles()
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.chrome.setFill()
        bounds.fill()
        Theme.separator.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        // Underline the selected tab.
        if let button = tabButtons.first(where: { $0.tag == selected.rawValue }) {
            let frame = convert(button.bounds, from: button)
            Theme.accent.setFill()
            NSRect(x: frame.minX, y: bounds.maxY - 28, width: frame.width, height: 2).fill()
        }
    }

    override var isFlipped: Bool { false }
}

/// The Error List tab: errors and warnings parsed from the last run. Double-click to go to the line.
final class ErrorListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onOpen: ((URL, Diagnostic) -> Void)?
    private(set) var diagnostics: [Diagnostic] = []
    private var folder: URL?
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "No errors or warnings.")
    /// The selected error, explained in plain words under the list.
    private let explanation = NSTextField(wrappingLabelWithString: "")
    private var explanationHeight: NSLayoutConstraint!

    var count: Int { diagnostics.count }

    /// The explanation shown for the selected error, for scripts.
    var shownExplanation: String? { explanation.isHidden ? nil : explanation.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for (id, title, width) in [("icon", "", 24.0), ("message", "Description", 520.0), ("file", "File", 180.0), ("line", "Line", 50.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = id == "icon" ? 24 : 40
            table.addTableColumn(column)
        }
        table.style = .plain
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        empty.textColor = .secondaryLabelColor
        explanation.font = .systemFont(ofSize: 12)
        explanation.isHidden = true
        explanation.isSelectable = true
        for view in [scroll, empty, explanation] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        explanationHeight = explanation.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: explanation.topAnchor, constant: -4),
            explanation.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            explanation.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            explanation.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            explanationHeight,
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(_ diagnostics: [Diagnostic], folder: URL?) {
        self.diagnostics = diagnostics
        self.folder = folder
        empty.isHidden = !diagnostics.isEmpty
        table.reloadData()
        showExplanation()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showExplanation() }

    /// Selects a row (for scripts), showing its explanation.
    func select(row: Int) {
        guard diagnostics.indices.contains(row) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
    }

    private func showExplanation() {
        let row = table.selectedRow
        let text = diagnostics.indices.contains(row) ? diagnostics[row].explanation : nil
        explanation.stringValue = text.map { "💡 " + $0 } ?? ""
        explanation.isHidden = text == nil
        // Measured from the text itself: the label's fitting size would honor its own height constraint (0 while hidden).
        let width = max(bounds.width - 20, 200)
        explanation.preferredMaxLayoutWidth = width
        let height = explanation.attributedStringValue.boundingRect(with: NSSize(width: width, height: 1000),
                                                                    options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        explanationHeight.constant = text == nil ? 0 : min(ceil(height) + 2, 60)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { diagnostics.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let diagnostic = diagnostics[row]
        switch column?.identifier.rawValue {
        case "icon":
            let isError = diagnostic.severity == .error
            let image = NSImageView(image: NSImage(systemSymbolName: isError ? "xmark.circle.fill" : "exclamationmark.triangle.fill",
                                                   accessibilityDescription: diagnostic.severity.rawValue)!)
            image.contentTintColor = isError ? Theme.errorRed : Theme.warningYellow
            return image
        case "message":
            let field = label(diagnostic.message)
            if let explanation = diagnostic.explanation { field.toolTip = diagnostic.message + "\n\n💡 " + explanation }
            return field
        case "file": return label((diagnostic.file as NSString).lastPathComponent, secondary: true)
        default: return label("\(diagnostic.line)", secondary: true)
        }
    }

    private func label(_ text: String, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = text
        return field
    }

    @objc private func openSelected() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard diagnostics.indices.contains(row), let folder else { return }
        onOpen?(diagnostics[row].url(relativeTo: folder), diagnostics[row])
    }
}

/// The References tab: results of Find All References. Double-click to go there.
final class ReferencesView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onOpen: ((URL, Int, Int) -> Void)?
    private var rows: [(location: LanguageSession.Location, preview: String, match: NSRange?)] = []
    private let table = NSTableView()
    private let placeholder: String
    private let summary: NSTextField

    var count: Int { rows.count }

    init(placeholder: String = "Use Find All References (⇧F12) on a symbol.") {
        self.placeholder = placeholder
        summary = NSTextField(labelWithString: placeholder)
        super.init(frame: .zero)
        for (id, title, width) in [("file", "File", 180.0), ("line", "Line", 50.0), ("preview", "Code", 600.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.style = .plain
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        summary.textColor = .secondaryLabelColor
        summary.font = .systemFont(ofSize: 11)
        for view in [summary, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            summary.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            summary.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            scroll.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func set(title: String, _ locations: [LanguageSession.Location]) {
        var cache: [URL: [String]] = [:]
        rows = locations.map { location in
            let lines = cache[location.url] ?? (try? String(contentsOf: location.url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
            cache[location.url] = lines
            let preview = lines.indices.contains(location.line - 1) ? lines[location.line - 1].trimmingCharacters(in: .whitespaces) : ""
            return (location, preview, nil)
        }
        let files = Set(locations.map(\.url)).count
        summary.stringValue = title.isEmpty ? placeholder
            : "\(locations.count) reference\(locations.count == 1 ? "" : "s") to “\(title)” in \(files) file\(files == 1 ? "" : "s")"
        table.reloadData()
    }

    /// Find in Files results, with the matched text highlighted.
    func set(summary text: String?, matches: [SearchMatch]) {
        rows = matches.map { match in
            // Show the line without its indentation; keep the highlight on the match.
            let indent = match.preview.prefix { $0 == " " || $0 == "\t" }.utf16.count
            let preview = String(match.preview.dropFirst(match.preview.prefix { $0 == " " || $0 == "\t" }.count))
            let start = max(match.column - 1 - indent, 0)
            return (LanguageSession.Location(url: match.url, line: match.line, column: match.column), preview,
                    NSRange(location: start, length: min(match.length, max((preview as NSString).length - start, 0))))
        }
        summary.stringValue = text ?? placeholder
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        if column?.identifier.rawValue == "preview", let match = item.match {
            let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let text = NSMutableAttributedString(string: item.preview, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            if NSMaxRange(match) <= text.length {
                text.addAttributes([.backgroundColor: Theme.searchMatch, .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)], range: match)
            }
            let field = NSTextField(labelWithAttributedString: text)
            field.lineBreakMode = .byTruncatingTail
            field.toolTip = item.location.url.path
            return field
        }
        let text: String
        switch column?.identifier.rawValue {
        case "file": text = item.location.url.lastPathComponent
        case "line": text = "\(item.location.line)"
        default: text = item.preview
        }
        let field = NSTextField(labelWithString: text)
        field.font = column?.identifier.rawValue == "preview" ? .monospacedSystemFont(ofSize: 11.5, weight: .regular) : .systemFont(ofSize: 12)
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = item.location.url.path
        return field
    }

    @objc private func openSelected() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard rows.indices.contains(row) else { return }
        let location = rows[row].location
        onOpen?(location.url, location.line, location.column)
    }
}

/// The Terminal tab: a zsh session for one-line commands (`git status`, `npm install`, `ls`, …).
/// It has no pseudo-terminal, so full-screen programs such as vim or top don't work here.
final class TerminalView: NSView {
    private let scroll = NSTextView.scrollableTextView()
    private var textView: NSTextView { scroll.documentView as! NSTextView }
    private let prompt = NSTextField(labelWithString: "%")
    private let input = NSTextField()
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var shell: Process?
    private var stdin: FileHandle?
    private var history: [String] = []
    private var historyIndex = 0
    private var pending = ""
    private static let marker = "\u{1E}CWD:"
    /// After each command: it may have made, moved or deleted files the Explorer shows.
    var onCommandFinished: (() -> Void)?
    var directory: URL = FileManager.default.homeDirectoryForCurrentUser {
        didSet { if shell != nil, oldValue != directory { send("cd \(CommandTemplate.shellQuote(directory.path))", echo: false) } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        textView.isEditable = false
        textView.font = font
        textView.backgroundColor = Theme.background
        textView.textContainerInset = NSSize(width: 6, height: 6)
        scroll.borderType = .noBorder
        prompt.font = font
        prompt.textColor = Theme.accent
        input.font = font
        input.isBordered = false
        input.focusRingType = .none
        input.drawsBackground = false
        input.placeholderString = "Type a command and press Return (↑ for history)"
        input.target = self
        input.action = #selector(submit)
        input.delegate = self
        let interrupt = FileTreeView.iconButton("stop.circle", "Interrupt (Ctrl-C)", #selector(interruptCommand), self)
        let row = NSStackView(views: [prompt, input, interrupt])
        row.spacing = 6
        let separator = NSBox()
        separator.boxType = .separator
        for view in [scroll, separator, row] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 4),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
    }

    func startIfNeeded() {
        window?.makeFirstResponder(input)
        guard shell == nil || shell?.isRunning == false else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l"]
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "dumb"
        // There's no terminal to draw colors: ask tools not to send them (Laravel, npm…), as the Output pane does.
        environment["NO_COLOR"] = "1"
        environment["CLICOLOR"] = "0"
        environment["PAGER"] = "cat"
        environment["GIT_PAGER"] = "cat"
        process.environment = environment
        let output = Pipe(), input = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = input
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.receive(text) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.append("\n[Shell exited — press Return to start a new one]\n", color: .secondaryLabelColor) }
        }
        do {
            try process.run()
            shell = process
            stdin = input.fileHandleForWriting
            send("", echo: false)   // prints the first prompt
        } catch {
            append("Couldn't start zsh: \(error.localizedDescription)\n", color: .systemRed)
        }
    }

    func clear() { textView.string = "" }

    private func send(_ command: String, echo: Bool) {
        if echo { append("\(prompt.stringValue) \(command)\n", color: Theme.accent) }
        let line = command + "\nprintf '\\n\(Self.marker)%s\\n' \"$PWD\"\n"
        try? stdin?.write(contentsOf: Data(line.utf8))
    }

    /// Splits out the marker lines that report the shell's current folder after each command.
    private func receive(_ text: String) {
        pending += text
        while let range = pending.range(of: Self.marker) {
            guard let end = pending[range.upperBound...].firstIndex(of: "\n") else { break }
            var before = String(pending[..<range.lowerBound])
            if before.hasSuffix("\n") { before.removeLast() }   // the newline printf added
            append(Runner.stripTerminalCodes(before), color: Theme.text)
            let cwd = String(pending[range.upperBound..<end])
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            prompt.stringValue = (cwd == home ? "~" : (cwd as NSString).lastPathComponent) + " %"
            pending = String(pending[pending.index(after: end)...])
            onCommandFinished?()
        }
        // Show output that can't be part of a marker right away.
        if !pending.contains("\u{1E}") {
            append(Runner.stripTerminalCodes(pending), color: Theme.text)
            pending = ""
        }
    }

    private func append(_ text: String, color: NSColor) {
        guard !text.isEmpty, let storage = textView.textStorage else { return }
        storage.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        if storage.length > 1_000_000 { storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - 800_000)) }
        textView.scrollToEndOfDocument(nil)
    }

    @objc private func submit() {
        let command = input.stringValue
        input.stringValue = ""
        if shell?.isRunning != true { startIfNeeded() }
        if command == "clear" { return clear() }
        if !command.isEmpty, history.last != command { history.append(command) }
        historyIndex = history.count
        send(command, echo: true)
    }

    @objc private func interruptCommand() {
        guard let shell, shell.isRunning else { return }
        // Interrupt what the shell is running, not the shell itself.
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        ps.arguments = ["-INT", "-P", String(shell.processIdentifier)]
        try? ps.run()
        append("^C\n", color: .secondaryLabelColor)
    }

    func stop() { shell?.terminate() }

    var inputField: NSTextField { input }
}

extension TerminalView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !history.isEmpty else { return false }
        if selector == #selector(NSResponder.moveUp(_:)) {
            historyIndex = max(historyIndex - 1, 0)
        } else if selector == #selector(NSResponder.moveDown(_:)) {
            historyIndex = min(historyIndex + 1, history.count)
        } else {
            return false
        }
        input.stringValue = historyIndex < history.count ? history[historyIndex] : ""
        input.currentEditor()?.moveToEndOfDocument(nil)
        return true
    }
}
