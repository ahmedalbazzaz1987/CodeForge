# Changelog

## 0.14.18

- **The same version and features as the Windows version** (0.14.18 on both).
- **PowerShell scripts**, as in the Windows version: colors, and ⌘R runs them with PowerShell 7 (`brew install powershell`).
- The Error List reads **PHP, Lua, sqlite3, PowerShell and bash** errors (they used to leave it empty), and **F#
  messages that go on over several lines** aren't cut after the first one. Lua shortens long paths to `.../report.lua`:
  the Error List still opens the file.
- **New Project ▸ Avalonia makes a project that builds**: Avalonia's templates from NuGet target the newest .NET
  (.NET 11), which the .NET 10 SDK can't build ("NETSDK1045"). Kryndev sets a new project to the installed SDK's
  version and says so in the Output window.
- **New Project ▸ .NET MAUI App explains a missing workload** in plain words instead of only an exit code.
- These came from the QA campaign, which runs every language and template on both versions.

## 0.14.16

- **The new Kryndev identity, Kinetic K.** The app icon (Finder, the Dock, ⌘-Tab, About) and the Start Page's logo
  come from the Kryndev Brand Kit v1.0, used exactly as supplied: the Start Page shows the kit's mark and wordmark in
  their version for a dark or a light theme. The icon file is the kit's own (`branding/Kryndev.icns`); the app's ID,
  name and updates don't change.
- **Perl debugging follows perlbrew and plenv.** F5 uses the perl your shell finds (after `perlbrew switch`, the one you
  switched to), else Homebrew's, else the system's. To pin one, set its path in Tools ▸ Options ▸ Debugging ▸ Perl.
- The Perl debugger is the same as the Windows version's (it also understands Windows paths).

## 0.14.15

- Debugging Perl (F5): breakpoints, Step Over, Step Into, Step Out, Continue and Pause, the call stack, local variables
  (arrays, hashes and objects open to show what's in them) and evaluating expressions. It runs the script under
  `perl -d` with Kryndev's own debugger, which uses only modules that come with Perl: nothing to install. Steps stay in
  the project's files, not Perl's own modules; the program's output appears as it's printed, and what you type in the
  Output pane goes to the program.
- Opening a project brings back the tabs it had when you last worked on it, with the same one selected, as Visual Studio
  does. The first time, it opens the project's main file (Program.cs, main.py, index.html, a Swift package's
  main.swift…). Clicking the project marked "(open)" on the Start Page brings its tabs back too, if you had closed them.

## 0.14.14

- CodeLens no longer says "0 references" above every Perl sub: Perl Navigator can't find references, so Kryndev doesn't ask
  it. Find All References (⇧F12) in Perl searches the project's files for the name instead (as for languages without a
  language server), and the same goes for any server that can't find references.

## 0.14.13

- Go to Definition (F12) falls back to Kryndev's own index of the project (the one behind Class View) when the language
  server finds nothing. Perl Navigator doesn't find a sub defined in another file of the project (`Shapes::circle_area`
  in `lib/Shapes.pm`); it does now, and so does any other language whose server misses one.
- Language servers that ask which folder the project is (`workspace/workspaceFolders`) get the answer they got when
  starting, instead of none.

## 0.14.12

- Perl: syntax colors (variables such as `$name`, `@list`, `%hash` and `$#list`), Start (⌘R) runs `perl`, Perl errors
  and `die` messages go to the Error List at their line, and Run All Tests runs the `t/` folder with `prove`, listing
  failed tests. Subs and packages appear in Class View and the Navigation Bar, the Toolbox and Insert Snippet have Perl
  snippets, and IntelliSense comes from Perl Navigator, which Kryndev can install. Files: .pl, .pm, .t, .cgi and
  scripts starting with `#!/usr/bin/perl`.

## 0.14.11

- Open recent on the Start Page shows what happened: the project you pick is marked "(open)", with a line pointing to the
  Explorer. It opened before, but the page stayed the same, as if the click did nothing. One click opens it; a
  double-click no longer opens the project that moved under the mouse.
- Git runs with its own, empty input instead of Kryndev's, as on Windows (where it hung when Kryndev was started from a
  console).

