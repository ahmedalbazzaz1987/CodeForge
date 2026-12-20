import CryptoKit
import Foundation
import XCTest

/// The app's brand artwork is the Kryndev Brand Kit v1.0's own files, unchanged (see branding/README.md).
final class BrandingTests: XCTestCase {
    func testBrandingIsTheKitsFiles() throws {
        let branding = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("branding")
        let expected = [
            "Kryndev.icns": "a9013bab5dfd3391b3057b2363d2fcfe99d08170a83f6f67f0dd2a2aa008ec0a",
            "kryndev-horizontal-dark.png": "0fe9132ac9028b82c7950004c9055c857119ecf1c28a4ba668ae7030a37c094c",
            "kryndev-horizontal-light.png": "0208f9a8857ded7a449f2c08f827c0440f51378941ea06f7fba5d2b990cea0d5",
        ]
        for (name, hash) in expected {
            let data = try Data(contentsOf: branding.appendingPathComponent(name))
            XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), hash, name)
        }
    }

    func testTheAppBundleUsesTheKitsIcon() throws {
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
        XCTAssertTrue(script.contains("<key>CFBundleIconFile</key><string>Kryndev</string>"))
        XCTAssertTrue(script.contains("cp branding/Kryndev.icns \"$APP/Contents/Resources/Kryndev.icns\""))
        // The identity installed copies update by stays as it was.
        XCTAssertTrue(script.contains("<key>CFBundleIdentifier</key><string>io.github.ahmedalbazzaz1987.codeforge</string>"))
        XCTAssertTrue(script.contains("<key>CFBundleExecutable</key><string>CodeForge</string>"))
    }
}
