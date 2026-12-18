import CoreGraphics
import Foundation

// MARK: - Step MS1: magnetic rails

/// A rail the hand pointer can be captured by (MS1), built from the chrome layout: a row of
/// buttons (the top row of bars, or a dock on its own row), a column (a persistent side panel),
/// or a free 2D sheet (an open popover, menu or sheet with a grid of controls).
///
/// While captured, the pointer moves along the rail (relative, in hand units) with the cross-axis
/// fixed to the rail's centre line; a free rail moves in both axes inside its frame.
public struct HandRail: Sendable, Equatable {
    public enum Axis: Sendable, Equatable {
        case horizontal
        case vertical
        case free
    }

    /// "top", "dock2" (another row: a second dock row or a bottom dock), "side", "sheet"; a second
    /// rail of a kind gets a number ("side2", "sheet2").
    public var id: String
    public var axis: Axis
    /// The rail's targets, in order along the axis (free: as the chrome lists them).
    public var targets: [HandChrome.Target]
    /// What captures the hand (each grown by `regionGrowth`): the bars of a row, a panel, a sheet.
    public var regions: [CGRect]
    /// The cross-axis centre line: a row's y, a column's x (free: unused).
    public var line: CGFloat
    /// The pointer's room: along the axis, the first target to the last plus `extentMargin`; a
    /// free rail's frame.
    public var bounds: CGRect
    /// The cross-axis direction toward the canvas: +1 (down or right) or -1 (up or left).
    public var canvasSide: CGFloat
    /// The open menu this rail is, if any.
    public var menuID: String?
    /// Along the axis (rows and columns): each target's span, its extent with overlapping
    /// neighbours split at the midpoint of their centres (a badge on a swatch keeps its own part).
    public var zones: [(id: String, span: ClosedRange<CGFloat>)] = []

    public static func == (a: HandRail, b: HandRail) -> Bool {
        a.id == b.id && a.axis == b.axis && a.targets == b.targets && a.regions == b.regions && a.line == b.line
            && a.bounds == b.bounds && a.canvasSide == b.canvasSide && a.menuID == b.menuID && a.zone == b.zone
    }

    /// Step MS1: the target whose zone along the axis holds `along` (rows: x, columns: y).
    public func zone(at along: CGFloat, margin: CGFloat = 0) -> String? {
        zones.first { ($0.span.lowerBound - margin...$0.span.upperBound + margin).contains(along) }?.id
    }

    public func zone(of id: String) -> ClosedRange<CGFloat>? { zones.first { $0.id == id }?.span }

    static func zones(_ targets: [HandChrome.Target], vertical: Bool) -> [(id: String, span: ClosedRange<CGFloat>)] {
        let ordered = targets.sorted { (vertical ? $0.centre.y : $0.centre.x) < (vertical ? $1.centre.y : $1.centre.x) }
        func low(_ t: HandChrome.Target) -> CGFloat { vertical ? t.frame.minY : t.frame.minX }
        func high(_ t: HandChrome.Target) -> CGFloat { vertical ? t.frame.maxY : t.frame.maxX }
        func centre(_ t: HandChrome.Target) -> CGFloat { vertical ? t.centre.y : t.centre.x }
        return ordered.indices.map { i in
            var lo = low(ordered[i]), hi = high(ordered[i])
            if i > 0, high(ordered[i - 1]) > lo { lo = max(lo, (centre(ordered[i - 1]) + centre(ordered[i])) / 2) }
            if i + 1 < ordered.count, low(ordered[i + 1]) < hi { hi = min(hi, (centre(ordered[i]) + centre(ordered[i + 1])) / 2) }
            return (ordered[i].id, lo...max(lo, hi))
        }
    }

    /// Targets that sit mostly inside a larger one (a badge) do not decide a row or a column.
    static func primary(_ targets: [HandChrome.Target]) -> [HandChrome.Target] {
        let kept = targets.filter { t in
            let area = t.frame.width * t.frame.height
            return !targets.contains { o in
                o.id != t.id && o.frame.width * o.frame.height > area && {
                    let i = o.frame.intersection(t.frame)
                    return !i.isNull && i.width * i.height > area / 2
                }()
            }
        }
        return kept.isEmpty ? targets : kept
    }

    /// Targets whose centres are this close across the axis are one row (or one column).
    public static let rowTolerance: CGFloat = 12
    /// The pointer may run this far past the first and last targets.
    public static let extentMargin: CGFloat = 8
    /// A rail captures the absolute pointer this far round its regions.
    public static let regionGrowth: CGFloat = 24

