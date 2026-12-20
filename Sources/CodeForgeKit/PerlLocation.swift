import Foundation

/// Which perl Kryndev debugs with: the one set in Options, else the one the user's shell finds (perlbrew, plenv or PATH,
/// so a `perlbrew switch` is followed), else a standard install. A perl set in Options that isn't there gives nil, so
/// the user hears about it rather than debugging with another perl.
public enum PerlLocation {
    public static func choose(setting: String?, shell: String?, standard: [String], isExecutable: (String) -> Bool) -> String? {
        if let setting = setting?.trimmingCharacters(in: .whitespacesAndNewlines), !setting.isEmpty {
            let path = (setting as NSString).expandingTildeInPath
            return isExecutable(path) ? path : nil
        }
        if let shell, isExecutable(shell) { return shell }
        return standard.first(where: isExecutable)
    }

    /// The path `command -v perl` printed: the last line that is an absolute path (an interactive shell's startup files
    /// may print other things first).
    public static func path(fromShellOutput output: String) -> String? {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { $0.hasPrefix("/") }
    }
}
