import XCTest
@testable import CodeForgeKit

final class PerlTests: XCTestCase {
    func testFilesAndScriptsArePerl() {
        for name in ["hello.pl", "Shapes.pm", "basic.t", "form.cgi", "cpanfile"] {
            XCTAssertEqual(Languages.forFile(named: name).id, "perl", name)
        }
        XCTAssertEqual(Languages.forFile(named: "tool", firstLine: "#!/usr/bin/env perl").id, "perl")
        XCTAssertEqual(Languages.forFile(named: "tool", firstLine: "#!/usr/bin/perl -w").id, "perl")
        XCTAssertEqual(Languages.language(id: "perl")?.runCommand, "perl {file}")
        XCTAssertEqual(ToolRequirement.displayName(for: "perl"), "Perl")
    }

    func testHighlighting() {
        let text = "my @list = (1, 2); print $#list; # last index\nmy %age = (ann => 3);"
        let tokens = Tokenizer(language: Languages.language(id: "perl")!).tokens(in: text)
        func kind(of word: String) -> TokenKind? {
            let range = (text as NSString).range(of: word)
            return tokens.first { NSIntersectionRange($0.range, range).length > 0 }?.kind
        }
        XCTAssertEqual(kind(of: "my"), .keyword)
        XCTAssertEqual(kind(of: "@list"), .attribute)
        XCTAssertEqual(kind(of: "$#list"), .attribute, "$#list is a variable, not the start of a comment")
        XCTAssertEqual(kind(of: "# last index"), .comment)
        XCTAssertEqual(kind(of: "%age"), .attribute)
    }

    func testSubsAndPackagesInClassView() {
        let code = """
            use strict;
            use warnings;

            sub area {
                my ($r) = @_;
                return 3.14 * $r * $r;
            }

            package Shape;

            sub new {
                my ($class) = @_;
                return bless {}, $class;
            }

            sub describe { return "shape" }

            package Circle {
                sub radius { 1 }
            }
            1;
            """
        let symbols = SymbolParser.symbols(in: code, languageId: "perl")
        XCTAssertTrue(SymbolParser.supports(languageId: "perl"))
        XCTAssertEqual(symbols.first { $0.name == "area" }?.kind, .function)
        XCTAssertNil(symbols.first { $0.name == "area" }?.container)
        XCTAssertEqual(symbols.first { $0.name == "Shape" }?.kind, .class)
        XCTAssertEqual(symbols.first { $0.name == "new" }?.kind, .constructor)
        XCTAssertEqual(symbols.first { $0.name == "describe" }?.container, "Shape")
        XCTAssertEqual(symbols.first { $0.name == "Circle" }?.kind, .class)
        XCTAssertEqual(symbols.first { $0.name == "radius" }?.container, "Circle")
        XCTAssertFalse(symbols.contains { $0.name == "strict" || $0.name == "warnings" }, "use lines aren't fields")
    }

    func testErrorsAndFailedTests() {
        let output = """
            syntax error at hello.pl line 3, near "print"
            Execution of hello.pl aborted due to compilation errors.
            Died at /p/run.pl line 7.
            Use of uninitialized value $x in addition (+) at /p/run.pl line 4.
            not ok 2 - adds two numbers
            #   Failed test 'adds two numbers'
            #   at t/basic.t line 5.
            #          got: '5'
            #     expected: '4'
            #   Failed test at t/basic.t line 9.
            """
        XCTAssertEqual(DiagnosticParser.parse(output), [
            Diagnostic(severity: .error, message: "syntax error, near \"print\"", file: "hello.pl", line: 3),
            Diagnostic(severity: .error, message: "Died", file: "/p/run.pl", line: 7),
            Diagnostic(severity: .warning, message: "Use of uninitialized value $x in addition (+)", file: "/p/run.pl", line: 4),
            Diagnostic(severity: .error, message: "Test failed: adds two numbers", file: "t/basic.t", line: 5),
            Diagnostic(severity: .error, message: "Test failed", file: "t/basic.t", line: 9),
        ])
    }

    func testRunAllTestsUsesProve() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("t"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(BuildSystem.testCommand(in: url), "an empty t folder isn't a test suite")
        try "use Test::More;\nok(1);\ndone_testing;\n".write(to: url.appendingPathComponent("t/basic.t"), atomically: true, encoding: .utf8)
        XCTAssertEqual(BuildSystem.testCommand(in: url), "prove -lv t")
    }

    func testSnippetsToolboxAndLanguageServer() {
        // Perl variables stay as they are: only $0 and ${1:…} are fields.
        let open = BuiltInSnippets.all.first { $0.languageId == "perl" && $0.shortcut == "open" }!
        let expanded = SnippetTemplate.expand(open.body).text
        XCTAssertTrue(expanded.contains("open(my $fh, '<', 'file.txt')"), expanded)
        XCTAssertTrue(expanded.contains("chomp $line;"), expanded)
        let sub = SnippetTemplate.expand(BuiltInSnippets.all.first { $0.languageId == "perl" && $0.shortcut == "sub" }!.body).text
        XCTAssertEqual(sub, "sub name {\n    my ($arg) = @_;\n    \n}")
        XCTAssertEqual(ToolboxCatalog.groups(forLanguage: "perl").map(\.name), ["Perl Snippets"])
        let foreach = ToolboxCatalog.groups(forLanguage: "perl")[0].items.first { $0.name == "foreach" }!
        XCTAssertEqual(foreach.expanded(indent: "").text, "foreach my $item (@items) {\n    \n}")
        XCTAssertEqual(LanguageServerSpecs.spec(forLanguage: "perl")?.npmPackages, ["perlnavigator-server"])
    }

    func testGoToDefinitionFromTheIndex() {
        // Perl Navigator finds nothing for subs in another file; Kryndev's own index (Class View's) does.
        let module = URL(fileURLWithPath: "/p/lib/Shapes.pm")
        let symbols = SymbolParser.symbols(in: "package Shapes;\n\nsub new { return bless {}, shift }\n\nsub circle_area {\n    return 1;\n}\n\nsub describe { 'shape' }\n1;\n",
                                           languageId: "perl", url: module)
        let script = "use Shapes;\nmy $a = Shapes::circle_area(2);\nmy $s = Shapes->new;\nprint $s->describe;\n"
        func definition(of word: String) -> (url: URL?, line: Int)? {
            BasicIntelliSense.definition(at: (script as NSString).range(of: word).location + 1, text: script, languageId: "perl", symbols: symbols)
        }
        XCTAssertEqual(definition(of: "circle_area")?.url, module)
        XCTAssertEqual(definition(of: "circle_area")?.line, 5)
        XCTAssertEqual(definition(of: "describe")?.line, 9)
    }
}
