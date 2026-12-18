import Foundation
import Testing
@testable import PendaUI

/// PendaTokens against the Tokens board (step 4.1): the board's HTML is parsed for its hex values
/// and pixel sizes, and every token must be the board's value, in points (px ÷ 2).
@Suite struct TokenBoardTests {
    static let board: String = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("design/boards/Tokens.dc.html")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.replacing(/\s+/, with: " ")
    }()

    /// Every "name / #hex" label pair on the board.
    static let labelledHex: [String: UInt32] = {
        var result: [String: UInt32] = [:]
        for match in board.matches(of: />([^<>]+)<\/span><span style="[^"]*">#([0-9A-Fa-f]{6})<\/span>/) {
            result[String(match.1)] = UInt32(match.2, radix: 16)
        }
        return result
    }()

    static func px(_ value: Substring) -> CGFloat { CGFloat(Double(value)!) / 2 }

    @Test func boardIsRead() {
        #expect(!Self.board.isEmpty)
        #expect(Self.board.contains("All values are 4K pixels. Divide by two for points in the app."))
    }

    @Test(arguments: PendaTokens.Neutral.all + PendaTokens.Accent.all + PendaTokens.Material.all)
    func colour(_ token: ColorToken) {
        #expect(Self.labelledHex[token.name] == token.hex, "\(token.name): board \(Self.labelledHex[token.name].map { String(format: "#%06X", $0) } ?? "missing"), token \(token.hexString)")
    }

    @Test func brandGradient() throws {
        let match = try #require(Self.board.firstMatch(of: /linear-gradient\(90deg, ([^)]*)\)/))
        let stops = match.1.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let tokens = PendaTokens.Brand.gradient.stops
        #expect(stops.count == tokens.count)
        for (stop, token) in zip(stops, tokens) {
            let parts = stop.split(separator: " ")
            #expect(UInt32(parts[0].dropFirst(), radix: 16) == token.color.hex)
            #expect(Double(parts[1].dropLast())! / 100 == token.location)
        }
        #expect(PendaTokens.Brand.gradient.angle == 90)
    }

    /// The two stroke samples: border width, the 135° white stops and the panel fill.
    @Test(arguments: [PendaTokens.Stroke.soft, PendaTokens.Stroke.strong])
    func stroke(_ token: StrokeToken) throws {
        let pattern = /border: (\d+)px solid transparent; background: linear-gradient\(180deg, #([0-9A-F]{6}) 0%, #([0-9A-F]{6}) 100%\) padding-box, linear-gradient\(135deg, (.*?)\) border-box/
        let samples = Self.board.matches(of: pattern)
        let sample = try #require(samples.first { Self.px($0.1) == token.width })
        #expect(UInt32(sample.2, radix: 16) == PendaTokens.Stroke.panelFill.stops[0].color.hex)
        #expect(UInt32(sample.3, radix: 16) == PendaTokens.Stroke.panelFill.stops[1].color.hex)
        let stops = sample.4.matches(of: /rgba\(255,255,255,([0-9.]+)\) (\d+)%/)
        #expect(stops.count == token.gradient.stops.count)
        for (stop, expected) in zip(stops, token.gradient.stops) {
            #expect(expected.color.hex == 0xFFFFFF)
            #expect(Double(stop.1)! == expected.color.opacity)
            #expect(Double(stop.2)! / 100 == expected.location)
        }
        #expect(token.gradient.angle == 135)
    }

    @Test(arguments: PendaTokens.Typeface.scale)
    func type(_ token: TypeToken) throws {
        let rows = Self.board.matches(of: />([A-Za-z]+)<\/span><span style="[^"]*">Geist (\d+), (\d+) \/ (\d+)<\/span><\/div><span style="([^"]*)"/)
        let row = try #require(rows.first { $0.1 == token.name })
        #expect(Int(row.2) == token.weight.rawValue)
        #expect(Self.px(row.3) == token.size)
        #expect(Self.px(row.4) == token.lineHeight)
        let tracking = row.5.firstMatch(of: /letter-spacing: (-?[0-9.]+)(em)?/).map { Double($0.1)! } ?? 0
        #expect(abs(Double(token.tracking) - tracking) < 1e-9)
    }

    @Test func radii() throws {
        let rows = Self.board.matches(of: /border-radius: (\d+)px;[^>]*><\/div><span style="[^"]*">(\d+) (inner|control|bar|panel)<\/span>/)
        var board: [String: CGFloat] = [:]
        for row in rows {
            #expect(row.1 == row.2, "sample radius \(row.1) labelled \(row.2)")
            board[String(row.3)] = Self.px(row.2)
        }
        #expect(board["inner"] == PendaTokens.Radius.inner)
        #expect(board["control"] == PendaTokens.Radius.control)
        #expect(board["bar"] == PendaTokens.Radius.bar)
        #expect(board["panel"] == PendaTokens.Radius.panel)
        // Full: a 220 px box with 110 px corners, a capsule.
        #expect(Self.board.contains(/width: 220px; height: 220px; border-radius: 110px/))
        #expect(PendaTokens.Radius.full.isInfinite)
    }

    @Test func spacing() throws {
        let start = try #require(Self.board.range(of: ">Spacing</h2>"))
        let section = Self.board[start.upperBound...]
        let rows = section.matches(of: /width: (\d+)px; height: 96px;[^>]*><\/div><span style="[^"]*">(\d+)<\/span>/)
        #expect(rows.map { Self.px($0.2) } == PendaTokens.Spacing.scale)
        for row in rows { #expect(row.1 == row.2) }
    }
}
