import XCTest
@testable import CodeForgeKit

final class ProjectSessionTests: XCTestCase {
    private func folder(_ files: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for file in files {
            let path = url.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "".write(to: path, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testMainFileForAProjectOpenedTheFirstTime() throws {
        func main(_ files: [String]) throws -> String? {
            let root = try folder(files)
            return ProjectSession.mainFile(in: root).map { String($0.path.dropFirst(root.path.count + 1)) }
        }
        XCTAssertEqual(try main(["App.csproj", "Program.cs", "Helpers.cs"]), "Program.cs")
        XCTAssertEqual(try main(["README.md", "requirements.txt", "app.py", "utils.py"]), "app.py")
        XCTAssertEqual(try main(["Cargo.toml", "src/main.rs", "src/lib.rs"]), "src/main.rs")
        XCTAssertEqual(try main(["Package.swift", "Sources/Tool/main.swift"]), "Sources/Tool/main.swift")
        XCTAssertEqual(try main(["style.css", "index.html"]), "index.html")
        // No usual entry point: the first script at the top, not a test, and not Markdown.
        XCTAssertEqual(try main(["CHANGES.md", "test_shapes.py", "shapes.py", "README.md"]), "shapes.py")
        XCTAssertEqual(try main(["broken.pl", "hello.pl", "lib/Shapes.pm", "t/basic.t"]), "broken.pl")
        // Nothing to run: the README; nothing at all: nothing.
        XCTAssertEqual(try main(["CHANGES.md", "README.md", "notes.txt"]), "README.md")
        XCTAssertNil(try main([]))
    }
}