    /// Step MS2: what captures the absolute pointer: the top row to 100 pt under its bottom edge
    /// and anywhere above; a second dock row 60 pt above and below; a bottom dock to 100 pt over
    /// its top edge and anywhere below; a side panel to 60 pt out from its canvas-side edge and
    /// anywhere over it; a sheet 24 pt round it. Along a row (and down a panel) 24 pt past its ends.
    public var zone: [CGRect] = []

    /// Step MS2: the top row's zone reaches this far under it, and a bottom dock's over it...
    public static let topReach: CGFloat = 100
    /// ...a second dock row's this far above and below, and a side panel's out from its edge.
    public static let rowReach: CGFloat = 60
    public static let sideReach: CGFloat = 60
    static let far: CGFloat = 100_000

    /// Whether the absolute pointer is in this rail's capture zone.
    public func captures(_ point: CGPoint) -> Bool { zone.contains { $0.contains(point) } }

    /// How far the point is from the rail's own regions (0 inside one).
    public func distance(to point: CGPoint) -> CGFloat {
        regions.map { r in hypot(max(r.minX - point.x, 0, point.x - r.maxX), max(r.minY - point.y, 0, point.y - r.maxY)) }.min() ?? .infinity
    }

    /// Step MS2: the rail that captures `point`: of those whose zones hold it, the nearest by its
    /// own regions (a sheet or a panel over the top row's zone wins where it is).
    public static func capturing(_ point: CGPoint, in rails: [HandRail]) -> HandRail? {
        rails.filter { $0.captures(point) }.min { $0.distance(to: point) < $1.distance(to: point) }
    }

    /// The zone for this rail's kind, from its regions.
    mutating func makeZone() {
        let g = Self.regionGrowth
        guard let first = regions.first else { return }
        let union = regions.dropFirst().reduce(first) { $0.union($1) }
        switch axis {
        case .free:
            zone = regions.map { $0.insetBy(dx: -g, dy: -g) }
        case .horizontal:
            let left = union.minX - g, width = union.width + 2 * g
            if id == "top" {
                zone = [CGRect(x: left, y: -Self.far, width: width, height: Self.far + union.maxY + Self.topReach)]
            } else if canvasSide < 0 {
                zone = [CGRect(x: left, y: union.minY - Self.topReach, width: width, height: Self.far)]
            } else {
                zone = [CGRect(x: left, y: union.minY - Self.rowReach, width: width, height: union.height + 2 * Self.rowReach)]
            }
        case .vertical:
            let top = union.minY - g, height = union.height + 2 * g
            zone = [canvasSide < 0
                ? CGRect(x: union.minX - Self.sideReach, y: top, width: Self.far, height: height)
                : CGRect(x: -Self.far, y: top, width: Self.far + union.maxX + Self.sideReach, height: height)]
        }
    }

    /// The target nearest `point` and where the captured pointer starts for it: its centre along
    /// the axis, the cross-axis on the line (free: the centre).
    public func snap(_ point: CGPoint) -> (point: CGPoint, target: HandChrome.Target?) {
        guard let target = targets.min(by: { $0.distance(to: point) < $1.distance(to: point) }) else {
            return (clamp(point), nil)
        }
        // Rows and columns: the snapped point lies in the target's own zone (a badge's centre may
        // sit in its larger neighbour's).
        if axis != .free, let span = zone(of: target.id) {
            let along = (span.lowerBound + span.upperBound) / 2
            return (axis == .horizontal ? CGPoint(x: along, y: line) : CGPoint(x: line, y: along), target)
        }
        switch axis {
        case .horizontal: return (CGPoint(x: target.centre.x, y: line), target)
        case .vertical: return (CGPoint(x: line, y: target.centre.y), target)
        case .free: return (target.centre, target)
        }
    }

    /// `point` kept to the rail: along the axis inside its extent, across on the line (free:
    /// inside its frame).
    public func clamp(_ point: CGPoint) -> CGPoint {
        let x = min(max(point.x, bounds.minX), bounds.maxX)
        let y = min(max(point.y, bounds.minY), bounds.maxY)
        switch axis {
        case .horizontal: return CGPoint(x: x, y: line)
        case .vertical: return CGPoint(x: line, y: y)
        case .free: return CGPoint(x: x, y: y)
        }
    }

