import AppKit
import CodeForgeKit

/// One open file's connection to its language server: keeps the server's copy in sync and asks it questions.
final class LanguageSession {
    struct Location {
        let url: URL
        let line: Int        // 1-based
        let column: Int      // 1-based
    }

    struct CompletionItem {
        let label: String
        let detail: String
        let kind: Int
        let text: String
        let filterText: String
        let sortText: String
        /// The range the server wants replaced (UTF-16 offsets), if it gave one.
        let replaceStart: Int?
        /// A code snippet's body: accepting the item expands it.
        var snippet: String? = nil
        /// What the item is, shown beside the list; nil until the server is asked (see `raw`).
        var documentation: String? = nil
        /// The server's item, to ask it for the documentation with completionItem/resolve.
        var raw: [String: Any]? = nil
    }

    let server: LanguageServer
    let url: URL
    private weak var document: EditorDocument?
    private var version = 1
    private var pendingChange: DispatchWorkItem?
    private var uri: String { url.absoluteString }

    init(document: EditorDocument, server: LanguageServer, url: URL) {
        self.document = document
        self.server = server
        self.url = url
        let languageId = LanguageServerSpecs.languageId(forLanguage: document.language.id, fileExtension: url.pathExtension)
        tellClangdTheStandard(for: document.language.id)
        server.notify("textDocument/didOpen", ["textDocument": [
            "uri": uri, "languageId": languageId, "version": version, "text": document.textView.string,
        ]])
        server.whenReady { [weak server] in server?.pullDiagnostics(for: url) }
    }

