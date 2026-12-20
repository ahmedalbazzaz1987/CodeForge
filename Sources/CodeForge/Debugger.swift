import AppKit
import CodeForgeKit

/// Talks to a Debug Adapter Protocol server (Xcode's `lldb-dap`) over its stdin and stdout.
final class DebugAdapter {
    var onEvent: ((String, [String: Any]) -> Void)?
    var onExit: (() -> Void)?
    private let process = Process()
    private var stdin: FileHandle?
    /// The process's own input. For Perl the adapter is the program, so what's typed in the Output pane goes here.
    private var processInput: FileHandle?
    private var buffer = LSPMessageBuffer()   // DAP uses the same Content-Length framing as LSP
    private var sequence = 1
    private var pending: [Int: ([String: Any]) -> Void] = [:]

    static func executable() -> URL? {
        let finder = Process()
        finder.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        finder.arguments = ["--find", "lldb-dap"]
        let pipe = Pipe()
        finder.standardOutput = pipe
        finder.standardError = FileHandle.nullDevice
        guard (try? finder.run()) != nil else { return nil }
        let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        finder.waitUntilExit()
        return finder.terminationStatus == 0 && !path.isEmpty ? URL(fileURLWithPath: path) : nil
    }

    /// Requests made before a socket adapter is connected; sent once it is.
    private var queued: [[String: Any]] = []
    private var connected = false
    private var socket: FileHandle?
    private var printed = ""