    /// The rails of a chrome layout. Open menus are free rails. Every other region's targets
    /// (those whose centre is inside it) make a row when their centres' y agree within 12 pt (rows
    /// at one height across regions join: the document bar, dock and action bar on one row), a
    /// column when their x agree, else a free sheet. The highest row in the upper half of the hand
    /// area is "top"; other rows are "dock2".
    public static func build(_ chrome: HandChrome) -> [HandRail] {
        var rails: [HandRail] = []
        var claimed = Set<String>()
        var counts: [String: Int] = [:]
        func name(_ base: String) -> String {
            counts[base, default: 0] += 1
            return counts[base]! == 1 ? base : "\(base)\(counts[base]!)"
        }
        let middle = CGPoint(x: chrome.handArea.midX, y: chrome.handArea.midY)
        func side(_ value: CGFloat, toward: CGFloat) -> CGFloat { toward >= value ? 1 : -1 }

        for menu in chrome.menus {
            let targets = chrome.targets.filter { !claimed.contains($0.id) && (menu.items.contains($0.id) || menu.frame.contains($0.centre)) }
            claimed.formUnion(targets.map(\.id))
            rails.append(HandRail(id: name("sheet"), axis: .free, targets: targets, regions: [menu.frame], line: 0,
                                  bounds: menu.frame, canvasSide: 1, menuID: menu.id))
        }
        var rows: [(y: CGFloat, regions: [CGRect], targets: [HandChrome.Target])] = []
        for region in chrome.regions where !chrome.menus.contains(where: { $0.frame == region }) {
            let targets = chrome.targets.filter { !claimed.contains($0.id) && region.contains($0.centre) }
            guard !targets.isEmpty else { continue }
            claimed.formUnion(targets.map(\.id))
            let deciding = primary(targets)
            let ys = deciding.map(\.centre.y), xs = deciding.map(\.centre.x)
            if ys.max()! - ys.min()! <= rowTolerance {
                let y = ys.reduce(0, +) / CGFloat(ys.count)
                if let index = rows.firstIndex(where: { abs($0.y - y) <= rowTolerance }) {
                    rows[index].regions.append(region)
                    rows[index].targets += targets
                    let all = primary(rows[index].targets).map(\.centre.y)
                    rows[index].y = all.reduce(0, +) / CGFloat(all.count)
                } else {
                    rows.append((y, [region], targets))
                }
            } else if xs.max()! - xs.min()! <= rowTolerance {
                let x = xs.reduce(0, +) / CGFloat(xs.count)
                let ordered = targets.sorted { $0.centre.y < $1.centre.y }
                let top = ordered.map(\.frame.minY).min()! - extentMargin, bottom = ordered.map(\.frame.maxY).max()! + extentMargin
                var rail = HandRail(id: name("side"), axis: .vertical, targets: ordered, regions: [region], line: x,
                                    bounds: CGRect(x: x, y: top, width: 0, height: bottom - top),
                                    canvasSide: side(x, toward: middle.x))
                rail.zones = zones(ordered, vertical: true)
                rails.append(rail)
            } else {
                rails.append(HandRail(id: name("sheet"), axis: .free, targets: targets, regions: [region], line: 0,
                                      bounds: region, canvasSide: 1))
            }
        }
        var top = rows.filter { $0.y < middle.y }.map(\.y).min()
        var docks = 1
        for row in rows.sorted(by: { $0.y < $1.y }) {
            let ordered = row.targets.sorted { $0.centre.x < $1.centre.x }
            let left = ordered.map(\.frame.minX).min()! - extentMargin, right = ordered.map(\.frame.maxX).max()! + extentMargin
            let id: String
            if let y = top, y == row.y {
                id = "top"
                top = nil
            } else {
                docks += 1
                id = "dock\(docks)"
            }
            var rail = HandRail(id: id, axis: .horizontal, targets: ordered, regions: row.regions, line: row.y,
                                bounds: CGRect(x: left, y: row.y, width: right - left, height: 0),
                                canvasSide: side(row.y, toward: middle.y))
            rail.zones = zones(ordered, vertical: false)
            rails.append(rail)
        }
        for index in rails.indices { rails[index].makeZone() }
        return rails
    }
}

/// Step MS1: a captured hand's movement this frame: its raw index knuckle (Vision's image
/// coordinates) and its size (HD1's smoothed hand unit, raw image units).
public struct HandRailMotion: Sendable, Equatable {
    public var knuckle: SIMD2<Double>
    public var unit: Double

    public init(knuckle: SIMD2<Double>, unit: Double) {
        self.knuckle = knuckle
        self.unit = unit
    }
}
