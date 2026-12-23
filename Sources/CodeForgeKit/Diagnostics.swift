import Foundation

/// An error or warning found in a tool's output, for the Error List.
public struct Diagnostic: Equatable, Hashable, Sendable {
    public enum Severity: String, Sendable { case error, warning }

    public let severity: Severity
    public let message: String
    /// The path as the tool printed it (absolute, or relative to the folder it ran in).
    public let file: String
    public let line: Int
    public let column: Int?
    /// Where the problem ends, when the tool reports it (1-based, end exclusive).
    public let endLine: Int?
    public let endColumn: Int?
    /// The tool's code for the problem (CS0103, E0308…), when it gives one apart from the message.
    public let code: String?

    public init(severity: Severity, message: String, file: String, line: Int, column: Int? = nil, endLine: Int? = nil, endColumn: Int? = nil,
                code: String? = nil) {
        self.severity = severity
        self.message = message
        self.file = file
        self.line = line
        self.column = column
        self.endLine = endLine
        self.endColumn = endColumn
        self.code = code
    }

    /// What the problem means and how to fix it, in plain words (nil when there's no explanation for it).
    public var explanation: String? {
        ErrorExplanations.explain(message, code: code, languageId: Languages.forFile(named: (file as NSString).lastPathComponent).id)
    }

    public func url(relativeTo folder: URL) -> URL {
        file.hasPrefix("/") ? URL(fileURLWithPath: file) : folder.appendingPathComponent(file).standardizedFileURL
    }
}