    /// `socket`: the adapter talks over TCP and prints its address first (Delve's "DAP server listening at: host:port").
    func start(_ executable: URL, arguments: [String] = [], environment: [String: String]? = nil, socket: Bool = false,
               directory: URL? = nil) -> Bool {
        let input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = socket ? output : FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { socket ? self?.adapterPrinted(data) : self?.receive(data) }
        }
        process.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.onExit?() } }
        guard (try? process.run()) != nil else { return false }
        processInput = input.fileHandleForWriting
        if socket {
            stdin = nil
        } else {
            stdin = input.fileHandleForWriting
            connected = true
        }
        return true
    }

    /// Before connecting: look for the address. After: anything the adapter prints is the program's own output.
    private func adapterPrinted(_ data: Data) {
        let text = String(decoding: data, as: UTF8.self)
        guard !connected else { return onEvent?("output", ["category": "stdout", "output": text]) ?? () }
        printed += text
        guard let range = printed.range(of: #"listening at: ([0-9.]+):(\d+)"#, options: .regularExpression) else { return }
        let address = printed[range].components(separatedBy: ": ").last ?? ""
        let parts = address.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]), let handle = Self.connect(host: String(parts[0]), port: port) else {
            onEvent?("output", ["category": "stderr", "output": "Couldn't connect to the debugger at \(address).\n"])
            return terminate()
        }
        socket = handle
        stdin = handle
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        connected = true
        queued.forEach(write)
        queued.removeAll()
    }

    private static func connect(host: String, port: UInt16) -> FileHandle? {
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr(host)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else { close(descriptor); return nil }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func request(_ command: String, _ arguments: [String: Any] = [:], completion: (([String: Any]) -> Void)? = nil) {
        let seq = sequence
        sequence += 1
        if let completion { pending[seq] = completion }
        write(["seq": seq, "type": "request", "command": command, "arguments": arguments])
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func sendInput(_ line: String) {
        try? processInput?.write(contentsOf: Data((line + "\n").utf8))
    }

    private func write(_ message: [String: Any]) {
        guard connected else { return queued.append(message) }
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? stdin?.write(contentsOf: LSPMessageBuffer.frame(data))
    }

    private func receive(_ data: Data) {
        for body in buffer.append(data) {
            guard let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { continue }
            switch message["type"] as? String {
            case "response":
                if let seq = message["request_seq"] as? Int { pending.removeValue(forKey: seq)?(message) }
            case "event":
                onEvent?(message["event"] as? String ?? "", message["body"] as? [String: Any] ?? [:])
            case "request":
                // Reverse requests (e.g. runInTerminal) aren't supported; say so.
                write(["seq": sequence, "type": "response", "request_seq": message["seq"] ?? 0, "success": false,
                       "command": message["command"] ?? "", "message": "not supported"])
                sequence += 1
            default: break
            }
        }
    }
}

/// Which debug adapter to start and how to launch the program with it.
struct DebugConfiguration {
    let adapter: URL
    var adapterArguments: [String] = []
    var environment: [String: String]?
    let adapterID: String
    let launch: [String: Any]
    /// LLDB needs macOS's permission to control another process; debugpy doesn't.
    var needsDeveloperAccess = false
    /// Delve speaks the protocol over TCP rather than stdin and stdout.
    var usesSocket = false
    /// The adapter is the program itself (Perl), so it takes what's typed in the Output pane as the program's input.
    var forwardsInput = false
    /// Where the adapter starts. Perl's adapter is the program itself, which looks for `use lib 'lib'` from there.
    var directory: URL?

    /// Compiled programs (C, C++, Objective-C, Swift, Rust, Go) with Xcode's lldb-dap.
    static func lldb(program: URL, folder: URL) -> DebugConfiguration? {
        guard let adapter = DebugAdapter.executable() else { return nil }
        return DebugConfiguration(adapter: adapter, adapterID: "lldb-dap",
                                  launch: ["program": program.path, "args": [String](), "cwd": folder.path, "stopOnEntry": false],
                                  needsDeveloperAccess: true)
    }

    /// Go programs with Delve, which (unlike LLDB) can show Go's variables. CodeForge builds the program; Delve runs it.
    static func delve(program: URL, folder: URL) -> DebugConfiguration? {
        guard let dlv = GoDebugging.executable else { return nil }
        return DebugConfiguration(adapter: dlv, adapterArguments: ["dap", "--listen=127.0.0.1:0"], environment: LanguageServerManager.environment,
                                  adapterID: "go",
                                  launch: ["type": "go", "request": "launch", "mode": "exec", "program": program.path, "cwd": folder.path,
                                           "stopOnEntry": false, "outputMode": "remote"],
                                  needsDeveloperAccess: true, usesSocket: true)
    }

    /// A built .NET program (its .dll) under netcoredbg. ASP.NET apps get their launch profile's address.
    static func dotnet(assembly: URL, project: URL) -> DebugConfiguration? {
        guard DotNetDebugging.isInstalled, let dotnet = DotNetDebugging.dotnet else { return nil }
        let folder = project.deletingLastPathComponent()
        var env: [String: String] = ["DOTNET_ENVIRONMENT": "Development", "ASPNETCORE_ENVIRONMENT": "Development"]
        if let settings = try? Data(contentsOf: folder.appendingPathComponent("Properties/launchSettings.json")),
           let json = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
           let profiles = json["profiles"] as? [String: Any],
           let urls = profiles.values.compactMap({ ($0 as? [String: Any])?["applicationUrl"] as? String }).first {
            // Plain HTTP only: the HTTPS development certificate may not be trusted on this Mac.
            env["ASPNETCORE_URLS"] = urls.split(separator: ";").first { $0.hasPrefix("http://") }.map(String.init) ?? urls
        }
        var environment = LanguageServerManager.environment
        environment["DOTNET_ROOT"] = environment["DOTNET_ROOT"] ?? dotnet.deletingLastPathComponent().path
        return DebugConfiguration(adapter: DotNetDebugging.executable, adapterArguments: ["--interpreter=vscode"], environment: environment,
                                  adapterID: "coreclr",
                                  launch: ["type": "coreclr", "request": "launch", "program": dotnet.path, "args": [assembly.path],
                                           "cwd": folder.path, "env": env, "stopAtEntry": false, "justMyCode": true,
                                           "console": "internalConsole"])
    }

    /// Perl scripts under `perl -d` with Kryndev's own debugger module, which needs nothing installed (see `PerlDebugger`).
    static func perl(file: URL, folder: URL) -> DebugConfiguration? {
        guard let perl = PerlDebugging.perl,
              let module = try? PerlDebugger.install(in: PerlDebugging.installDirectory) else { return nil }
        let environment = LanguageServerManager.environment.merging(PerlDebugger.environment(module: module)) { $1 }
        return DebugConfiguration(adapter: perl, adapterArguments: ["-d", file.path], environment: environment, adapterID: "perl",
                                  launch: ["type": "perl", "request": "launch", "program": file.path, "cwd": folder.path, "stopOnEntry": false],
                                  usesSocket: true, forwardsInput: true, directory: folder)
    }

    /// Python scripts with debugpy, installed into CodeForge's own folder.
    static func python(file: URL, folder: URL) -> DebugConfiguration? {
        guard let python = PythonDebugging.python, PythonDebugging.isInstalled else { return nil }
        var environment = LanguageServerManager.environment
        environment["PYTHONPATH"] = PythonDebugging.installDirectory.path
        return DebugConfiguration(adapter: python, adapterArguments: ["-m", "debugpy.adapter"], environment: environment, adapterID: "debugpy",
                                  launch: ["type": "python", "request": "launch", "program": file.path, "cwd": folder.path,
                                           "python": python.path, "console": "internalConsole", "justMyCode": true,
                                           "redirectOutput": true, "stopOnEntry": false, "env": ["PYTHONUNBUFFERED": "1"]])
    }
}

/// Go debugging with Delve (`brew install delve`), when it's installed. Without it, Go is debugged with LLDB.
enum GoDebugging {
    static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/dlv", "/usr/local/bin/dlv", home + "/go/bin/dlv"].map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// .NET debugging (C#, VB.NET, F#) with Samsung's open-source netcoredbg, installed into CodeForge's own folder.
/// Microsoft's own .NET debugger is licensed only for Microsoft's products, so CodeForge can't use it.
enum DotNetDebugging {
    static let installDirectory = LanguageServerManager.installDirectory.deletingLastPathComponent().appendingPathComponent("netcoredbg")
    static var executable: URL { installDirectory.appendingPathComponent("netcoredbg/netcoredbg") }
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    /// Apple silicon uses the latest release; the last one with an Intel build is 3.1.3.
    static var downloadURL: String {
        #if arch(arm64)
        "https://github.com/Samsung/netcoredbg/releases/latest/download/netcoredbg-osx-arm64.zip"
        #else
        "https://github.com/Samsung/netcoredbg/releases/download/3.1.3-1062/netcoredbg-osx-amd64.tar.gz"
        #endif
    }

    /// Downloads and unpacks netcoredbg, then signs it locally so macOS will run it.
    static var installCommand: String {
        let folder = CommandTemplate.shellQuote(installDirectory.path)
        let archive = downloadURL.hasSuffix(".zip") ? "netcoredbg.zip" : "netcoredbg.tar.gz"
        let unpack = archive.hasSuffix(".zip") ? "unzip -q -o \(archive)" : "tar -xzf \(archive)"
        return "mkdir -p \(folder) && cd \(folder) && rm -rf netcoredbg && curl -fL --progress-bar -o \(archive) \(downloadURL) && \(unpack) && rm -f \(archive)"
            + " && codesign --force --sign - netcoredbg/netcoredbg netcoredbg/*.dylib >/dev/null 2>&1; test -x netcoredbg/netcoredbg && echo 'netcoredbg is installed.'"
    }

    static var dotnet: URL? {
        ["/opt/homebrew/bin/dotnet", "/usr/local/share/dotnet/dotnet", "/usr/local/bin/dotnet", NSHomeDirectory() + "/.dotnet/dotnet"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}

/// Finding perl, and where Kryndev keeps its Perl debugger module.
enum PerlDebugging {
    static let installDirectory = LanguageServerManager.installDirectory.deletingLastPathComponent().appendingPathComponent("perl-debugger")

    /// The perl set in Tools ▸ Options (empty: the one your shell finds).
    static var setting: String? { UserDefaults.standard.string(forKey: "perlPath") }

    /// The perl set in Options, else the one the shell finds (perlbrew, plenv, PATH), else Homebrew's or the system's.
    static var perl: URL? {
        PerlLocation.choose(setting: setting, shell: shellPerl(), standard: ["/opt/homebrew/bin/perl", "/usr/local/bin/perl", "/usr/bin/perl"],
                            isExecutable: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    /// `command -v perl` in an interactive login zsh, which reads .zprofile and .zshrc, where perlbrew and plenv set
    /// themselves up. Given up after a few seconds, so a slow startup file can't hold up debugging.
    private static func shellPerl() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "command -v perl"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(4)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); return nil }
        return PerlLocation.path(fromShellOutput: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }
}

/// Finding Python and installing debugpy for Python debugging.
enum PythonDebugging {
    static let installDirectory = LanguageServerManager.installDirectory.deletingLastPathComponent().appendingPathComponent("debugpy")

    static var python: URL? {
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: installDirectory.appendingPathComponent("debugpy/__init__.py").path)
    }

    /// Installs debugpy for the same Python that will run the program.
    static var installCommand: String? {
        python.map { "\(CommandTemplate.shellQuote($0.path)) -m pip install --disable-pip-version-check --upgrade --target \(CommandTemplate.shellQuote(installDirectory.path)) debugpy" }
    }
}

/// One debugging run: launches the program under a debug adapter and tracks where it stopped.
final class DebugSession {
    struct Frame {
        let id: Int
        let name: String
        let file: URL?
        let line: Int
    }

    enum State { case starting, running, paused, ended }

    private let adapter = DebugAdapter()
    private(set) var state: State = .starting { didSet { onStateChange?() } }
    private(set) var threadId = 0
    private(set) var frames: [Frame] = []
    private(set) var stopReason = ""
    let configuration: DebugConfiguration
    var breakpoints: () -> [URL: Set<Int>] = { [:] }

    var onStateChange: (() -> Void)?
    var onOutput: ((String, ConsoleView.Kind) -> Void)?
    var onStopped: (() -> Void)?

    init(_ configuration: DebugConfiguration) {
        self.configuration = configuration
    }

    func start() -> Bool {
        guard adapter.start(configuration.adapter, arguments: configuration.adapterArguments, environment: configuration.environment,
                            socket: configuration.usesSocket, directory: configuration.directory) else { return false }
        adapter.onEvent = { [weak self] event, body in self?.handle(event, body) }
        adapter.onExit = { [weak self] in self?.state = .ended }
        adapter.request("initialize", [
            "clientID": "codeforge", "clientName": "Kryndev", "adapterID": configuration.adapterID,
            "linesStartAt1": true, "columnsStartAt1": true, "pathFormat": "path",
            "supportsVariableType": true, "supportsRunInTerminalRequest": false,
        ])
        // macOS asks for permission the first time a debugger controls a program; explain if the launch stalls.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, state == .starting, configuration.needsDeveloperAccess else { return }
            onOutput?("""

                The debugger is waiting for macOS to allow it to control the program.
                • Look for a password prompt (“Developer Tools Access”) and approve it, or
                • run this once in Terminal, then start debugging again:  sudo DevToolsSecurity -enable

                """, .error)
        }
        adapter.request("launch", configuration.launch) { [weak self] response in
            if response["success"] as? Bool == false {
                self?.onOutput?("Couldn't start debugging: \(response["message"] as? String ?? "unknown error")\n", .error)
                self?.stop()
            }
        }
        return true
    }

    private func handle(_ event: String, _ body: [String: Any]) {
        switch event {
        case "initialized":
            sendAllBreakpoints()
            adapter.request("configurationDone")
            state = .running
        case "stopped":
            threadId = body["threadId"] as? Int ?? threadId
            stopReason = body["description"] as? String ?? body["reason"] as? String ?? "paused"
            loadFrames()
        case "continued":
            frames = []
            state = .running
        case "output":
            guard let text = body["output"] as? String else { return }
            let category = body["category"] as? String ?? "console"
            if category == "telemetry" { return }   // adapter-internal events (debugpy sends "ptvsd", "debugpy")
            if text.hasPrefix("Type 'dlv help'") { return }   // Delve's hint for its own command line
            // The debugger's own messages can lack a line ending, and the program's first line would join on to them.
            let isProgram = category == "stderr" || category == "stdout"
            onOutput?(isProgram || text.hasSuffix("\n") ? text : text + "\n", category == "stderr" ? .error : isProgram ? .output : .info)
        case "exited":
            let code = body["exitCode"] as? Int ?? 0
            onOutput?("\n[Program exited with code \(code)]\n", code == 0 ? .info : .error)
        case "terminated":
            stop()
        default: break
        }
    }

    private func loadFrames() {
        adapter.request("stackTrace", ["threadId": threadId, "startFrame": 0, "levels": 60]) { [weak self] response in
            guard let self else { return }
            let list = (response["body"] as? [String: Any])?["stackFrames"] as? [[String: Any]] ?? []
            frames = list.map { frame in
                let path = (frame["source"] as? [String: Any])?["path"] as? String
                return Frame(id: frame["id"] as? Int ?? 0, name: frame["name"] as? String ?? "?",
                             file: path.map { URL(fileURLWithPath: $0) }, line: frame["line"] as? Int ?? 0)
            }
            state = .paused
            onStopped?()
        }
    }

    /// The path the compiler recorded in the program's debug information. netcoredbg matches it exactly, so a project
    /// reached through a symbolic link (or /tmp) would otherwise never stop at its breakpoints.
    static func realPath(of file: URL) -> String {
        guard let resolved = realpath(file.path, nil) else { return file.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func sendBreakpoints(for file: URL, lines: Set<Int>) {
        guard state != .ended else { return }
        adapter.request("setBreakpoints", [
            "source": ["path": Self.realPath(of: file), "name": file.lastPathComponent],
            "breakpoints": lines.sorted().map { ["line": $0] },
        ])
    }

    private func sendAllBreakpoints() {
        for (file, lines) in breakpoints() { sendBreakpoints(for: file, lines: lines) }
    }

    /// The variables in a frame's first scope (usually "Locals"). Top-level code (a Swift main.swift, a script) has no
    /// locals, its variables being globals: then the frame's "Globals" scope, so the window isn't empty there.
    func locals(frame: Int, completion: @escaping ([Variable]) -> Void) {
        adapter.request("scopes", ["frameId": frame]) { [weak self] response in
            let scopes = (response["body"] as? [String: Any])?["scopes"] as? [[String: Any]] ?? []
            guard let reference = scopes.first?["variablesReference"] as? Int, reference > 0 else { return completion([]) }
            let globals = scopes.dropFirst().first { ($0["name"] as? String)?.lowercased() == "globals" }?["variablesReference"] as? Int
            self?.variables(reference) { list in
                guard list.isEmpty, let globals, globals > 0 else { return completion(list) }
                self?.variables(globals, completion: completion)
            }
        }
    }

    func variables(_ reference: Int, completion: @escaping ([Variable]) -> Void) {
        adapter.request("variables", ["variablesReference": reference]) { response in
            let list = (response["body"] as? [String: Any])?["variables"] as? [[String: Any]] ?? []
            completion(list.map { Variable(name: $0["name"] as? String ?? "", value: $0["value"] as? String ?? "",
                                           type: $0["type"] as? String ?? "", reference: $0["variablesReference"] as? Int ?? 0) })
        }
    }

    func evaluate(_ expression: String, frame: Int?, completion: @escaping (String) -> Void) {
        // "watch" evaluates the text as an expression and returns just the value ("30", not "(int) $0 = 30").
        var arguments: [String: Any] = ["expression": expression, "context": "watch"]
        if let frame { arguments["frameId"] = frame }
        adapter.request("evaluate", arguments) { response in
            if response["success"] as? Bool == false {
                completion("error: " + (response["message"] as? String ?? "can't evaluate"))
            } else {
                completion((response["body"] as? [String: Any])?["result"] as? String ?? "")
            }
        }
    }

    func resume() { command("continue") }
    func stepOver() { command("next") }
    func stepInto() { command("stepIn") }
    func stepOut() { command("stepOut") }
    func pause() { adapter.request("pause", ["threadId": threadId]) }
    func sendInput(_ line: String) { adapter.sendInput(line) }

    private func command(_ name: String) {
        guard state == .paused else { return }
        state = .running
        frames = []
        adapter.request(name, ["threadId": threadId])
    }

    func stop() {
        guard state != .ended else { return }
        adapter.request("disconnect", ["terminateDebuggee": true])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [adapter] in adapter.terminate() }
        state = .ended
    }
}

/// A variable shown in the Locals tree. `reference` > 0 means it has children.
final class Variable {
    let name: String
    let value: String
    let type: String
    let reference: Int
    var children: [Variable]?

    init(name: String, value: String, type: String, reference: Int) {
        self.name = name
        self.value = value
        self.type = type
        self.reference = reference
    }
}

/// The Debug tab: Locals on the left, Call Stack on the right, and an expression field.
final class DebugPanel: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate {
    weak var session: DebugSession?
    var onSelectFrame: ((DebugSession.Frame) -> Void)?
    var onEvaluate: ((String) -> Void)?
    private let locals = NSOutlineView()
    private let stack = NSTableView()
    private let expression = NSTextField()
    private let result = NSTextField(labelWithString: "")
    private var variables: [Variable] = []
    private var frames: [DebugSession.Frame] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        // All three columns share the width, so Value stays visible in a narrow window.
        for (id, title, width) in [("name", "Name", 120.0), ("value", "Value", 170.0), ("type", "Type", 80.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = 50
            column.resizingMask = [.autoresizingMask, .userResizingMask]
            locals.addTableColumn(column)
            if id == "name" { locals.outlineTableColumn = column }
        }
        locals.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        locals.style = .plain
        locals.rowHeight = 19
        locals.usesAlternatingRowBackgroundColors = true
        locals.dataSource = self
        locals.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("frame"))
        column.title = "Call Stack"
        stack.addTableColumn(column)
        stack.style = .plain
        stack.rowHeight = 19
        stack.dataSource = self
        stack.delegate = self
        stack.target = self
        stack.action = #selector(frameClicked)

        expression.placeholderString = "Expression to evaluate, for example: count * 2"
        expression.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        expression.target = self
        expression.action = #selector(evaluate)

        let localsScroll = NSScrollView(), stackScroll = NSScrollView()
        localsScroll.documentView = locals
        localsScroll.hasVerticalScroller = true
        stackScroll.documentView = stack
        stackScroll.hasVerticalScroller = true
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(localsScroll)
        split.addArrangedSubview(stackScroll)
        split.setHoldingPriority(.init(249), forSubviewAt: 0)   // the variables get the extra width
        stackScroll.widthAnchor.constraint(equalToConstant: 220).withPriority(.init(255)).isActive = true
        stackScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        result.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        result.textColor = Theme.accent
        result.lineBreakMode = .byTruncatingTail
        result.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let evaluateButton = NSButton(title: "Evaluate", target: self, action: #selector(evaluate))
        evaluateButton.controlSize = .small
        for view in [split, expression, evaluateButton, result] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: topAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor),
            split.trailingAnchor.constraint(equalTo: trailingAnchor),
            expression.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 4),
            expression.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            expression.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5),
            evaluateButton.leadingAnchor.constraint(equalTo: expression.trailingAnchor, constant: 6),
            evaluateButton.centerYAnchor.constraint(equalTo: expression.centerYAnchor),
            result.leadingAnchor.constraint(equalTo: evaluateButton.trailingAnchor, constant: 10),
            result.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            result.centerYAnchor.constraint(equalTo: expression.centerYAnchor),
            expression.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            localsScroll.widthAnchor.constraint(equalTo: split.widthAnchor, multiplier: 0.6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        locals.sizeToFit()   // all columns inside the panel, however wide it is
    }

    func show(frames: [DebugSession.Frame], selected: Int, variables: [Variable]) {
        self.frames = frames
        self.variables = variables
        stack.reloadData()
        if frames.indices.contains(selected) { stack.selectRowIndexes([selected], byExtendingSelection: false) }
        locals.reloadData()
    }

    func showResult(_ text: String) {
        result.stringValue = "= " + text
        result.toolTip = text
    }

    func clear() {
        result.stringValue = ""
        show(frames: [], selected: -1, variables: [])
    }

    @objc private func frameClicked() {
        guard frames.indices.contains(stack.selectedRow) else { return }
        onSelectFrame?(frames[stack.selectedRow])
    }

    @objc private func evaluate() {
        let text = expression.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        onEvaluate?(text)
    }

    // Locals

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let variable = item as? Variable else { return variables.count }
        return variable.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Variable)?.children?[index] ?? variables[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        ((item as? Variable)?.reference ?? 0) > 0
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let variable = notification.userInfo?["NSObject"] as? Variable, variable.children == nil else { return }
        variable.children = []
        session?.variables(variable.reference) { [weak self] children in
            variable.children = children
            self?.locals.reloadItem(variable, reloadChildren: true)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let variable = item as? Variable else { return nil }
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "name": text = variable.name
        case "value": text = variable.value
        default: text = variable.type
        }
        let field = NSTextField(labelWithString: text)
        field.font = tableColumn?.identifier.rawValue == "type" ? .systemFont(ofSize: 11) : .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        field.textColor = tableColumn?.identifier.rawValue == "type" ? .secondaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = text
        return field
    }

    // Call stack

    func numberOfRows(in tableView: NSTableView) -> Int { frames.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let frame = frames[row]
        let location = frame.file.map { " — \($0.lastPathComponent):\(frame.line)" } ?? ""
        let field = NSTextField(labelWithString: frame.name + location)
        field.font = .systemFont(ofSize: 12)
        field.textColor = frame.file == nil ? .secondaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }
}

