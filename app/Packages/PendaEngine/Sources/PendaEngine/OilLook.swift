import Foundation

/// Steps OL1 and OL2: oil looks like oil. One switch for all of it, so the old pins can be proved:
/// lone drops stay round (rounder curvature normals), a drop of another colour inside a body stays
/// its own lens, water trapped where bodies merge fills in (OL2), and oil is shaded as a thin clear
/// lens over the water. Off: exactly as before OL1.
/// Step OL0: off by default; the shipped oil is the pre-OL1 oil (colours blend across bodies, no
/// rim, band or highlight). OL1 and OL2 stay here behind the switch.
public enum OilLook {
    nonisolated(unsafe) public static var ol1 = false
    /// The darker band inside each body's rim (OL2); off only to measure it.
    nonisolated(unsafe) public static var darkBand = true
}
