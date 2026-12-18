import CoreGraphics
@testable import PendaUI
import SwiftUI
import Testing

/// Step HP2: each hand target's declared shape is its control's own clip and border shape, so the
/// focus outline lands on the control's border. No rendering: the views' own constants.
@MainActor
@Suite("HandOutlineTests")
struct HandOutlineTests {
    private typealias T = PendaTokens

    @Test func sliderOutlineIsTheSliderBorder() {
        #expect(HandTargetShape.rounded(T.Radius.control).cornerRadius(for: CGSize(width: 400, height: 80)) == PanelSlider.radius)
        #expect(PanelSlider.handShape == .rounded(PanelSlider.radius))
        #expect(PanelSlider.radius == T.Radius.control)
    }

    @Test func capsuleAndCircleRadii() {
        #expect(HandTargetShape.capsule.cornerRadius(for: CGSize(width: 300, height: 60)) == 30)
        #expect(HandTargetShape.circle.cornerRadius(for: CGSize(width: 90, height: 120)) == 45)
        let even = HandTargetShape.rounded(12).cornerRadii(for: CGSize(width: 100, height: 50))
        #expect(even.topLeading == 12 && even.bottomTrailing == 12)
    }

    @Test func segmentsUseTheirOwnRadius() {
        #expect(SegmentedChoice.handShape == .rounded(SegmentedChoice.segmentRadius))
        #expect(SegmentedChoice.segmentRadius == T.Radius.inner)
    }

    @Test func pigmentCardsUseTheirOwnRadius() {
        #expect(PigmentCard.handShape == .rounded(PigmentCard.radius))
    }

    @Test func menuRowsUseTheirOwnRadius() {
        #expect(PopoverMenu.handShape == .rounded(PopoverMenu.rowRadius))
        #expect(PopoverMenu.rowRadius == T.Menu.rowRadius)
    }

    /// The strip's ends round, the cells between are square, and each cell's clip matches its outline.
    @Test func collectionCellsMatchTheirClip() {
        let r = CollectionRow.stripRadius
        #expect(r == T.Radius.control - T.Colour.rowPadding.other)
        let size = CGSize(width: 80, height: 400)
        for (index, count) in [(0, 1), (0, 5), (2, 5), (4, 5)] {
            let outline = CollectionRow.cellShape(index, of: count).cornerRadii(for: size)
            let clip = CollectionRow.cellRadii(index, of: count)
            #expect(outline == clip, "cell \(index) of \(count)")
        }
        #expect(CollectionRow.cellRadii(0, of: 5).topLeading == r && CollectionRow.cellRadii(0, of: 5).topTrailing == 0)
        #expect(CollectionRow.cellRadii(2, of: 5) == RectangleCornerRadii())
        #expect(CollectionRow.cellRadii(4, of: 5).bottomTrailing == r && CollectionRow.cellRadii(4, of: 5).bottomLeading == 0)
    }
}
