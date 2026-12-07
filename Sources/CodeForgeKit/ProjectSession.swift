import Foundation

/// What a project shows when it's opened: the tabs it had last time (kept by the app), or the first time, its main file,
/// as Visual Studio opens a solution's Program.cs.
public enum ProjectSession {
    /// The usual entry points, in order; the first that exists is the main file.
    static let entryPoints = [
        "Program.cs", "Program.vb", "Program.fs", "main.py", "app.py", "manage.py", "main.go", "src/main.rs", "main.rs",
        "main.swift", "src/index.ts", "src/index.js", "index.ts", "index.js", "main.js", "app.js", "server.js", "index.html",
        "index.php", "main.c", "main.cpp", "Main.java", "src/Main.java", "main.kt", "main.lua", "main.rb", "main.pl",
    ]

    /// The file to open when a project is opened for the first time: an entry point, else the first program file at the
    /// top of the folder (a script you can run, not a test), else the README. Nil for an empty folder.
    public static func mainFile(in folder: URL) -> URL? {
        let fm = FileManager.default
        for name in entryPoints where fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
            return folder.appendingPathComponent(name)
        }
        // A Swift package: Sources/<target>/main.swift.
        let sources = folder.appendingPathComponent("Sources")
        for target in ((try? fm.contentsOfDirectory(atPath: sources.path)) ?? []).sorted() {
            let main = sources.appendingPathComponent(target).appendingPathComponent("main.swift")
            if fm.fileExists(atPath: main.path) { return main }
        }
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        let program = names.first { name in
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: folder.appendingPathComponent(name).path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
            let lowered = name.lowercased()
            if lowered.hasPrefix("test") || lowered.contains("_test.") || lowered.contains(".test.") || lowered.hasSuffix(".t") { return false }
            let language = Languages.forFile(named: name)
            return language.runCommand != nil && language.id != "markdown"   // Markdown "runs" by opening in another app
        }
        if let program { return folder.appendingPathComponent(program) }
        if let readme = names.first(where: { $0.lowercased().hasPrefix("readme") }) { return folder.appendingPathComponent(readme) }
        return nil
    }
}