    /// Without a compile database clangd assumes an old C++ standard and reports errors the compiler doesn't.
    /// Give it the same standard that Start and Build use (compile_flags.txt or compile_commands.json take priority).
    private func tellClangdTheStandard(for language: String) {
        guard server.spec.id == "clangd", let (compiler, standard) = ["cpp": ("clang++", "-std=c++20"), "c": ("clang", "-std=c17")][language] else { return }
        let folders = [url.deletingLastPathComponent(), server.root]
        let names = ["compile_commands.json", "compile_flags.txt", "build/compile_commands.json", ".clangd"]
        if folders.contains(where: { folder in names.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } }) { return }
        server.notify("workspace/didChangeConfiguration", ["settings": ["compilationDatabaseChanges": [
            url.path: ["workingDirectory": url.deletingLastPathComponent().path, "compilationCommand": [compiler, standard, url.path]],
        ]]])
    }

    var triggerCharacters: Set<String> { server.triggerCharacters }

    func textChanged() {
        pendingChange?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sendChange() }
        pendingChange = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Sends any waiting edit now, so a request sees the latest text.
    func flush() {
        guard let work = pendingChange, !work.isCancelled else { return }
        work.cancel()
        sendChange()
    }

    private func sendChange() {
        pendingChange = nil
        guard let text = document?.textView.string else { return }
        version += 1
        server.notify("textDocument/didChange", [
            "textDocument": ["uri": uri, "version": version],
            "contentChanges": [["text": text]],
        ])
        server.pullDiagnostics(for: url)
    }

    func saved() {
        flush()
        server.notify("textDocument/didSave", ["textDocument": ["uri": uri]])
    }

    func close() {
        pendingChange?.cancel()
        server.notify("textDocument/didClose", ["textDocument": ["uri": uri]])
    }

    // MARK: Requests

    private func params(at offset: Int) -> [String: Any] {
        flush()
        let lines = TextLines(document?.textView.string ?? "")
        let position = lines.position(of: offset)
        return ["textDocument": ["uri": uri], "position": ["line": position.line, "character": position.character]]
    }

    func completion(at offset: Int, handler: @escaping ([CompletionItem]) -> Void) {
        let lines = TextLines(document?.textView.string ?? "")
        server.request("textDocument/completion", params(at: offset)) { result in
            let raw = (result as? [String: Any])?["items"] as? [[String: Any]] ?? result as? [[String: Any]] ?? []
            handler(raw.prefix(2000).compactMap { item in
                guard let label = item["label"] as? String else { return nil }
                var text = item["insertText"] as? String ?? label
                var replaceStart: Int?
                if let edit = item["textEdit"] as? [String: Any] {
                    text = edit["newText"] as? String ?? text
                    let range = (edit["range"] ?? edit["replace"] ?? edit["insert"]) as? [String: Any]
                    if let start = range?["start"] as? [String: Any], let line = start["line"] as? Int, let character = start["character"] as? Int {
                        replaceStart = lines.offset(line: line, character: character)
                    }
                }
                // A snippet with fields to fill in is expanded when accepted (Tab moves between its fields).
                var snippet: String?
                if item["insertTextFormat"] as? Int == 2 {
                    if SnippetTemplate.hasFields(text) { snippet = text }
                    text = Self.stripSnippet(text)
                }
                return CompletionItem(label: label.trimmingCharacters(in: .whitespaces), detail: item["detail"] as? String ?? "",
                                      kind: item["kind"] as? Int ?? 0, text: text,
                                      filterText: item["filterText"] as? String ?? label, sortText: item["sortText"] as? String ?? label,
                                      replaceStart: replaceStart, snippet: snippet, documentation: Self.documentation(item["documentation"]), raw: item)
            })
        }
    }

    /// Documentation as a string or MarkupContent, as plain text (nil if there is none).
    static func documentation(_ value: Any?) -> String? {
        let text = (value as? String) ?? ((value as? [String: Any])?["value"] as? String)
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let plain = HoverText.plain(text)
        return plain.isEmpty ? nil : plain
    }

    /// Parameter Info at an offset: the signatures, the active one and the active parameter.
    func signatureHelp(at offset: Int, handler: @escaping ((signatures: [SignatureInfo], active: Int, parameter: Int)) -> Void) {
        var parameters = params(at: offset)
        parameters["context"] = ["triggerKind": 1, "isRetrigger": false]
        server.request("textDocument/signatureHelp", parameters) { handler(ParameterInfo.fromLSP($0)) }
    }

    /// Asks the server for an item's documentation and fuller detail.
    func resolve(_ item: CompletionItem, handler: @escaping (_ documentation: String?, _ detail: String?) -> Void) {
        guard let raw = item.raw, server.resolvesCompletions else { return handler(nil, nil) }
        server.request("completionItem/resolve", raw) { result in
            let resolved = result as? [String: Any]
            handler(Self.documentation(resolved?["documentation"]), resolved?["detail"] as? String)
        }
    }

    func hover(at offset: Int, handler: @escaping (String?) -> Void) {
        server.request("textDocument/hover", params(at: offset)) { result in
            let contents = (result as? [String: Any])?["contents"]
            let text: String?
            if let markup = contents as? [String: Any] {
                text = markup["value"] as? String
            } else if let string = contents as? String {
                text = string
            } else if let list = contents as? [Any] {
                text = list.compactMap { ($0 as? String) ?? ($0 as? [String: Any])?["value"] as? String }.joined(separator: "\n\n")
            } else {
                text = nil
            }
            handler(text.map(HoverText.plain).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    func definition(at offset: Int, handler: @escaping ([Location]) -> Void) {
        server.request("textDocument/definition", params(at: offset)) { handler(Self.locations($0)) }
    }

    struct Symbol {
        let name: String
        let line: Int          // 1-based line of the name
        let character: Int     // 0-based UTF-16 column of the name
        let endLine: Int       // 1-based last line of the body
    }

    /// Functions, methods, classes and other types in this file (nested ones included).
    func symbols(handler: @escaping ([Symbol]) -> Void) {
        flush()
        let interesting: Set<Int> = [5, 6, 9, 10, 11, 12, 23]   // class, method, constructor, enum, interface, function, struct
        let lines = (document?.textView.string ?? "").components(separatedBy: "\n")
        server.request("textDocument/documentSymbol", ["textDocument": ["uri": uri]]) { result in
            var symbols: [Symbol] = []
            /// Older servers give only the whole declaration's range, which can start at attributes or doc comments
            /// (`#[derive(Debug)]`, `[Fact]`, `///`) above it; point at the name inside it instead.
            func namePosition(_ name: String, line: Int, from column: Int, to lastLine: Int) -> (Int, Int) {
                // Swift's "area(radius:)", C#'s "List<T>", Go's "(*Server).routes": the identifier is what's written in
                // the code.
                var bare = Substring(name)
                if bare.hasPrefix("("), let receiver = bare.range(of: ").") { bare = bare[receiver.upperBound...] }
                let word = String(bare.prefix { $0 != "(" && $0 != "<" && $0 != " " }.split(separator: ".").last ?? "")
                guard !word.isEmpty else { return (line, column) }
                for index in line...max(line, lastLine) where lines.indices.contains(index) {
                    let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    // A doc comment or attribute above the declaration can mention the name too.
                    if index < lastLine, ["//", "/*", "*", "#", "--", "'"].contains(where: { trimmed.hasPrefix($0) }) { continue }
                    let text = lines[index] as NSString
                    let start = index == line ? min(column, text.length) : 0
                    let found = text.range(of: "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b", options: .regularExpression,
                                           range: NSRange(location: start, length: text.length - start))
                    if found.location != NSNotFound { return (index, found.location) }
                }
                return (line, column)
            }
            func position(_ range: Any?) -> (Int, Int)? {
                guard let start = (range as? [String: Any])?["start"] as? [String: Any],
                      let line = start["line"] as? Int, let character = start["character"] as? Int else { return nil }
                return (line, character)
            }
            func endLine(_ range: Any?) -> Int? { ((range as? [String: Any])?["end"] as? [String: Any])?["line"] as? Int }
            func walk(_ items: [[String: Any]]) {
                for item in items {
                    let range = item["range"] ?? (item["location"] as? [String: Any])?["range"]
                    if interesting.contains(item["kind"] as? Int ?? 0), let (start, character) = position(item["selectionRange"] ?? range) {
                        let name = item["name"] as? String ?? ""
                        let (line, column) = item["selectionRange"] == nil
                            ? namePosition(name, line: start, from: character, to: endLine(range) ?? start) : (start, character)
                        symbols.append(Symbol(name: name, line: line + 1, character: column, endLine: (endLine(range) ?? line) + 1))
                    }
                    walk(item["children"] as? [[String: Any]] ?? [])
                }
            }
            walk(result as? [[String: Any]] ?? [])
            handler(symbols)
        }
    }

    /// How many places use the symbol at a position (its declaration not included).
    func referenceCount(line: Int, character: Int, handler: @escaping (Int) -> Void) {
        server.request("textDocument/references", [
            "textDocument": ["uri": uri], "position": ["line": line - 1, "character": character],
            "context": ["includeDeclaration": false],
        ]) { result in
            // The same place can come back under two spellings of its path (e.g. /tmp and /private/tmp).
            let places = Set(((result as? [[String: Any]]) ?? []).compactMap { location -> String? in
                guard let uri = location["uri"] as? String, let url = URL(string: uri),
                      let start = (location["range"] as? [String: Any])?["start"] as? [String: Any] else { return nil }
                return "\(url.resolvingSymlinksInPath().path):\(start["line"] ?? 0):\(start["character"] ?? 0)"
            })
            handler(places.count)
        }
    }

    func references(at offset: Int, handler: @escaping ([Location]) -> Void) {
        var parameters = params(at: offset)
        parameters["context"] = ["includeDeclaration": true]
        server.request("textDocument/references", parameters) { handler(Self.locations($0)) }
    }

    /// Asks for a rename and returns the edits per file: (start offset… is computed by the caller from line/character).
    func rename(at offset: Int, to newName: String, handler: @escaping ([URL: [(range: [String: Any], text: String)]]) -> Void) {
        var parameters = params(at: offset)
        parameters["newName"] = newName
        server.request("textDocument/rename", parameters) { handler(Self.workspaceEdits($0)) }
    }

    typealias Edits = [URL: [(range: [String: Any], text: String)]]

    /// The text edits in an LSP WorkspaceEdit, per file.
    static func workspaceEdits(_ result: Any?) -> Edits {
        var edits: Edits = [:]
        let workspaceEdit = result as? [String: Any]
        func add(_ uri: String, _ list: [[String: Any]]) {
            guard let url = URL(string: uri) else { return }
            for edit in list {
                if let range = edit["range"] as? [String: Any], let text = edit["newText"] as? String {
                    edits[url, default: []].append((range, text))
                }
            }
        }
        for (uri, list) in workspaceEdit?["changes"] as? [String: [[String: Any]]] ?? [:] { add(uri, list) }
        for change in workspaceEdit?["documentChanges"] as? [[String: Any]] ?? [] {
            if let uri = (change["textDocument"] as? [String: Any])?["uri"] as? String, let list = change["edits"] as? [[String: Any]] {
                add(uri, list)
            }
        }
        return edits
    }

    struct CodeAction {
        let title: String
        let kind: String
        let isPreferred: Bool
        let raw: [String: Any]
    }

    /// Quick fixes and refactorings the server offers for a range (with the problems reported there).
    func codeActions(range: NSRange, diagnostics: [Diagnostic], handler: @escaping ([CodeAction]) -> Void) {
        flush()
        let lines = TextLines(document?.textView.string ?? "")
        let start = lines.position(of: range.location), end = lines.position(of: NSMaxRange(range))
        func position(_ p: (line: Int, character: Int)) -> [String: Any] { ["line": p.line, "character": p.character] }
        let problems: [[String: Any]] = diagnostics.compactMap { diagnostic in
            guard let column = diagnostic.column else { return nil }
            let endLine = (diagnostic.endLine ?? diagnostic.line) - 1, endColumn = (diagnostic.endColumn ?? column) - 1
            guard diagnostic.line - 1 <= end.line, endLine >= start.line else { return nil }
            return ["range": ["start": ["line": diagnostic.line - 1, "character": column - 1], "end": ["line": endLine, "character": endColumn]],
                    "message": diagnostic.message, "severity": diagnostic.severity == .error ? 1 : 2]
        }
        server.request("textDocument/codeAction", [
            "textDocument": ["uri": uri],
            "range": ["start": position(start), "end": position(end)],
            "context": ["diagnostics": problems, "triggerKind": 1],
        ]) { result in
            let items = (result as? [[String: Any]] ?? []).compactMap { item -> CodeAction? in
                guard let title = item["title"] as? String, item["disabled"] == nil else { return nil }
                return CodeAction(title: title, kind: item["kind"] as? String ?? "", isPreferred: item["isPreferred"] as? Bool ?? false, raw: item)
            }
            handler(items)
        }
    }

    /// Runs a code action: applies its edit (resolving it first if the server left it out), then its command.
    func perform(_ action: CodeAction, apply: @escaping (Edits) -> Void) {
        let run: ([String: Any]) -> Void = { [weak self] item in
            if let edit = item["edit"] { apply(Self.workspaceEdits(edit)) }
            // A bare Command has "command" as a string; a CodeAction nests it.
            let command = item["command"] as? [String: Any] ?? (item["command"] is String ? item : nil)
            if let command, let name = command["command"] as? String {
                self?.server.request("workspace/executeCommand", ["command": name, "arguments": command["arguments"] ?? []]) { _ in }
            }
        }
        if action.raw["edit"] == nil, action.raw["command"] == nil, server.resolvesCodeActions {
            server.request("codeAction/resolve", action.raw) { result in run(result as? [String: Any] ?? action.raw) }
        } else {
            run(action.raw)
        }
    }

    private static func locations(_ result: Any?) -> [Location] {
        let list = result as? [[String: Any]] ?? (result as? [String: Any]).map { [$0] } ?? []
        return list.compactMap { item in
            guard let uri = (item["uri"] ?? item["targetUri"]) as? String, let url = URL(string: uri),
                  let range = (item["range"] ?? item["targetSelectionRange"]) as? [String: Any],
                  let start = range["start"] as? [String: Any],
                  let line = start["line"] as? Int, let character = start["character"] as? Int else { return nil }
            return Location(url: url, line: line + 1, column: character + 1)
        }
    }

    /// "print(${1:value})$0" → "print(value)"
    static func stripSnippet(_ text: String) -> String { SnippetTemplate.plainText(text) }
}

/// Events from the editor that IntelliSense reacts to.
protocol CodeTextViewAssistant: AnyObject {
    func textView(_ textView: CodeTextView, didInsert text: String)
    func textViewDidDeleteBackward(_ textView: CodeTextView)
    /// Return true to swallow an editing command (arrow keys, Return, Tab, Escape) while the completion list is open.
    func textView(_ textView: CodeTextView, handle command: Selector) -> Bool
    func textViewRequestedCompletion(_ textView: CodeTextView)
    /// Edit ▸ Insert Snippet: the language's snippets to pick from at the caret.
    func textViewRequestedSnippets(_ textView: CodeTextView)
    func textView(_ textView: CodeTextView, hoverAt index: Int)
    func textViewEndedHover(_ textView: CodeTextView)
    func textView(_ textView: CodeTextView, goToDefinitionAt index: Int)
    /// Tab after a snippet shortcut (`prop`, `For`, `cw`…) expands it. Returns true if it did.
    func textViewExpandSnippet(_ textView: CodeTextView) -> Bool
    /// The caret moved (Parameter Info follows it through a call's arguments).
    func textViewDidChangeSelection(_ textView: CodeTextView)
}

/// Completion list, hover info, definitions, references, rename and refactorings for one window. Files with a
/// language server use it; others (VB.NET above all) get IntelliSense from the project's own symbols.
final class IntelliSense: CodeTextViewAssistant {
    var document: (CodeTextView) -> EditorDocument? = { _ in nil }
    var documents: () -> [EditorDocument] = { [] }
    var projectFolder: () -> URL? = { nil }
    var diagnostics: (URL) -> [Diagnostic] = { _ in [] }
    var onOpenLocation: ((URL, Int, Int?) -> Void)?
    var onReferences: ((String, [LanguageSession.Location]) -> Void)?
    var onStatus: ((String) -> Void)?
    private let completion = CompletionPopup()
    private let parameterInfo = ParameterInfoPopup()
    private let history = CompletionHistory()
    private var signatureGeneration = 0
    private var signatureRefresh: DispatchWorkItem?
    private var hoverPopover: NSPopover?
    private var hoverIndex = -1
    private var requestGeneration = 0

    private static let identifierCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))
    /// Languages where completion without a language server would only get in the way.
    private static let plainLanguages: Set<String> = ["text", "markdown", "diff", "json", "yaml", "toml"]

    private func usesBasic(_ document: EditorDocument) -> Bool {
        document.session == nil && !Self.plainLanguages.contains(document.language.id) && document.textView.isEditable
    }

    // MARK: Completion

    func textView(_ textView: CodeTextView, didInsert text: String) {
        closeHover()
        guard let document = document(textView), !completion.isAccepting else { return }
        // Parameter Info opens on ( and , and follows the caret through the arguments.
        if text == "(" || text == "," || document.session?.server.signatureTriggerCharacters?.contains(text) == true {
            showParameterInfo(in: textView, explicit: false)
        } else if parameterInfo.isVisible {
            refreshParameterInfoSoon(textView)
        }
        let isIdentifier = text.count == 1 && text.unicodeScalars.allSatisfy { Self.identifierCharacters.contains($0) }
        if completion.isVisible {
            if isIdentifier { return completion.refilter() }
            completion.hide()
        }
        let triggers = document.session?.triggerCharacters ?? (usesBasic(document) ? ["."] : [])
        if let last = text.last, triggers.contains(String(last)) {
            requestCompletion(textView, document: document)
        } else if isIdentifier, wordStart(in: textView) == textView.selectedRange().location - 1, document.session != nil || usesBasic(document) {
            requestCompletion(textView, document: document)   // first letter of a new word
        }
    }

    func textViewDidDeleteBackward(_ textView: CodeTextView) {
        if completion.isVisible { completion.refilter() }
        if parameterInfo.isVisible { refreshParameterInfoSoon(textView) }
    }

    func textViewDidChangeSelection(_ textView: CodeTextView) {
        if parameterInfo.isVisible { refreshParameterInfoSoon(textView) }
    }

    func textView(_ textView: CodeTextView, handle command: Selector) -> Bool {
        if completion.isVisible, completion.handle(command) { return true }
        guard parameterInfo.isVisible, !completion.isVisible else { return false }
        switch command {
        case #selector(NSResponder.moveUp(_:)) where parameterInfo.overloadCount > 1: parameterInfo.cycle(-1)
        case #selector(NSResponder.moveDown(_:)) where parameterInfo.overloadCount > 1: parameterInfo.cycle(1)
        case #selector(NSResponder.cancelOperation(_:)): parameterInfo.hide()
        default: return false
        }
        return true
    }

    func textViewRequestedCompletion(_ textView: CodeTextView) {
        guard let document = document(textView), document.session != nil || usesBasic(document) else { return NSSound.beep() }
        requestCompletion(textView, document: document, explicit: true)
    }

    /// Insert Snippet, as in Visual Studio: a list of only this language's snippets at the caret. Picking one inserts it
    /// with its fields to fill in, like typing its shortcut and pressing Tab.
    func textViewRequestedSnippets(_ textView: CodeTextView) {
        guard let document = document(textView) else { return NSSound.beep() }
        let items = snippetItems(document.language.id)
        guard !items.isEmpty else {
            onStatus?("No snippets for \(document.language.name): add some in Tools ▸ Code Snippets Manager")
            return NSSound.beep()
        }
        requestGeneration += 1      // a completion request still on its way mustn't replace this list
        completion.languageId = document.language.id
        completion.session = document.session
        completion.history = history
        completion.onAccepted = { [weak self, weak document] item, _ in
            guard let self, let document else { return }
            history.used(item.label, languageId: document.language.id)
        }
        completion.show(items, in: textView, wordStart: textView.selectedRange().location)
    }

    private func snippetItems(_ language: String) -> [LanguageSession.CompletionItem] {
        SnippetStore.library.snippets(forLanguage: language).map {
            LanguageSession.CompletionItem(label: $0.shortcut, detail: $0.title, kind: 15, text: $0.shortcut, filterText: $0.shortcut,
                                           sortText: "~" + $0.shortcut, replaceStart: nil, snippet: $0.body)
        }
    }

    private func requestCompletion(_ textView: CodeTextView, document: EditorDocument, explicit: Bool = false) {
        completion.languageId = document.language.id
        completion.session = document.session
        completion.history = history
        completion.onAccepted = { [weak self, weak document] item, textView in
            guard let self, let document else { return }
            history.used(item.label, languageId: document.language.id)
            // A method accepted with its parentheses: show what goes in them.
            if let codeView = textView as? CodeTextView,
               ParameterInfo.call(in: codeView.string, at: codeView.selectedRange().location, language: document.language) != nil {
                DispatchQueue.main.async { [weak self, weak codeView] in
                    if let codeView { self?.showParameterInfo(in: codeView, explicit: false) }
                }
            }
        }
        requestGeneration += 1
        let generation = requestGeneration
        let cursor = textView.selectedRange().location
        guard let session = document.session else {
            // No language server: keywords, the project's symbols, .NET classes (VB), snippets and words.
            let symbols = ProjectIndex.shared.symbols(including: document)
            let result = BasicIntelliSense.completions(text: textView.string, offset: cursor, languageId: document.language.id,
                                                       symbols: symbols, snippets: SnippetStore.library.snippets(forLanguage: document.language.id))
            let items = result.items.map {
                LanguageSession.CompletionItem(label: $0.label, detail: $0.detail, kind: $0.kind, text: $0.text, filterText: $0.label,
                                               sortText: ($0.kind == 1 ? "~~" : $0.kind == 15 ? "~" : "") + $0.label.lowercased(), replaceStart: nil, snippet: $0.snippetBody)
            }
            // Only open on its own when there's something better than words in the file.
            guard !items.isEmpty, explicit || items.contains(where: { $0.kind != 1 }) else { return }
            completion.show(items, in: textView, wordStart: result.wordStart)
            return
        }
        let language = document.language.id
        session.completion(at: cursor) { [weak self, weak textView] items in
            guard let self, let textView, generation == requestGeneration else { return }
            let isMember = cursor > 0 && (textView.string as NSString).character(at: wordStart(in: textView) > 0 ? wordStart(in: textView) - 1 : 0) == 0x2E
            let all = items + (isMember ? [] : snippetItems(language))
            guard !all.isEmpty else { return }
            let start = items.compactMap(\.replaceStart).min() ?? wordStart(in: textView)
            completion.show(all, in: textView, wordStart: min(start, textView.selectedRange().location))
        }
    }

    func textViewExpandSnippet(_ textView: CodeTextView) -> Bool {
        guard let document = document(textView), textView.selectedRange().length == 0 else { return false }
        let start = wordStart(in: textView)
        let cursor = textView.selectedRange().location
        guard cursor > start else { return false }
        let word = (textView.string as NSString).substring(with: NSRange(location: start, length: cursor - start))
        guard let snippet = SnippetStore.library.snippet(shortcut: word, languageId: document.language.id) else { return false }
        completion.hide()
        textView.setSelectedRange(NSRange(location: start, length: cursor - start))
        textView.insertSnippet(snippet.toolboxItem)
        return true
    }

    private func wordStart(in textView: NSTextView) -> Int {
        let ns = textView.string as NSString
        var index = textView.selectedRange().location
        while index > 0, let scalar = UnicodeScalar(ns.character(at: index - 1)), Self.identifierCharacters.contains(scalar) {
            index -= 1
        }
        return index
    }

    // MARK: Parameter Info

    /// Parameter Info (⇧⌘Space): the ways to call the function the caret is in, its current argument in bold.
    func showParameterInfo(in textView: CodeTextView, explicit: Bool = true) {
        guard let document = document(textView) else { return }
        signatureGeneration += 1
        let generation = signatureGeneration
        let cursor = textView.selectedRange().location
        let text = textView.string
        let call = ParameterInfo.call(in: text, at: cursor, language: document.language)
        let fromProject = { [weak self, weak textView] in
            guard let self, let textView, generation == signatureGeneration else { return }
            guard let call else {
                parameterInfo.hide()
                if explicit { onStatus?("No parameter info here: put the caret inside a call's parentheses") }
                return
            }
            let symbols = ProjectIndex.shared.symbols(including: document)
            let signatures = ParameterInfo.basic(text: text, call: call, language: document.language, symbols: symbols)
            guard !signatures.isEmpty else {
                parameterInfo.hide()
                if explicit { onStatus?("No parameter info for “\(call.name)”") }
                return
            }
            parameterInfo.show(signatures, active: ParameterInfo.bestOverload(signatures, argument: call.argument), argument: call.argument,
                               at: call.nameStart, paren: call.openParen, in: textView)
        }
        if let session = document.session, session.server.signatureTriggerCharacters != nil {
            session.signatureHelp(at: cursor) { [weak self, weak textView] help in
                guard let self, let textView, generation == signatureGeneration, textView.selectedRange().location == cursor else { return }
                guard !help.signatures.isEmpty else { return fromProject() }
                parameterInfo.show(help.signatures, active: help.active, argument: help.parameter,
                                   at: call?.nameStart ?? cursor, paren: call?.openParen ?? -1, in: textView)
            }
            return
        }
        fromProject()
    }

    private func refreshParameterInfoSoon(_ textView: CodeTextView) {
        signatureRefresh?.cancel()
        let work = DispatchWorkItem { [weak self, weak textView] in
            guard let self, let textView, parameterInfo.isVisible else { return }
            showParameterInfo(in: textView, explicit: false)
        }
        signatureRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func closeParameterInfo() {
        signatureGeneration += 1
        parameterInfo.hide()
    }

    /// The signature Parameter Info shows (the current parameter in [brackets]), for scripts.
    var parameterInfoText: String? { parameterInfo.isVisible ? parameterInfo.text : nil }

    /// The selected completion item's explanation, for scripts.
    var completionExplanation: String? { completion.isVisible ? completion.shownExplanation : nil }

    /// What a keyword means (void, let, padding…), where language servers have nothing to say about it.
    private func keywordGuide(at index: Int, in textView: NSTextView, document: EditorDocument) -> String? {
        guard let (word, range, _) = BasicIntelliSense.word(at: index, in: textView.string) else { return nil }
        let language = document.language
        let isCSS = ["css", "scss", "less"].contains(language.id)
        let isKeyword = language.caseInsensitiveKeywords
            ? (language.keywords.union(language.types)).contains { $0.lowercased() == word.lowercased() }
            : language.keywords.contains(word) || language.types.contains(word)
        guard isKeyword || isCSS else { return nil }
        // Not in a string or comment.
        let ns = textView.string as NSString
        let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
        let masked = ExtractMethod.mask(ns.substring(with: line), language: language) as NSString
        let at = range.location - line.location
        guard at < masked.length, masked.character(at: at) == ns.character(at: range.location) else { return nil }
        return KeywordGuide.explain(word, languageId: language.id).map { "\(word): \($0)" }
    }

    // MARK: Hover

    func textView(_ textView: CodeTextView, hoverAt index: Int) {
        guard index != hoverIndex, let document = document(textView) else { return }
        closeHover()
        hoverIndex = index
        let problem = document.diagnosticMessage(at: index)
        let show: (String?) -> Void = { [weak self, weak textView] info in
            guard let self, let textView, hoverIndex == index else { return }
            let text = [problem, info].compactMap { $0 }.joined(separator: "\n\n")
            if !text.isEmpty { showHover(text, at: index, in: textView) }
        }
        let guide = { [weak self, weak textView] () -> String? in
            guard let self, let textView else { return nil }
            return keywordGuide(at: index, in: textView, document: document)
        }
        if let session = document.session {
            session.hover(at: index) { show($0 ?? guide()) }
        } else if usesBasic(document) {
            show(BasicIntelliSense.hover(at: index, text: textView.string, languageId: document.language.id, symbols: ProjectIndex.shared.symbols(including: document)) ?? guide())
        } else {
            show(guide())
        }
    }

    func textViewEndedHover(_ textView: CodeTextView) {
        closeHover()
    }

    private func showHover(_ text: String, at index: Int, in textView: NSTextView) {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer, textView.window != nil else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        let label = NSTextField(wrappingLabelWithString: String(text.prefix(1500)))
        label.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        label.preferredMaxLayoutWidth = 520
        label.isSelectable = true
        let controller = NSViewController()
        let size = label.fittingSize
        label.frame = NSRect(x: 10, y: 8, width: min(size.width, 520), height: size.height)
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: label.frame.width + 20, height: label.frame.height + 16))
        controller.view.addSubview(label)
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .semitransient
        popover.animates = false
        popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        hoverPopover = popover
    }

    func closeHover() {
        hoverIndex = -1
        hoverPopover?.close()
        hoverPopover = nil
    }

    // MARK: Navigation

    func textView(_ textView: CodeTextView, goToDefinitionAt index: Int) {
        guard let document = document(textView) else { return }
        // Kryndev's own index of the project (the one behind Class View).
        let fromIndex = { [weak self] in
            let symbols = ProjectIndex.shared.symbols(including: document)
            guard let found = BasicIntelliSense.definition(at: index, text: textView.string, languageId: document.language.id, symbols: symbols),
                  let url = found.url ?? document.url else {
                self?.onStatus?("No definition found")
                return NSSound.beep()
            }
            self?.onOpenLocation?(url, found.line, nil)
        }
        guard let session = document.session else { return fromIndex() }
        session.definition(at: index) { [weak self] locations in
            // A server that finds nothing isn't the last word: Perl Navigator doesn't find subs in the project's other
            // files (lib/Shapes.pm), which the index has.
            guard let location = locations.first else { return fromIndex() }
            self?.onOpenLocation?(location.url, location.line, location.column)
        }
    }

    func findReferences(in textView: CodeTextView) {
        guard let document = document(textView) else { return NSSound.beep() }
        let ns = textView.string as NSString
        let index = textView.selectedRange().location
        guard let range = wordRange(in: ns, at: index) else { return NSSound.beep() }
        let word = ns.substring(with: range)
        if let session = document.session, session.server.findsReferences {
            session.references(at: index) { [weak self] in self?.onReferences?(word, $0) }
            return
        }
        // Without a language server: every whole-word use in the project's files of this language.
        let matches = wholeWordMatches(of: word, language: document.language)
        onReferences?(word, matches.map { LanguageSession.Location(url: $0.url, line: $0.line, column: $0.column) })
    }

    /// Whole-word matches of a name in the project (open documents use their current text).
    private func wholeWordMatches(of word: String, language: Language) -> [SearchMatch] {
        let options = SearchOptions(matchCase: !language.caseInsensitiveKeywords, wholeWord: true, fileTypes: language.extensions.map { "*.\($0)" }.joined(separator: ";"))
        guard let expression = FileSearch.expression(for: word, options: options) else { return [] }
        let open = Dictionary(documents().compactMap { document in document.url.map { ($0.standardizedFileURL, document.textView.string) } }, uniquingKeysWith: { a, _ in a })
        var files = projectFolder().map { FileSearch.files(in: $0, fileTypes: options.fileTypes) } ?? []
        for url in open.keys where Languages.forFile(named: url.lastPathComponent).id == language.id && !files.contains(where: { $0.standardizedFileURL == url }) { files.append(url) }
        return files.flatMap { url -> [SearchMatch] in
            guard let text = open[url.standardizedFileURL] ?? FileSearch.text(of: url) else { return [] }
            let masked = ExtractMethod.mask(text, language: language) as NSString
            // Skip matches inside strings and comments.
            return FileSearch.matches(in: text, url: url, expression: expression).filter { match in
                let offset = TextLines(text).lineStarts[match.line - 1] + match.column - 1
                return offset < masked.length && masked.character(at: offset) == (text as NSString).character(at: offset)
            }
        }
    }

    /// Asks for a new name and renames the symbol everywhere the language server knows about,
    /// or (without a server) every whole-word use in the project's files of this language.
    func rename(in textView: CodeTextView) {
        guard let document = document(textView) else { return NSSound.beep() }
        let ns = textView.string as NSString
        let index = textView.selectedRange().location
        guard let range = wordRange(in: ns, at: index) else { return NSSound.beep() }
        let old = ns.substring(with: range)
        let message = document.session != nil ? "Enter the new name. Every reference is updated."
            : "Enter the new name. Every “\(old)” in this project's \(document.language.name) files is renamed (whole words, not in strings or comments)."
        guard let new = Prompt.ask("Rename “\(old)”", message: message, defaultValue: old, confirm: "Rename")?.trimmingCharacters(in: .whitespaces),
              !new.isEmpty, new != old else { return }
        guard let session = document.session else {
            let matches = wholeWordMatches(of: old, language: document.language)
            var edits: LanguageSession.Edits = [:]
            for match in matches {
                let range: [String: Any] = ["start": ["line": match.line - 1, "character": match.column - 1],
                                            "end": ["line": match.line - 1, "character": match.column - 1 + match.length]]
                edits[match.url, default: []].append((range, new))
            }
            guard !edits.isEmpty else { return NSSound.beep() }
            apply(edits, summary: "Renamed")
            return
        }
        session.rename(at: range.location, to: new) { [weak self] edits in
            guard !edits.isEmpty else {
                self?.onStatus?("Nothing to rename here")
                return NSSound.beep()
            }
            self?.apply(edits, summary: "Renamed")
        }
    }

    /// Applies edits to open documents (undoable) and to files on disk.
    func apply(_ edits: LanguageSession.Edits, summary: String = "Changed") {
        var count = 0
        for (url, list) in edits {
            count += list.count
            if let open = documents().first(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) {
                open.apply(list)
            } else if var text = try? String(contentsOf: url, encoding: .utf8) {
                text = Self.apply(list, to: text)
                try? text.write(to: url, atomically: true, encoding: .utf8)
                ProjectIndex.shared.update(url, text: text)
            }
        }
        onStatus?("\(summary) \(count) occurrence\(count == 1 ? "" : "s") in \(edits.count) file\(edits.count == 1 ? "" : "s")")
    }

    // MARK: Refactoring

    /// Quick Actions and Refactorings (⌥↩): the server's fixes and refactorings, plus Extract Method and Rename.
    func showQuickActions(in textView: CodeTextView) {
        guard let document = document(textView) else { return }
        let selection = textView.selectedRange()
        let show: ([LanguageSession.CodeAction]) -> Void = { [weak self, weak textView] actions in
            guard let self, let textView else { return }
            let menu = NSMenu(title: "Quick Actions")
            menu.autoenablesItems = false
            let sorted = actions.sorted { ($0.isPreferred ? 0 : 1, $0.kind.hasPrefix("quickfix") ? 0 : 1) < ($1.isPreferred ? 0 : 1, $1.kind.hasPrefix("quickfix") ? 0 : 1) }
            for action in sorted.prefix(30) {
                let item = ActionItem(title: action.title) { [weak self] in
                    document.session?.perform(action) { self?.apply($0, summary: "Applied “\(action.title)”:") }
                }
                item.image = NSImage(systemSymbolName: action.kind.hasPrefix("quickfix") ? "lightbulb.fill" : "wrench.and.screwdriver", accessibilityDescription: nil)
                menu.addItem(item)
            }
            let serverExtracts = actions.contains { $0.kind.hasPrefix("refactor.extract") && $0.title.lowercased().contains("method") || $0.title.lowercased().contains("extract function") }
            if !serverExtracts, ExtractMethod.supports(languageId: document.language.id), selection.length > 0 {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                menu.addItem(ActionItem(title: "Extract Method…") { [weak self, weak textView] in if let textView { self?.extractMethod(in: textView) } })
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(ActionItem(title: "Rename…") { [weak self, weak textView] in if let textView { self?.rename(in: textView) } })
            let caret = textView.firstRect(forCharacterRange: NSRange(location: selection.location, length: 0), actualRange: nil)
            guard let window = textView.window else { return }
            let point = textView.convert(window.convertPoint(fromScreen: NSPoint(x: caret.minX, y: caret.minY)), from: nil)
            menu.popUp(positioning: nil, at: point, in: textView)
        }
        guard let session = document.session else { return show([]) }
        session.codeActions(range: selection, diagnostics: document.url.map(diagnostics) ?? []) { show($0) }
    }

    /// Extract Method (⌥⌘M): the language server's, when it has one; otherwise CodeForge's own.
    func extractMethod(in textView: CodeTextView) {
        guard let document = document(textView) else { return }
        let selection = textView.selectedRange()
        guard selection.length > 0 else {
            onStatus?("Select the lines to extract first")
            return NSSound.beep()
        }
        let builtIn = { [weak self, weak textView] in
            guard let self, let textView else { return }
            guard ExtractMethod.supports(languageId: document.language.id) else {
                return Prompt.show("Extract Method isn't available here", message: ExtractMethod.Failure.unsupportedLanguage.localizedDescription, style: .informational)
            }
            guard let name = Prompt.ask("Extract Method", message: "Name of the new method:", defaultValue: ExtractMethod.defaultName(forLanguage: document.language.id),
                                        confirm: "Extract")?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            switch ExtractMethod.extract(textView.string, selection: selection, languageId: document.language.id, name: name) {
            case .success(let result):
                let all = NSRange(location: 0, length: (textView.string as NSString).length)
                guard textView.shouldChangeText(in: all, replacementString: result.text) else { return }
                textView.textStorage?.replaceCharacters(in: all, with: result.text)
                textView.didChangeText()
                textView.setSelectedRange(result.nameRange)
                textView.scrollRangeToVisible(result.nameRange)
                onStatus?("Extracted method “\(name)”")
            case .failure(let error):
                Prompt.show("Couldn't extract a method", message: error.localizedDescription, style: .informational)
            }
        }
        guard let session = document.session else { return builtIn() }
        session.codeActions(range: selection, diagnostics: []) { [weak self] actions in
            let extract = actions.first { $0.kind.hasPrefix("refactor.extract") && ($0.title.lowercased().contains("method") || $0.title.lowercased().contains("function")) }
            guard let extract else { return builtIn() }
            session.perform(extract) { self?.apply($0, summary: "Extracted:") }
        }
    }

    static func apply(_ edits: [(range: [String: Any], text: String)], to text: String) -> String {
        let lines = TextLines(text)
        let ns = NSMutableString(string: text)
        for (start, end, newText) in edits.compactMap({ resolve($0, lines) }).sorted(by: { $0.0 > $1.0 }) {
            ns.replaceCharacters(in: NSRange(location: start, length: end - start), with: newText)
        }
        return ns as String
    }

    static func resolve(_ edit: (range: [String: Any], text: String), _ lines: TextLines) -> (Int, Int, String)? {
        guard let start = edit.range["start"] as? [String: Any], let end = edit.range["end"] as? [String: Any],
              let sl = start["line"] as? Int, let sc = start["character"] as? Int,
              let el = end["line"] as? Int, let ec = end["character"] as? Int else { return nil }
        return (lines.offset(line: sl, character: sc), lines.offset(line: el, character: ec), edit.text)
    }

    private func wordRange(in ns: NSString, at index: Int) -> NSRange? {
        var start = index, end = index
        func isWord(_ i: Int) -> Bool {
            guard i >= 0, i < ns.length, let scalar = UnicodeScalar(ns.character(at: i)) else { return false }
            return Self.identifierCharacters.contains(scalar)
        }
        while isWord(start - 1) { start -= 1 }
        while isWord(end) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// The IntelliSense list that appears under the cursor, with the selected item explained beside it.
final class CompletionPopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let table = NSTableView()
    private var items: [LanguageSession.CompletionItem] = []
    private var shown: [LanguageSession.CompletionItem] = []
    private weak var textView: NSTextView?
    private var wordStart = 0
    private(set) var isAccepting = false
    /// The language of the list's file, for explaining keywords and built-in functions.
    var languageId = ""
    /// The server to ask for an item's documentation (completionItem/resolve).
    weak var session: LanguageSession?
    var history: CompletionHistory?
    /// Called after an item is inserted.
    var onAccepted: ((LanguageSession.CompletionItem, NSTextView) -> Void)?
    private let detailPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 100),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let detailText = NSTextField(wrappingLabelWithString: "")
    /// Documentation the server sent when asked, by item.
    private var resolved: [String: (documentation: String?, detail: String?)] = [:]

    var isVisible: Bool { panel.isVisible }

    override init() {
        super.init()
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item")))
        table.headerView = nil
        table.rowHeight = 20
        table.intercellSpacing = .zero
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(accept)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        panel.contentView = Self.frame(scroll, margins: NSSize(width: 1, height: 1))
        for window in [panel, detailPanel] {
            window.hasShadow = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .popUpMenu
        }
        detailText.isSelectable = false
        detailPanel.contentView = Self.frame(detailText, margins: NSSize(width: 10, height: 8))
    }

    private static func frame(_ content: NSView, margins: NSSize) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.fillColor = Theme.sidebar
        box.borderColor = Theme.separator
        box.borderWidth = 1
        box.cornerRadius = 4
        box.contentViewMargins = margins
        box.contentView = content
        return box
    }

    func show(_ items: [LanguageSession.CompletionItem], in textView: NSTextView, wordStart: Int) {
        self.items = items
        self.textView = textView
        self.wordStart = wordStart
        resolved = [:]
        refilter()
    }

    private func recency(_ item: LanguageSession.CompletionItem) -> Int { history?.recency(of: item.label, languageId: languageId) ?? 0 }

    func refilter() {
        guard let textView else { return hide() }
        let cursor = textView.selectedRange().location
        guard cursor >= wordStart else { return hide() }
        let prefix = (textView.string as NSString).substring(with: NSRange(location: wordStart, length: cursor - wordStart))
        if prefix.isEmpty {
            // Names picked lately first, then the server's order.
            let ranked: [(item: LanguageSession.CompletionItem, recency: Int)] = items.map { ($0, recency($0)) }
            shown = ranked.sorted { a, b in a.recency != b.recency ? a.recency > b.recency : a.item.sortText < b.item.sortText }.map(\.item)
        } else {
            // The best kind of match first (exact, start, capitals: sb → StringBuilder…), then names picked lately.
            var ranked: [(item: LanguageSession.CompletionItem, score: Int, recency: Int)] = []
            for item in items {
                if let score = CompletionMatch.score(prefix, item.filterText) { ranked.append((item, score, recency(item))) }
            }
            ranked.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                if a.recency != b.recency { return a.recency > b.recency }
                return a.item.sortText < b.item.sortText
            }
            shown = ranked.map(\.item)
        }
        if shown.count > 300 { shown = Array(shown.prefix(300)) }
        // Nothing left, or the only match is exactly what's typed.
        guard !shown.isEmpty, !(shown.count == 1 && shown[0].text == prefix) else { return hide() }
        table.reloadData()
        table.selectRowIndexes([0], byExtendingSelection: false)
        table.scrollRowToVisible(0)
        position()
    }

    private func position() {
        guard let textView, let window = textView.window else { return }
        let caret = textView.firstRect(forCharacterRange: NSRange(location: wordStart, length: 0), actualRange: nil)
        let height = CGFloat(min(shown.count, 10)) * table.rowHeight + 4
        var frame = NSRect(x: caret.minX - 26, y: caret.minY - height - 2, width: 440, height: height)
        if let screen = window.screen?.visibleFrame, frame.minY < screen.minY {
            frame.origin.y = caret.maxY + 2   // no room below: open above the line
        }
        panel.setFrame(frame, display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        showDetail()
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        hideDetail()
    }

    private func hideDetail() {
        detailPanel.parent?.removeChildWindow(detailPanel)
        detailPanel.orderOut(nil)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if panel.isVisible { showDetail() }
    }

    /// The selected item's explanation (for scripts).
    var shownExplanation: String? { detailPanel.isVisible ? detailText.stringValue : nil }

    /// What to say about an item: its signature, then the server's documentation, what a keyword or built-in function means,
    /// or a snippet's text.
    private func describe(_ item: LanguageSession.CompletionItem) -> (title: String, body: String?) {
        let fetched = resolved[item.label + "\u{1}\(item.kind)"]
        let detail = fetched?.detail ?? item.detail
        let title = !detail.isEmpty && item.kind != 14 && detail != "Keyword" ? detail : item.label
        let body: String?
        if let documentation = fetched?.documentation ?? item.documentation, !documentation.isEmpty {
            body = documentation
        } else if item.kind == 14 || item.detail == "Keyword" {
            body = KeywordGuide.explain(item.label, languageId: languageId)
        } else if item.kind == 15, let snippet = item.snippet {
            body = "Snippet: press Tab to insert it, then Tab to move between the parts to fill in.\n\n" + SnippetTemplate.plainText(snippet)
        } else if [2, 3].contains(item.kind) {
            body = BuiltInFunctions.explain(languageId: languageId, name: item.label)
        } else {
            body = nil
        }
        return (title, body.map { $0.count > 900 ? String($0.prefix(900)) + "…" : $0 })
    }

    private func showDetail() {
        guard panel.isVisible, shown.indices.contains(table.selectedRow), let window = panel.parent else { return hideDetail() }
        let item = shown[table.selectedRow]
        let (title, body) = describe(item)
        // Ask the server once for documentation it left out of the list.
        let key = item.label + "\u{1}\(item.kind)"
        if body == nil, resolved[key] == nil, let session, item.raw != nil {
            resolved[key] = (nil, nil)
            session.resolve(item) { [weak self] documentation, detail in
                guard let self else { return }
                resolved[key] = (documentation, detail)
                if panel.isVisible, shown.indices.contains(table.selectedRow), shown[table.selectedRow].label == item.label { showDetail() }
            }
        }
        guard body != nil || title != item.label else { return hideDetail() }
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: NSColor.labelColor,
        ])
        if let body {
            text.append(NSAttributedString(string: "\n\n" + body, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]))
        }
        detailText.attributedStringValue = text
        detailText.preferredMaxLayoutWidth = 306
        // Measured from the text itself: the field's fitting size can come out a line short.
        let textHeight = ceil(text.boundingRect(with: NSSize(width: 306, height: 4000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        let height = min(textHeight + 24, 280)
        let list = panel.frame
        var frame = NSRect(x: list.maxX + 4, y: list.maxY - height, width: 330, height: height)
        if let screen = window.screen?.visibleFrame, frame.maxX > screen.maxX { frame.origin.x = list.minX - 4 - 330 }
        detailPanel.setFrame(frame, display: true)
        if detailPanel.parent == nil { window.addChildWindow(detailPanel, ordered: .above) }
        detailPanel.orderFront(nil)
    }

    func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): move(9)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): move(-9)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): accept()
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.complete(_:)): hide()
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            hide()
            return false
        default: return false
        }
        return true
    }

    private func move(_ delta: Int) {
        let row = min(max(table.selectedRow + delta, 0), shown.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func accept() {
        guard let textView, shown.indices.contains(table.selectedRow) else { return hide() }
        let item = shown[table.selectedRow]
        let cursor = textView.selectedRange().location
        let start = min(wordStart, cursor)
        hide()
        isAccepting = true
        if let body = item.snippet, let codeView = textView as? CodeTextView {
            codeView.setSelectedRange(NSRange(location: start, length: cursor - start))
            codeView.insertSnippet(ToolboxItem(item.label, "text.badge.plus", body))
        } else {
            textView.insertText(item.text, replacementRange: NSRange(location: start, length: cursor - start))
        }
        isAccepting = false
        onAccepted?(item, textView)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = shown[row]
        let (letter, color) = Self.badge(for: item.kind)
        let badge = NSTextField(labelWithString: letter)
        badge.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        badge.textColor = color
        badge.alignment = .center
        let label = NSTextField(labelWithString: item.label)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: item.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.alignment = .right
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [badge, label, NSView(), detail])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
        badge.widthAnchor.constraint(equalToConstant: 14).isActive = true
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return row
    }

    /// LSP CompletionItemKind → a letter and color, like Visual Studio's icons.
    private static func badge(for kind: Int) -> (String, NSColor) {
        switch kind {
        case 2, 3, 4: ("ƒ", .systemPurple)              // method, function, constructor
        case 5, 10: ("◆", .systemBlue)                   // field, property
        case 6, 12, 21: ("v", .systemBlue)               // variable, value, constant
        case 7, 22: ("C", .systemOrange)                 // class, struct
        case 8: ("I", .systemTeal)                       // interface
        case 9: ("{}", .systemGray)                      // module
        case 13, 20: ("E", .systemYellow)                // enum, enum member
        case 14: ("k", .systemPink)                      // keyword
        case 15: ("⋯", .systemGray)                      // snippet
        case 25: ("T", .systemTeal)                      // type parameter
        default: ("•", .secondaryLabelColor)
        }
    }
}

