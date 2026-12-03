import Foundation

/// A new file from Project ▸ Add New Item…, like Visual Studio's item templates.
public struct ItemTemplate: Sendable {
    public let name: String
    public let group: String
    public let fileExtension: String
    public let defaultName: String
    /// File contents. `{{name}}` is the file name without its extension, `{{namespace}}` the namespace of its folder.
    public let contents: String
    /// A second file made next to it, like a Razor Page's .cshtml.cs: the suffix after the name, and its contents.
    public var companionSuffix: String? = nil
    public var companionContents: String = ""
}

public enum ItemTemplates {
    public static let all: [ItemTemplate] = [
        ItemTemplate(name: "Class", group: "C#", fileExtension: "cs", defaultName: "Class1",
                     contents: "namespace {{namespace}};\n\npublic class {{name}}\n{\n}\n"),
        ItemTemplate(name: "Interface", group: "C#", fileExtension: "cs", defaultName: "IInterface1",
                     contents: "namespace {{namespace}};\n\npublic interface {{name}}\n{\n}\n"),
        ItemTemplate(name: "Record", group: "C#", fileExtension: "cs", defaultName: "Record1",
                     contents: "namespace {{namespace}};\n\npublic record {{name}}();\n"),
        // Like Visual Studio: the page and its PageModel class in Page1.cshtml.cs.
        ItemTemplate(name: "Razor Page", group: "ASP.NET", fileExtension: "cshtml", defaultName: "Page1",
                     contents: "@page\n@model {{name}}Model\n@{\n    ViewData[\"Title\"] = \"{{name}}\";\n}\n\n<h1>{{name}}</h1>\n",
                     companionSuffix: ".cshtml.cs",
                     companionContents: "using Microsoft.AspNetCore.Mvc;\nusing Microsoft.AspNetCore.Mvc.RazorPages;\n\nnamespace {{namespace}};\n\npublic class {{name}}Model : PageModel\n{\n    public void OnGet()\n    {\n    }\n}\n"),
        ItemTemplate(name: "Razor View (partial)", group: "ASP.NET", fileExtension: "cshtml", defaultName: "_Partial1",
                     contents: "@* {{name}}: shown inside other pages with <partial name=\"{{name}}\" /> *@\n<div>\n</div>\n"),
        ItemTemplate(name: "Razor Component", group: "ASP.NET", fileExtension: "razor", defaultName: "Component1",
                     contents: "<h3>{{name}}</h3>\n\n@code {\n}\n"),
        ItemTemplate(name: "Class", group: "VB.NET", fileExtension: "vb", defaultName: "Class1",
                     contents: "Public Class {{name}}\n\nEnd Class\n"),
        ItemTemplate(name: "Module", group: "VB.NET", fileExtension: "vb", defaultName: "Module1",
                     contents: "Module {{name}}\n\nEnd Module\n"),
        ItemTemplate(name: "HTML Page", group: "Web", fileExtension: "html", defaultName: "page1",
                     contents: "<!doctype html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"utf-8\">\n  <title>{{name}}</title>\n</head>\n<body>\n\n</body>\n</html>\n"),
        ItemTemplate(name: "Style Sheet", group: "Web", fileExtension: "css", defaultName: "styles", contents: "body {\n}\n"),
        ItemTemplate(name: "JavaScript File", group: "Web", fileExtension: "js", defaultName: "script", contents: ""),
        ItemTemplate(name: "TypeScript File", group: "Web", fileExtension: "ts", defaultName: "module1", contents: "export {};\n"),
        ItemTemplate(name: "JSON File", group: "General", fileExtension: "json", defaultName: "settings", contents: "{\n}\n"),
        ItemTemplate(name: "Swift File", group: "Swift", fileExtension: "swift", defaultName: "File1", contents: "import Foundation\n"),
        ItemTemplate(name: "Python File", group: "Python", fileExtension: "py", defaultName: "module1", contents: ""),
        ItemTemplate(name: "C Source File", group: "C/C++", fileExtension: "c", defaultName: "source1", contents: "#include <stdio.h>\n"),
        ItemTemplate(name: "C++ Source File", group: "C/C++", fileExtension: "cpp", defaultName: "source1", contents: "#include <iostream>\n"),
        ItemTemplate(name: "Header File", group: "C/C++", fileExtension: "h", defaultName: "header1",
                     contents: "#pragma once\n"),
        ItemTemplate(name: "Text File", group: "General", fileExtension: "txt", defaultName: "TextFile1", contents: ""),
        ItemTemplate(name: "Markdown File", group: "General", fileExtension: "md", defaultName: "README", contents: "# {{name}}\n"),
    ]

