import Foundation
import PendaEngine

// MARK: - Step HM2: two hands, two colours

/// Which of the document's two paint colours a hand paints with.
public enum PaintRole: Int, Sendable, Equatable, Codable {
    /// Today's current colour: the right hand, the mouse, trackpad and Pencil.
    case primary = 0
    /// The left hand's.
    case secondary = 1

    /// The contact source a hand in this role paints as: the engine gives the left-hand source
    /// the secondary colour (`PendaRenderer.setSourceColour`), every other source the primary.
    public var source: ContactSource { self == .primary ? .handRight : .handLeft }
}

/// The two paint colours of a document, and the rules that give each hand one.
public enum HandColours {
    /// One hand as the camera sees it: the pipeline's hand, Vision's chirality (nil: unknown) and
    /// when it appeared.
    public struct Seen: Sendable, Equatable {
        public var hand: Hand
        public var chirality: Hand?
        public var since: TimeInterval

        public init(hand: Hand, chirality: Hand?, since: TimeInterval) {
            self.hand = hand
            self.chirality = chirality
            self.since = since
        }
    }

    /// Each hand's role: the right hand by Vision's chirality paints with primary, the left with
    /// secondary. A chirality unknown, or both hands reporting the same side: the hand that
    /// appeared first gets primary (the earlier `since`; a tie, the right).
    public static func roles(_ hands: [Seen]) -> [Hand: PaintRole] {
        let known = hands.compactMap(\.chirality)
        if known.count == hands.count, Set(known).count == known.count {
            return Dictionary(uniqueKeysWithValues: hands.map { ($0.hand, $0.chirality == .right ? .primary : .secondary) })
        }
        let order = hands.sorted { ($0.since, $0.hand == .right ? 0 : 1) < ($1.since, $1.hand == .right ? 0 : 1) }
        return Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1.hand, $0 == 0 ? .primary : .secondary) })
    }

    /// The secondary colour a document starts with: the most recent colour other than `primary`,
    /// else the palette's second ink (its first with only one).
    public static func defaultSecondary(primary: UInt32, recents: [UInt32], palette: [UInt32]) -> UInt32 {
        if let recent = recents.first(where: { $0 & 0xFF_FFFF != primary & 0xFF_FFFF }) { return recent }
        return palette.count > 1 ? palette[1] : palette.first ?? primary
    }

    /// The colour a role paints with: with "Two hands, two colours" off, both hands primary.
    public static func colour(for role: PaintRole, primary: UInt32, secondary: UInt32, twoColours: Bool) -> UInt32 {
        twoColours && role == .secondary ? secondary : primary
    }
}

/// Step HM2: a document's two paint colours (sRGB 0xRRGGBB).
public struct HandColourPair: Sendable, Equatable {
    public var primary: UInt32
    public var secondary: UInt32

    public init(primary: UInt32, secondary: UInt32) {
        self.primary = primary
        self.secondary = secondary
    }

    public subscript(role: PaintRole) -> UInt32 {
        get { role == .primary ? primary : secondary }
        set { if role == .primary { primary = newValue & 0xFF_FFFF } else { secondary = newValue & 0xFF_FFFF } }
    }

    /// A quick menu item picked by a hand painting as `role`: a colour item sets that hand's colour
    /// only. Returns the step it makes (nil: not a colour item, or no change).
    public mutating func pick(_ item: QuickMenuItem, role: PaintRole) -> PaintColourStep? {
        guard item.isEnabled, case let .colour(hex) = item.kind else { return nil }
        let before = self[role]
        self[role] = hex
        return before == self[role] ? nil : PaintColourStep(which: role.rawValue, before: before, after: self[role])
    }
}