/// Parameter Info: the ways to call the function the caret is in, above the line, with the current argument in bold and what
/// the function and that parameter are for. ↑ and ↓ move between overloads.
final class ParameterInfoPopup {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 40),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let label = NSTextField(wrappingLabelWithString: "")
    private var signatures: [SignatureInfo] = []
    private var selected = 0
    private var argument = 0
    private var paren = -1
    private var anchor = 0
    private weak var textView: NSTextView?

    var isVisible: Bool { panel.isVisible }
    var overloadCount: Int { signatures.count }

    init() {
        let box = NSBox()
        box.boxType = .custom
        box.fillColor = Theme.sidebar
        box.borderColor = Theme.separator
        box.borderWidth = 1
        box.cornerRadius = 4
        box.contentViewMargins = NSSize(width: 8, height: 5)
        box.contentView = label
        label.isSelectable = false
        panel.contentView = box
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
    }

    /// Shows the signatures for the call whose name starts at `anchor`. The same call again keeps the overload the user chose.
    func show(_ signatures: [SignatureInfo], active: Int, argument: Int, at anchor: Int, paren: Int, in textView: NSTextView) {
        let sameCall = isVisible && paren == self.paren && signatures.count == self.signatures.count && textView === self.textView
        self.signatures = signatures
        self.argument = argument
        self.paren = paren
        self.anchor = anchor
        self.textView = textView
        selected = sameCall ? min(selected, signatures.count - 1) : min(max(active, 0), max(signatures.count - 1, 0))
        render()
    }

    func cycle(_ delta: Int) {
        guard signatures.count > 1 else { return }
        selected = (selected + delta + signatures.count) % signatures.count
        render()
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private var parameter: Int { signatures.indices.contains(selected) ? ParameterInfo.activeParameter(signatures[selected], argument: argument) : -1 }

    /// The signature with the current parameter in [brackets] (for scripts).
    var text: String {
        guard signatures.indices.contains(selected) else { return "" }
        let signature = signatures[selected]
        guard parameter >= 0, NSMaxRange(signature.parameters[parameter]) <= (signature.label as NSString).length else { return signature.label }
        let ns = signature.label as NSString
        let range = signature.parameters[parameter]
        return ns.substring(to: range.location) + "[" + ns.substring(with: range) + "]" + ns.substring(from: NSMaxRange(range))
    }

    private func render() {
        guard let textView, let window = textView.window, signatures.indices.contains(selected) else { return hide() }
        let signature = signatures[selected]
        let code = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let text = NSMutableAttributedString()
        if signatures.count > 1 {
            text.append(NSAttributedString(string: "▲▼ \(selected + 1) of \(signatures.count)   ",
                                           attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        let label = NSMutableAttributedString(string: signature.label, attributes: [.font: code, .foregroundColor: NSColor.labelColor])
        if parameter >= 0, NSMaxRange(signature.parameters[parameter]) <= label.length {
            label.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold), range: signature.parameters[parameter])
        }
        text.append(label)
        var notes: [String] = []
        if !signature.documentation.isEmpty { notes.append(signature.documentation.count > 500 ? String(signature.documentation.prefix(500)) + "…" : signature.documentation) }
        if parameter >= 0, signature.parameterDocs.indices.contains(parameter), !signature.parameterDocs[parameter].isEmpty {
            notes.append((signature.label as NSString).substring(with: signature.parameters[parameter]) + ": " + signature.parameterDocs[parameter])
        }
        if !notes.isEmpty {
            text.append(NSAttributedString(string: "\n" + notes.joined(separator: "\n"),
                                           attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        self.label.attributedStringValue = text
        self.label.preferredMaxLayoutWidth = 560
        let bounds = text.boundingRect(with: NSSize(width: 560, height: 4000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let width = min(ceil(bounds.width), 560) + 24
        let height = ceil(bounds.height) + 16
        // Above the line, like Visual Studio, so the completion list below stays clear.
        let caret = textView.firstRect(forCharacterRange: NSRange(location: min(anchor, (textView.string as NSString).length), length: 0), actualRange: nil)
        var frame = NSRect(x: caret.minX - 8, y: caret.maxY + 2, width: width, height: height)
        if let screen = window.screen?.visibleFrame {
            if frame.maxY > screen.maxY { frame.origin.y = caret.minY - height - 2 }
            if frame.maxX > screen.maxX { frame.origin.x = max(screen.maxX - width, screen.minX) }
        }
        panel.setFrame(frame, display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }
}
