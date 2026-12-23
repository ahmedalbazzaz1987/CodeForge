import XCTest
@testable import CodeForgeKit

final class BuildSystemTests: XCTestCase {
    private func folder(_ files: [String: String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testSwiftPackageFindsExecutable() throws {
        let f = try folder(["Package.swift": #"let package = Package(name: "Pkg", targets: [.executableTarget(name: "Tool")])"#])
        let plan = BuildSystem.detect(in: f)
        XCTAssertEqual(plan?.build, "swift build")
        XCTAssertEqual(plan?.program, f.path + "/.build/debug/Tool")
    }

    func testCargoAndMakeAndNone() throws {
        let cargo = try folder(["Cargo.toml": "[package]\nname = \"demo\"\nversion = \"0.1.0\"\n"])
        XCTAssertEqual(BuildSystem.detect(in: cargo)?.program, cargo.path + "/target/debug/demo")
        XCTAssertEqual(BuildSystem.detect(in: try folder(["Makefile": "all:\n"]))?.build, "make")
        XCTAssertNil(BuildSystem.detect(in: try folder(["main.py": ""])))
        XCTAssertEqual(BuildSystem.detect(in: try folder(["package.json": #"{"scripts": {"start": "node ."}}"#]))?.run, "npm start")
        XCTAssertNil(BuildSystem.detect(in: try folder(["package.json": #"{"name": "x"}"#])))
    }

    /// Start on a C program with several source files runs what make builds; compiling only main.c can't link.
    func testMakeStartsTheProgramTheMakefileBuilds() throws {
        let f = try folder(["Makefile": "CFLAGS = -g\ninventory: main.o inventory.o\n\t$(CC) $^ -o $@\n%.o: %.c\n\t$(CC) -c $<\nclean:\n\trm -f inventory *.o\n"])
        let plan = BuildSystem.detect(in: f)
        XCTAssertEqual(plan?.run, "make && './inventory'")
        XCTAssertEqual(plan?.program, f.path + "/inventory")
        XCTAssertEqual(plan?.languages.contains("c"), true)
        XCTAssertEqual(BuildSystem.makeProgram("CC := clang\n.PHONY: all\nall: bin/app tools\n"), "bin/app")
        XCTAssertEqual(BuildSystem.makeProgram("%.o: %.c\n\tcc -c $<\napp: a.o\n"), "app")
        XCTAssertNil(BuildSystem.makeProgram("all:\n"))
        XCTAssertNil(BuildSystem.makeProgram("$(TARGET): main.o\n"))
        XCTAssertNil(BuildSystem.makeProgram("clean:\n\trm -f *.o\n"))
        XCTAssertEqual(BuildSystem.detect(in: try folder(["Makefile": "app: main.c\nrun: app\n\t./app --demo\n"]))?.run, "make run")
    }

    /// A file changed outside the editor reloads in a tab with no edits; with edits, the user is asked.
    func testExternalChangesReloadOrAsk() {
        XCTAssertEqual(ExternalChange.action(diskText: "a", savedText: "a", editorText: "a b"), .none)
        XCTAssertEqual(ExternalChange.action(diskText: "new", savedText: "old", editorText: "old"), .reload)
        XCTAssertEqual(ExternalChange.action(diskText: "mine", savedText: "old", editorText: "mine"), .adopt)
        XCTAssertEqual(ExternalChange.action(diskText: "theirs", savedText: "old", editorText: "mine"), .ask)
    }

    func testJavaClassFilesStayOutOfTheSourceFolder() {
        let plan = BuildSystem.singleFile(URL(fileURLWithPath: "/p/Main.java"), languageId: "java", outputDirectory: URL(fileURLWithPath: "/out"))
        XCTAssertEqual(plan?.build, "javac -d '/out/Main' '/p/Main.java'")
    }

    /// Start in a Laravel project serves the site and opens it, instead of running a routes file with php.
    func testLaravelServesTheSite() throws {
        let f = try folder(["artisan": "", "composer.json": "{}", "package.json": #"{"scripts": {"build": "vite build"}}"#])
        XCTAssertEqual(BuildSystem.detect(in: f)?.run, "php artisan serve")
        XCTAssertEqual(BuildSystem.detect(in: f)?.build, "composer install")
        XCTAssertEqual(BuildSystem.listeningAddress("   INFO  Server running on [http://127.0.0.1:8000]."), "http://127.0.0.1:8000")
        XCTAssertEqual(BuildSystem.listeningAddress("Now listening on: http://[::]:5080"), "http://localhost:5080")
        XCTAssertNil(BuildSystem.listeningAddress("Building..."))
    }

    func testSingleFileC() {
        let plan = BuildSystem.singleFile(URL(fileURLWithPath: "/p/main.c"), languageId: "c", outputDirectory: URL(fileURLWithPath: "/out"))
        XCTAssertEqual(plan?.build, "clang -std=c17 -g -O0 -Wall '/p/main.c' -o '/out/main'")
        XCTAssertEqual(plan?.program, "/out/main")
        XCTAssertNil(BuildSystem.singleFile(URL(fileURLWithPath: "/p/a.py"), languageId: "python", outputDirectory: URL(fileURLWithPath: "/o"))?.program)
        XCTAssertNil(BuildSystem.singleFile(URL(fileURLWithPath: "/p/a.md"), languageId: "markdown", outputDirectory: URL(fileURLWithPath: "/o")))
    }
}

final class DotNetTests: XCTestCase {
    func testDotNetProjectDetection() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Web"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "".write(to: folder.appendingPathComponent("Shop.sln"), atomically: true, encoding: .utf8)
        try "<Project/>".write(to: folder.appendingPathComponent("Web/Web.csproj"), atomically: true, encoding: .utf8)
        let plan = BuildSystem.detect(in: folder)
        XCTAssertEqual(plan?.name, ".NET (Shop)")
        XCTAssertEqual(plan?.build, "dotnet build")
        XCTAssertEqual(plan?.run, "dotnet run --project 'Web/Web.csproj'")
        XCTAssertTrue(plan?.languages.contains("vb") ?? false)
    }

    func testMSBuildErrorsAndVB() {
        let output = "/p/Program.vb(5,27): error BC30451: 'x' is not declared. [/p/HelloVB.vbproj]\n"
        XCTAssertEqual(DiagnosticParser.parse(output),
                       [Diagnostic(severity: .error, message: "'x' is not declared.", file: "/p/Program.vb", line: 5, column: 27)])
        let vb = Tokenizer(language: Languages.forFile(named: "Program.vb"))
        let tokens = vb.tokens(in: "Dim name As String = \"Hi\" ' greet")
        XCTAssertTrue(tokens.contains(Token(range: NSRange(location: 0, length: 3), kind: .keyword)))
        XCTAssertTrue(tokens.contains { $0.kind == .comment })
        XCTAssertEqual(Languages.forFile(named: "Index.cshtml").id, "razor")
        XCTAssertEqual(Languages.forFile(named: "App.vbproj").id, "html")
    }

    /// PowerShell scripts, as in the Windows version (QA campaign parity check): colored and run with pwsh.
    func testPowerShell() {
        let language = Languages.forFile(named: "inventory.ps1")
        XCTAssertEqual(language.id, "powershell")
        XCTAssertEqual(language.runCommand, "pwsh -NoProfile -File {file}")
        let source = "Function Get-Asset { param($Name) # find it\n  Write-Output $Name }"
        let tokens = Tokenizer(language: language).tokens(in: source)
        let ns = source as NSString
        func kind(of text: String) -> TokenKind? { tokens.first { ns.substring(with: $0.range) == text }?.kind }
        XCTAssertEqual(kind(of: "Function"), .keyword, "keywords ignore case")
        XCTAssertEqual(kind(of: "$Name"), .attribute)
        XCTAssertEqual(kind(of: "Write-Output"), .function)
        XCTAssertEqual(kind(of: "# find it"), .comment)
    }

    /// QA campaign (Windows): New Project ▸ .NET MAUI App failed with exit code 103 and no reason when the workload was missing.
    func testExplainsAMissingMauiWorkload() {
        let maui = ProjectTemplates.dotnet.first { $0.id == "maui" }!
        let output = "No templates or subcommands found matching: 'maui'.\nDid you mean one of the following templates?\n"
        XCTAssertTrue(ProjectTemplates.creationFailureHint(for: maui, output: output)?.contains("dotnet workload install maui") ?? false)
        XCTAssertNil(ProjectTemplates.creationFailureHint(for: maui, output: "The template \"MAUI\" was created successfully."))
    }

    /// QA campaign (Windows): Avalonia's templates made a .NET 11 project that the .NET 10 SDK couldn't build (NETSDK1045).
    func testSetsANewProjectToTheInstalledSdk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("App.csproj"), desktop = folder.appendingPathComponent("Desktop/Desktop.csproj")
        try "<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework></PropertyGroup></Project>".write(to: app, atomically: true, encoding: .utf8)
        try "<TargetFrameworks>net11.0-maccatalyst;net10.0-maccatalyst;net8.0</TargetFrameworks>".write(to: desktop, atomically: true, encoding: .utf8)
        XCTAssertEqual(ProjectTemplates.matchInstalledSdk(in: folder, sdkMajor: ProjectTemplates.sdkMajor("10.0.405\n")).count, 2)
        XCTAssertTrue(try String(contentsOf: app, encoding: .utf8).contains("<TargetFramework>net10.0</TargetFramework>"))
        XCTAssertEqual(try String(contentsOf: desktop, encoding: .utf8), "<TargetFrameworks>net10.0-maccatalyst;net8.0</TargetFrameworks>")
        XCTAssertTrue(ProjectTemplates.matchInstalledSdk(in: folder, sdkMajor: 0).isEmpty)
        XCTAssertEqual(ProjectTemplates.sdkMajor("\nWelcome to .NET 10.0!\n---------------------\nSDK Version: 10.0.405\n\n10.0.405\n"), 10)
    }

    func testDotNetTemplateCommand() {
        let template = ProjectTemplates.dotnet.first { $0.id == "vb-console" }!
        XCTAssertEqual(ProjectTemplates.creationCommand(for: template, named: "My Tool"), "dotnet new console -lang VB -o 'My Tool' -n MyTool")
        XCTAssertNil(ProjectTemplates.creationCommand(for: ProjectTemplates.general[0], named: "x"))
    }
}
