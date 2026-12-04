import Foundation

/// What to do when an open file changed on disk outside the editor (a git checkout, a formatter, another app), as
/// Visual Studio does: reload a tab with no unsaved edits, and ask before replacing one that has some.
public enum ExternalChange: Equatable, Sendable {
    /// Nothing to do: the file on disk already matches what the tab last read or saved.
    case none
    /// The tab's edits now match the disk: it isn't unsaved any more.
    case adopt
    /// Replace the tab's text with the disk's.
    case reload
    /// Both changed: ask whether to reload (losing the tab's edits) or keep them.
    case ask

    public static func action(diskText: String, savedText: String, editorText: String) -> ExternalChange {
        if diskText == savedText { return .none }
        if diskText == editorText { return .adopt }
        return editorText == savedText ? .reload : .ask
    }
}