    /// The file name with the template's extension added when the user didn't type one.
    public static func fileName(_ typed: String, for template: ItemTemplate) -> String {
        let name = typed.trimmingCharacters(in: .whitespaces)
        let base = name.isEmpty ? template.defaultName : name
        return (base as NSString).pathExtension.isEmpty ? base + "." + template.fileExtension : base
    }

    public static func contents(of template: ItemTemplate, fileName: String, namespace: String) -> String {
        fill(template.contents, fileName: fileName, namespace: namespace)
    }

    private static func fill(_ text: String, fileName: String, namespace: String) -> String {
        text.replacingOccurrences(of: "{{name}}", with: (fileName as NSString).deletingPathExtension)
            .replacingOccurrences(of: "{{namespace}}", with: namespace)
    }

    /// The files to write: the item, and its companion if the template has one.
    public static func files(of template: ItemTemplate, fileName: String, namespace: String) -> [(name: String, contents: String)] {
        var files = [(name: fileName, contents: contents(of: template, fileName: fileName, namespace: namespace))]
        if let suffix = template.companionSuffix {
            files.append((name: (fileName as NSString).deletingPathExtension + suffix,
                          contents: fill(template.companionContents, fileName: fileName, namespace: namespace)))
        }
        return files
    }

    /// The template that fits the name that was typed: "Shop.cs" with "Class (.vb)" selected is a C# class, not a VB one.
    /// The same template name in the typed extension first, then any template for that extension.
    public static func matching(_ template: ItemTemplate, fileName: String) -> ItemTemplate {
        let typed = (fileName as NSString).pathExtension.lowercased()
        guard !typed.isEmpty, typed != template.fileExtension else { return template }
        return all.first { $0.fileExtension == typed && $0.name == template.name }
            ?? all.first { $0.fileExtension == typed }
            ?? template
    }

    /// The templates with the given groups first (the project's language, then the open file's), the rest in order.
    public static func ordered(firstGroups: [String]) -> [ItemTemplate] {
        let rank = { (template: ItemTemplate) in firstGroups.firstIndex(of: template.group) ?? firstGroups.count }
        return all.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// The groups to list first for a project: its language from the project file, and ASP.NET for a web project.
    public static func preferredGroups(projectFiles: [String], openFileExtension: String?) -> [String] {
        var groups: [String] = []
        switch openFileExtension?.lowercased() {
        case "cshtml", "razor": groups.append("ASP.NET")
        case "vb": groups.append("VB.NET")
        case "cs": groups.append("C#")
        default: break
        }
        if projectFiles.contains(where: { $0.lowercased().hasSuffix(".vbproj") }) { groups.append("VB.NET") }
        if projectFiles.contains(where: { $0.lowercased().hasSuffix(".csproj") }) { groups += ["C#", "ASP.NET"] }
        var seen = Set<String>()
        return groups.filter { seen.insert($0).inserted }
    }

    /// The namespace for a new file, like Visual Studio: the project's root namespace plus its folders (Pages → Shop.Pages).
    public static func namespace(root: String, relativeFolder: String) -> String {
        let parts = relativeFolder.split(separator: "/").map { ProjectTemplates.identifier(for: String($0)) }
        return ([root] + parts).joined(separator: ".")
    }
}