/// The strip of debug buttons shown above the editor while debugging.
final class DebugBar: NSView {
    private let status = NSTextField(labelWithString: "")
    private let continueButton: NSButton
    private let pauseButton: NSButton
    private var stepButtons: [NSButton] = []

    init(target: AnyObject) {
        func button(_ symbol: String, _ tip: String, _ action: String, _ color: NSColor? = nil) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: target, action: NSSelectorFromString(action))
            button.isBordered = false
            button.toolTip = tip
            button.contentTintColor = color ?? .labelColor
            return button
        }
        continueButton = button("play.fill", "Continue (F5)", "debugContinue:", .systemGreen)
        pauseButton = button("pause.fill", "Pause", "debugPause:")
        stepButtons = [
            button("arrow.uturn.right", "Step Over (F10)", "debugStepOver:"),
            button("arrow.down.to.line", "Step Into (F11)", "debugStepInto:"),
            button("arrow.up.to.line", "Step Out (⇧F11)", "debugStepOut:"),
        ]
        super.init(frame: .zero)
        let stop = button("stop.fill", "Stop Debugging (⇧F5)", "stopDebugging:", .systemRed)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        let row = NSStackView(views: [continueButton, pauseButton] + stepButtons + [stop, status])
        row.spacing = 14
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ state: DebugSession.State, reason: String) {
        let paused = state == .paused
        continueButton.isEnabled = paused
        pauseButton.isEnabled = state == .running
        stepButtons.forEach { $0.isEnabled = paused }
        status.stringValue = switch state {
        case .starting: "Starting…"
        case .running: "Running"
        case .paused: "Paused — " + reason
        case .ended: "Ended"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.chrome.setFill()
        bounds.fill()
        Theme.statusBusy.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