## 0.14.10

- Edit ▸ Insert Snippet (⌃⌘X) lists the language's snippets at the caret, as in Visual Studio, instead of opening
  the Code Snippets Manager; pick one and Tab through its fields.
- CodeLens counts references at the symbol's name: Rust and Go showed "0 references" for used types and methods,
  sometimes on the attribute line above them. Kryndev now asks servers for hierarchical symbols.
- Run All Tests runs Laravel (`php artisan test --without-tty`, which failed without a terminal) and PHPUnit
  projects, and Python's tests run once: failing pytest tests ran again under unittest.
- Class View and Find in Files skip the `vendor` folder at a project's top (Composer, Go, Bundler); a deeper one,
  like Laravel's `resources/views/vendor`, is still searched.
- The Error List no longer keeps a closed project's problems that its language server reported late.
- The Explorer shows files that Pull, a branch switch or a terminal command added or removed, and the Git panel and
  status bar follow git commands typed in the terminal.
- The Terminal drops color codes (Laravel's output showed `[30;42;1m`) and asks tools not to send them.
- Navigate Backward returns to the column the caret was at.

## 0.14.9

- Extract Method passes variables used only inside interpolated strings (f"{radius}", $"{name}", `${count}`,
  "\(count)"), which it left out, so the new method failed with "name is not defined".
- Extract Method no longer takes the next line when the selection only reaches into its indentation (Home, then
  Shift+Down): selecting the lines before a `return` said the selection returned from the method.

## 0.14.8

- Git Changes after a merge conflict: conflicted files get their own Merge Changes section with a Mark Resolved (✓)
  button, instead of appearing under both Staged Changes and Changes with a "Commit Staged" button that Git refuses.
  Commit says to resolve the conflicts first.

## 0.14.7

- The Toolbox has items for PHP (with a Laravel tab: route, controller, model, migration column, Blade), SQL, F#,
  Objective-C, Kotlin, Ruby, Shell and Lua files, which had none.
- Add Connection no longer shows an empty band between its rows, and long hints wrap instead of running off the edge:
  the sheet has a fixed width its hint wraps at.

## 0.14.6

- The debugger's variables list isn't empty in top-level code any more (a Swift main.swift, a script): when a frame has
  no local variables, it shows the program's globals, as Xcode does.

## 0.14.5

- Running a query that returns fewer rows than the previous one no longer makes Kryndev quit (Query Results redrew the
  old rows against the new result).
- MySQL results show Arabic and emoji correctly: the client is told to use UTF-8 instead of following the locale, which
  is empty for an app and turned them into "????".
- Add Connection doesn't ask for a password again when Test Connection already succeeded without one.

## 0.14.4

- Kryndev no longer quits when it opens a project whose files have emoji or Windows line endings inside strings or
  comments (it crashed while indexing a Laravel project, on every launch after that).
- Laravel projects: Start serves the site with `php artisan serve` and opens it in the browser, and Build runs
  `composer install`. Before, Start ran the open PHP file on its own.

## 0.14.3

Fixes found by a full functional test of Kryndev:

- A tab follows its file when it changes outside Kryndev (a git checkout, a formatter, the terminal): it reloads when
  it has no unsaved edits, and Kryndev asks before replacing edits. Before, the next Save silently wrote the old text
  back over the change.
- Start in a C or C++ project with a Makefile runs the program make builds (or `make run`), and the debugger debugs it.
  Before, Start compiled only the open file, so a program with several source files failed to link.
- Build in an npm project runs npm install first, like dotnet build restores, so a project just cloned builds.
- TypeScript builds use the real TypeScript compiler: they fetched an unrelated npm package called "tsc" and failed.
- Java builds put their class files in the build folder instead of next to the source.

## 0.14.2

Fixes found by building a whole ASP.NET Core shopping site in Kryndev:

- Arabic text in the editor is joined as Arabic is written: the monospaced font squeezed each letter into its own cell,
  so Arabic letters now come from Geeza Pro.
- Add New Item lists the project's own templates first (C# and ASP.NET in a C# web project, VB.NET in a VB project);
  the C# class was hidden above the list's first visible row.
- Add New Item makes the file the name says: "Shop.cs" is a C# class even when "Class (.vb)" is selected.
- A new Razor Page comes with its PageModel class in Page1.cshtml.cs, like Visual Studio; new templates for a C# record
  and a Razor partial view.
- New C# files get their folder's namespace (Shop.Pages for a file in Pages), like Visual Studio.

## 0.14.1

- The Error List shows the plain-language explanation of the selected error (it was measured as zero lines high).
- The explanation beside the completion list shows all its lines (the last one was cut off).

## 0.14.0

IntelliSense that helps people learning to program, in every language:

- **Parameter Info** (⇧⌘Space, and on its own when you type `(` or `,`): the ways to call the function you're in, with
  the argument you're typing in bold and what the function and that parameter are for. ↑ and ↓ move between overloads.
  It comes from the language server, or without one from your project, the .NET classes (VB.NET) and the common
  built-in functions of each language (`print`, `printf`, `console.log`, `fmt.Println`…).
- **Explanations beside the completion list**: the selected item's signature and documentation, what a keyword means
  (`void`, `let`, `async`…, and CSS properties like `margin` and `padding`), or a snippet's text. Hovering a keyword
  explains it too.
- **Snippets with fields to fill in**: `for`, `prop`, `class` and the other snippets now select their first part to
  type over; Tab and ⇧Tab move between the parts, and a name used in several places (the loop variable) changes
  everywhere at once. Return or Escape finishes. Methods from language servers come with their arguments to fill in.
- **Smarter ordering**: capitals and word starts find names (`sb` → StringBuilder, `wl` → WriteLine), the best match
  comes first, and names you picked lately come before others.
- **Errors explained in plain words**: the common errors of C#, VB.NET, C, C++, Python, JavaScript, TypeScript, Java,
  Go, Rust and Swift get a line on what they mean and how to fix them, in the hover and under the Error List.

## 0.13.0

- **CodeForge is now Kryndev**, with a new icon. Only the name changed: features, settings, projects and updates stay
  as they were, and the update installs over the existing copy (Finder shows it as Kryndev even if its file is still
  CodeForge.app).

## 0.12.4

- Update messages show the release notes as flowing text, instead of breaking lines where the changelog wraps.

## 0.12.3

- Opening a project also closes files that were opened on their own while no folder was open, so tabs left from
  earlier sessions go too.

## 0.12.2

From re-checking the 0.11.1 fixes on the Mac.

- **Opening another project closes every tab**, as closing a solution in Visual Studio does. Files from outside the
  project (opened on their own, or left from earlier projects) stayed open before, and their errors stayed in the Error
  List, so tabs piled up from project to project. Unsaved files are still asked about first.

## 0.12.1

Fixes found while testing the Windows version, brought to the Mac.

- **.NET exceptions and failed tests go to the Error List**, at the first line of your own code in the stack trace, with
  the exception or the assertion's message. Double-click to go there.
- **Inserting two Toolbox items in a row** puts the second after the first, on its own line, instead of inside it.
- **F# snippets**: `let`, `rec`, `type`, `union`, `match`, `for`, `pf`, `async` and `try`, with Tab or from the Toolbox.
- Checked on the Mac and already working: projects in folders with Arabic names, Arabic typed into a running program,
  and color codes in program output.

## 0.12.0

- **Go variables while debugging.** With Delve installed (`brew install delve`), Go programs are debugged with it, so the
  Locals panel shows variables, structs and slices. Without it, CodeForge still uses LLDB and says how to get Delve.
- **IntelliSense for Java** with Eclipse's language server (`brew install jdtls`): member lists, hover, Go to Definition,
  references and live errors.
- Hover text no longer shows Markdown links and stars as raw text.

## 0.11.6

Fixes from testing .NET MAUI with the workload installed.

- **MAUI apps start on the Mac.** Start only opened the last build, so a new project failed and edits didn't show. It now
  builds first. Start and Build no longer stop at .NET's check for one exact Xcode version, even when Xcode is newer.
- **Build works without the Android SDK.** On a Mac, Build makes the Mac version only.
- **Start Debugging on a MAUI app** says debugging isn't available for MAUI yet, instead of failing with build errors.
- If the MAUI templates are missing right after installing the workload, the message now suggests `dotnet workload repair`.

## 0.11.5

Fixes from testing IntelliSense and stepping in Go and Rust.

- **Reference counts are right in Rust.** rust-analyzer answers "no references" while it reads the project, so every
  function showed "0 references" until the file was saved. CodeForge now waits for it and asks again. Any language server
  that reports its progress gets the same treatment.
- The debugger's own messages no longer run into the first line of the program's output.
- The install hints for rust-analyzer and gopls now use Homebrew, which works whichever way Rust and Go were installed.

## 0.11.4

Fixes from testing Java, Go and Rust with the tools installed.

- **Go breakpoints now stop.** Go compresses its debug information by default, which LLDB can't read, so they were
  silently skipped. Stepping and the call stack work too. LLDB can't show Go's variables, and the Output panel says so.
- **Start Debugging on a Java file** says debugging isn't available for Java yet, instead of asking for a program to debug.
- Go compile errors and Rust panics show in red.

## 0.11.3

- Breakpoints in single C and C++ files stop again when the file is reached through a symbolic link (or under /tmp). This
  was a side effect of the .NET breakpoint fix in 0.11.2. Ordinary folders were not affected.

## 0.11.2

More fixes, from running every project template and testing the debugger.

- **Start on a test project runs its tests** (xUnit, NUnit, MSTest). Before, it finished without doing or saying anything.
  Failing tests show in red and no longer add a false entry to the Error List.
- **Start on a class library** explains that a library can't be started, as Visual Studio does, instead of showing
  dotnet's own error. Start Debugging does the same.
- **Go and Rust projects** now get the "isn't installed" message at Start too, not just when they're created.
- **.NET breakpoints stop in projects reached through a symbolic link** (or under /tmp). They were silently skipped, and the file no longer opens in a second tab.
- Lines that a program writes in pieces, as dotnet does, get the right color. Prompts still show right away.

## 0.11.1

Fixes from a full test of the Mac version.

**Running programs**
- Programs now run on a real terminal (a pseudo-terminal). Output that was lost when a program crashed now appears, and
  stdout and stderr come in the order they were written. A crash says so: "The program crashed: Segmentation fault".
- Output colors go by the content: errors red, warnings yellow, and no more red "Build complete!".
- Progress that rewrites its line (like git's percentages) keeps only the last version, and SwiftPM's step counter is hidden.
- The Stop button says "Stopped" instead of reporting a failure.
- The Input row under Output is taller, and clicking anywhere in it works. Start puts the cursor there, and it returns to
  the code when the program ends.
- If a language's tools aren't installed (Java, Go, Rust…), New Project and Start say what to install, instead of failing
  with an unclear message. Java is checked properly, because macOS always has a /usr/bin/java that does nothing by itself.

**Error List and IntelliSense**
- An error reported by both the build and the language server is listed once.
- C and C++ files no longer show false errors from a missing language standard: clangd is told C17 or C++20 unless the
  project has its own settings, and new C and C++ projects include `compile_flags.txt`.
- TypeScript runs now list type errors in the Error List, and the program still runs.

**Projects and windows**
- Opening another project closes the old project's tabs, errors, output, Find Results and Task List, like closing a solution
  in Visual Studio. It asks about unsaved files first. Closing a tab removes its errors from the list.
- Properties shows the new size and date after a save.
- In a small window the editor keeps its room: the side panes and the bottom panel give way, and panel tabs that don't
  fit move to a » menu. The Debug panel's columns fit the panel, so Value stays visible.
- The output no longer wraps too early when the panel was hidden at first.
- New Project closes its sheet before the project opens, and Xcode's tools are looked up in the background at launch, so
  the first C, C++ or Swift project shouldn't freeze the window.

**Toolbox and snippets**
- Snippets for C, C++, Java, Go and Rust, and a TypeScript group of its own.

## 0.11.0

A modern look, and more of Visual Studio's everyday tools. By Ahmed Al-Bazzaz.

- **New color themes** in Tools ▸ Options: **Modern Light** and **Modern Dark** (the new defaults, with calm neutrals, an
  indigo accent and softer syntax colors), **Gray** (a second dark option in neutral graphite with a teal accent) and
  **Midnight** (deep navy). Visual Studio's own colors are still there as **Visual Studio Light** and **Visual Studio Dark**.
- **Task List** (⌥⌘T): every TODO, FIXME, HACK, UNDONE, BUG and XXX comment in the project. Only real comments count,
  not the same words in code or strings. Double-click to go there.
- **Bookmarks** (Edit ▸ Bookmarks): Toggle (⌃⌘K), Next (⌃⌘N), Previous (⌃⌘P) and Clear All. A bar in the margin marks each
  one; they stay on their code as you edit, and are remembered between launches.
- **Breakpoints follow their code** too when lines are added or removed above them.
- **Navigate Backward and Forward** (⌃- and ⌃⇧-, with toolbar buttons), like a browser's history, after Go to Definition,
  search results, bookmarks and switching tabs.
- The app, its About panel, the Start Page and the license now credit **Ahmed Al-Bazzaz**.

## 0.10.0

Closer to Visual Studio Professional: refactoring, Find in Files, Class View, Object Browser, Server Explorer, code
snippets, color themes, VB.NET IntelliSense, more .NET templates and .NET debugging.

- **.NET debugging** (F5) for C#, VB.NET, F# and ASP.NET Core: breakpoints, stepping, Locals, Call Stack and Evaluate.
  It uses netcoredbg, Samsung's open-source .NET debugger, which CodeForge offers to download the first time.
- **VB.NET IntelliSense** without a language server: member lists after `.` for your own classes and common .NET classes
  (`Console.`, `List(Of T).`, `String`, `DateTime`, `File`, LINQ…), keywords, locals, hover info, Go to Definition (F12),
  Find All References (⇧F12) and Rename (F2). Other languages without a server get keyword, symbol and word completion.
- **Find in Files / Replace in Files** (⇧⌘F / ⇧⌘H): the whole project, the current folder or the open documents; match
  case, whole word, regular expressions and file types. Results go to a new **Find Results** tab with the matches
  highlighted; Replace All in open files can be undone.
- **Refactoring.** Edit ▸ Refactor ▸ **Quick Actions and Refactorings** (⌥↩) shows the language server's fixes and
  refactorings; **Extract Method** (⌥⌘M) uses the server's when it has one, and CodeForge's own for VB.NET, C#, Python,
  JavaScript, TypeScript and Swift (parameters and the return value are worked out for you).
- **Class View** (⇧⌘C), a new tab next to Solution Explorer and Git: namespaces, classes, modules and their members, with
  search. **Object Browser** (⌥⌘J): your project's types and about 45 common .NET classes with their members.
- **Server Explorer** (⌃⌘S), a tab next to the Toolbox: connect to SQLite files, PostgreSQL, MySQL/MariaDB or SQL Server;
  browse tables, views and columns; double-click a table to see its data. **Tools ▸ Execute Query** (⇧⌘E) runs a SQL tab
  and shows the rows in a new **Query Results** tab.
- **Code snippets**: type a shortcut (`prop`, `ctor`, `foreach`, `cw`, `Sub`, `For`, `Try`…) and press Tab. **Tools ▸ Code
  Snippets Manager** (⌃⌘B) adds, changes and deletes snippets for each language; they also appear in IntelliSense and in a
  Code Snippets group in the Toolbox.
- **Color themes** in Tools ▸ Options: Light, Dark, Blue, High Contrast, Monokai, Dracula, Solarized Dark and Solarized Light.
- **Customizable toolbar** (View ▸ Toolbars ▸ Customize…, or right-click the toolbar) with new buttons: Build, Run All
  Tests, Find in Files, Quick Actions, Comment/Uncomment, Add New Item, Git Changes, Toolbox, Server Explorer, Class View
  and Object Browser.
- **New Project templates**: ASP.NET Core Empty, gRPC Service, Worker Service, Blazor WebAssembly, Razor Class Library,
  .NET MAUI (runs on this Mac with Mac Catalyst), Avalonia desktop apps with XAML (like WPF, and they run on a Mac),
  xUnit (C# and VB.NET), MSTest and NUnit test projects, and an F# console app.

## 0.9.0

Visual Studio-style menus and tools.

- Menus in Visual Studio's order: File, Edit, View, Git, **Project**, Build, Debug, **Test**, **Tools**, Window, Help.
- **Project ▸ Add New Item…** (⇧⌘A): C# and VB.NET classes, interfaces and modules, Razor pages and components, HTML, CSS, JavaScript, TypeScript, JSON, Swift, Python, C/C++ and text files. It starts on a template that matches the file you're editing. **Add Existing Item…** copies files into the project.
- **Project ▸ Manage NuGet Packages…** adds a package (with an optional version) to a .NET project and lists its packages; **Project Properties** opens the project file.
- **Debug / Release** configuration box in the toolbar, used by Build and Start (`dotnet -c Release`, `swift -c release`, `cargo --release`, CMake and Xcode builds).
- **Test ▸ Run All Tests** (⌘U) runs `dotnet test`, `swift test`, `cargo test`, `go test`, `npm test`, pytest/unittest or `make test`.
- **Tools ▸ Options…** (also CodeForge ▸ Settings, ⌘,): color theme (system, light, dark), Solution Explorer side, font size, CodeLens, automatic update checks and reopening the last session.

## 0.8.2

- Design view: stray clicks that land on the page root (`<html>`) no longer replace the selected element in the Properties window.

## 0.8.1

- Properties window: changes always apply to the element it shows, even if the cursor moved in the meantime.
- The design view no longer selects elements on keyboard presses (Return or Space), only on mouse clicks.

## 0.8.0

The Toolbox, a web designer and the Properties window, arranged like Visual Studio.

- **Toolbox** (left, ⌥⌘X): controls and snippets for the current file. HTML controls (Button, Text Box, Check Box, Drop-Down List, Table, Form…), Bootstrap components, ASP.NET Tag Helpers for Razor pages, C# and VB.NET code snippets, SwiftUI controls, and Python, JavaScript and CSS snippets. Double-click an item to insert it at the cursor, or drag it into the editor. Search to filter.
- **Design / Split / Source** views for HTML pages (tabs under the editor). The design surface shows the page live as you type; click an element there to select its tag in the source.
- **Properties window** (under Solution Explorer, F4): the attributes of the HTML or Razor element at the cursor, editable in place, with + and − to add or remove attributes. For other files it shows the file's details.

## 0.7.0

.NET: VB.NET, C# and ASP.NET Core.

- **New Project** has .NET templates: ASP.NET Core Web App (Razor Pages), ASP.NET Core MVC, ASP.NET Core Web API, Blazor Web App, Console App and Class Library in **VB.NET** and **C#**. They're created with `dotnet new` (needs the .NET SDK: `brew install dotnet`).
- Syntax highlighting for **VB.NET**, **Razor** (`.cshtml`, `.razor`) and **F#**; project files (`.csproj`, `.vbproj`, `.slnx`, `.xaml`) are highlighted as XML.
- **Start** runs the whole project, like Visual Studio's startup project: `dotnet run` for .NET, and also `swift run`, `cargo run`, `go run .` and `npm start` for those project types. The Start button shows the project's name.
- ASP.NET sites open in your browser as soon as the server is ready.
- **Build** detects solutions and projects (`.sln`, `.slnx`, `.csproj`, `.vbproj`, `.fsproj`) and puts MSBuild errors (C#, VB.NET) in the Error List.
- **C# IntelliSense** with csharp-ls, installed with one click from the status bar.

## 0.6.1

- Python debugging no longer prints debugpy's internal "ptvsd" / "debugpy" messages in the Output.
- Pressing the line-number margin with VoiceOver or other accessibility tools toggles a breakpoint, instead of opening a tab-stop dialog.

## 0.6.0

- **Python debugging**: breakpoints, Step Over / Into / Out, Locals (expand objects, lists and dicts), Call Stack and Evaluate, using debugpy. The first time you debug Python, CodeForge offers to install debugpy (about 18 MB) into its own folder.
- Update notes in the "new version available" window no longer show Markdown symbols.

## 0.5.1

- Debug tab: an **Evaluate** button next to the expression field, and results show just the value (`= 30`).
- Undoing all edits back to the saved text now clears the unsaved mark on the tab.

## 0.5.0

Git and CodeLens.

- **Git Changes** next to the Explorer: see changed files (staged and unstaged), stage or unstage each one, write a message and commit, switch or create branches, and Fetch, Pull and Push. Double-click a file to see its changes as a highlighted diff; right-click to undo changes.
- **View History** shows the branch's commit log in a tab. Folders that aren't repositories offer **Create Git Repository**.
- The status bar shows the current branch, commits ahead/behind, and the number of changed files. Click it to open Git Changes.
- **CodeLens** after each function, method and type: how many references it has and who last changed it (from git blame), for example "2 references | Ahmed, 3 days ago". Turn it off in View ▸ Show CodeLens.
- Diff files (`.diff`, `.patch`) are highlighted.

## 0.4.0

Build and debug.

- **Build** (⇧⌘B) detects the project type: Swift packages, Cargo, Go modules, CMake, Xcode projects, Make, npm and TypeScript. Single C, C++, Objective-C, Swift, Rust and Go files are compiled with debug information. **Clean** and a per-project **Set Build Command…** are in the Build menu.
- **Debugger** using LLDB (Xcode's `lldb-dap`) for C, C++, Objective-C, Swift, Rust and Go programs: Start Debugging (F5), breakpoints (click the line-number margin or press F9), Continue, Step Over (F10), Step Into (F11), Step Out (⇧F11), Pause and Stop (⇧F5).
- **Debug tab** with Locals (expand structs and arrays), Call Stack (click a frame to go there) and an expression evaluator. The paused line is highlighted with a yellow arrow.
- Debug toolbar above the editor while debugging; the status bar turns orange.
- Breakpoints are remembered between launches.
- Tool output no longer shows terminal color codes, and an error reported by both the build and IntelliSense is listed once.

## 0.3.0

IntelliSense, powered by standard language servers.

- **Completions** as you type (and with ⌃Space or Esc), with kind icons and type details.
- **Quick info** when you rest the mouse on a symbol, including the error or warning under it.
- **Go to Definition** (F12 or ⌘-click), **Find All References** (⇧F12, results in the new References tab) and **Rename** (F2) across files.
- **Live errors and warnings** while you type: exact squiggles in the editor and entries in the Error List, before you run anything.
- Works out of the box for Swift (SourceKit-LSP) and C, C++ and Objective-C (clangd), using Xcode's tools.
- Python (Pyright) and JavaScript/TypeScript (TypeScript 7) are one click away: the status bar offers to install them into CodeForge's own folder. Go (gopls) and Rust (rust-analyzer) are used when installed.

## 0.2.0

A Visual Studio-style look and layout.

- New Visual Studio-style light and dark color themes for the editor and window.
- Explorer docked on the right like Solution Explorer (View ▸ Move Explorer to Left to change it).
- Bottom panel with three tabs: **Output**, **Error List** and **Terminal**.
- Error List: errors and warnings from compilers and runtimes (clang, Swift, Go, Rust, TypeScript, Python, Node.js, Java, Ruby) appear in a list. Double-click one to jump to the line, which is underlined in the editor.
- Terminal: run shell commands in the project folder, with history (↑/↓) and Ctrl-C.
- Start page with recent projects and Get started actions.
- File ▸ New Project… with templates for Python, C, C++, Swift, Node.js, TypeScript, web pages, Go, Rust, Java and an empty project.
- File ▸ Clone Repository… clones a Git repository and opens it.
- Toolbar with New Project, Open, Save All, a green Start button that shows what will run, and Stop.
- Status bar colored like Visual Studio: blue when ready, orange while running, purple with no folder open.

## 0.1.0

First release.

- Native macOS editor (about 1 MB) with a file explorer, tabs, line numbers and current-line highlight.
- Syntax highlighting for 25 languages and file types, in light and dark mode.
- Run the current file with ⌘R, or set a run command for the whole project; output and input in the console.
- Auto-indent, toggle comment, indent/outdent, find and replace, go to line, Quick Open (⌘P).
- Reopens your last folder and files on launch.
- Updates itself from GitHub Releases (checks once a day, or with Check for Updates…).
