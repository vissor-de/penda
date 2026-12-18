import PendaStudio
import Testing

/// Fix-1: the system cursor hides only over the canvas, with a painting tool, while nothing
/// covers the studio; hide and unhide stay balanced through any sequence.
@Suite("Cursor")
struct CursorTests {
    @Test("Every combination of region, cover and tool", arguments: CursorRegion.allCases)
    func everyCombination(region: CursorRegion) {
        for cover in CursorCover.allCases {
            for tool in CursorTool.allCases {
                let hidden = CursorPolicy.hidesSystemCursor(region: region, cover: cover, tool: tool)
                let expected = region == .canvas && cover == .none && tool == .paints
                #expect(hidden == expected, "\(region) \(cover) \(tool)")
            }
        }
    }

    @Test("Leaving the canvas or opening a sheet shows the arrow at once")
    func showsAtOnce() {
        var cursor = CursorVisibility()
        #expect(cursor.update(region: .canvas, cover: .none, tool: .paints) == .hide)
        #expect(cursor.update(region: .interface, cover: .none, tool: .paints) == .unhide)
        #expect(cursor.update(region: .canvas, cover: .none, tool: .paints) == .hide)
        #expect(cursor.update(region: .canvas, cover: .sheet, tool: .paints) == .unhide)
        #expect(cursor.update(region: .canvas, cover: .none, tool: .paints) == .hide)
        #expect(cursor.update(region: .canvas, cover: .menu, tool: .paints) == .unhide)
        #expect(cursor.update(region: .canvas, cover: .none, tool: .none) == nil)
        #expect(!cursor.isHidden)
    }

    @Test("Hides and unhides balance over every sequence of states")
    func balanced() {
        var states: [(CursorRegion, CursorCover, CursorTool)] = []
        for region in CursorRegion.allCases {
            for cover in CursorCover.allCases {
                for tool in CursorTool.allCases { states.append((region, cover, tool)) }
            }
        }
        // Every ordered pair of states, from every starting state: the hide count never runs
        // ahead by more than one, never below zero, and ends where the policy says.
        for first in states {
            for second in states {
                var cursor = CursorVisibility()
                var depth = 0
                for (region, cover, tool) in [first, second, first, second] {
                    switch cursor.update(region: region, cover: cover, tool: tool) {
                    case .hide?: depth += 1
                    case .unhide?: depth -= 1
                    case nil: break
                    }
                    #expect(depth == 0 || depth == 1)
                    #expect((depth == 1) == CursorPolicy.hidesSystemCursor(region: region, cover: cover, tool: tool))
                }
                _ = cursor.update(region: .outside, cover: .none, tool: .paints)
                #expect(!cursor.isHidden)
            }
        }
    }
}
