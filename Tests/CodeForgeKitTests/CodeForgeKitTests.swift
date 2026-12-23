import XCTest
@testable import CodeForgeKit

final class CodeForgeKitTests: XCTestCase {
    func testLanguageDetection() {
        XCTAssertEqual(Languages.forFile(named: "main.swift").id, "swift")
        XCTAssertEqual(Languages.forFile(named: "App.TSX").id, "typescript")
        XCTAssertEqual(Languages.forFile(named: "Makefile").id, "makefile")
        XCTAssertEqual(Languages.forFile(named: "deploy", firstLine: "#!/usr/bin/env python3").id, "python")
        XCTAssertEqual(Languages.forFile(named: "notes").id, "text")
    }

    func testEveryLanguageCompiles() {
        // An invalid combined pattern would silently disable highlighting, so check each one builds.
        for language in Languages.all {
            XCTAssertNotNil(Tokenizer(language: language).main, "pattern for \(language.id) did not compile")
        }
    }

    func testCommentInsideStringStaysString() {
        let swift = Tokenizer(language: Languages.language(id: "swift")!)
        let tokens = swift.tokens(in: #"let url = "http://x" // note"#)
        XCTAssertEqual(tokens.first { $0.kind == .keyword }?.range, NSRange(location: 0, length: 3))
        XCTAssertEqual(tokens.first { $0.kind == .string }?.range, NSRange(location: 10, length: 10))
        XCTAssertEqual(tokens.first { $0.kind == .comment }?.range, NSRange(location: 21, length: 7))
    }

    func testFunctionsTypesAndNumbers() {
        let python = Tokenizer(language: Languages.language(id: "python")!)
        let tokens = python.tokens(in: "def greet(Name, n=0x1F):\n    print(n)")
        XCTAssertTrue(tokens.contains(Token(range: NSRange(location: 4, length: 5), kind: .function)))
        XCTAssertTrue(tokens.contains(Token(range: NSRange(location: 10, length: 4), kind: .type)))
        XCTAssertTrue(tokens.contains(Token(range: NSRange(location: 18, length: 4), kind: .number)))
    }

    func testCommandTemplateQuotesPaths() {
        let file = URL(fileURLWithPath: "/tmp/it's here/hello.c")
        let command = CommandTemplate.expand("clang {file} -o {out} && {out}", file: file, outputDirectory: URL(fileURLWithPath: "/tmp/out"))
        XCTAssertEqual(command, #"clang '/tmp/it'\''s here/hello.c' -o '/tmp/out/hello' && '/tmp/out/hello'"#)
    }

    func testVersionOrdering() {
        XCTAssertLessThan(Version("0.9.2")!, Version("v0.10.0")!)
        XCTAssertEqual(Version("1.2")!, Version("1.2.0")!)
        XCTAssertGreaterThan(Version("2.0.0-beta")!, Version("1.9.9")!)
        XCTAssertNil(Version("latest"))
    }

    func testFuzzyMatchPrefersFileNames() {
        XCTAssertNil(FuzzyMatch.score("xyz", "Sources/main.swift"))
        let name = FuzzyMatch.score("main", "Sources/main.swift")!
        let scattered = FuzzyMatch.score("main", "Sources/MyApp/Info.plist.n")
        XCTAssertGreaterThan(name, scattered ?? Int.min)
    }
}

final class DiagnosticsAndTemplatesTests: XCTestCase {
    func testCompilerErrors() {
        let output = """
            main.c:5:9: error: use of undeclared identifier 'x'
            /tmp/a.swift:3:1: warning: variable 'y' was never used
            main.c:5:9: note: previous definition is here
            ./main.go:7:2: undefined: fmt.Printn
            Total: 55
            """
        let diagnostics = DiagnosticParser.parse(output)
        XCTAssertEqual(diagnostics, [
            Diagnostic(severity: .error, message: "use of undeclared identifier 'x'", file: "main.c", line: 5, column: 9),
            Diagnostic(severity: .warning, message: "variable 'y' was never used", file: "/tmp/a.swift", line: 3, column: 1),
            Diagnostic(severity: .error, message: "undefined: fmt.Printn", file: "./main.go", line: 7, column: 2),
        ])
    }

    func testPythonTraceback() {
        let output = """
            Traceback (most recent call last):
              File "/p/main.py", line 9, in <module>
                main()
              File "/p/main.py", line 4, in main
                print(nmae)
            NameError: name 'nmae' is not defined
            """
        XCTAssertEqual(DiagnosticParser.parse(output),
                       [Diagnostic(severity: .error, message: "NameError: name 'nmae' is not defined", file: "/p/main.py", line: 4)])
    }

    func testRustNodeAndTypeScript() {
        let rust = "error[E0425]: cannot find value `x` in this scope\n --> src/main.rs:2:20\n"
        XCTAssertEqual(DiagnosticParser.parse(rust).first?.file, "src/main.rs")
        let node = "/p/app.js:2\nconsole.log(y)\n        ^\n\nReferenceError: y is not defined\n    at Object.<anonymous> (/p/app.js:2:13)\n"
        XCTAssertEqual(DiagnosticParser.parse(node), [Diagnostic(severity: .error, message: "ReferenceError: y is not defined", file: "/p/app.js", line: 2)])
        let ts = "index.ts(3,7): error TS2322: Type 'string' is not assignable to type 'number'.\n"
        XCTAssertEqual(DiagnosticParser.parse(ts).first?.column, 7)
    }

    /// Output copied from the QA campaign's L1 runs (PHP, Lua, sqlite3 and F# errors used to leave the Error List empty or cut short).
    func testPhpLuaSqliteAndFSharpErrors() {
        let php = """
            PHP Parse error:  syntax error, unexpected token ";" in /qa/php/report.php on line 2

            Parse error: syntax error, unexpected token ";" in /qa/php/report.php on line 2
            PHP Warning:  Undefined variable $total in /qa/php/report.php on line 7
            """
        XCTAssertEqual(DiagnosticParser.parse(php), [
            Diagnostic(severity: .error, message: "syntax error, unexpected token \";\"", file: "/qa/php/report.php", line: 2),
            Diagnostic(severity: .warning, message: "Undefined variable $total", file: "/qa/php/report.php", line: 7),
        ])
        let sqlite = "Parse error near line 3: near \"SELEC\": syntax error\n  SELEC 1;\n  ^--- error here\n"
        XCTAssertEqual(DiagnosticParser.parse(sqlite, file: "/qa/sql/report.sql"),
                       [Diagnostic(severity: .error, message: "near \"SELEC\": syntax error", file: "/qa/sql/report.sql", line: 3)])
        XCTAssertEqual(DiagnosticParser.parse(sqlite), [], "without the file that ran, there is nowhere to point")
        let fsharp = """
            /qa/fs/report.fsx(1,14): error FS0001: This expression was expected to have type
                'int'    
            but here has type
                'string'    

            [Finished with exit code 1 in 11.65s]
            """
        XCTAssertEqual(DiagnosticParser.parse(fsharp).map(\.message), ["This expression was expected to have type 'int' but here has type 'string'"])
        let lua = "lua: .../Campaign/fixtures/lua/basic-error/report.lua:2: unexpected symbol near <eof>\nlua: report.lua:5: attempt to call a nil value (global 'prnt')\n"
        XCTAssertEqual(DiagnosticParser.parse(lua, file: "/Users/me/Campaign/fixtures/lua/basic-error/report.lua"), [
            Diagnostic(severity: .error, message: "unexpected symbol near <eof>", file: "/Users/me/Campaign/fixtures/lua/basic-error/report.lua", line: 2),
            Diagnostic(severity: .error, message: "attempt to call a nil value (global 'prnt')", file: "report.lua", line: 5),
        ])
        let typescript = "index.ts(3,7): error TS2322: Type 'string' is not assignable to type 'number'.\nTotal: 5\n"
        XCTAssertEqual(DiagnosticParser.parse(typescript).first?.message, "Type 'string' is not assignable to type 'number'.", "only F# messages go on")
    }

    /// PowerShell errors, as the Windows version reads them (QA campaign): PowerShell 7 on a Mac, and Windows PowerShell.
    func testPowerShellErrors() {
        let seven = """
            ParserError: /qa/report.ps1:1
            Line |
               1 |  if ( {
                 |        ~
                 | Missing closing '}' in statement block or type definition.

            Get-Item: /qa/report.ps1:3
            Line |
               3 |  Get-Item /nope
                 |  ~~~~~~~~~~~~~~
                 | Cannot find path '/nope' because it does not exist.
            """
        XCTAssertEqual(DiagnosticParser.parse(seven), [
            Diagnostic(severity: .error, message: "Missing closing '}' in statement block or type definition.", file: "/qa/report.ps1", line: 1),
            Diagnostic(severity: .error, message: "Cannot find path '/nope' because it does not exist.", file: "/qa/report.ps1", line: 3),
        ])
        let windows = """
            At C:\\qa\\report.ps1:1 char:6
            + if ( {
            +      ~
            Missing closing '}' in statement block or type definition.
                + CategoryInfo          : ParserError: (:) [], ParentContainsErrorRecordException
            """
        XCTAssertEqual(DiagnosticParser.parse(windows),
                       [Diagnostic(severity: .error, message: "Missing closing '}' in statement block or type definition.", file: "C:\\qa\\report.ps1", line: 1, column: 6)])
    }

    /// bash's error format (a script run with bash, as the Windows version runs .sh files; zsh's `file:1:` is read already).
    func testBashErrors() {
        let output = "/qa/report.sh: line 1: syntax error near unexpected token `fi'\n/qa/report.sh: line 1: `fi'\n"
        XCTAssertEqual(DiagnosticParser.parse(output),
                       [Diagnostic(severity: .error, message: "syntax error near unexpected token `fi'", file: "/qa/report.sh", line: 1)])
    }

    func testTemplatesCreateFiles() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        for template in ProjectTemplates.general {
            let folder = try ProjectTemplates.create(template, named: "My App \(template.id)", in: parent)
            let main = folder.appendingPathComponent(ProjectTemplates.mainFile(of: template, named: "My App \(template.id)"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: main.path), template.id)
            XCTAssertFalse(try String(contentsOf: main, encoding: .utf8).contains("{{"), template.id)
        }
        XCTAssertEqual(ProjectTemplates.identifier(for: "2nd try!"), "App2ndtry")
    }
}