/// Reads compiler and runtime error formats from plain output:
/// clang/gcc/swiftc/go/javac/ruby (`file:line:col: error: message`), TypeScript (`file(line,col): error …`),
/// Rust (`error: …` then `--> file:line:col`), Python tracebacks, Node.js stack traces, and .NET unhandled exceptions and
/// failed tests (at the first stack frame that has a file and line: your code, not the framework's), and Perl
/// (`message at file.pl line 3.`, and prove's `Failed test` followed by `at t/file.t line 3.`), PHP (`Parse error: … in
/// file.php on line 2`), Lua (`lua: file.lua:2: message`, where a long path is cut to `.../end/of/path.lua`), sqlite3 (`Parse error near line 1: …`, which names no file: it is the file that was run) and F#
/// messages that go on over the next lines, and PowerShell (PowerShell 7's `ParserError: file.ps1:3` followed by
/// `| message`, Windows PowerShell's `At file.ps1:3 char:5`), and bash (`script.sh: line 3: message`).
public enum DiagnosticParser {
    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    private static let compiler = regex(#"^((?!\[)(?=[^:\n]*[./])[^\s:][^:\n]*?):(\d+):(?:(\d+):)?\s*(?:(fatal error|error|warning|note)\s*(?:\[[^\]]*\])?:)?\s*(.+)$"#)
    /// TypeScript and MSBuild (.NET): `file(line,col): error CODE: message [project]`
    private static let typescript = regex(#"^\s*([^\s(][^(\n]*\.\w+)\((\d+),(\d+)\):\s*(error|warning)\s*(?:[A-Z]+\d+)?:?\s*(.+?)(?:\s+\[[^\]\n]+\])?$"#)
    private static let rustHeader = regex(#"^(error|warning)(?:\[\w+\])?: (.+)$"#)
    private static let rustLocation = regex(#"^\s*--> ([^:\n]+):(\d+):(\d+)"#)
    private static let pythonFrame = regex(#"^\s*File "([^"]+)", line (\d+)"#)
    private static let nodeLocation = regex(#"^(/[^:\n]+\.[cm]?[jt]sx?):(\d+)$"#)
    private static let exceptionLine = regex(#"^([A-Za-z_][\w.]*(?:Error|Exception|Warning|Interrupt|Exit)(?::.*)?)$"#)
    private static let dotnetUnhandled = regex(#"^Unhandled exception\. (.+)$"#)
    private static let dotnetFailedTest = regex(#"^\s*Failed (\S+) \["#)
    private static let perl = regex(#"^#?\s*(.*?)\s*\bat (\S+\.(?:pl|pm|t|cgi)) line (\d+)(.*)$"#)
    private static let perlFailedTest = regex(#"^#\s+Failed test\s*(.*?)\s*$"#)
    private static let dotnetFrame = regex(#"^\s+at .+ in (.+):line (\d+)\s*$"#)
    private static let php = regex(#"^(?:PHP )?(Parse error|Fatal error|Warning|Notice|Deprecated):\s+(.+?) in (\S.*?\.php) on line (\d+)\s*$"#)
    private static let powerShellAt = regex(#"^At (.+?\.ps[md]?1):(\d+) char:(\d+)\s*$"#)
    private static let powerShell7 = regex(#"^([A-Za-z][\w-]*): (.+?\.ps[md]?1):(\d+)\s*$"#)
    private static let powerShell7Line = regex(#"^\s*(?:Line |\d+ )?\|(.*)$"#)
    private static let bash = regex(#"^(.+?\.(?:sh|bash|zsh|command)): line (\d+): (.+)$"#)
    private static let lua = regex(#"^lua[\d.]*: (.+?\.lua):(\d+): (.+)$"#)
    private static let sqlite = regex(#"^(?:Parse|Runtime) error near line (\d+): (.+)$"#)

    /// `file` is the file that was run, for tools that report a line but no file (sqlite3 reads it from standard input).
    public static func parse(_ output: String, file runFile: String? = nil) -> [Diagnostic] {
        var results: [Diagnostic] = []
        var seen = Set<Diagnostic>()
        func add(_ diagnostic: Diagnostic) {
            if seen.insert(diagnostic).inserted { results.append(diagnostic) }
        }

        var pendingRust: (Diagnostic.Severity, String)?
        var pendingFrame: (file: String, line: Int)?   // last Python/Node location, waiting for its exception line
        var pendingDotNet: String?                     // a .NET exception or failed test, waiting for its first frame with a file
        var testMessageNext = false
        var perlTest: String?                          // prove's "Failed test 'name'", waiting for its "at file line N."
        var fsharpMessage: Int?                        // an F# error whose message goes on until a blank line
        var powerShellAt: (file: String, line: Int, column: Int, before: String)?   // Windows PowerShell: "At file:3 char:5"
        var powerShell7: (file: String, line: Int, message: [String])?            // PowerShell 7: "ParserError: file:3"
        var previous = ""                              // the last line with text, for Windows PowerShell's runtime errors

        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            let ns = line as NSString
            let all = NSRange(location: 0, length: ns.length)
            func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            }

            if let at = powerShellAt {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                // The code and its ~~~ marker come first; a parse error's message follows them, a runtime error's came before "At".
                if trimmed.hasPrefix("+"), !trimmed.hasPrefix("+ CategoryInfo"), !trimmed.hasPrefix("+ FullyQualifiedErrorId") { continue }
                let said = !trimmed.isEmpty && !trimmed.hasPrefix("+")
                let message = said ? trimmed : at.before
                if !message.isEmpty { add(Diagnostic(severity: .error, message: message, file: at.file, line: at.line, column: at.column)) }
                powerShellAt = nil
                if said { previous = ""; continue }
            }
            if let ps7 = powerShell7 {
                if let match = powerShell7Line.firstMatch(in: line, range: all) {
                    // "   3 |  code" and "     |  ~~~~" lines show the code; "     | message" lines say what's wrong.
                    let text = group(match, 1)!.trimmingCharacters(in: .whitespaces)
                    let gutter = line[..<line.firstIndex(of: "|")!].trimmingCharacters(in: .whitespaces)
                    if gutter.isEmpty, !text.isEmpty, !text.trimmingCharacters(in: CharacterSet(charactersIn: "~ ")).isEmpty {
                        powerShell7?.message.append(text)
                    }
                    continue
                }
                if !ps7.message.isEmpty {
                    add(Diagnostic(severity: .error, message: ps7.message.joined(separator: " "), file: ps7.file, line: ps7.line))
                }
                powerShell7 = nil
            }
            if let match = Self.powerShellAt.firstMatch(in: line, range: all) {
                powerShellAt = (group(match, 1)!, Int(group(match, 2)!)!, Int(group(match, 3)!)!, previous)
                continue
            }
            if let match = Self.powerShell7.firstMatch(in: line, range: all) {
                powerShell7 = (group(match, 2)!, Int(group(match, 3)!)!, [])
                continue
            }
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { previous = line.trimmingCharacters(in: .whitespaces) }
            if let index = fsharpMessage {
                let more = line.trimmingCharacters(in: .whitespaces)
                if more.isEmpty || results[index].message.count > 300 {
                    fsharpMessage = nil
                } else {
                    let first = results[index]
                    seen.remove(first)
                    let longer = Diagnostic(severity: first.severity, message: first.message + " " + more, file: first.file, line: first.line,
                                            column: first.column, code: first.code)
                    results[index] = longer
                    seen.insert(longer)
                    continue
                }
            }
            if let match = bash.firstMatch(in: line, range: all) {
                // bash repeats the line it couldn't read as "script.sh: line 1: `fi'": that's the code, not another problem.
                let said = group(match, 3)!
                if !(said.hasPrefix("`") && said.hasSuffix("'")) {
                    add(Diagnostic(severity: .error, message: said, file: group(match, 1)!, line: Int(group(match, 2)!)!))
                }
                continue
            }
            if let match = php.firstMatch(in: line, range: all) {
                let kind = group(match, 1)!
                add(Diagnostic(severity: kind.hasSuffix("error") ? .error : .warning, message: group(match, 2)!, file: group(match, 3)!,
                               line: Int(group(match, 4)!)!))
                continue
            }
            if let match = lua.firstMatch(in: line, range: all) {
                // Lua shortens a long path to ".../rest"; the file that ran is the one that ends that way.
                var file = group(match, 1)!
                if file.hasPrefix("..."), let run = runFile, run.hasSuffix(String(file.dropFirst(3))) { file = run }
                add(Diagnostic(severity: .error, message: group(match, 3)!, file: file, line: Int(group(match, 2)!)!))
                continue
            }
            if let file = runFile, let match = sqlite.firstMatch(in: line, range: all) {
                add(Diagnostic(severity: .error, message: group(match, 2)!, file: file, line: Int(group(match, 1)!)!))
                continue
            }
            if let match = dotnetUnhandled.firstMatch(in: line, range: all) {
                pendingDotNet = group(match, 1)
                continue
            }
            if let match = dotnetFailedTest.firstMatch(in: line, range: all) {
                pendingDotNet = "Test failed: " + group(match, 1)!
                continue
            }
            if pendingDotNet != nil, line.trimmingCharacters(in: .whitespaces) == "Error Message:" {
                testMessageNext = true
                continue
            }
            if testMessageNext, let failed = pendingDotNet, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                pendingDotNet = failed + " — " + line.trimmingCharacters(in: .whitespaces)
                testMessageNext = false
                continue
            }
            if let message = pendingDotNet, let match = dotnetFrame.firstMatch(in: line, range: all) {
                add(Diagnostic(severity: .error, message: message, file: group(match, 1)!, line: Int(group(match, 2)!)!))
                pendingDotNet = nil
                continue
            }
            if let match = perlFailedTest.firstMatch(in: line, range: all) {
                let name = group(match, 1)!.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if let at = perl.firstMatch(in: line, range: all), name.hasPrefix("at ") {   // an unnamed test: one line
                    add(Diagnostic(severity: .error, message: "Test failed", file: group(at, 2)!, line: Int(group(at, 3)!)!))
                    continue
                }
                perlTest = name.isEmpty ? "Test failed" : "Test failed: " + name
                continue
            }
            if let match = perl.firstMatch(in: line, range: all) {
                // "syntax error at hello.pl line 3, near "x"" → "syntax error, near "x""; a bare "at t/a.t line 5." ends a failed test.
                let rest = group(match, 4)!.trimmingCharacters(in: CharacterSet(charactersIn: " .")),
                    said = group(match, 1)!
                let message = perlTest ?? (said + (rest.isEmpty ? "" : (rest.hasPrefix(",") ? rest : " " + rest)))
                perlTest = nil
                if !message.isEmpty {
                    let warning = ["Use of uninitialized", "Useless use", "Name \"", "Scalar value", "Possible "].contains { said.hasPrefix($0) }
                    add(Diagnostic(severity: warning ? .warning : .error, message: message, file: group(match, 2)!, line: Int(group(match, 3)!)!))
                }
                continue
            }
            if let match = rustHeader.firstMatch(in: line, range: all) {
                pendingRust = (group(match, 1) == "warning" ? .warning : .error, group(match, 2) ?? "")
                continue
            }
            if let match = rustLocation.firstMatch(in: line, range: all), let (severity, message) = pendingRust {
                add(Diagnostic(severity: severity, message: message, file: group(match, 1)!,
                               line: Int(group(match, 2)!)!, column: Int(group(match, 3)!)))
                pendingRust = nil
                continue
            }
            if let match = pythonFrame.firstMatch(in: line, range: all) {
                pendingFrame = (group(match, 1)!, Int(group(match, 2)!)!)
                continue
            }
            if let match = nodeLocation.firstMatch(in: line, range: all) {
                pendingFrame = (group(match, 1)!, Int(group(match, 2)!)!)
                continue
            }
            if let frame = pendingFrame, let match = exceptionLine.firstMatch(in: line, range: all) {
                add(Diagnostic(severity: .error, message: group(match, 1)!, file: frame.file, line: frame.line))
                pendingFrame = nil
                continue
            }
            if let match = typescript.firstMatch(in: line, range: all) {
                let file = group(match, 1)!
                let count = results.count
                add(Diagnostic(severity: group(match, 4) == "warning" ? .warning : .error, message: group(match, 5)!,
                               file: file, line: Int(group(match, 2)!)!, column: Int(group(match, 3)!)))
                // The F# compiler breaks a message over lines ("expected to have type / 'int' / but here has type …").
                if results.count > count, [".fs", ".fsx", ".fsi"].contains(where: { file.hasSuffix($0) }) { fsharpMessage = count }
                continue
            }
            if let match = compiler.firstMatch(in: line, range: all) {
                let kind = group(match, 4)
                if kind == "note" { continue }
                add(Diagnostic(severity: kind == "warning" ? .warning : .error, message: group(match, 5)!,
                               file: group(match, 1)!, line: Int(group(match, 2)!)!, column: group(match, 3).flatMap { Int($0) }))
            }
        }
        if let at = powerShellAt, !at.before.isEmpty {
            add(Diagnostic(severity: .error, message: at.before, file: at.file, line: at.line, column: at.column))
        }
        if let ps7 = powerShell7, !ps7.message.isEmpty {
            add(Diagnostic(severity: .error, message: ps7.message.joined(separator: " "), file: ps7.file, line: ps7.line))
        }
        return results
    }
}

/// The same problem can come from the build and from the language server, in slightly different words.
public enum DiagnosticMerge {
    /// The build's problems plus the language server's, without listing one problem twice. The two can disagree by a
    /// line: for a missing ';' the compiler names the line that lacks it, and clangd the line after. The build's wins.
    public static func merged(run: [Diagnostic], live: [Diagnostic], folder: URL) -> [Diagnostic] {
        func same(_ a: Diagnostic, _ b: Diagnostic, within lines: Int) -> Bool {
            guard abs(a.line - b.line) <= lines, path(of: a, in: folder) == path(of: b, in: folder) else { return false }
            let first = normalized(a.message), second = normalized(b.message)
            return first == second || first.contains(second) || second.contains(first)
        }
        var result: [Diagnostic] = []
        for diagnostic in run where !result.contains(where: { same($0, diagnostic, within: 0) }) { result.append(diagnostic) }
        let fromRun = result
        for diagnostic in live where !fromRun.contains(where: { same($0, diagnostic, within: 1) }) && !result.contains(where: { same($0, diagnostic, within: 0) }) {
            result.append(diagnostic)
        }
        return result
    }

    /// A problem's file, with symlinks resolved (the same place can be /tmp or /private/tmp).
    public static func path(of diagnostic: Diagnostic, in folder: URL) -> String {
        diagnostic.url(relativeTo: folder).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// "Expected ';' after expression (fix available)" and "expected ';' after expression [-Wfoo]" say the same thing.
    static func normalized(_ message: String) -> String {
        message.lowercased()
            .replacingOccurrences(of: #"\s*\((?:fix available|fixes available)\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[[^\]]*\]\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
