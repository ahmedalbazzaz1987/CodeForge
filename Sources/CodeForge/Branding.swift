import AppKit

/// The Kinetic K brand kit's artwork (Kryndev Brand Kit v1.0), used as supplied: never redrawn or recolored.
/// The files are in `branding/`; `scripts/build-app.sh` copies them into the app's Resources.
enum Branding {
    /// The kit's horizontal lockup (mark and outlined wordmark), 310 × 112, in its version for the theme's background.
    static let lockup: NSImage = {
        let dark = file("kryndev-horizontal-dark"), light = file("kryndev-horizontal-light")
        let image = NSImage(size: NSSize(width: 310, height: 112), flipped: false) { rect in
            // Drawn again for each appearance, so it follows the color theme and macOS's light or dark mode.
            (Theme.palette(for: NSAppearance.currentDrawing()).isDark ? dark : light)?.draw(in: rect)
            return true
        }
        image.accessibilityDescription = "Kryndev"
        return image
    }()

    private static func file(_ name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") { return NSImage(contentsOf: url) }
        // A development build runs from .build, outside an app bundle: the repository's copy.
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return NSImage(contentsOf: repository.appendingPathComponent("branding/\(name).png"))
    }
}
