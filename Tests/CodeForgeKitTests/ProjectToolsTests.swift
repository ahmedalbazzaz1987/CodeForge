import XCTest
@testable import CodeForgeKit

final class ProjectToolsTests: XCTestCase {
    func testReleaseConfiguration() {
        let swift = BuildPlan(name: "Swift package", build: "swift build", program: "/p/.build/debug/Tool", folder: "/p", run: "swift run")
        let release = BuildSystem.plan(swift, for: .release)
        XCTAssertEqual(release.build, "swift build -c release")
        XCTAssertEqual(release.run, "swift run -c release")
        XCTAssertEqual(release.program, "/p/.build/release/Tool")
        let dotnet = BuildPlan(name: ".NET", build: "dotnet build", folder: "/p", run: "dotnet run --project 'Web/Web.csproj'")
        XCTAssertEqual(BuildSystem.plan(dotnet, for: .release).run, "dotnet run -c Release --project 'Web/Web.csproj'")
        XCTAssertEqual(BuildSystem.plan(dotnet, for: .debug).build, "dotnet build")
    }

    func testTestCommands() throws {
        func folder(_ files: [String: String]) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for (name, text) in files { try text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            addTeardownBlock { try? FileManager.default.removeItem(at: url) }
            return url
        }
        XCTAssertEqual(BuildSystem.testCommand(in: try folder(["App.vbproj": ""])), "dotnet test")
        XCTAssertEqual(BuildSystem.testCommand(in: try folder(["Package.swift": ""])), "swift test")
        let python = try XCTUnwrap(BuildSystem.testCommand(in: try folder(["test_math.py": ""])))
        XCTAssertTrue(python.contains("python3 -m pytest") && python.contains("python3 -m unittest"))
        XCTAssertFalse(python.contains("||"), "failing tests would run a second time under unittest")
        XCTAssertEqual(BuildSystem.testCommand(in: try folder(["artisan": "", "composer.json": "{}", "phpunit.xml": ""])), "php artisan test --without-tty")
        XCTAssertEqual(BuildSystem.testCommand(in: try folder(["composer.json": "{}", "phpunit.xml.dist": ""])), "vendor/bin/phpunit")
        XCTAssertNil(BuildSystem.testCommand(in: try folder(["main.py": ""])))
    }

    func testItemTemplatesFollowTheTypedNameAndTheProject() {
        let vbClass = ItemTemplates.all.first { $0.group == "VB.NET" && $0.name == "Class" }!
        // "Shop.cs" typed with the VB class selected makes a C# class.
        let chosen = ItemTemplates.matching(vbClass, fileName: "Shop.cs")
        XCTAssertEqual(chosen.group, "C#")
        XCTAssertEqual(chosen.name, "Class")
        XCTAssertEqual(ItemTemplates.matching(vbClass, fileName: "Shop.vb").group, "VB.NET")
        XCTAssertEqual(ItemTemplates.matching(vbClass, fileName: "notes.md").name, "Markdown File")
        XCTAssertEqual(ItemTemplates.matching(vbClass, fileName: "data.xyz").group, "VB.NET")

        let groups = ItemTemplates.preferredGroups(projectFiles: ["Shop.csproj", "Program.cs"], openFileExtension: "cshtml")
        XCTAssertEqual(groups, ["ASP.NET", "C#"])
        XCTAssertEqual(ItemTemplates.ordered(firstGroups: groups).first?.name, "Razor Page")
        XCTAssertEqual(ItemTemplates.ordered(firstGroups: ["VB.NET"]).first?.group, "VB.NET")
        XCTAssertEqual(ItemTemplates.ordered(firstGroups: []).count, ItemTemplates.all.count)

        XCTAssertEqual(ItemTemplates.namespace(root: "Shop", relativeFolder: "Pages/Admin Area"), "Shop.Pages.AdminArea")
        XCTAssertEqual(ItemTemplates.namespace(root: "Shop", relativeFolder: ""), "Shop")
    }

    func testRazorPageComesWithItsPageModel() {
        let page = ItemTemplates.all.first { $0.name == "Razor Page" }!
        let files = ItemTemplates.files(of: page, fileName: "Product.cshtml", namespace: "Shop.Pages")
        XCTAssertEqual(files.map(\.name), ["Product.cshtml", "Product.cshtml.cs"])
        XCTAssertTrue(files[0].contents.hasPrefix("@page\n@model ProductModel"))
        XCTAssertTrue(files[1].contents.contains("namespace Shop.Pages;"))
        XCTAssertTrue(files[1].contents.contains("public class ProductModel : PageModel"))
        let partial = ItemTemplates.all.first { $0.name == "Razor View (partial)" }!
        XCTAssertEqual(ItemTemplates.files(of: partial, fileName: "_Card.cshtml", namespace: "Shop.Pages").count, 1)
    }

    func testItemTemplates() {
        let vbClass = ItemTemplates.all.first { $0.group == "VB.NET" && $0.name == "Class" }!
        XCTAssertEqual(ItemTemplates.fileName("Customer", for: vbClass), "Customer.vb")
        XCTAssertEqual(ItemTemplates.fileName("", for: vbClass), "Class1.vb")
        XCTAssertEqual(ItemTemplates.contents(of: vbClass, fileName: "Customer.vb", namespace: "Shop"), "Public Class Customer\n\nEnd Class\n")
        let csClass = ItemTemplates.all.first { $0.group == "C#" && $0.name == "Class" }!
        XCTAssertTrue(ItemTemplates.contents(of: csClass, fileName: "Order.cs", namespace: "Shop").hasPrefix("namespace Shop;"))
    }
}
