import Foundation
import Testing

/// Step UP1 (rule a): colours live in the token file only. Any view file holding a raw
/// `Color(red:green:blue:)` (or an NSColor one) or a six-digit hex literal fails.
@Suite struct ViewLiteralTests {
    static let app: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() // PendaUI
        .deletingLastPathComponent().deletingLastPathComponent() // app

    /// Every view file: PendaUI's sources and the app's views; the token file is the one exception.
    static var viewFiles: [URL] {
        let ui = app.appendingPathComponent("Packages/PendaUI/Sources/PendaUI")
        var files = (FileManager.default.enumerator(at: ui, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "PendaTokens.swift" }
        for name in ["StudioView", "CanvasView", "PendaApp", "PendaCommands"] {
            files.append(app.appendingPathComponent("Sources/PendaApp/\(name).swift"))
        }
        return files
    }

    static var patterns: [Regex<Substring>] { [
        try! Regex(#"Color\(\s*(?:\.[A-Za-z0-9]+\s*,\s*)?red:"#),
        try! Regex(#"NSColor\(\s*(?:[A-Za-z]+[Rr]ed|red):"#),
        try! Regex(#"\b0x[0-9A-Fa-f]{6}\b"#),
        try! Regex(#"#[0-9A-Fa-f]{6}\b"#),
    ] }

    /// The file's code, its comments dropped.
    static func code(_ text: String) -> [(Int, String)] {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
            let line = String(line)
            let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
            return (index + 1, code)
        }
    }

    @Test func viewFilesAreFound() {
        let files = Self.viewFiles
        #expect(files.count > 20)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func noRawColoursOutsideTheTokenFile() throws {
        var found: [String] = []
        for file in Self.viewFiles {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in Self.code(text) where Self.patterns.contains(where: { line.contains($0) }) {
                found.append("\(file.lastPathComponent):\(number): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(found.isEmpty, "raw colour literals: \(found.joined(separator: "\n"))")
    }

    /// The guard itself catches each form.
    @Test(arguments: ["Color(red: 1, green: 0, blue: 0)", "Color(.sRGB, red: 1, green: 0, blue: 0)",
                      "NSColor(calibratedRed: 1, green: 0, blue: 0, alpha: 1)", "let ink: UInt32 = 0x3050AA",
                      "Color(hex: \"#3050AA\")"])
    func catches(_ line: String) {
        #expect(Self.patterns.contains { line.contains($0) })
    }
}
