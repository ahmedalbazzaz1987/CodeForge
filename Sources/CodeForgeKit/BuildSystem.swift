import Foundation

/// How to build (and where to find the program to debug) for a project or a single file.
public struct BuildPlan: Equatable, Sendable {
    public let name: String
    /// Builds with debug information. Runs in `folder`.
    public let build: String
    public let clean: String?
    /// The program to debug after building (absolute), when it can be known in advance.
    public let program: String?
    public let folder: String
    /// Runs the whole project (Start), when the project type has a standard way to do it.
    public let run: String?
    /// Languages that belong to the project: Start runs the project for these files, and the file itself otherwise.
    public let languages: [String]

    public init(name: String, build: String, clean: String? = nil, program: String? = nil, folder: String,
                run: String? = nil, languages: [String] = []) {
        self.name = name
        self.build = build
        self.clean = clean
        self.program = program
        self.folder = folder
        self.run = run
        self.languages = languages
    }
}

/// Visual Studio's solution configurations.
public enum BuildConfiguration: String, CaseIterable, Sendable {
    case debug = "Debug"
    case release = "Release"
}

public enum BuildSystem {
    /// The plan with its build and run commands switched to a configuration (Debug is the default everywhere).
    public static func plan(_ plan: BuildPlan, for configuration: BuildConfiguration) -> BuildPlan {
        guard configuration == .release else { return plan }
        func release(_ command: String?) -> String? {
            guard let command else { return nil }
            let rules: [(String, String)] = [
                ("dotnet build", "dotnet build -c Release"), ("dotnet run", "dotnet run -c Release"),
                ("swift build", "swift build -c release"), ("swift run", "swift run -c release"),
                ("cargo build", "cargo build --release"), ("cargo run", "cargo run --release"),
                ("cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug", "cmake -S . -B build -DCMAKE_BUILD_TYPE=Release"),
                ("xcodebuild -configuration Debug", "xcodebuild -configuration Release"),
            ]
            for (debug, optimized) in rules where command.hasPrefix(debug) {
                return optimized + command.dropFirst(debug.count)
            }
            return command
        }
        return BuildPlan(name: plan.name, build: release(plan.build) ?? plan.build, clean: plan.clean,
                         program: plan.program?.replacingOccurrences(of: "/.build/debug/", with: "/.build/release/")
                            .replacingOccurrences(of: "/target/debug/", with: "/target/release/"),
                         folder: plan.folder, run: release(plan.run), languages: plan.languages)
    }

