import AppKit
import CodeForgeKit

private extension NSToolbarItem.Identifier {
    static let files = Self("files")
    static let newProject = Self("newProject")
    static let open = Self("open")
    static let saveAll = Self("saveAll")
    static let start = Self("start")
    static let debug = Self("debug")
    static let configuration = Self("configuration")
    static let stop = Self("stop")
    static let panel = Self("panel")
    static let build = Self("build")
    static let runTests = Self("runTests")
    static let findInFiles = Self("findInFiles")
    static let comment = Self("comment")
    static let gitChanges = Self("gitChanges")
    static let toolbox = Self("toolbox")
    static let classView = Self("classView")
    static let serverExplorer = Self("serverExplorer")
    static let addItem = Self("addItem")
    static let quickActions = Self("quickActions")
    static let objectBrowser = Self("objectBrowser")
    static let navigateBack = Self("navigateBack")
    static let navigateForward = Self("navigateForward")
    static let taskList = Self("taskList")
}

/// The main window: editor tabs, explorer, bottom panel (Output, Error List, Terminal) and status bar.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, NSToolbarDelegate,
    NSMenuItemValidation, NSToolbarItemValidation
{
    private(set) var workspaceURL: URL?
    private var documents: [EditorDocument] = []
    private var selectedIndex = -1
    private var current: EditorDocument? { documents.indices.contains(selectedIndex) ? documents[selectedIndex] : nil }

    private let outerSplit = NSSplitView()
    private let innerSplit = NSSplitView()
    private let explorer = FileTreeView()
    private lazy var sidebar = SidebarView(explorer: explorer)
    private var git: GitChangesView { sidebar.git }
    private let toolbox = ToolboxView()
    /// Toolbox and Server Explorer, on the left like Visual Studio.
    private lazy var toolPane = ToolPane(toolbox: toolbox)
    /// SQL query tabs and the connection each runs against.
    private var queryConnections: [ObjectIdentifier: DataConnection] = [:]
    private var queryCount = 0
    private let properties = PropertiesView()
    /// Solution Explorer / Git Changes above the Properties window, like Visual Studio's right-hand column.
    private let explorerPane = NSSplitView()
    private var designHosts: [ObjectIdentifier: DesignHost] = [:]
    private var pendingPropertiesUpdate: DispatchWorkItem?
    private let configurationMenu = NSPopUpButton()

    /// Debug or Release, like Visual Studio's Solution Configurations box.
    private var configuration: BuildConfiguration {
        BuildConfiguration(rawValue: defaults.string(forKey: "configuration") ?? "") ?? .debug
    }
    /// Where the element shown in the Properties window starts, so edits change that element even if the cursor moved.
    private var propertiesTagLocation: (document: ObjectIdentifier, location: Int)?
    private let branchButton = NSButton()
    private let tabBar = TabBarView()
    private let editorHost = NSView()
    private let startPage = StartPage()
    private let panel = BottomPanel()
    private var console: ConsoleView { panel.output }
    private let statusBar = StatusBar()
    private let startButton = NSButton()
    private let runStatus = NSTextField(labelWithString: "")
    private let cursorStatus = NSTextField(labelWithString: "")
    private let languageMenu = NSPopUpButton()
    private let runner = Runner()
    private let intelliSense = IntelliSense()
    private let intelliButton = NSButton()
    private var runDiagnostics: [Diagnostic] = []
    private var liveDiagnostics: [URL: [Diagnostic]] = [:]
    private var pendingInstall: LanguageServerSpec?
    private var afterBuild: (() -> Void)?
    private var debugSession: DebugSession?
    private var selectedFrame: DebugSession.Frame?
    private lazy var debugBar = DebugBar(target: self)
    private var debugBarHeight: NSLayoutConstraint!
    /// Breakpoint lines (1-based) per file path; saved between launches.
    private var breakpoints: [String: Set<Int>] = [:]
    /// Bookmarked lines (1-based) per file path; saved between launches.
    private var bookmarks: [String: Set<Int>] = [:]
    /// Where you've been, for Navigate Backward and Forward.
    private var history = NavigationHistory<Place>()
    private var isNavigatingHistory = false
    private struct Place: Equatable {
        let path: String
        let line: Int
        /// Where in the line the cursor was, so Navigate Backward returns to it. Places on the same line are the same place.
        var column = 1

        static func == (a: Place, b: Place) -> Bool { a.path == b.path && a.line == b.line }
    }
    private var untitledCount = 0
    private var isRunning = false
    private var runFolder: URL?
    /// The file a run started from, for tools whose errors give a line but no file (sqlite3).
    private var runFile: URL?
    /// The template a New Project command is creating, to explain a failure (a missing workload).
    private var creatingTemplate: ProjectTemplate?
    private var pendingClone: URL?
    private var didPlaceDividers = false
    private var isKeepingEditorUsable = false

    private let defaults = UserDefaults.standard
    private var fontSize: CGFloat {
        get { CGFloat(defaults.double(forKey: "fontSize").clamped(9, 32, default: 13)) }
        set { defaults.set(Double(newValue), forKey: "fontSize") }
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 720, height: 420)
        window.title = "Kryndev"
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        buildLayout()
        buildToolbar()
        if !window.setFrameUsingName("CodeForgeMain") { window.center() }
        window.setFrameAutosaveName("CodeForgeMain")
        connectCallbacks()
        select(-1)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidBecomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)
        // A file can change while Kryndev is in front too: from its own terminal, a build step or Git.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.reloadFilesChangedOnDisk()
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    private func buildLayout() {
        let editorArea = NSView()
        debugBarHeight = debugBar.heightAnchor.constraint(equalToConstant: 0)
        debugBar.isHidden = true
        for view in [tabBar, debugBar, editorHost] {
            view.translatesAutoresizingMaskIntoConstraints = false
            editorArea.addSubview(view)
        }
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: editorArea.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: editorArea.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: editorArea.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 30),
            debugBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            debugBar.leadingAnchor.constraint(equalTo: editorArea.leadingAnchor),
            debugBar.trailingAnchor.constraint(equalTo: editorArea.trailingAnchor),
            debugBarHeight,
            editorHost.topAnchor.constraint(equalTo: debugBar.bottomAnchor),
            editorHost.leadingAnchor.constraint(equalTo: editorArea.leadingAnchor),
            editorHost.trailingAnchor.constraint(equalTo: editorArea.trailingAnchor),
            editorHost.bottomAnchor.constraint(equalTo: editorArea.bottomAnchor),
        ])

        innerSplit.isVertical = false
        innerSplit.dividerStyle = .thin
        innerSplit.delegate = self
        innerSplit.addArrangedSubview(editorArea)
        innerSplit.addArrangedSubview(panel)
        innerSplit.setHoldingPriority(.init(260), forSubviewAt: 1)

        explorerPane.isVertical = false
        explorerPane.dividerStyle = .thin
        explorerPane.delegate = self
        explorerPane.addArrangedSubview(sidebar)
        explorerPane.addArrangedSubview(properties)
        explorerPane.setHoldingPriority(.init(260), forSubviewAt: 1)

        outerSplit.isVertical = true
        outerSplit.dividerStyle = .thin
        outerSplit.delegate = self
        arrangeExplorer()

        for field in [runStatus, cursorStatus] {
            field.font = .systemFont(ofSize: 11)
            field.textColor = .white
            field.lineBreakMode = .byTruncatingTail
        }
        runStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        languageMenu.isBordered = false
        languageMenu.font = .systemFont(ofSize: 11)
        languageMenu.contentTintColor = .white
        languageMenu.controlSize = .small
        languageMenu.addItems(withTitles: ([Languages.plainText] + Languages.all).map(\.name))
        for (item, language) in zip(languageMenu.itemArray, [Languages.plainText] + Languages.all) {
            item.representedObject = language.id
        }
        languageMenu.target = self
        languageMenu.action = #selector(languageChosen(_:))
        let status = statusBar
        intelliButton.isBordered = false
        intelliButton.font = .systemFont(ofSize: 11)
        intelliButton.contentTintColor = .white
        intelliButton.target = self
        intelliButton.action = #selector(intelliButtonClicked(_:))
        branchButton.isBordered = false
        branchButton.font = .systemFont(ofSize: 11)
        branchButton.contentTintColor = .white
        branchButton.imagePosition = .imageLeading
        branchButton.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Branch")
        branchButton.target = self
        branchButton.action = #selector(showGitChanges(_:))
        branchButton.isHidden = true
        let items = NSStackView(views: [runStatus, NSView(), intelliButton, cursorStatus, languageMenu, branchButton])
        items.spacing = 14
        items.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        items.translatesAutoresizingMaskIntoConstraints = false
        status.addSubview(items)
        NSLayoutConstraint.activate([
            items.topAnchor.constraint(equalTo: status.topAnchor),
            items.bottomAnchor.constraint(equalTo: status.bottomAnchor),
            items.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            items.trailingAnchor.constraint(equalTo: status.trailingAnchor),
        ])

        let root = NSView()
        for view in [outerSplit, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            outerSplit.topAnchor.constraint(equalTo: root.topAnchor),
            outerSplit.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            outerSplit.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: outerSplit.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            status.heightAnchor.constraint(equalToConstant: 22),
        ])
        window?.contentView = root
        explorerPane.isHidden = defaults.bool(forKey: "explorerHidden")
        toolPane.isHidden = defaults.bool(forKey: "toolboxHidden")
        properties.isHidden = defaults.bool(forKey: "propertiesHidden")
        panel.isHidden = defaults.bool(forKey: "consoleHidden")
    }

    private var explorerOnRight: Bool { defaults.object(forKey: "explorerOnRight") as? Bool ?? true }

    /// [Toolbox | editor | Solution Explorer + Properties], like Visual Studio; mirrored when the explorer is on the left.
    private func arrangeExplorer() {
        outerSplit.arrangedSubviews.forEach { outerSplit.removeArrangedSubview($0); $0.removeFromSuperview() }
        let views: [NSView] = explorerOnRight ? [toolPane, innerSplit, explorerPane] : [explorerPane, innerSplit, toolPane]
        views.forEach(outerSplit.addArrangedSubview)
        for (index, view) in views.enumerated() {
            outerSplit.setHoldingPriority(view === innerSplit ? .init(250) : .init(260), forSubviewAt: index)
        }
    }

    /// Sets a side pane's width: the first divider for the left pane, the second for the right one.
    private func place(_ pane: NSView, width: Double) {
        guard !pane.isHidden, let index = outerSplit.arrangedSubviews.firstIndex(of: pane) else { return }
        if index == 0 {
            outerSplit.setPosition(width, ofDividerAt: 0)
        } else {
            outerSplit.setPosition(outerSplit.bounds.width - width, ofDividerAt: 1)
        }
    }

    private func placeExplorerDivider() {
        place(explorerPane, width: defaults.double(forKey: "explorerWidth").clamped(150, 500, default: 270))
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        guard !didPlaceDividers else { return }
        didPlaceDividers = true
        window?.contentView?.layoutSubtreeIfNeeded()
        placeDividers()
    }

    private func placeDividers() {
        // Read before moving anything: each move saves the sizes it produces.
        let panelHeight = defaults.double(forKey: "consoleHeight").clamped(80, 800, default: 220)
        let explorerWidth = defaults.double(forKey: "explorerWidth").clamped(150, 500, default: 270)
        let toolboxWidth = defaults.double(forKey: "toolboxWidth").clamped(150, 400, default: 210)
        let propertiesHeight = defaults.double(forKey: "propertiesHeight").clamped(120, 700, default: 260)
        place(toolPane, width: toolboxWidth)
        place(explorerPane, width: explorerWidth)
        if !panel.isHidden { innerSplit.setPosition(innerSplit.bounds.height - panelHeight, ofDividerAt: 0) }
        if !properties.isHidden { explorerPane.setPosition(explorerPane.bounds.height - propertiesHeight, ofDividerAt: 0) }
        keepEditorUsable()
    }

    /// In a small window the side panes and the bottom panel give way, so the code always has room.
    /// The sizes the user chose stay saved for when the window is bigger again.
    private func keepEditorUsable() {
        isKeepingEditorUsable = true
        defer { isKeepingEditorUsable = false }
        let width = outerSplit.bounds.width, height = innerSplit.bounds.height
        guard width > 0, height > 0 else { return }
        if innerSplit.frame.width < 520 {
            let room = max(width - 520, 0)
            let sides = [toolPane, explorerPane].filter { !$0.isHidden }
            for side in sides { place(side, width: max(room / CGFloat(sides.count), 160)) }
        }
        if !panel.isHidden, innerSplit.arrangedSubviews[0].frame.height < height * 0.55 {
            innerSplit.setPosition((height * 0.55).rounded(), ofDividerAt: 0)
        }
        if !properties.isHidden, sidebar.frame.height < explorerPane.bounds.height * 0.45 {
            explorerPane.setPosition((explorerPane.bounds.height * 0.45).rounded(), ofDividerAt: 0)
        }
    }

    func windowDidResize(_ notification: Notification) {
        if didPlaceDividers { keepEditorUsable() }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        guard splitView === outerSplit else { return max(proposed, 120) }
        let views = splitView.arrangedSubviews
        if index == 0 { return views[0].isHidden ? proposed : 150 }
        return views[2].isHidden ? proposed : splitView.bounds.width - 500
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        guard splitView === outerSplit else { return splitView.bounds.height - 80 }
        let views = splitView.arrangedSubviews
        if index == 0 { return views[0].isHidden ? proposed : 450 }
        return views[2].isHidden ? proposed : splitView.bounds.width - 150
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard didPlaceDividers, !isKeepingEditorUsable else { return }
        if !toolPane.isHidden { defaults.set(Double(toolPane.frame.width), forKey: "toolboxWidth") }
        if !properties.isHidden, !explorerPane.isHidden { defaults.set(Double(properties.frame.height), forKey: "propertiesHeight") }
        if !explorerPane.isHidden { defaults.set(Double(explorerPane.frame.width), forKey: "explorerWidth") }
        if !panel.isHidden { defaults.set(Double(panel.frame.height), forKey: "consoleHeight") }
    }

    private func buildToolbar() {
        let toolbar = NSToolbar(identifier: "CodeForgeToolbar2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        // View ▸ Toolbars ▸ Customize…: drag buttons in and out, like Visual Studio's Customize dialog.
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window?.toolbar = toolbar
        window?.toolbarStyle = .unified

        startButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Start")
        startButton.imagePosition = .imageLeading
        startButton.bezelStyle = .texturedRounded
        startButton.contentTintColor = .systemGreen
        startButton.font = .systemFont(ofSize: 12, weight: .medium)
        startButton.target = self
        startButton.action = #selector(runActiveFile(_:))
        startButton.toolTip = "Start (⌘R)"
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.newProject, .open, .saveAll, .navigateBack, .navigateForward, .flexibleSpace, .configuration, .start, .debug, .stop, .flexibleSpace, .panel, .files]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Each item once, then the extras; spaces can be added any number of times.
        var seen = Set<NSToolbarItem.Identifier>()
        return (toolbarDefaultItemIdentifiers(toolbar) + [.build, .runTests, .findInFiles, .quickActions, .comment, .addItem, .gitChanges,
                                                          .toolbox, .serverExplorer, .classView, .objectBrowser, .taskList, .space])
            .filter { seen.insert($0).inserted }
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == .configuration {
            configurationMenu.removeAllItems()
            configurationMenu.addItems(withTitles: BuildConfiguration.allCases.map(\.rawValue))
            configurationMenu.selectItem(withTitle: configuration.rawValue)
            configurationMenu.target = self
            configurationMenu.action = #selector(configurationChosen(_:))
            configurationMenu.toolTip = "Solution Configuration"
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Configuration"
            item.view = configurationMenu
            return item
        }
        if id == .start {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Start"
            item.view = startButton
            return item
        }
        let specs: [NSToolbarItem.Identifier: (String, String, Selector)] = [
            .files: ("Explorer", explorerOnRight ? "sidebar.right" : "sidebar.left", #selector(toggleExplorer(_:))),
            .newProject: ("New Project", "plus.rectangle.on.folder", #selector(newProject(_:))),
            .open: ("Open", "folder", #selector(openDocument(_:))),
            .saveAll: ("Save All", "square.and.arrow.down.on.square", #selector(saveAllDocuments(_:))),
            .stop: ("Stop", "stop.fill", #selector(stopRunning(_:))),
            .debug: ("Debug", "ladybug", #selector(startDebugging(_:))),
            .panel: ("Panel", "rectangle.bottomthird.inset.filled", #selector(toggleConsole(_:))),
            .build: ("Build", "hammer", #selector(buildProject(_:))),
            .runTests: ("Run All Tests", "checkmark.diamond", #selector(runAllTests(_:))),
            .findInFiles: ("Find in Files", "doc.text.magnifyingglass", #selector(findInFiles(_:))),
            .quickActions: ("Quick Actions", "lightbulb", #selector(showQuickActions(_:))),
            .comment: ("Comment / Uncomment", "text.bubble", #selector(CodeTextView.toggleComment(_:))),
            .addItem: ("Add New Item", "doc.badge.plus", #selector(addNewItem(_:))),
            .gitChanges: ("Git Changes", "arrow.triangle.branch", #selector(showGitChanges(_:))),
            .toolbox: ("Toolbox", "wrench.and.screwdriver", #selector(toggleToolbox(_:))),
            .serverExplorer: ("Server Explorer", "cylinder.split.1x2", #selector(showServerExplorer(_:))),
            .classView: ("Class View", "list.bullet.indent", #selector(showClassView(_:))),
            .objectBrowser: ("Object Browser", "books.vertical", #selector(showObjectBrowser(_:))),
            .navigateBack: ("Navigate Backward", "chevron.backward", #selector(navigateBackward(_:))),
            .navigateForward: ("Navigate Forward", "chevron.forward", #selector(navigateForward(_:))),
            .taskList: ("Task List", "checklist", #selector(showTaskList(_:))),
        ]
        guard let (label, symbol, action) = specs[id] else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = id == .comment ? nil : self
        item.action = action
        if id == .stop { item.image = item.image?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) }
        return item
    }

    // MARK: Wiring

    private func connectCallbacks() {
        tabBar.onSelect = { [weak self] in
            self?.recordPlace()
            self?.select($0)
        }
        tabBar.onClose = { [weak self] in _ = self?.closeDocument(at: $0) }
        explorer.onOpenFile = { [weak self] in self?.open($0) }
        explorer.onOpenFolder = { [weak self] in self?.openDocument(nil) }
        explorer.onRenamed = { [weak self] old, new in
            for document in self?.documents ?? [] {
                guard let url = document.url, url == old || url.path.hasPrefix(old.path + "/") else { continue }
                document.url = URL(fileURLWithPath: new.path + url.path.dropFirst(old.path.count))
                document.language = Languages.forFile(named: document.url!.lastPathComponent)
            }
            self?.refreshChrome()
        }
        explorer.onTrashed = { [weak self] trashed in
            guard let self else { return }
            for index in documents.indices.reversed() {
                if let url = documents[index].url, url == trashed || url.path.hasPrefix(trashed.path + "/") {
                    documents.remove(at: index)
                    if index <= selectedIndex { selectedIndex -= 1 }
                }
            }
            select(documents.isEmpty ? -1 : max(selectedIndex, 0))
        }
        console.onInput = { [weak self] line in
            guard let self else { return }
            if let debugSession, debugSession.state != .ended, debugSession.configuration.forwardsInput {
                console.append(line + "\n", .input)
                return debugSession.sendInput(line)
            }
            guard runner.isRunning else {
                runStatus.stringValue = "No program is running to receive input"
                return NSSound.beep()
            }
            console.append(line + "\n", .input)
            runner.send(line)
        }
        runner.onOutput = { [weak self] text, kind in
            self?.console.append(text, kind)
            self?.openBrowserIfServerStarted(text)
        }
        panel.onHide = { [weak self] in self?.setConsoleVisible(false) }
        panel.references.onOpen = { [weak self] url, line, column in self?.open(url, line: line, column: column) }
        panel.findResults.onOpen = { [weak self] url, line, column in self?.open(url, line: line, column: column) }
        panel.taskList.onOpen = { [weak self] url, line, column in self?.open(url, line: line, column: column) }
        intelliSense.document = { [weak self] textView in self?.documents.first { $0.textView === textView } }
        intelliSense.documents = { [weak self] in self?.documents ?? [] }
        intelliSense.projectFolder = { [weak self] in self?.workspaceURL }
        intelliSense.diagnostics = { [weak self] url in self?.liveDiagnostics[url.standardizedFileURL] ?? [] }
        LanguageServerManager.shared.onApplyEdit = { [weak self] edits in self?.intelliSense.apply(edits, summary: "Changed") }
        ProjectIndex.shared.onChange = { [weak self] in
            self?.sidebar.classView.reload()
            ObjectBrowserWindow.shared.reload()
        }
        sidebar.classView.onOpen = { [weak self] url, line in self?.open(url, line: line) }
        ObjectBrowserWindow.shared.onOpen = { [weak self] url, line in
            self?.open(url, line: line)
            self?.window?.makeKeyAndOrderFront(nil)
        }
        SnippetStore.onChange = { [weak self] in self?.toolbox.show(language: self?.current?.language, force: true) }
        toolPane.servers.onShowData = { [weak self] connection, table in
            self?.runQuery(DatabaseClient.topRowsQuery(connection.kind, table: table), on: connection, title: table)
        }
        toolPane.servers.onNewQuery = { [weak self] connection in self?.newQuery(on: connection) }
        let find = FindInFilesWindow.shared
        find.context = { [weak self] in
            guard let self else { return (nil, nil, []) }
            let open = documents.compactMap { document in document.url.map { ($0, document.textView.string) } }
            return (workspaceURL, current?.url?.deletingLastPathComponent(), open)
        }
        find.onResults = { [weak self] summary, matches in
            guard let self else { return }
            panel.findResults.set(summary: summary, matches: matches)
            showPanelTab(.findResults)
            panel.updateTabTitles()
        }
        find.onStatus = { [weak self] in self?.runStatus.stringValue = $0 }
        find.onReplaceInOpenDocuments = { [weak self] expression, replacement, isRegex, urls in
            var handled = Set<URL>()
            var count = 0
            for document in self?.documents ?? [] {
                guard let url = document.url?.standardizedFileURL, urls.contains(url) else { continue }
                let textView = document.textView
                let result = FileSearch.replace(in: textView.string, expression: expression, with: replacement, regularExpression: isRegex)
                guard result.count > 0 else { continue }
                let all = NSRange(location: 0, length: (textView.string as NSString).length)
                if textView.shouldChangeText(in: all, replacementString: result.text) {
                    textView.textStorage?.replaceCharacters(in: all, with: result.text)
                    textView.didChangeText()
                    handled.insert(url)
                    count += result.count
                }
            }
            return (handled, count)
        }
        intelliSense.onOpenLocation = { [weak self] url, line, column in self?.open(url, line: line, column: column) }
        intelliSense.onStatus = { [weak self] in self?.runStatus.stringValue = $0 }
        intelliSense.onReferences = { [weak self] word, locations in
            guard let self else { return }
            panel.references.set(title: word, locations)
            showPanelTab(.references)
        }
        LanguageServerManager.shared.onServerIdle = { [weak self] server in
            guard let self else { return }
            documents.filter { $0.session?.server === server }.forEach(updateCodeLens)
        }
        LanguageServerManager.shared.onDiagnostics = { [weak self] url, diagnostics in
            guard let self else { return }
            // A server still finishing with the project just closed can report on its files: those aren't this
            // project's errors. Keep reports for files in the project folder or open in a tab.
            let file = url.standardizedFileURL
            let path = file.resolvingSymlinksInPath().path
            let isOpen = documents.contains { $0.url?.standardizedFileURL.resolvingSymlinksInPath().path == path }
            let inProject = workspaceURL.map { path.hasPrefix($0.standardizedFileURL.resolvingSymlinksInPath().path + "/") } ?? false
            guard isOpen || inProject else { return }
            liveDiagnostics[file] = diagnostics
            refreshDiagnostics()
        }
        panel.errors.onOpen = { [weak self] url, diagnostic in self?.open(url, line: diagnostic.line, column: diagnostic.column) }
        git.onOpenFile = { [weak self] in self?.open($0) }
        git.onShowText = { [weak self] title, text, language in self?.openReadOnly(title: title, text: text, languageId: language) }
        git.onMessage = { [weak self] in self?.runStatus.stringValue = $0 }
        // Pull, a branch switch or a command in the terminal can add or remove files: show them, as on returning
        // to Kryndev. (Open tabs already follow their files.)
        git.onFilesChanged = { [weak self] in self?.explorer.reload() }
        // A command in the terminal can also be git itself (switch, pull, commit): the branch and changes follow.
        panel.terminal.onCommandFinished = { [weak self] in
            self?.explorer.reload()
            self?.git.refresh()
        }
        git.onStatusChange = { [weak self] status in self?.updateBranchButton(status) }
        toolbox.onInsert = { [weak self] item in
            guard let self, let current, current.textView.isEditable else { return NSSound.beep() }
            if let host = designHosts[ObjectIdentifier(current)], host.mode == .design { host.setMode(.split) }
            current.textView.insertSnippet(item)
        }
        properties.onChangeAttribute = { [weak self] index, name, value in self?.changeAttribute(index, name: name, value: value) }
        startPage.onOpenRecent = { [weak self] in self?.open($0) }
        startPage.onNewProject = { [weak self] in self?.newProject(nil) }
        startPage.onOpen = { [weak self] in self?.openDocument(nil) }
        startPage.onClone = { [weak self] in self?.cloneRepository(nil) }
        startPage.onNewFile = { [weak self] in self?.newDocument(nil) }
        runner.onExit = { [weak self] status, seconds in self?.runFinished(status: status, seconds: seconds) }
    }

    @objc private func appDidBecomeActive() {
        explorer.reload()
        git.refresh()
        reloadFilesChangedOnDisk()
    }

    private var askingAboutDiskChange = false

    /// Tabs follow changes made to their files outside Kryndev, as in Visual Studio: without this, the next Save
    /// silently put back the old text over a git checkout or a formatter's work.
    private func reloadFilesChangedOnDisk() {
        guard !askingAboutDiskChange else { return }
        var changed = false
        for document in documents {
            switch document.reloadFromDisk() {
            case .none: continue
            case .adopt, .reload: changed = true
            case .ask:
                // Unsaved edits would be lost: ask, but only while the user is here to answer.
                guard NSApp.isActive else { continue }
                askingAboutDiskChange = true
                if let index = documents.firstIndex(where: { $0 === document }) { select(index) }
                if Prompt.confirm("“\(document.displayName)” changed on disk",
                                  message: "It was changed outside Kryndev, and this tab has unsaved changes. Reload it from disk and lose them?",
                                  button: "Reload") {
                    document.reloadFromDisk(force: true)
                    changed = true
                } else {
                    document.keepEdits()
                }
                askingAboutDiskChange = false
            }
        }
        if changed, current != nil { updateProperties() }
    }

    // MARK: Documents

    /// Opens a file and moves the cursor to a 1-based line (and column).
    func open(_ url: URL, line: Int, column: Int? = nil) {
        recordPlace()
        open(url)
        guard let current, current.url?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() else { return }
        current.reveal(line: line, column: column)
    }

    /// Opens a file in a tab, or a folder as the workspace.
    func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            setWorkspace(url)
            return
        }
        let target = url.standardizedFileURL
        // The same file through a symbolic link (a debugger reports the real path) is the same tab.
        if let index = documents.firstIndex(where: { $0.url?.resolvingSymlinksInPath() == target.resolvingSymlinksInPath() }) {
            return select(index)
        }
        do {
            let document = makeDocument(url: target, text: try EditorDocument.readText(target))
            documents.append(document)
            select(documents.count - 1)
            NSDocumentController.shared.noteNewRecentDocumentURL(target)
        } catch {
            Prompt.show("Couldn't open “\(url.lastPathComponent)”", message: error.localizedDescription)
        }
    }

    /// `restoringFiles`: open the project's tabs from last time (or its main file), as Visual Studio does. Not when the caller
    /// opens files itself (Kryndev's own session at launch, a new project's template).
    func setWorkspace(_ url: URL?, restoringFiles: Bool = true) {
        // Like closing a solution in Visual Studio: the old project's tabs, errors and output go with it.
        // Also when no folder was open: files opened on their own don't carry over into a project.
        if workspaceURL?.standardizedFileURL != url?.standardizedFileURL {
            guard closeProject() else { return }
        }
        workspaceURL = url
        explorer.setRoot(url)
        documents.forEach(attachLanguageServer)
        panel.terminal.directory = url ?? FileManager.default.homeDirectoryForCurrentUser
        git.folder = url
        ProjectIndex.shared.setFolder(url)
        if let url {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            if explorerPane.isHidden { toggleExplorer(nil) }
        }
        startPage.openFolder = url
        if let url, restoringFiles, documents.isEmpty { reopenFiles(of: url) }
        if current == nil { startPage.reload() }
        refreshChrome()
        saveSession()
    }

    /// The tabs a project had when it was last open, if their files are still there; the first time, its main file.
    private func reopenFiles(of folder: URL) {
        let entry = (defaults.dictionary(forKey: "projectFiles") ?? [:])[folder.standardizedFileURL.path] as? [String: Any]
        let files = (entry?["files"] as? [String] ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        if files.isEmpty {
            if let main = ProjectSession.mainFile(in: folder) { open(main) }
            return
        }
        files.forEach { open(URL(fileURLWithPath: $0)) }
        if let selected = entry?["selected"] as? String,
           let index = documents.firstIndex(where: { $0.url?.standardizedFileURL.path == URL(fileURLWithPath: selected).standardizedFileURL.path }) {
            select(index)
        }
    }

    /// Keeps the open project's tabs for the next time it's opened (the 40 projects used most recently).
    private func rememberProjectFiles() {
        guard let workspaceURL else { return }
        let files = documents.compactMap { $0.url?.path }
        guard !files.isEmpty else { return }   // closing every tab isn't a choice to remember: the project would open empty
        var all = defaults.dictionary(forKey: "projectFiles") ?? [:]
        all[workspaceURL.standardizedFileURL.path] = ["files": files, "selected": current?.url?.path ?? "", "time": Date().timeIntervalSince1970]
        if all.count > 40 {
            let oldest = all.sorted { (($0.value as? [String: Any])?["time"] as? Double ?? 0) < (($1.value as? [String: Any])?["time"] as? Double ?? 0) }
            oldest.prefix(all.count - 40).forEach { all.removeValue(forKey: $0.key) }
        }
        defaults.set(all, forKey: "projectFiles")
    }

    /// Closes every tab, as closing a solution in Visual Studio does (asking about unsaved ones first), and clears what
    /// the project left behind. Files from outside the project go too: kept, they piled up from project to project
    /// with their errors. Returns false if the user cancelled, which leaves everything as it was.
    private func closeProject() -> Bool {
        for document in documents where document.isDirty {
            if let index = documents.firstIndex(where: { $0 === document }) { select(index) }
            guard confirmDiscard(document) else { return false }
        }
        rememberProjectFiles()
        debugSession?.stop()
        runner.stop()
        for document in documents { document.session = nil }
        designHosts = [:]
        documents.removeAll()
        selectedIndex = -1
        liveDiagnostics = [:]
        runDiagnostics = []
        runFolder = nil
        console.clear(nil)
        runStatus.stringValue = ""
        panel.references.set(title: "", [])
        panel.findResults.set(summary: nil, matches: [])
        panel.taskList.set(summary: nil, matches: [])
        refreshDiagnostics()
        select(-1)
        return true
    }

    private func makeDocument(url: URL?, text: String, name customName: String? = nil) -> EditorDocument {
        var name = customName ?? "Untitled"
        if url == nil, customName == nil {
            untitledCount += 1
            if untitledCount > 1 { name += " \(untitledCount)" }
        }
        let document = EditorDocument(url: url, text: text, fontSize: fontSize, untitledName: name)
        document.textView.assistant = intelliSense
        if let path = url?.standardizedFileURL.path {
            document.ruler.breakpoints = breakpoints[path] ?? []
            document.ruler.bookmarks = bookmarks[path] ?? []
        }
        document.onLinesChange = { [weak self, weak document] line, removed, added in
            guard let document else { return }
            self?.linesChanged(in: document, line: line, removed: removed, added: added)
        }
        document.ruler.onToggleBreakpoint = { [weak self, weak document] line in
            guard let document else { return }
            self?.toggleBreakpoint(in: document, line: line)
        }
        document.onStateChange = { [weak self, weak document] in
            guard let self, let document else { return }
            // A new file name or language may need a different language server.
            if document.session?.url != document.url?.standardizedFileURL
                || document.session.map({ !$0.server.spec.languages.contains(document.language.id) }) == true
                || (document.session == nil && document.url != nil && !triedSessions.contains(ObjectIdentifier(document))) {
                attachLanguageServer(document)
            }
            refreshChrome()
        }
        attachLanguageServer(document)
        document.onSelectionChange = { [weak self, weak document] in
            if document === self?.current {
                self?.updateCursorStatus()
                self?.schedulePropertiesUpdate()
            }
        }
        document.onTextChange = { [weak self, weak document] in
            guard let self, let document else { return }
            designHosts[ObjectIdentifier(document)]?.textChanged()
        }
        return document
    }

    private func select(_ index: Int) {
        selectedIndex = documents.indices.contains(index) ? index : -1
        editorHost.subviews.forEach { $0.removeFromSuperview() }
        if current == nil { startPage.reload() }
        let content: NSView = current.map { contentView(for: $0) } ?? startPage
        content.translatesAutoresizingMaskIntoConstraints = false
        editorHost.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: editorHost.topAnchor),
            content.leadingAnchor.constraint(equalTo: editorHost.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: editorHost.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: editorHost.bottomAnchor),
        ])
        if let current {
            window?.makeFirstResponder(current.textView)
            if let url = current.url { explorer.select(url) }
        }
        toolbox.show(language: current?.language)
        updateProperties()
        refreshChrome()
    }

    /// HTML pages get the Design / Split / Source views; everything else is just the editor.
    private func contentView(for document: EditorDocument) -> NSView {
        guard document.language.id == "html", document.url.map({ ["html", "htm", "xhtml"].contains($0.pathExtension.lowercased()) }) ?? true else {
            if let host = designHosts.removeValue(forKey: ObjectIdentifier(document)) {
                document.scrollView.removeFromSuperview()
                host.removeFromSuperview()
            }
            return document.scrollView
        }
        if let host = designHosts[ObjectIdentifier(document)] { return host }
        let host = DesignHost(document: document)
        host.onSelectElement = { [weak self, weak document] tag, index in
            guard let document else { return }
            self?.selectElement(tag, index: index, in: document)
        }
        designHosts[ObjectIdentifier(document)] = host
        return host
    }

    /// Clicking an element in the design view puts the cursor in its tag (index = its place among tags with that name).
    private func selectElement(_ tag: String, index: Int, in document: EditorDocument) {
        let text = document.textView.string as NSString
        guard index >= 0, let regex = try? NSRegularExpression(pattern: "<" + NSRegularExpression.escapedPattern(for: tag) + #"(?=[\s/>])"#, options: .caseInsensitive) else { return }
        let matches = regex.matches(in: text as String, range: NSRange(location: 0, length: text.length))
        guard matches.indices.contains(index) else { return }
        let location = matches[index].range.location + 1
        document.textView.setSelectedRange(NSRange(location: location, length: 0))
        document.textView.scrollRangeToVisible(document.textView.selectedRange())
        updateProperties()
    }

    // MARK: Toolbox and Properties

    private func schedulePropertiesUpdate() {
        pendingPropertiesUpdate?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.updateProperties() }
        pendingPropertiesUpdate = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// The element at the cursor in HTML and Razor files; otherwise the file's details.
    private func updateProperties() {
        guard !properties.isHidden else { return }
        guard let current else { return properties.showNothing() }
        if ["html", "razor"].contains(current.language.id),
           let tag = HTMLTag.at(current.textView.selectedRange().location, in: current.textView.string) {
            propertiesTagLocation = (ObjectIdentifier(current), tag.range.location)
            properties.show(tag: tag)
        } else {
            propertiesTagLocation = nil
            properties.show(file: current)
        }
    }

    /// Rewrites the tag at the cursor after a change in the Properties window (one undoable edit).
    private func changeAttribute(_ index: Int, name: String?, value: String?) {
        guard let current, let shown = propertiesTagLocation, shown.document == ObjectIdentifier(current) else { return }
        let textView = current.textView
        guard var tag = HTMLTag.at(shown.location + 1, in: textView.string), tag.range.location == shown.location else { return NSSound.beep() }
        if index >= tag.attributes.count {
            guard let name else { return }
            tag.attributes.append((name, value ?? ""))
        } else if let name {
            tag.attributes[index] = (name, value)
        } else {
            tag.attributes.remove(at: index)
        }
        let replacement = tag.source
        guard textView.shouldChangeText(in: tag.range, replacementString: replacement) else { return }
        textView.textStorage?.replaceCharacters(in: tag.range, with: replacement)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: tag.range.location + 1, length: 0))
        updateProperties()
    }

    @objc func toggleToolbox(_ sender: Any?) {
        setToolPaneVisible(toolPane.isHidden)
        if !toolPane.isHidden { toolPane.show(0) }
    }

    private func setToolPaneVisible(_ visible: Bool) {
        guard toolPane.isHidden == visible else { return }
        toolPane.isHidden = !visible
        defaults.set(toolPane.isHidden, forKey: "toolboxHidden")
        outerSplit.adjustSubviews()
        place(toolPane, width: defaults.double(forKey: "toolboxWidth").clamped(150, 400, default: 230))
    }

    @objc func toggleProperties(_ sender: Any?) {
        properties.isHidden.toggle()
        defaults.set(properties.isHidden, forKey: "propertiesHidden")
        explorerPane.adjustSubviews()
        if !properties.isHidden {
            let height = defaults.double(forKey: "propertiesHeight").clamped(120, 700, default: 260)
            explorerPane.setPosition(explorerPane.bounds.height - height, ofDividerAt: 0)
            updateProperties()
        }
    }

    private var triedSessions = Set<ObjectIdentifier>()

    /// Connects a document to its language server for IntelliSense, if one is installed.
    private func attachLanguageServer(_ document: EditorDocument) {
        triedSessions.insert(ObjectIdentifier(document))
        guard let url = document.url?.standardizedFileURL else { document.session = nil; return }
        let root = workspaceURL.flatMap { url.path.hasPrefix($0.path + "/") ? $0 : nil } ?? url.deletingLastPathComponent()
        guard let server = LanguageServerManager.shared.server(for: document.language, root: root) else {
            document.session = nil
            return
        }
        if document.session?.server === server, document.session?.url == url { return }
        document.session = LanguageSession(document: document, server: server, url: url)
        // Give the server a moment to read the project before asking for CodeLens data.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak document] in
            if let document { self?.updateCodeLens(document) }
        }
    }

    /// Shows build/run errors and live language-server errors together.
    private func refreshDiagnostics() {
        let live = liveDiagnostics.values.flatMap { $0 }
        let folder = runFolder ?? workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser
        panel.errors.set(DiagnosticMerge.merged(run: runDiagnostics, live: live, folder: folder), folder: folder)
        panel.updateTabTitles()
        for document in documents {
            guard let url = document.url?.standardizedFileURL else { continue }
            let path = url.resolvingSymlinksInPath().path
            let fromRun = runDiagnostics.filter { DiagnosticMerge.path(of: $0, in: folder) == path }
            document.setDiagnostics(DiagnosticMerge.merged(run: fromRun, live: liveDiagnostics[url] ?? [], folder: folder))
        }
    }

    /// Returns false if the user cancelled.
    @discardableResult
    private func closeDocument(at index: Int) -> Bool {
        guard documents.indices.contains(index) else { return true }
        guard confirmDiscard(documents[index]) else { return false }
        documents[index].session = nil
        if let url = documents[index].url?.standardizedFileURL { liveDiagnostics[url] = nil }
        documents.remove(at: index)
        if index < selectedIndex || selectedIndex >= documents.count { selectedIndex -= 1 }
        select(selectedIndex)
        refreshDiagnostics()
        saveSession()
        return true
    }

    /// Asks to save a document with unsaved changes. Returns false if the user cancelled.
    private func confirmDiscard(_ document: EditorDocument) -> Bool {
        guard document.isDirty else { return true }
        #if DEBUG
        if let answer = ProcessInfo.processInfo.environment["CF_DISCARD"] {
            print("ASKED about unsaved \(document.displayName); answering \(answer)")
            switch answer {
            case "save": return save(document)
            case "dont": return true
            default: return false
            }
        }
        #endif
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(document.displayName)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(document)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// Checks every unsaved document before the window closes or the app quits.
    func confirmCloseAll() -> Bool {
        for (index, document) in documents.enumerated() where document.isDirty {
            select(index)
            guard confirmDiscard(document) else { return false }
        }
        return true
    }

    @discardableResult
    private func save(_ document: EditorDocument) -> Bool {
        guard document.url != nil else { return saveAs(document) }
        do {
            try document.write()
            if let url = document.url { ProjectIndex.shared.update(url, text: document.textView.string) }
            if panel.selected == .taskList { refreshTaskList() }
            if document === current { updateProperties() }   // size and date changed
            git.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak document] in
                if let document { self?.updateCodeLens(document) }
            }
            return true
        } catch {
            Prompt.show("Couldn't save “\(document.displayName)”", message: error.localizedDescription)
            return false
        }
    }

    private func saveAs(_ document: EditorDocument) -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.url?.lastPathComponent ?? document.displayName
        panel.directoryURL = document.url?.deletingLastPathComponent() ?? workspaceURL
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let wasPlainText = document.language.id == Languages.plainText.id
        document.url = url
        if wasPlainText || document.language.id != Languages.forFile(named: url.lastPathComponent).id {
            document.language = Languages.forFile(named: url.lastPathComponent)
        }
        let saved = save(document)
        explorer.reload()
        saveSession()
        return saved
    }

    // MARK: Chrome

    private func refreshChrome() {
        tabBar.update(documents.map {
            TabBarView.Tab(title: $0.displayName, isDirty: $0.isDirty, toolTip: $0.url?.path)
        }, selected: selectedIndex)
        window?.title = current?.displayName ?? "Kryndev"
        window?.subtitle = workspaceURL?.lastPathComponent ?? ""
        window?.representedURL = current?.url
        window?.isDocumentEdited = current?.isDirty ?? false
        languageMenu.isHidden = current == nil
        if let id = current?.language.id, let item = languageMenu.itemArray.first(where: { $0.representedObject as? String == id }) {
            languageMenu.select(item)
        }
        updateCursorStatus()
        updateIntelliSenseStatus()
        updateRunChrome()
    }

    /// The Start button names what ⌘R will run; the status bar is orange while running, purple with no folder.
    private func updateRunChrome() {
        let custom = customCommandKey.flatMap { defaults.string(forKey: $0) }
        let project = custom == nil ? projectRunPlan : nil
        startButton.title = " " + (custom != nil ? workspaceURL!.lastPathComponent
            : project.map { _ in workspaceURL!.lastPathComponent } ?? current?.displayName ?? "Start")
        startButton.toolTip = project.map { "Start \($0.name): \($0.run ?? "") (⌘R)" } ?? "Start (⌘R)"
        startButton.isEnabled = !isRunning && (custom != nil || current != nil)
        let debugging = debugSession != nil
        statusBar.color = isRunning || debugging ? Theme.statusBusy : (workspaceURL == nil ? Theme.statusIdle : Theme.statusAccent)
        startButton.isEnabled = startButton.isEnabled && !debugging
        window?.toolbar?.validateVisibleItems()
    }

    /// "IntelliSense: SourceKit-LSP", or an offer to install the server for this language.
    private func updateIntelliSenseStatus() {
        guard let current, let spec = LanguageServerSpecs.spec(forLanguage: current.language.id) else {
            // VB.NET and other languages without a server get CodeForge's own IntelliSense.
            let basic = current.map { SymbolParser.supports(languageId: $0.language.id) } ?? false
            intelliButton.isHidden = !basic
            intelliButton.title = "IntelliSense: Kryndev"
            intelliButton.toolTip = "Completions (⌃Space) from your project and common .NET classes, hover info, Go to Definition (F12), Find All References (⇧F12), Rename (F2) and Extract Method (⌥⌘M)"
            return
        }
        intelliButton.isHidden = false
        if current.session != nil {
            intelliButton.title = "IntelliSense: \(spec.name)"
            intelliButton.toolTip = "Completions (⌃Space), hover info, Go to Definition (F12), Find All References (⇧F12), Rename (F2)"
        } else if current.url == nil {
            intelliButton.title = "IntelliSense: save the file first"
            intelliButton.toolTip = nil
        } else if LanguageServerManager.shared.installCommand(for: spec) != nil {
            intelliButton.title = "Install \(current.language.name) IntelliSense…"
            intelliButton.toolTip = "Installs \(spec.name) into Kryndev's own folder"
        } else {
            intelliButton.title = "IntelliSense: \(spec.name) not found"
            intelliButton.toolTip = spec.installHint
        }
    }

    @objc private func intelliButtonClicked(_ sender: Any?) {
        guard let current, LanguageServerSpecs.spec(forLanguage: current.language.id) != nil else { return }
        guard let spec = LanguageServerSpecs.spec(forLanguage: current.language.id), current.session == nil else { return }
        guard let command = LanguageServerManager.shared.installCommand(for: spec) else {
            return Prompt.show("\(spec.name) isn't installed", message: spec.installHint, style: .informational)
        }
        let message = spec.dotnetTool != nil
            ? "Kryndev will use the .NET SDK to download \(spec.name) into its own folder (about 30 MB)."
            : "Kryndev will run npm to download \(spec.npmPackages.joined(separator: ", ")) into its own folder (about 50 MB). You need Node.js (brew install node)."
        guard Prompt.confirm("Install \(spec.name)?", message: message, button: "Install") else { return }
        pendingInstall = spec
        start(command, in: FileManager.default.homeDirectoryForCurrentUser)
    }

    @objc func goToDefinition(_ sender: Any?) {
        guard let current else { return }
        intelliSense.textView(current.textView, goToDefinitionAt: current.textView.selectedRange().location)
    }

    @objc func findAllReferences(_ sender: Any?) {
        if let current { intelliSense.findReferences(in: current.textView) }
    }

    @objc func renameSymbol(_ sender: Any?) {
        if let current { intelliSense.rename(in: current.textView) }
    }

    private func updateCursorStatus() {
        guard let current else { return cursorStatus.stringValue = "" }
        let position = current.cursorPosition
        let selected = current.textView.selectedRange().length
        let indent = current.language.indentWithTabs ? "Tabs" : "Spaces: 4"
        cursorStatus.stringValue = "Ln \(position.line), Col \(position.column)" + (selected > 0 ? " (\(selected) selected)" : "") + "    \(indent)    UTF-8"
    }

    @objc private func languageChosen(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String, let language = Languages.language(id: id) else { return }
        current?.language = language
    }

    // MARK: Session

    func saveSession() {
        rememberProjectFiles()
        defaults.set(workspaceURL?.path, forKey: "workspace")
        defaults.set(documents.compactMap { $0.url?.path }, forKey: "openFiles")
        defaults.set(current?.url?.path, forKey: "selectedFile")
    }

    func restoreSession() {
        if let saved = defaults.dictionary(forKey: "breakpoints") as? [String: [Int]] {
            breakpoints = saved.mapValues(Set.init)
        }
        if let saved = defaults.dictionary(forKey: "bookmarks") as? [String: [Int]] {
            bookmarks = saved.mapValues(Set.init)
        }
        // Read everything first: opening the folder saves the (still empty) session.
        let files = defaults.stringArray(forKey: "openFiles") ?? []
        let selected = defaults.string(forKey: "selectedFile")
        if let path = defaults.string(forKey: "workspace"), FileManager.default.fileExists(atPath: path) {
            setWorkspace(URL(fileURLWithPath: path), restoringFiles: false)   // its tabs are opened just below
        }
        for path in files where FileManager.default.fileExists(atPath: path) {
            open(URL(fileURLWithPath: path))
        }
        if let path = selected,
           let index = documents.firstIndex(where: { $0.url?.standardizedFileURL == URL(fileURLWithPath: path).standardizedFileURL }) {
            select(index)
        }
        saveSession()
    }

    // MARK: File menu

    @objc func newDocument(_ sender: Any?) {
        documents.append(makeDocument(url: nil, text: ""))
        select(documents.count - 1)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose a folder to open as a project, or files to edit."
        panel.directoryURL = workspaceURL
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(open)
    }

    @objc func quickOpen(_ sender: Any?) {
        guard let workspaceURL, let window else { return openDocument(sender) }
        QuickOpen(root: workspaceURL) { [weak self] in self?.open($0) }.show(in: window)
    }

    @objc func saveDocument(_ sender: Any?) {
        if let current { save(current) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        if let current { _ = saveAs(current) }
    }

    @objc func saveAllDocuments(_ sender: Any?) {
        for document in documents where document.isDirty { save(document) }
    }

    @objc func closeTab(_ sender: Any?) {
        if current != nil { closeDocument(at: selectedIndex) } else { window?.performClose(sender) }
    }

    @objc func closeFolder(_ sender: Any?) {
        setWorkspace(nil)
    }

    @objc func selectNextTab(_ sender: Any?) {
        if !documents.isEmpty { select((selectedIndex + 1) % documents.count) }
    }

    @objc func selectPreviousTab(_ sender: Any?) {
        if !documents.isEmpty { select((selectedIndex - 1 + documents.count) % documents.count) }
    }

    // MARK: View menu

    @objc func toggleExplorer(_ sender: Any?) {
        explorerPane.isHidden.toggle()
        defaults.set(explorerPane.isHidden, forKey: "explorerHidden")
        outerSplit.adjustSubviews()
        placeExplorerDivider()
    }

    @objc func toggleConsole(_ sender: Any?) {
        setConsoleVisible(panel.isHidden)
    }

    private func setConsoleVisible(_ visible: Bool) {
        guard panel.isHidden == visible else { return }
        panel.isHidden = !visible
        defaults.set(!visible, forKey: "consoleHidden")
        innerSplit.adjustSubviews()
        if visible {
            let height = defaults.double(forKey: "consoleHeight").clamped(80, 800, default: 220)
            innerSplit.setPosition(innerSplit.bounds.height - height, ofDividerAt: 0)
        }
    }

    @objc func increaseFontSize(_ sender: Any?) { setFontSize(fontSize + 1) }
    @objc func decreaseFontSize(_ sender: Any?) { setFontSize(fontSize - 1) }
    @objc func resetFontSize(_ sender: Any?) { setFontSize(13) }

    private func setFontSize(_ size: CGFloat) {
        fontSize = min(max(size, 9), 32)
        documents.forEach { $0.setFontSize(fontSize) }
    }

    // MARK: Run menu

    private var customCommandKey: String? { workspaceURL.map { "runCommand:" + $0.path } }

    /// Runs the project's custom command if one is set, otherwise the current file.
    @objc func runActiveFile(_ sender: Any?) {
        if let key = customCommandKey, let command = defaults.string(forKey: key), !command.isEmpty, let folder = workspaceURL {
            saveAllDocuments(nil)
            guard toolIsInstalled(for: command) else { return }
            start(command, in: folder)
            return console.focusInput()
        }
        // Like Visual Studio's startup project: Start runs the whole project when the file belongs to it.
        if let plan = projectRunPlan, let run = plan.run {
            saveAllDocuments(nil)
            runningLanguage = nil
            guard toolIsInstalled(for: run), !sayLibraryCantStart() else { return }
            start(run, in: URL(fileURLWithPath: plan.folder))
            return console.focusInput()
        }
        guard let document = current else {
            return Prompt.show("Nothing to run", message: "Open a file, or choose Debug ▸ Set Run Command… to run a command for this folder.")
        }
        guard document.url != nil || saveAs(document), let file = document.url else { return }
        if document.isDirty { guard save(document) else { return } }
        guard let template = document.language.runCommand else {
            return Prompt.show("Kryndev doesn't know how to run \(document.language.name) files",
                               message: "Choose Debug ▸ Set Run Command… to enter the command for this folder.")
        }
        guard toolIsInstalled(for: template) else { return }
        let output = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "CodeForge").appendingPathComponent("build")
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        start(CommandTemplate.expand(template, file: file, outputDirectory: output), in: file.deletingLastPathComponent())
        runFile = file
        console.focusInput()   // a program may ask for input, and Return shouldn't go to the editor
    }

    /// A class library has no program to start; say so, as Visual Studio does, rather than show dotnet's own error.
    private func sayLibraryCantStart() -> Bool {
        guard let workspaceURL, let library = BuildSystem.libraryProject(in: workspaceURL) else { return false }
        setConsoleVisible(true)
        panel.show(.output)
        console.clear(nil)
        console.append("\(library) is a class library, so it can't be started directly. Use Build to compile it, or add it to a program that uses it.\n", .info)
        runStatus.stringValue = "A class library can't be started"
        return true
    }

    /// Says what to install, instead of running a command that can only fail.
    private func toolIsInstalled(for command: String) -> Bool {
        guard let tool = ToolRequirement.tool(ofCommand: command), !ToolCheck.isAvailable(tool) else { return true }
        let name = ToolRequirement.displayName(for: tool)
        setConsoleVisible(true)
        panel.show(.output)
        console.clear(nil)
        console.append("\(name) isn't installed, so this can't run yet.\n\(ToolRequirement.installHint(for: tool))\n", .error)
        runStatus.stringValue = "\(name) isn't installed"
        return false
    }

    private var runningLanguage: Language?
    private var openedBrowserForRun = false

    /// The detected project, when Start should run it instead of the current file.
    private var projectRunPlan: BuildPlan? {
        guard let workspaceURL, let detected = BuildSystem.detect(in: workspaceURL), detected.run != nil else { return nil }
        let plan = BuildSystem.plan(detected, for: configuration)
        guard let current else { return plan }
        return plan.languages.contains(current.language.id) ? plan : nil
    }

    /// ASP.NET (and other web servers) print the address they listen on; open it once, like Visual Studio does.
    private func openBrowserIfServerStarted(_ text: String) {
        guard !openedBrowserForRun, let address = BuildSystem.listeningAddress(text), let url = URL(string: address) else { return }
        openedBrowserForRun = true
        console.append("Opening \(url.absoluteString) in your browser…\n", .info)
        #if DEBUG
        if ProcessInfo.processInfo.environment["CF_NO_BROWSER"] != nil { return }
        #endif
        NSWorkspace.shared.open(url)
    }

    private func start(_ command: String, in folder: URL) {
        runningLanguage = defaults.string(forKey: customCommandKey ?? "")?.isEmpty == false ? nil : current?.language
        setConsoleVisible(true)
        panel.show(.output)
        console.clear(nil)
        console.append("$ \(command)\n", .info)
        runStatus.stringValue = "Running…"
        runFolder = folder
        runFile = nil
        openedBrowserForRun = false
        isRunning = true
        runDiagnostics = []
        refreshDiagnostics()
        runner.run(command, in: folder)
        updateRunChrome()
    }

    private func runFinished(status: Int32, seconds: TimeInterval) {
        let time = String(format: "%.2fs", seconds)
        // The program no longer needs input: typing goes back to the code.
        if console.isWaitingInInput, let editor = current?.textView { window?.makeFirstResponder(editor) }
        if runner.wasStopped {
            console.append("\n[Stopped after \(time)]\n", .info)
            isRunning = false
            afterBuild = nil
            pendingClone = nil
            pendingInstall = nil
            runStatus.stringValue = "Stopped"
            return updateRunChrome()
        }
        console.append("\n[Finished with exit code \(status) in \(time)]\n", status == 0 ? .info : .error)
        if status == 127, let hint = runningLanguage?.installHint {
            console.append("A required tool wasn't found. \(hint)\n", .info)
        }
        isRunning = false
        let diagnostics = DiagnosticParser.parse(console.text, file: runFile?.path)
        runDiagnostics = diagnostics
        refreshDiagnostics()
        let errorCount = diagnostics.filter { $0.severity == .error }.count
        if status != 0, errorCount > 0 { panel.show(.errors) }
        let created = creatingTemplate
        creatingTemplate = nil
        if status == 0 {
            // A run can succeed with problems listed (TypeScript still runs after a type error).
            runStatus.stringValue = "Finished in \(time)" + (errorCount > 0 ? " — \(errorCount) error\(errorCount == 1 ? "" : "s") in the Error List" : "")
        } else {
            runStatus.stringValue = errorCount > 0 ? "Failed — \(errorCount) error\(errorCount == 1 ? "" : "s")" : "Failed (exit code \(status))"
        }
        if status != 0, let created, let hint = ProjectTemplates.creationFailureHint(for: created, output: console.text) {
            console.append(hint + "\n", .info)
            runStatus.stringValue = "\(created.name) couldn't be created"
        }
        updateRunChrome()
        if let clone = pendingClone {
            pendingClone = nil
            if status == 0 { setWorkspace(clone) }
        }
        if let next = afterBuild {
            afterBuild = nil
            if status == 0 { next() }
        }
        git.refresh()
        if let spec = pendingInstall {
            pendingInstall = nil
            if status == 0 {
                console.append("\n\(spec.name) is installed. IntelliSense is on for \(spec.languages.joined(separator: ", ")) files.\n", .info)
                documents.filter { spec.languages.contains($0.language.id) }.forEach(attachLanguageServer)
                refreshChrome()
            }
        }
    }

    @objc func editRunCommand(_ sender: Any?) {
        guard let key = customCommandKey else {
            return Prompt.show("Open a folder first", message: "A run command is saved for each project folder.")
        }
        let message = """
            This command runs in the project folder when you press ⌘R, for example `swift run`, `npm start`, \
            `make` or `python3 main.py`. Leave it empty to run the current file instead.
            """
        guard let command = Prompt.ask("Run Command for “\(workspaceURL!.lastPathComponent)”", message: message,
                                       defaultValue: defaults.string(forKey: key) ?? "", confirm: "Save") else { return }
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        trimmed.isEmpty ? defaults.removeObject(forKey: key) : defaults.set(trimmed, forKey: key)
        updateRunChrome()
    }

    // MARK: Projects

    @objc func newProject(_ sender: Any?) {
        guard let window else { return }
        NewProjectSheet { [weak self] template, name, location in
            self?.createProject(template, named: name, in: location)
        }.show(in: window)
    }

    /// The installed .NET SDK's version (`dotnet --version` in the login shell's PATH), or "" when dotnet doesn't answer.
    private static func dotnetSdkVersion() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["dotnet", "--version"]
        var environment = LanguageServerManager.environment
        environment["DOTNET_NOLOGO"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        // Not waitUntilExit: it runs the main run loop meanwhile, so other events (a click on Run) would be handled in
        // the middle of finishing this one. dotnet has closed its output by now, so this is a few milliseconds.
        while process.isRunning { usleep(5_000) }
        return String(decoding: data, as: UTF8.self)
    }

    private func createProject(_ template: ProjectTemplate, named name: String, in location: URL) {
            if let tool = ToolRequirement.tool(for: template), !ToolCheck.isAvailable(tool) {
                let name = ToolRequirement.displayName(for: tool)
                guard Prompt.confirm("\(name) isn't installed",
                                     message: "This project needs it to run. \(ToolRequirement.installHint(for: tool))\n\nYou can create the project now and install it later.",
                                     button: template.command != nil ? "Try Anyway" : "Create Anyway") else { return }
            }
            if let command = ProjectTemplates.creationCommand(for: template, named: name) {
                // .NET templates come from `dotnet new`; open the project once it has been created.
                let folder = location.appendingPathComponent(name)
                guard !FileManager.default.fileExists(atPath: folder.path) else {
                    return Prompt.show("“\(name)” already exists", message: "Choose a different name or location.")
                }
                afterBuild = { [weak self] in
                    // A template from NuGet (Avalonia) can target a newer .NET than the SDK here: such a project couldn't build.
                    let sdk = ProjectTemplates.sdkMajor(Self.dotnetSdkVersion())
                    if !ProjectTemplates.matchInstalledSdk(in: folder, sdkMajor: sdk).isEmpty {
                        self?.console.append("The template targets a newer .NET than the SDK installed here, so the project now targets .NET \(sdk).\n", .info)
                    }
                    self?.setWorkspace(folder, restoringFiles: false)
                    self?.open(folder.appendingPathComponent(ProjectTemplates.mainFile(of: template, named: name)))
                }
                runningLanguage = Languages.language(id: "csharp")
                start(command, in: location)
                runStatus.stringValue = "Creating \(template.name)…"
                creatingTemplate = template
                return
            }
            do {
                let folder = try ProjectTemplates.create(template, named: name, in: location)
                if let command = template.runCommand { defaults.set(command, forKey: "runCommand:" + folder.path) }
                setWorkspace(folder, restoringFiles: false)
                open(folder.appendingPathComponent(ProjectTemplates.mainFile(of: template, named: name)))
            } catch {
                Prompt.show("Couldn't create the project", message: error.localizedDescription)
            }
    }

    @objc func cloneRepository(_ sender: Any?) {
        guard let address = Prompt.ask("Clone a repository", message: "Enter the repository URL, for example https://github.com/owner/project.git",
                                       confirm: "Continue")?.trimmingCharacters(in: .whitespaces), !address.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Clone Here"
        panel.message = "Choose the folder to put the repository in."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        var name = (address as NSString).lastPathComponent
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        pendingClone = parent.appendingPathComponent(name)
        start("git clone --progress \(CommandTemplate.shellQuote(address))", in: parent)
    }

    @objc func stopRunning(_ sender: Any?) {
        runner.stop()
    }

    @objc func clearConsole(_ sender: Any?) {
        console.clear(nil)
    }

    @objc func focusConsoleInput(_ sender: Any?) {
        setConsoleVisible(true)
        panel.show(.output)
        console.focusInput()
    }

    @objc func showOutput(_ sender: Any?) { showPanelTab(.output) }
    @objc func showErrorList(_ sender: Any?) { showPanelTab(.errors) }
    @objc func showTerminal(_ sender: Any?) { showPanelTab(.terminal) }

    private func showPanelTab(_ tab: BottomPanel.Tab) {
        setConsoleVisible(true)
        panel.show(tab)
    }

    @objc func toggleExplorerSide(_ sender: Any?) {
        defaults.set(!explorerOnRight, forKey: "explorerOnRight")
        arrangeExplorer()
        outerSplit.layoutSubtreeIfNeeded()
        placeExplorerDivider()
        if let toolbar = window?.toolbar, let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .files }) {
            toolbar.items[index].image = NSImage(systemSymbolName: explorerOnRight ? "sidebar.right" : "sidebar.left", accessibilityDescription: "Explorer")
        }
    }

    // MARK: Build

    private func buildKey(_ name: String) -> String? { workspaceURL.map { name + ":" + $0.path } }

    private var outputDirectory: URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "CodeForge").appendingPathComponent("build")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The project's custom build command, its detected build system, or the current file on its own.
    private func buildPlan() -> BuildPlan? {
        if let workspaceURL, let key = buildKey("buildCommand"), let command = defaults.string(forKey: key) {
            return BuildPlan(name: "custom command", build: command, program: nil, folder: workspaceURL.path)
        }
        if let workspaceURL, let plan = BuildSystem.detect(in: workspaceURL) { return BuildSystem.plan(plan, for: configuration) }
        guard let current, let file = current.url else { return nil }
        // Compile the real path, so the debug information matches the path breakpoints are set with.
        let realFile = URL(fileURLWithPath: DebugSession.realPath(of: file))
        return BuildSystem.singleFile(realFile, languageId: current.language.id, outputDirectory: outputDirectory)
    }

    @objc private func configurationChosen(_ sender: NSPopUpButton) {
        defaults.set(sender.titleOfSelectedItem, forKey: "configuration")
        runStatus.stringValue = "Configuration: \(configuration.rawValue)"
        updateRunChrome()
    }

    // MARK: Project, Test and Tools menus

    /// Where new items go: the current file's folder inside the project, or the project folder.
    private var itemFolder: URL? {
        if let file = current?.url, let workspaceURL, file.path.hasPrefix(workspaceURL.path + "/") { return file.deletingLastPathComponent() }
        return workspaceURL ?? current?.url?.deletingLastPathComponent()
    }

    @objc func addNewItem(_ sender: Any?) {
        guard let folder = itemFolder, let window else {
            return Prompt.show("Open a folder first", message: "New items are added to the open project folder.")
        }
        let root = workspaceURL ?? folder
        let relative = folder.path.hasPrefix(root.path + "/") ? String(folder.path.dropFirst(root.path.count + 1)) : ""
        let namespace = ItemTemplates.namespace(root: ProjectTemplates.identifier(for: root.lastPathComponent), relativeFolder: relative)
        let projectFiles = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let groups = ItemTemplates.preferredGroups(projectFiles: projectFiles, openFileExtension: current?.url?.pathExtension)
        AddItemSheet(folder: folder, firstGroups: groups) { [weak self] template, name in
            let files = ItemTemplates.files(of: template, fileName: name, namespace: namespace)
            if let existing = files.first(where: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }) {
                return Prompt.show("“\(existing.name)” already exists", message: "Choose a different name.")
            }
            do {
                for file in files {
                    try file.contents.write(to: folder.appendingPathComponent(file.name), atomically: true, encoding: .utf8)
                }
                self?.explorer.reload()
                self?.open(folder.appendingPathComponent(name))
            } catch {
                Prompt.show("Couldn't create “\(name)”", message: error.localizedDescription)
            }
        }.show(in: window)
    }

    @objc func addExistingItem(_ sender: Any?) {
        guard let folder = itemFolder else { return Prompt.show("Open a folder first", message: "Files are copied into the open project folder.") }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose files to copy into \(folder.lastPathComponent)."
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for source in panel.urls {
            let target = folder.appendingPathComponent(source.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: source, to: target)
            } catch {
                Prompt.show("Couldn't add “\(source.lastPathComponent)”", message: error.localizedDescription)
            }
        }
        explorer.reload()
        if let first = panel.urls.first { open(folder.appendingPathComponent(first.lastPathComponent)) }
    }

    private var isDotNetProject: Bool { buildPlan()?.name.hasPrefix(".NET") ?? false }

    @objc func manageNuGetPackages(_ sender: Any?) {
        guard let folder = buildPlan().map({ URL(fileURLWithPath: $0.folder) }), isDotNetProject else {
            return Prompt.show("NuGet packages are for .NET projects", message: "Open a folder with a .csproj, .vbproj or .sln file.")
        }
        guard let package = Prompt.ask("Add NuGet Package", message: "Enter a package name, optionally with a version, for example: Newtonsoft.Json or Dapper 2.1.35. "
                                       + "The packages already in the project are listed in the Output.", confirm: "Install")?
            .trimmingCharacters(in: .whitespaces), !package.isEmpty else {
            start("dotnet list package", in: folder)
            return
        }
        let parts = package.split(separator: " ").map(String.init)
        var command = "dotnet add package " + CommandTemplate.shellQuote(parts[0])
        if parts.count > 1 { command += " --version " + CommandTemplate.shellQuote(parts[1]) }
        start(command + " && dotnet list package", in: folder)
    }

    @objc func openProjectFile(_ sender: Any?) {
        guard let workspaceURL else { return }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: workspaceURL.path)) ?? []).sorted()
        let preferred = [".csproj", ".vbproj", ".fsproj", ".slnx", ".sln"]
        let file = names.first { name in preferred.contains { name.hasSuffix($0) } }
            ?? ["Package.swift", "Cargo.toml", "package.json", "go.mod", "CMakeLists.txt", "Makefile", "pyproject.toml"].first { names.contains($0) }
        guard let file else { return Prompt.show("No project file", message: "This folder doesn't have a project file Kryndev recognizes.") }
        open(workspaceURL.appendingPathComponent(file))
    }

    @objc func runAllTests(_ sender: Any?) {
        guard let workspaceURL, let command = BuildSystem.testCommand(in: workspaceURL) else {
            return Prompt.show("No tests found", message: "Kryndev runs tests for .NET (dotnet test), Swift packages, Cargo, Go, npm (a \"test\" script), Python (pytest or unittest) and Makefiles with a test target.")
        }
        saveAllDocuments(nil)
        runningLanguage = nil
        start(command, in: workspaceURL)
        runStatus.stringValue = "Running tests…"
    }

    @objc func showOptions(_ sender: Any?) {
        OptionsWindow.shared.onChange = { [weak self] in self?.optionsChanged() }
        OptionsWindow.shared.show()
    }

    private func optionsChanged() {
        setFontSize(CGFloat(defaults.double(forKey: "fontSize")))
        documents.forEach(updateCodeLens)
        let isRight = outerSplit.arrangedSubviews.last === explorerPane
        if isRight != explorerOnRight {
            arrangeExplorer()
            outerSplit.layoutSubtreeIfNeeded()
            placeDividers()
        }
    }

    @objc func buildProject(_ sender: Any?) {
        build { [weak self] in self?.runStatus.stringValue = "Build succeeded" }
    }

    private func build(then next: @escaping () -> Void) {
        saveAllDocuments(nil)
        if let current, current.url == nil { guard saveAs(current) else { return } }
        guard let plan = buildPlan() else {
            return Prompt.show("Nothing to build", message: "Open a project folder or a source file, or set a build command with Build ▸ Set Build Command….")
        }
        guard toolIsInstalled(for: plan.build) else { return }
        afterBuild = next
        start(plan.build, in: URL(fileURLWithPath: plan.folder))
        runStatus.stringValue = "Building \(plan.name)…"
    }

    @objc func cleanProject(_ sender: Any?) {
        guard let plan = buildPlan(), let clean = plan.clean else {
            return Prompt.show("Nothing to clean", message: "This project type has no clean step.")
        }
        start(clean, in: URL(fileURLWithPath: plan.folder))
    }

    @objc func editBuildCommand(_ sender: Any?) {
        guard let key = buildKey("buildCommand") else {
            return Prompt.show("Open a folder first", message: "A build command is saved for each project folder.")
        }
        let detected = workspaceURL.flatMap(BuildSystem.detect(in:))
        let message = "Runs in the project folder for Build (⇧⌘B) and before debugging. Leave it empty to use "
            + (detected.map { "the detected \($0.name) build: \($0.build)" } ?? "the current file's compiler") + "."
        guard let command = Prompt.ask("Build Command", message: message, defaultValue: defaults.string(forKey: key) ?? "", confirm: "Save") else { return }
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        trimmed.isEmpty ? defaults.removeObject(forKey: key) : defaults.set(trimmed, forKey: key)
    }

    // MARK: Debug

    @objc func startDebugging(_ sender: Any?) {
        if let debugSession, debugSession.state == .paused { return debugSession.resume() }
        guard debugSession == nil, !isRunning else { return }
        if current?.language.id == "python" { return startPythonDebugging() }
        if current?.language.id == "perl" { return startPerlDebugging() }
        if sayLibraryCantStart() { return }
        if let workspaceURL, BuildSystem.isMauiProject(in: workspaceURL) {
            return Prompt.show("Debugging isn't available for .NET MAUI apps yet",
                               message: "Kryndev debugs other C#, VB.NET and F# programs. Use Start (⌘R) to run this app on your Mac.")
        }
        if isDotNetProject, projectRunPlan != nil || ["csharp", "vb", "fsharp", "razor"].contains(current?.language.id ?? "") {
            return startDotNetDebugging()
        }
        if let language = current?.language.id, ["javascript", "typescript", "ruby", "php", "shell", "java", "kotlin", "lua"].contains(language), buildPlan()?.program == nil {
            return Prompt.show("Debugging isn't available for \(current!.language.name) yet",
                               message: "Kryndev debugs Python, Perl, .NET (C#, VB.NET, F#) and compiled programs (C, C++, Objective-C, Swift, Rust and Go). Use Start (⌘R) to run this file.")
        }
        build { [weak self] in self?.launchDebugger() }
    }

    /// Python runs under debugpy; it's installed (once, with the user's OK) the first time.
    private func startPythonDebugging() {
        guard let document = current else { return }
        guard document.url != nil || saveAs(document), let file = document.url else { return }
        saveAllDocuments(nil)
        let folder = workspaceURL.flatMap { file.path.hasPrefix($0.path + "/") ? $0 : nil } ?? file.deletingLastPathComponent()
        let launch = { [weak self] in
            guard let self, let configuration = DebugConfiguration.python(file: file, folder: folder) else {
                return Prompt.show("Couldn't start the Python debugger", message: "Kryndev needs python3 and the debugpy package.")
            }
            startSession(configuration, title: file.lastPathComponent)
        }
        if PythonDebugging.isInstalled { return launch() }
        guard let command = PythonDebugging.installCommand else {
            return Prompt.show("Python wasn't found", message: "Install Python 3 (for example: brew install python), then try again.")
        }
        guard Prompt.confirm("Install the Python debugger?", message: "Kryndev will use pip to download debugpy (about 20 MB) into its own folder. This happens once.",
                             button: "Install") else { return }
        afterBuild = launch
        start(command, in: FileManager.default.homeDirectoryForCurrentUser)
        runStatus.stringValue = "Installing debugpy…"
    }

    /// Perl runs under `perl -d` with Kryndev's own debugger module: nothing to install.
    private func startPerlDebugging() {
        guard let document = current else { return }
        guard document.url != nil || saveAs(document), let file = document.url else { return }
        saveAllDocuments(nil)
        let folder = workspaceURL.flatMap { file.path.hasPrefix($0.path + "/") ? $0 : nil } ?? file.deletingLastPathComponent()
        guard let configuration = DebugConfiguration.perl(file: file, folder: folder) else {
            if let setting = PerlDebugging.setting, !setting.trimmingCharacters(in: .whitespaces).isEmpty {
                return Prompt.show("Perl wasn't found", message: "There's no perl at \(setting), the path set in Tools ▸ Options. Change it there, or clear it to use the perl your shell finds.")
            }
            return Prompt.show("Perl wasn't found", message: "Kryndev debugs Perl with perl itself. Install it (for example: brew install perl), then try again.")
        }
        startSession(configuration, title: file.lastPathComponent)
    }

    /// C#, VB.NET and F# projects: build (Debug), then run the program under netcoredbg, installed the first time with the user's OK.
    private func startDotNetDebugging() {
        guard let workspaceURL, let project = BuildSystem.dotnetProject(in: workspaceURL) else {
            return Prompt.show("No .NET project", message: "Open the folder that has the .csproj, .vbproj or .fsproj file.")
        }
        let launch = { [weak self] in
            guard let self else { return }
            guard let assembly = BuildSystem.dotnetAssembly(project: project) else {
                return Prompt.show("The program wasn't found", message: "The build didn't produce \(project.deletingPathExtension().lastPathComponent).dll in bin/Debug.")
            }
            guard let configuration = DebugConfiguration.dotnet(assembly: assembly, project: project) else {
                return Prompt.show("Couldn't start the .NET debugger", message: "Kryndev needs the .NET SDK (brew install dotnet) and netcoredbg.")
            }
            openedBrowserForRun = false
            startSession(configuration, title: assembly.lastPathComponent)
        }
        // Always debug a Debug build, whatever the toolbar says: Release builds can't stop on most lines.
        let build = { [weak self] in
            guard let self else { return }
            saveAllDocuments(nil)
            afterBuild = launch
            runningLanguage = current?.language
            start("dotnet build -c Debug " + CommandTemplate.shellQuote(project.path), in: project.deletingLastPathComponent())
            runStatus.stringValue = "Building for debugging…"
        }
        if DotNetDebugging.isInstalled { return build() }
        guard Prompt.confirm("Install the .NET debugger?",
                             message: "Kryndev debugs C#, VB.NET and F# with netcoredbg, Samsung's open-source .NET debugger (MIT license). It downloads it from GitHub (about 15 MB) into its own folder. This happens once.",
                             button: "Install") else { return }
        afterBuild = build
        start(DotNetDebugging.installCommand, in: FileManager.default.homeDirectoryForCurrentUser)
        runStatus.stringValue = "Installing netcoredbg…"
    }

    private func launchDebugger() {
        let customProgram = buildKey("debugProgram").flatMap { defaults.string(forKey: $0) }
        guard let path = customProgram ?? buildPlan()?.program, FileManager.default.isExecutableFile(atPath: path) else {
            return chooseDebugProgram(thenStart: true)
        }
        let folder = workspaceURL ?? URL(fileURLWithPath: path).deletingLastPathComponent()
        let isGo = current?.language.id == "go" || buildPlan()?.languages.contains("go") == true
        if isGo, let configuration = DebugConfiguration.delve(program: URL(fileURLWithPath: path), folder: folder) {
            return startSession(configuration, title: path)
        }
        guard let configuration = DebugConfiguration.lldb(program: URL(fileURLWithPath: path), folder: folder) else {
            return Prompt.show("Couldn't start the debugger", message: "Kryndev uses lldb-dap from Xcode. Install Xcode, then run: xcode-select -s /Applications/Xcode.app")
        }
        startSession(configuration, title: path)
        if current?.language.id == "go" {
            console.append("LLDB can stop and step through Go code, but it can't show Go's variables. To see them, install Delve: brew install delve\n", .info)
        }
    }

    private func startSession(_ configuration: DebugConfiguration, title: String) {
        let session = DebugSession(configuration)
        session.breakpoints = { [weak self] in
            Dictionary(uniqueKeysWithValues: (self?.breakpoints ?? [:]).map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
        session.onOutput = { [weak self] text, kind in
            self?.console.append(text, kind)
            self?.openBrowserIfServerStarted(text)    // ASP.NET under the debugger
        }
        session.onStopped = { [weak self] in self?.debuggerStopped() }
        session.onStateChange = { [weak self] in self?.debugStateChanged() }
        console.append("\nDebugging \(title)\n", .info)
        guard session.start() else {
            return Prompt.show("Couldn't start the debugger", message: "The debug adapter (\(configuration.adapter.lastPathComponent)) didn't start.")
        }
        debugSession = session
        panel.debug.session = session
        panel.debug.onSelectFrame = { [weak self] frame in self?.selectFrame(frame) }
        panel.debug.onEvaluate = { [weak self] expression in
            self?.debugSession?.evaluate(expression, frame: self?.selectedFrame?.id) { self?.panel.debug.showResult($0) }
        }
        debugBar.isHidden = false
        debugBarHeight.constant = 30
        debugStateChanged()
    }

    private func debuggerStopped() {
        guard let session = debugSession else { return }
        selectFrame(session.frames.first { $0.file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false } ?? session.frames.first)
        showPanelTab(.debug)
        NSApp.activate()
    }

    private func selectFrame(_ frame: DebugSession.Frame?) {
        guard let session = debugSession, let frame else { return }
        selectedFrame = frame
        documents.forEach { $0.setExecutionLine(nil) }
        if let file = frame.file, FileManager.default.fileExists(atPath: file.path) {
            open(file)
            current?.setExecutionLine(frame.line)
        }
        session.locals(frame: frame.id) { [weak self] variables in
            guard let self else { return }
            panel.debug.show(frames: session.frames, selected: session.frames.firstIndex { $0.id == frame.id } ?? 0, variables: variables)
        }
    }

    private func debugStateChanged() {
        guard let session = debugSession else { return }
        debugBar.update(session.state, reason: session.stopReason)
        if session.state == .running { documents.forEach { $0.setExecutionLine(nil) } }
        if session.state == .ended {
            debugSession = nil
            selectedFrame = nil
            documents.forEach { $0.setExecutionLine(nil) }
            panel.debug.clear()
            debugBar.isHidden = true
            debugBarHeight.constant = 0
            runStatus.stringValue = "Debugging ended"
        } else {
            runStatus.stringValue = session.state == .paused ? "Paused" : "Debugging…"
        }
        updateRunChrome()
    }

    @objc func stopDebugging(_ sender: Any?) { debugSession?.stop() }
    @objc func debugContinue(_ sender: Any?) { debugSession?.resume() }
    @objc func debugPause(_ sender: Any?) { debugSession?.pause() }
    @objc func debugStepOver(_ sender: Any?) { debugSession?.stepOver() }
    @objc func debugStepInto(_ sender: Any?) { debugSession?.stepInto() }
    @objc func debugStepOut(_ sender: Any?) { debugSession?.stepOut() }

    @objc func setDebugProgram(_ sender: Any?) {
        chooseDebugProgram(thenStart: false)
    }

    private func chooseDebugProgram(thenStart: Bool) {
        guard let key = buildKey("debugProgram") else {
            return Prompt.show("No program to debug", message: "The build didn't produce a program Kryndev could find. Open the project folder, or debug a single C, C++, Swift or Rust file.")
        }
        let panel = NSOpenPanel()
        panel.message = "Choose the program to debug. Kryndev remembers it for this folder."
        panel.directoryURL = workspaceURL
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defaults.set(url.path, forKey: key)
        if thenStart { launchDebugger() }
    }

    @objc func toggleBreakpointAtCursor(_ sender: Any?) {
        guard let current else { return }
        toggleBreakpoint(in: current, line: current.cursorPosition.line)
    }

    private func toggleBreakpoint(in document: EditorDocument, line: Int) {
        guard let url = document.url?.standardizedFileURL else { return NSSound.beep() }
        var lines = breakpoints[url.path] ?? []
        if lines.contains(line) { lines.remove(line) } else { lines.insert(line) }
        breakpoints[url.path] = lines.isEmpty ? nil : lines
        document.ruler.breakpoints = lines
        debugSession?.sendBreakpoints(for: url, lines: lines)
        saveBreakpoints()
    }

    @objc func deleteAllBreakpoints(_ sender: Any?) {
        for (path, _) in breakpoints { debugSession?.sendBreakpoints(for: URL(fileURLWithPath: path), lines: []) }
        breakpoints = [:]
        documents.forEach { $0.ruler.breakpoints = [] }
        saveBreakpoints()
    }

    private func saveBreakpoints() {
        defaults.set(breakpoints.mapValues { Array($0) }, forKey: "breakpoints")
    }

    // MARK: Bookmarks, navigation and the Task List

    /// Bookmarks and breakpoints stay on their code when lines are added or removed above them.
    private func linesChanged(in document: EditorDocument, line: Int, removed: Int, added: Int) {
        document.ruler.bookmarks = BookmarkLines.shift(document.ruler.bookmarks, editLine: line, removed: removed, added: added)
        document.ruler.breakpoints = BookmarkLines.shift(document.ruler.breakpoints, editLine: line, removed: removed, added: added)
        guard let url = document.url?.standardizedFileURL else { return }
        bookmarks[url.path] = document.ruler.bookmarks.isEmpty ? nil : document.ruler.bookmarks
        breakpoints[url.path] = document.ruler.breakpoints.isEmpty ? nil : document.ruler.breakpoints
        saveBookmarks()
        saveBreakpoints()
    }

    private func saveBookmarks() {
        defaults.set(bookmarks.mapValues { Array($0) }, forKey: "bookmarks")
    }

    @objc func toggleBookmark(_ sender: Any?) {
        guard let current, let url = current.url?.standardizedFileURL else { return NSSound.beep() }
        var lines = current.ruler.bookmarks
        let line = current.cursorPosition.line
        if lines.contains(line) { lines.remove(line) } else { lines.insert(line) }
        current.ruler.bookmarks = lines
        bookmarks[url.path] = lines.isEmpty ? nil : lines
        saveBookmarks()
    }

    @objc func nextBookmark(_ sender: Any?) { goToBookmark(backward: false) }
    @objc func previousBookmark(_ sender: Any?) { goToBookmark(backward: true) }

    private func goToBookmark(backward: Bool) {
        let place = (path: current?.url?.standardizedFileURL.path ?? "", line: current?.cursorPosition.line ?? 0)
        let existing = bookmarks.filter { FileManager.default.fileExists(atPath: $0.key) }
        guard let target = BookmarkLines.next(after: place, in: existing, backward: backward) else {
            runStatus.stringValue = "No bookmarks yet: toggle one with ⌃⌘K"
            return NSSound.beep()
        }
        open(URL(fileURLWithPath: target.path), line: target.line)
    }

    @objc func clearBookmarks(_ sender: Any?) {
        bookmarks = [:]
        documents.forEach { $0.ruler.bookmarks = [] }
        saveBookmarks()
    }

    private var currentPlace: Place? {
        guard let current, let url = current.url?.standardizedFileURL else { return nil }
        return Place(path: url.path, line: current.cursorPosition.line, column: current.cursorPosition.column)
    }

    /// Remembers where the cursor is before a jump to somewhere else.
    private func recordPlace() {
        guard !isNavigatingHistory, let currentPlace else { return }
        history.record(currentPlace)
    }

    private func go(to place: Place) {
        isNavigatingHistory = true
        open(URL(fileURLWithPath: place.path), line: place.line, column: place.column)
        isNavigatingHistory = false
    }

    @objc func navigateBackward(_ sender: Any?) {
        guard let from = currentPlace ?? history.back.last, let place = history.goBack(from: from) else { return NSSound.beep() }
        go(to: place)
    }

    @objc func navigateForward(_ sender: Any?) {
        guard let from = currentPlace, let place = history.goForward(from: from) else { return NSSound.beep() }
        go(to: place)
    }

    @objc func showTaskList(_ sender: Any?) {
        showPanelTab(.taskList)
        refreshTaskList()
    }

    /// Scans the project (or just the open files) for TODO comments in the background.
    private func refreshTaskList() {
        let folder = workspaceURL
        let open = documents.compactMap { document in document.url.map { ($0, document.textView.string, document.language) } }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var tasks = folder.map { TaskScanner.tasks(in: $0) } ?? []
            // Open files count with their current, possibly unsaved, text.
            for (url, text, language) in open {
                tasks.removeAll { $0.url.standardizedFileURL == url.standardizedFileURL }
                tasks += TaskScanner.tasks(in: text, url: url, language: language)
            }
            tasks.sort { ($0.url.path, $0.line) < ($1.url.path, $1.line) }
            let matches = tasks.map { SearchMatch(url: $0.url, line: $0.line, column: 1, length: ($0.token as NSString).length, preview: $0.text.isEmpty ? $0.token : "\($0.token): \($0.text)") }
            DispatchQueue.main.async {
                guard let self else { return }
                let files = Set(tasks.map(\.url)).count
                self.panel.taskList.set(summary: tasks.isEmpty ? "No TODO, FIXME, HACK, UNDONE, BUG or XXX comments found."
                    : "\(tasks.count) task\(tasks.count == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")", matches: matches)
                self.panel.updateTabTitles()
            }
        }
    }

    // MARK: Find, refactoring and tool windows

    private var selectedText: String? {
        guard let current else { return nil }
        let range = current.textView.selectedRange()
        return range.length > 0 ? (current.textView.string as NSString).substring(with: range) : nil
    }

    @objc func findInFiles(_ sender: Any?) { FindInFilesWindow.shared.show(replacing: false, initialText: selectedText) }
    @objc func replaceInFiles(_ sender: Any?) { FindInFilesWindow.shared.show(replacing: true, initialText: selectedText) }
    @objc func showFindResults(_ sender: Any?) { showPanelTab(.findResults) }

    @objc func showQuickActions(_ sender: Any?) {
        if let current { intelliSense.showQuickActions(in: current.textView) }
    }

    /// Parameter Info (⇧⌘Space, Ctrl+Shift+Space in Visual Studio).
    @objc func showParameterInfo(_ sender: Any?) {
        if let current { intelliSense.showParameterInfo(in: current.textView) }
    }

    /// Shows the Error List with the first error that has a plain-language explanation selected (for snapshots).
    func debugSelectExplainedError() {
        panel.show(.errors)
        if let row = panel.errors.diagnostics.firstIndex(where: { $0.explanation != nil }) { panel.errors.select(row: row) }
        print("--- ERROR BAR: \(panel.errors.shownExplanation ?? "none")")
    }

    @objc func extractMethod(_ sender: Any?) {
        if let current { intelliSense.extractMethod(in: current.textView) }
    }

    @objc func showClassView(_ sender: Any?) {
        if explorerPane.isHidden { toggleExplorer(nil) }
        sidebar.show(2)
        if ProjectIndex.shared.symbols.isEmpty { ProjectIndex.shared.rebuild() }
    }

    @objc func showObjectBrowser(_ sender: Any?) { ObjectBrowserWindow.shared.show() }

    @objc func showServerExplorer(_ sender: Any?) {
        setToolPaneVisible(true)
        toolPane.show(1)
    }

    @objc func showSnippetsManager(_ sender: Any?) { SnippetsManagerWindow.shared.show(languageId: current?.language.id) }

    @objc func showQueryResults(_ sender: Any?) { showPanelTab(.queryResults) }

    /// A new SQL tab for a Server Explorer connection; Execute Query (⇧⌘E) runs it there.
    private func newQuery(on connection: DataConnection) {
        queryCount += 1
        let document = makeDocument(url: nil, text: "-- \(connection.name) (\(connection.kind.title))\n-- Run with Tools ▸ Execute Query (⇧⌘E). Select part of the text to run only that.\n\n", name: "SQLQuery\(queryCount).sql")
        document.language = Languages.language(id: "sql") ?? Languages.plainText
        queryConnections[ObjectIdentifier(document)] = connection
        documents.append(document)
        select(documents.count - 1)
        current?.textView.setSelectedRange(NSRange(location: (current?.textView.string as NSString?)?.length ?? 0, length: 0))
    }

    @objc func executeQuery(_ sender: Any?) {
        guard let current, current.language.id == "sql" else { return }
        let range = current.textView.selectedRange()
        let sql = range.length > 0 ? (current.textView.string as NSString).substring(with: range) : current.textView.string
        guard !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSSound.beep() }
        var connection = queryConnections[ObjectIdentifier(current)] ?? toolPane.servers.selectedConnection
        if connection == nil {
            let all = toolPane.servers.connections
            guard !all.isEmpty else {
                Prompt.show("No data connection", message: "Add one in Server Explorer (View ▸ Server Explorer, then +), then run the query again.", style: .informational)
                return showServerExplorer(nil)
            }
            let alert = NSAlert()
            alert.messageText = "Run the query on which connection?"
            let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
            menu.addItems(withTitles: all.map(\.name))
            alert.accessoryView = menu
            alert.addButton(withTitle: "Execute")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            connection = all[max(menu.indexOfSelectedItem, 0)]
            queryConnections[ObjectIdentifier(current)] = connection
        }
        guard let connection, toolPane.servers.prepare(connection) else { return }
        runQuery(sql, on: connection, title: connection.name)
    }

    private func runQuery(_ sql: String, on connection: DataConnection, title: String) {
        guard toolPane.servers.prepare(connection) else { return }
        runStatus.stringValue = "Executing query on \(connection.name)…"
        let started = Date()
        DatabaseService.run(sql, on: connection) { [weak self] result in
            guard let self else { return }
            let time = String(format: "%.2fs", Date().timeIntervalSince(started))
            switch result {
            case .success(let rows):
                panel.queryResults.show(rows, title: title)
                runStatus.stringValue = "Query completed in \(time)"
            case .failure(let error):
                panel.queryResults.showError(error.localizedDescription, title: title)
                runStatus.stringValue = "Query failed"
            }
            showPanelTab(.queryResults)
        }
    }

    @objc func customizeToolbar(_ sender: Any?) { window?.runToolbarCustomizationPalette(sender) }

    @objc func connectToDatabase(_ sender: Any?) {
        showServerExplorer(nil)
        toolPane.servers.addConnection()
    }

    // MARK: Git and CodeLens

    @objc func showGitChanges(_ sender: Any?) {
        if explorerPane.isHidden { toggleExplorer(nil) }
        sidebar.show(1)
    }

    @objc func showGitHistory(_ sender: Any?) {
        git.showHistory()
    }

    private func updateBranchButton(_ status: GitStatus?) {
        guard let status else { branchButton.isHidden = true; return }
        var title = " " + status.branch
        if status.ahead > 0 { title += " ↑\(status.ahead)" }
        if status.behind > 0 { title += " ↓\(status.behind)" }
        if !status.changes.isEmpty { title += "  ✎\(status.changes.count)" }
        branchButton.title = title
        branchButton.toolTip = "Git: \(status.changes.count) changed file\(status.changes.count == 1 ? "" : "s"). Click to open Git Changes."
        branchButton.isHidden = false
    }

    /// Opens text that isn't a file (a diff, the history) in a read-only tab.
    private func openReadOnly(title: String, text: String, languageId: String) {
        if let index = documents.firstIndex(where: { $0.url == nil && $0.displayName == title }) {
            documents.remove(at: index)
        }
        let document = EditorDocument(url: nil, text: text, fontSize: fontSize, untitledName: title)
        document.language = Languages.language(id: languageId) ?? Languages.plainText
        document.textView.isEditable = false
        document.onStateChange = { [weak self] in self?.refreshChrome() }
        documents.append(document)
        select(documents.count - 1)
    }

    private var showsCodeLens: Bool { defaults.object(forKey: "showCodeLens") as? Bool ?? true }

    @objc func toggleCodeLens(_ sender: Any?) {
        defaults.set(!showsCodeLens, forKey: "showCodeLens")
        documents.forEach(updateCodeLens)
    }

    /// CodeLens: "3 references | Ahmed, 2 days ago" after each function and type, from the language server and git blame.
    private func updateCodeLens(_ document: EditorDocument) {
        guard showsCodeLens, !document.isDirty, let session = document.session, let url = document.url else {
            document.textView.lenses = [:]
            return
        }
        let countsReferences = session.server.findsReferences
            && (session.server.spec.id != "sourcekit-lsp" || workspaceURL.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".build").path) } == true)
        session.symbols { [weak document] symbols in
            guard let document, !document.isDirty else { return }
            let symbols = Array(symbols.prefix(60))
            Git.run(["blame", "--line-porcelain", "--", url.lastPathComponent], in: url.deletingLastPathComponent()) { [weak document] result in
                guard let document, !document.isDirty else { return }
                let blame = result.succeeded ? GitBlame.parse(result.output) : [:]
                var lenses: [Int: String] = [:]
                var remaining = symbols.count
                func finish() {
                    remaining -= 1
                    if remaining <= 0, !document.isDirty { document.textView.lenses = lenses }
                }
                guard !symbols.isEmpty else { return document.textView.lenses = [:] }
                for symbol in symbols {
                    var parts: [String] = []
                    if let change = GitBlame.latest(in: blame, lines: symbol.line...max(symbol.line, symbol.endLine)) {
                        parts.append(change.isUncommitted ? "Not committed yet" : "\(change.author), \(RelativeTime.describe(change.time))")
                    }
                    guard countsReferences else {
                        if !parts.isEmpty { lenses[symbol.line] = parts.joined(separator: "  |  ") }
                        finish()
                        continue
                    }
                    session.referenceCount(line: symbol.line, character: symbol.character) { count in
                        // A server still reading the project answers "none" for everything. It's asked again when it's done.
                        if count > 0 || !session.server.isBusy {
                            parts.insert("\(count) reference\(count == 1 ? "" : "s")", at: 0)
                        }
                        if !parts.isEmpty { lenses[symbol.line] = parts.joined(separator: "  |  ") }
                        finish()
                    }
                }
            }
        }
    }

    #if DEBUG
    func debugSendInput(_ line: String) {
        console.onInput?(line)   // the same path as pressing Return in the field
    }

    /// Creates a project from a template, starts it, and reports what happened; for testing every template in turn.
    func debugTestTemplate(_ id: String, name: String, in location: URL, timeout: TimeInterval) {
        guard let template = ProjectTemplates.all.first(where: { $0.id == id }) else { print("RESULT: no template \(id)"); exit(2) }
        let began = Date()
        createProject(template, named: name, in: location)
        func whenIdle(_ limit: TimeInterval, then next: @escaping (Bool) -> Void) {
            let start = Date()
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
                guard let self else { return }
                let timedOut = Date().timeIntervalSince(start) > limit
                if !isRunning || timedOut { timer.invalidate(); next(timedOut) }
            }
        }
        whenIdle(150) { [weak self] timedOut in
            guard let self else { return }
            print("CREATED in \(Int(Date().timeIntervalSince(began)))s timedOut=\(timedOut) status=\(runStatus.stringValue) tabs=\(documents.map(\.displayName)) workspace=\(workspaceURL?.lastPathComponent ?? "-")")
            if self.documents.isEmpty {   // the project wasn't created: show why
                self.debugDump()
                exit(0)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.runActiveFile(nil)
                whenIdle(timeout) { timedOut in
                    print("RUN timedOut=\(timedOut)")
                    self.debugDump()
                    self.runner.stop()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }
                }
            }
        }
    }

    /// The bottom panel's » menu: lists its entries and picks one.
    func debugOverflow(pick title: String) {
        let menu = panel.overflowMenu()
        print("OVERFLOW:", menu.items.map(\.title), "hidden tabs:", panel.debugHiddenTabs)
        if let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index) }
        panel.layoutSubtreeIfNeeded()
        print("OVERFLOW picked:", panel.selected.title, "hidden tabs now:", panel.debugHiddenTabs)
    }

    /// A real mouse click, through the window's own event handling, on the Input row at a distance from its left edge.
    func debugClickInputRow(atX x: CGFloat) {
        guard let window else { return }
        window.makeFirstResponder(current?.textView)
        let point = console.inputRowPoint(x: x)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
        print("CLICK at x=\(x): focus \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none") inField=\(console.isWaitingInInput)")
    }

    func debugShowDebugTab() { showPanelTab(.debug) }

    func debugDump() {
        print("--- FRAMES: \(console.debugFrames)")
        print("--- COLORS: \(console.debugColoredLines)")
        print("--- OUTPUT ---\n\(console.text)\n--- STATUS: \(runStatus.stringValue)")
        print("--- ERRORS: \(panel.errors.diagnostics.map { "\(($0.file as NSString).lastPathComponent):\($0.line) \($0.message)" + ($0.explanation.map { " | " + $0 } ?? "") })")
        print("--- PARAMINFO: \(intelliSense.parameterInfoText ?? "none")")
        print("--- EXPLANATION: \(intelliSense.completionExplanation ?? "none")")
        print("--- TABS: \(documents.map(\.displayName)) focus: \(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
    }

    func debugShowTable(_ table: String) {
        guard let connection = toolPane.servers.connections.first else { return print("TABLE: no connection") }
        showServerExplorer(nil)
        toolPane.servers.expand(connection)
        runQuery(DatabaseClient.topRowsQuery(connection.kind, table: table), on: connection, title: table)
    }

    func documentForProbe(_ textView: CodeTextView) -> EditorDocument? { documents.first { $0.textView === textView } }
    func diagnosticsForProbe() -> [String] { liveDiagnostics.values.flatMap { $0 }.map { "\($0.line):\($0.column ?? 0) \($0.message)" } }
    #endif

    func stopAll() {
        debugSession?.stop()
        runner.stop()
        panel.terminal.stop()
        documents.forEach { $0.session = nil }
        LanguageServerManager.shared.stopAll()
    }

    // MARK: Validation

    private func isEnabled(_ action: Selector?) -> Bool {
        switch action {
        case #selector(stopRunning(_:)): runner.isRunning
        case #selector(runActiveFile(_:)): !isRunning && debugSession == nil
        case #selector(startDebugging(_:)): (!isRunning && debugSession == nil) || debugSession?.state == .paused
        case #selector(stopDebugging(_:)): debugSession != nil
        case #selector(debugContinue(_:)), #selector(debugStepOver(_:)), #selector(debugStepInto(_:)), #selector(debugStepOut(_:)):
            debugSession?.state == .paused
        case #selector(debugPause(_:)): debugSession?.state == .running
        case #selector(setDebugProgram(_:)), #selector(editBuildCommand(_:)), #selector(showGitChanges(_:)): workspaceURL != nil
        case #selector(showGitHistory(_:)): git.status != nil
        case #selector(addNewItem(_:)), #selector(addExistingItem(_:)), #selector(openProjectFile(_:)), #selector(runAllTests(_:)): workspaceURL != nil
        case #selector(manageNuGetPackages(_:)): isDotNetProject
        case #selector(deleteAllBreakpoints(_:)): !breakpoints.isEmpty
        case #selector(toggleBookmark(_:)): current?.url != nil
        case #selector(nextBookmark(_:)), #selector(previousBookmark(_:)), #selector(clearBookmarks(_:)): !bookmarks.isEmpty
        case #selector(navigateBackward(_:)): !history.back.isEmpty
        case #selector(navigateForward(_:)): !history.forward.isEmpty
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)): current != nil
        case #selector(goToDefinition(_:)), #selector(findAllReferences(_:)), #selector(renameSymbol(_:)), #selector(showQuickActions(_:)): current?.textView.isEditable == true
        case #selector(extractMethod(_:)): current?.textView.isEditable == true && (current?.textView.selectedRange().length ?? 0) > 0
        case #selector(executeQuery(_:)): current?.language.id == "sql"
        case #selector(saveAllDocuments(_:)): documents.contains { $0.isDirty }
        case #selector(closeFolder(_:)), #selector(editRunCommand(_:)): workspaceURL != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): documents.count > 1
        default: true
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleExplorer(_:)) { menuItem.title = explorerPane.isHidden ? "Show Explorer" : "Hide Explorer" }
        if menuItem.action == #selector(toggleConsole(_:)) { menuItem.title = panel.isHidden ? "Show Panel" : "Hide Panel" }
        if menuItem.action == #selector(startDebugging(_:)) { menuItem.title = debugSession?.state == .paused ? "Continue" : "Start Debugging" }
        if menuItem.action == #selector(toggleCodeLens(_:)) { menuItem.state = showsCodeLens ? .on : .off }
        if menuItem.action == #selector(toggleToolbox(_:)) { menuItem.title = toolPane.isHidden || toolPane.showsServers ? "Show Toolbox" : "Hide Toolbox" }
        if menuItem.action == #selector(toggleProperties(_:)) { menuItem.title = properties.isHidden ? "Show Properties Window" : "Hide Properties Window" }
        if menuItem.action == #selector(toggleExplorerSide(_:)) { menuItem.title = explorerOnRight ? "Move Explorer to Left" : "Move Explorer to Right" }
        return isEnabled(menuItem.action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        isEnabled(item.action)
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmCloseAll()
    }

    func windowWillClose(_ notification: Notification) {
        saveSession()
        stopAll()
    }
}

/// The colored bar at the bottom of the window.
final class StatusBar: NSView {
    var color: NSColor = Theme.statusAccent { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

private extension Double {
    /// Clamps a stored value, using `fallback` when nothing was stored (0).
    func clamped(_ low: Double, _ high: Double, default fallback: Double) -> Double {
        self == 0 ? fallback : Swift.min(Swift.max(self, low), high)
    }
}