    /// The command that runs a project's tests (Test ▸ Run All Tests), if the project type has one.
    public static func testCommand(in folder: URL) -> String? {
        let fm = FileManager.default
        let names = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        if names.contains(where: { $0.hasSuffix(".sln") || $0.hasSuffix(".slnx") || $0.hasSuffix(".csproj") || $0.hasSuffix(".vbproj") || $0.hasSuffix(".fsproj") }) {
            return "dotnet test"
        }
        if names.contains("Package.swift") { return "swift test" }
        if names.contains("Cargo.toml") { return "cargo test" }
        if names.contains("go.mod") { return "go test ./..." }
        if names.contains("package.json"),
           let manifest = try? String(contentsOf: folder.appendingPathComponent("package.json"), encoding: .utf8), manifest.contains("\"test\"") {
            return "npm test"
        }
        // Laravel runs PHPUnit through artisan; other PHP projects through Composer's phpunit.
        // --without-tty: Kryndev's Output isn't a terminal, and artisan's PHPUnit failed to start asking for one.
        if names.contains("artisan"), names.contains("composer.json") { return "php artisan test --without-tty" }
        if names.contains("phpunit.xml") || names.contains("phpunit.xml.dist") { return "vendor/bin/phpunit" }
        // Perl: test scripts (.t) in t/, run with prove; -l finds the project's own modules in lib/.
        if names.contains("t"), let tests = try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent("t").path),
           tests.contains(where: { $0.hasSuffix(".t") }) {
            return "prove -lv t"
        }
        let pythonTests = names.contains("tests") || names.contains("test") || names.contains("pytest.ini")
            || names.contains(where: { $0.hasPrefix("test_") && $0.hasSuffix(".py") })
        // pytest when it's installed, otherwise unittest. Not "pytest || unittest": failing tests would run twice.
        if pythonTests { return "if python3 -c 'import pytest' 2>/dev/null; then python3 -m pytest; else python3 -m unittest discover -v; fi" }
        if names.contains("Makefile"), let makefile = try? String(contentsOf: folder.appendingPathComponent("Makefile"), encoding: .utf8),
           makefile.range(of: #"(?m)^test:"#, options: .regularExpression) != nil {
            return "make test"
        }
        return nil
    }

    /// The address a web server says it listens on (ASP.NET's "Now listening on: http://…", Laravel's "Server running on
    /// [http://…]"), with a wildcard host made one a browser can open.
    public static func listeningAddress(_ output: String) -> String? {
        let patterns = [#"Now listening on: (https?://\S+)"#, #"Server running on \[(https?://[^\s\]]+)\]"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
                  let range = Range(match.range(at: 1), in: output) else { continue }
            return String(output[range]).replacingOccurrences(of: "[::]", with: "localhost").replacingOccurrences(of: "0.0.0.0", with: "localhost")
        }
        return nil
    }

    /// The program a Makefile builds by default: its first target, or the first prerequisite of `all`. Nil when that
    /// isn't a plain file name (a variable, a pattern, an object file or a phony target like `clean`).
    public static func makeProgram(_ makefile: String) -> String? {
        for line in makefile.components(separatedBy: "\n") {
            guard let first = line.first, ![" ", "\t", "#"].contains(first), let colon = line.firstIndex(of: ":") else { continue }
            let head = line[..<colon], rest = line[line.index(after: colon)...]
            // `NAME := value` and `NAME = a:b` are variables, not rules.
            if head.contains("=") || rest.hasPrefix("=") { continue }
            guard var name = head.split(separator: " ").first.map(String.init), !name.hasPrefix("."), !name.contains("%") else { continue }
            if name == "all" {
                guard let prerequisite = rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).first else { return nil }
                name = String(prerequisite)
            }
            let notAProgram = [".o", ".a", ".so", ".dylib"].contains(where: name.hasSuffix) || name.contains("$")
                || ["clean", "install", "test", "run", "check"].contains(name)
            return notAProgram ? nil : name
        }
        return nil
    }

    /// The .NET project file in a folder, or in the first subfolder that has one (a solution's project).
    public static func dotnetProject(in folder: URL) -> URL? {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        if let name = names.first(where: { [".csproj", ".vbproj", ".fsproj"].contains(where: $0.hasSuffix) }) { return folder.appendingPathComponent(name) }
        return firstProject(below: folder).map { URL(fileURLWithPath: $0, relativeTo: folder).standardizedFileURL }
    }

    /// The program a .NET build produced (bin/Debug/<framework>/<assembly>.dll), newest first, for the debugger.
    public static func dotnetAssembly(project: URL, configuration: BuildConfiguration = .debug) -> URL? {
        let text = (try? String(contentsOf: project, encoding: .utf8)) ?? ""
        let name = firstMatch(#"<AssemblyName>\s*([^<]+?)\s*</AssemblyName>"#, in: text) ?? project.deletingPathExtension().lastPathComponent
        let bin = project.deletingLastPathComponent().appendingPathComponent("bin").appendingPathComponent(configuration.rawValue)
        let frameworks = (try? FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)) ?? []
        return frameworks.map { $0.appendingPathComponent(name + ".dll") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .max { modified($0) < modified($1) }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func isTestProject(_ project: String) -> Bool {
        ["Microsoft.NET.Test.Sdk", "<IsTestProject>true", "MSTest.Sdk", "MSTest"].contains(where: project.contains)
    }

    /// The name of the class library in this folder, if the project there is one. A library can be built, but
    /// not started: without an <OutputType> of Exe, these SDKs build a library.
    public static func libraryProject(in folder: URL) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        guard let name = names.sorted().first(where: { [".csproj", ".vbproj", ".fsproj"].contains(where: $0.hasSuffix) }),
              let project = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) else { return nil }
        let plainSDK = project.contains("Sdk=\"Microsoft.NET.Sdk\"") || project.contains("Sdk=\"Microsoft.NET.Sdk.Razor\"")
        let makesProgram = project.contains("Exe</OutputType>") || project.contains("<UseMaui>true") || isTestProject(project)
        return plainSDK && !makesProgram ? (name as NSString).deletingPathExtension : nil
    }

    /// A .NET MAUI app runs on a Mac through Mac Catalyst, which the .NET debugger can't start the way it starts a program.
    public static func isMauiProject(in folder: URL) -> Bool {
        guard let project = dotnetProject(in: folder), let text = try? String(contentsOf: project, encoding: .utf8) else { return false }
        return text.contains("<UseMaui>true</UseMaui>")
    }

    /// Recognizes the project in a folder from the files at its top level.
    public static func detect(in folder: URL) -> BuildPlan? {
        let fm = FileManager.default
        let names = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        func read(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let path = folder.path

        let dotnetProject = names.sorted().first { [".csproj", ".vbproj", ".fsproj"].contains(where: $0.hasSuffix) }
        let solution = names.sorted().first { $0.hasSuffix(".sln") || $0.hasSuffix(".slnx") }
        if dotnetProject != nil || solution != nil {
            // `dotnet run` needs a project; with only a solution here, use the first project in a subfolder.
            var runTarget = ""
            if dotnetProject == nil, let project = firstProject(below: folder) { runTarget = " --project " + CommandTemplate.shellQuote(project) }
            let name = ((dotnetProject ?? solution)! as NSString).deletingPathExtension
            var run = "dotnet run" + runTarget
            // A test project has no program to run: `dotnet run` would do nothing and say nothing.
            if let project = dotnetProject, isTestProject(read(project)) { run = "dotnet test" }
            // .NET MAUI targets several platforms; on a Mac, Start runs the Mac Catalyst one. `dotnet build -t:Run` wouldn't
            // build first. .NET also refuses any Xcode but the one it was made for, even a newer one that works.
            var build = "dotnet build"
            if let project = dotnetProject, read(project).contains("<UseMaui>true</UseMaui>"),
               let catalyst = firstMatch(#"(net\d+\.\d+-maccatalyst)"#, in: read(project)) {
                run = "dotnet run -f \(catalyst) -p:ValidateXcodeVersion=false"
                // Building every platform would also need the Android SDK.
                build = "dotnet build -f \(catalyst) -p:ValidateXcodeVersion=false"
            }
            return BuildPlan(name: ".NET (\(name))", build: build, clean: "dotnet clean", folder: path,
                             run: run, languages: ["csharp", "vb", "fsharp", "razor", "html", "css", "javascript", "json"])
        }
        if names.contains("Package.swift") {
            let manifest = read("Package.swift")
            let product = firstMatch(#"\.executable(?:Target)?\(\s*name:\s*"([^"]+)""#, in: manifest)
                ?? firstMatch(#"Package\(\s*name:\s*"([^"]+)""#, in: manifest)
            return BuildPlan(name: "Swift package", build: "swift build", clean: "swift package clean",
                             program: product.map { path + "/.build/debug/" + $0 }, folder: path, run: "swift run", languages: ["swift"])
        }
        if names.contains("Cargo.toml") {
            let name = firstMatch(#"(?m)^\s*name\s*=\s*"([^"]+)""#, in: read("Cargo.toml"))
            return BuildPlan(name: "Cargo", build: "cargo build", clean: "cargo clean",
                             program: name.map { path + "/target/debug/" + $0 }, folder: path, run: "cargo run", languages: ["rust"])
        }
        if names.contains("go.mod") {
            return BuildPlan(name: "Go module", build: "go build -gcflags=all='-N -l' -ldflags=-compressdwarf=false -o .codeforge/debug-binary .",
                             clean: "go clean && rm -rf .codeforge", program: path + "/.codeforge/debug-binary", folder: path,
                             run: "go run .", languages: ["go"])
        }
        if names.contains("CMakeLists.txt") {
            return BuildPlan(name: "CMake", build: "cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug && cmake --build build",
                             clean: "rm -rf build", folder: path)
        }
        if names.contains(where: { $0.hasSuffix(".xcodeproj") }) {
            return BuildPlan(name: "Xcode project", build: "xcodebuild -configuration Debug build", clean: "xcodebuild clean", folder: path)
        }
        if names.contains("Makefile") || names.contains("makefile") {
            // Start runs the program the Makefile builds, as Visual Studio starts the project: the open file alone
            // wouldn't link when the program has more than one source file.
            let makefile = read(names.contains("Makefile") ? "Makefile" : "makefile")
            let program = makeProgram(makefile)
            let hasRunTarget = makefile.range(of: #"(?m)^run[ \t]*:"#, options: .regularExpression) != nil
            let run = hasRunTarget ? "make run" : program.map { "make && " + CommandTemplate.shellQuote("./" + $0) }
            return BuildPlan(name: "Make", build: "make", clean: "make clean",
                             program: program.map { folder.appendingPathComponent($0).path }, folder: path,
                             run: run, languages: ["c", "cpp", "objc", "makefile"])
        }
        // Laravel (it has a package.json too, for its front-end assets): Start serves the site, as Visual Studio runs a web project.
        if names.contains("artisan") && names.contains("composer.json") {
            return BuildPlan(name: "Laravel", build: "composer install", folder: path, run: "php artisan serve",
                             languages: ["php", "html", "css", "javascript"])
        }
        if names.contains("package.json") {
            let manifest = read("package.json")
            let hasBuild = manifest.contains("\"build\""), hasStart = manifest.contains("\"start\"")
            if hasBuild || hasStart {
                // Install first, like dotnet build restores: a project just cloned or unzipped has no node_modules yet.
                return BuildPlan(name: "npm", build: hasBuild ? "npm install && npm run build" : "npm install", folder: path,
                                 run: hasStart ? "npm start" : nil, languages: ["javascript", "typescript", "json", "html", "css"])
            }
        }
        if names.contains("tsconfig.json") {
            // `-p typescript`: without it, npx fetches the unrelated "tsc" package when TypeScript isn't installed here.
            return BuildPlan(name: "TypeScript", build: "npx --yes -p typescript tsc", folder: path)
        }
        return nil
    }

    /// Builds just one file (with debug information when it compiles to a program).
    public static func singleFile(_ file: URL, languageId: String, outputDirectory: URL) -> BuildPlan? {
        let templates: [String: String] = [
            "c": "clang -std=c17 -g -O0 -Wall {file} -o {out}",
            "cpp": "clang++ -std=c++20 -g -O0 -Wall {file} -o {out}",
            "objc": "clang -g -O0 -fobjc-arc -framework Foundation {file} -o {out}",
            "swift": "swiftc -g -Onone {file} -o {out}",
            "rust": "rustc -g {file} -o {out}",
            "go": "go build -gcflags=all='-N -l' -ldflags=-compressdwarf=false -o {out} {file}",
            "python": "python3 -m py_compile {file}",
            // Class files go to the build folder like other languages' output, not next to the source.
            "java": "javac -d {out} {file}",
            "typescript": "npx --yes -p typescript tsc --noEmit --skipLibCheck --target es2022 --module esnext --moduleResolution bundler {file}",
        ]
        guard let template = templates[languageId] else { return nil }
        let compiles = ["c", "cpp", "objc", "swift", "rust", "go"].contains(languageId)
        let program = outputDirectory.appendingPathComponent(file.deletingPathExtension().lastPathComponent).path
        return BuildPlan(name: file.lastPathComponent,
                         build: CommandTemplate.expand(template, file: file, outputDirectory: outputDirectory),
                         program: compiles ? program : nil, folder: file.deletingLastPathComponent().path)
    }

    private static func firstProject(below folder: URL) -> String? {
        let fm = FileManager.default
        for sub in ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where !sub.hasPrefix(".") {
            let files = (try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(sub).path)) ?? []
            if let project = files.sorted().first(where: { $0.hasSuffix(".csproj") || $0.hasSuffix(".vbproj") || $0.hasSuffix(".fsproj") }) {
                return sub + "/" + project
            }
        }
        return nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges > 1 else { return nil }
        return (text as NSString).substring(with: match.range(at: 1))
    }
}
