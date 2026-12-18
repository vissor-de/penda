import Foundation
import Testing
@testable import PendaEngine
import PendaScenes

/// Step 4.6: the physics panel. Every control is bound to a parameter the material has; the
/// bundled values are inside the ranges and applying them changes nothing; Reset gives the bundled
/// material back exactly; presets apply within range; a change undoes and redoes exactly.
@Suite("Physics panel")
struct PhysicsTests {
    static let library = MaterialLibrary()
    static let materialIDs = ["water", "honey", "milk-in-tea", "oil-on-water", "marbling", "suminagashi",
                              "watercolour-paper", "rice-paper", "silk", "canvas", "linen"]

    static func ids(_ id: String) -> [String] {
        PhysicsCatalog.parameterIDs(materialID: id, material: library.material(id: id).params)
    }

    /// Every control on every tab names a parameter the material has.
    @Test(arguments: materialIDs)
    func everyControlIsBound(_ id: String) throws {
        let bundled = Self.library.material(id: id).params
        let panel = PhysicsCatalog.panel(for: id)
        let controls = panel.material.controls + PhysicsCatalog.inks(for: bundled).controls + PhysicsCatalog.light(for: bundled).controls
        #expect(!panel.material.controls.isEmpty)
        for control in controls {
            let parameter = try #require(PhysicsParameters.parameter(control.parameter), "\(id) \(control.label)")
            #expect(parameter.value(in: bundled, bundled: bundled) != nil, "\(id) \(control.label): \(control.parameter) missing")
        }
        for preset in panel.presets {
            for key in preset.positions.keys {
                #expect(PhysicsParameters.parameter(key)?.value(in: bundled, bundled: bundled) != nil, "\(id) preset \(preset.name): \(key)")
            }
        }
        #expect(Set(panel.presets.map(\.id)).count == panel.presets.count)
    }

    /// The bundled values lie in every range, and setting them is the identity: the panel left
    /// alone keeps the material (so every pinned hash) exactly.
    @Test(arguments: materialIDs)
    func bundledValuesAreInRangeAndUnchanged(_ id: String) throws {
        let bundled = Self.library.material(id: id).params
        let values = PhysicsParameters.values(Self.ids(id), in: bundled, bundled: bundled)
        for (key, value) in values {
            let range = try #require(PhysicsParameters.parameter(key)).range
            #expect(range.contains(value), "\(id) \(key) = \(value) outside \(range)")
        }
        #expect(PhysicsParameters.applying(values, to: bundled, bundled: bundled) == bundled)
    }

    /// Reset: after any changes, the bundled values give the bundled material back exactly.
    @Test(arguments: materialIDs)
    func resetRestoresBundled(_ id: String) throws {
        let bundled = Self.library.material(id: id).params
        let ids = Self.ids(id)
        var changed = bundled
        for (index, key) in ids.enumerated() {
            let parameter = try #require(PhysicsParameters.parameter(key))
            parameter.set(parameter.value(at: index.isMultiple(of: 2) ? 0.9 : 0.1), in: &changed, bundled: bundled)
        }
        #expect(changed != bundled)
        let reset = PhysicsParameters.applying(PhysicsParameters.values(ids, in: bundled, bundled: bundled), to: changed, bundled: bundled)
        #expect(reset == bundled)
    }

    /// Each preset's values are within range and change the material; applied, they read back.
    @Test(arguments: materialIDs)
    func presetsApply(_ id: String) throws {
        let bundled = Self.library.material(id: id).params
        let panel = PhysicsCatalog.panel(for: id)
        #expect(panel.presets.count == 6)
        for preset in panel.presets {
            let values = PhysicsCatalog.values(of: preset, materialID: id)
            #expect(!values.isEmpty)
            let applied = PhysicsParameters.applying(values, to: bundled, bundled: bundled)
            for (key, value) in values {
                let parameter = try #require(PhysicsParameters.parameter(key))
                #expect(parameter.range.contains(value))
                let read = try #require(parameter.value(in: applied, bundled: bundled))
                #expect(abs(read - value) <= max(abs(value) * 1e-5, 1e-5), "\(id) \(preset.name) \(key)")
            }
        }
    }

    /// No dead controls ship (step 4.6): nothing is left unwired on any material or the Inks tab.
    @Test func nothingUnwired() {
        for id in Self.materialIDs { #expect(PhysicsCatalog.panel(for: id).unwired.isEmpty, "\(id)") }
        #expect(PhysicsCatalog.inksUnwired.isEmpty)
        #expect(PhysicsCatalog.panel(for: "milk-in-tea").links.map(\.label) == ["Milk weight"])
    }

    /// Canvas's Wetness and Blending are the paint's deposit wetness and wet pickup rate, which
    /// were shader constants: their defaults are those constants, and a file need not state them.
    @Test func paintDefaultsAreTheOldConstants() throws {
        for id in ["canvas", "linen"] {
            let paint = try #require(Self.library.material(id: id).params.paint)
            #expect(paint.pickupRate == 0.8 && paint.depositWetness == 1)
        }
        let encoded = try JSONEncoder().encode(Self.library.material(id: "canvas").params.paint)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("pickupRate"))
    }

    /// Slider positions and values round-trip, on linear and log scales.
    @Test func fractionsRoundTrip() throws {
        for parameter in PhysicsParameters.all where !parameter.isSwitch {
            for fraction in [0.0, 0.25, 0.5, 1] {
                let value = parameter.value(at: fraction)
                #expect(abs(parameter.fraction(of: value) - fraction) < 1e-4, "\(parameter.id) \(fraction)")
            }
        }
    }

    /// Tea strength scales the tea's depth from the bundled colour and comes back exactly at 1.
    @Test func teaStrength() throws {
        let bundled = Self.library.material(id: "milk-in-tea").params
        let tea = try #require(PhysicsParameters.parameter("tea"))
        var stronger = bundled
        tea.set(1.3, in: &stronger, bundled: bundled)
        #expect(stronger.mediumColor.z < bundled.mediumColor.z)
        tea.set(1, in: &stronger, bundled: bundled)
        #expect(stronger == bundled)
        #expect(tea.value(in: Self.library.material(id: "canvas").params, bundled: Self.library.material(id: "canvas").params) != nil)
    }
}

/// GPU parts: undo and redo of a change, the untouched panel's water hash, and the late range
/// ends. Every parameter's range ends are checked in the PhysicsRange parts below (step R1).
@Suite("Physics on the GPU", .serialized, .gpuHeavy)
struct PhysicsGPUTests {
    /// A change is one undo step named after it; undo gives back the canvas and the values before,
    /// redo the canvas when undo was pressed and the values after. A slider's drag is one step.
    @Test func changeUndoesAndRedoesExactly() throws {
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: "water"))
        session.inkSlot = 0
        UndoTests.gesture(session, id: 1, tool: .dropper, from: SIMD2(1900, 900), to: SIMD2(1900, 900))
        try session.run(until: 1)
        let bundled = session.material
        let before = try session.stateHash()
        try session.changePhysics(["viscosity": 20], name: "Change Thickness")
        try session.changePhysics(["viscosity": 40], name: "Change Thickness")
        #expect(session.undoName == "Change Thickness")
        #expect(session.material.viscosity == 40)
        try session.run(until: 2)
        let pressed = try session.stateHash()
        let afterMaterial = session.material
        #expect(try session.undo() == "Change Thickness")
        #expect(session.material == bundled, "undo puts the values before back")
        #expect(try session.stateHash() == before)
        #expect(session.undoCount == 1, "the drag was one step")
        #expect(try session.redo() == "Change Thickness")
        #expect(session.material == afterMaterial)
        #expect(try session.stateHash() == pressed)
        // Another parameter is another step.
        try session.changePhysics(["vorticity": 6], name: "Change Swirl")
        #expect(session.undoCount == 3)
        // A preset is one step, whatever it sets.
        let stormy = try #require(PhysicsCatalog.panel(for: "water").presets.first { $0.id == "stormy" })
        try session.changePhysics(PhysicsCatalog.values(of: stormy, materialID: "water"), name: "Apply Stormy")
        #expect(session.undoCount == 4)
        try session.undo()
        #expect(session.material.vorticity == 6)
    }

    /// The untouched panel: setting every value to its bundled one changes nothing, and Water's
    /// drops still render to the pinned hash.
    @Test func defaultsKeepTheWaterHash() throws {
        let session = try OffscreenSession(definition: MaterialLibrary().material(id: "water"))
        let ids = PhysicsCatalog.parameterIDs(materialID: "water", material: session.material)
        try session.changePhysics(PhysicsParameters.values(ids, in: session.material, bundled: session.bundledMaterial), name: "Reset")
        #expect(session.undoCount == 0, "no change, no step")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        try SceneMeasures.play(Scenes.drops, on: session, times: Scenes.drops.frameTimes) { _, session in
            for value in try session.render(width: 1920, height: 1080) {
                hash = (hash ^ UInt64(value)) &* 0x0000_0100_0000_01b3
            }
        }
        #expect(hash == HoneyTests.waterDropsHash)
    }

    /// Parameters whose quantity is not meant to be kept: fading ink fades.
    static let unkept: Set<String> = ["inkFade"]

    /// The ends changed or added after the 4.6 sweep (step 4.7's close of 4.6): canvas Wetness and
    /// Blending, oil's Merge at its new top of 1.
    @Test(arguments: [("canvas", "paint.depositWetness"), ("canvas", "paint.pickupRate"), ("oil on water", "oil.interfaceWidth")])
    func lateRangeEndsAreStable(_ name: String, _ id: String) throws {
        let item = try #require(UndoTests.cases.first { $0.name == name })
        try Self.checkEnds(item, ids: [id])
    }

    static func checkEnds(_ item: UndoTests.Case, ids: [String]) throws {
        let size = OffscreenSession.canvas
        let limit = QualityTierTests.keptLimit(QualityTierTests.Standard(name: item.name, definition: item.definition, scene: ""))
        let base = try CanvasSizeTests.played(item, size: size)
        for id in ids {
            let parameter = try #require(PhysicsParameters.parameter(id))
            var sessions = [base.session]
            var line = "PHYSICS-RANGE \(item.name) \(id)"
            for end in [parameter.range.lowerBound, parameter.range.upperBound] {
                var changed = item
                changed = UndoTests.Case(name: item.name, definition: Self.with(item.definition, id, end), tools: item.tools)
                let run = try CanvasSizeTests.played(changed, size: size)
                let change = abs(run.kept.1 - run.kept.0) / max(abs(run.kept.0), 1e-9)
                #expect(run.finite, "\(item.name) \(id) = \(end): not finite")
                if !Self.unkept.contains(id) {
                    #expect(change <= limit, "\(item.name) \(id) = \(end): kept \(run.kept.0) → \(run.kept.1)")
                }
                line += String(format: " · %g: finite %@ kept %.4f%%", end, run.finite ? "yes" : "NO", change * 100)
                sessions.append(run.session)
            }
            var costs = Array(repeating: [Double](), count: sessions.count)
            for round in 0..<70 {
                for index in sessions.indices {
                    let ms = try sessions[index].timedFrame(width: CanvasSizeTests.drawable.width, height: CanvasSizeTests.drawable.height)
                    if round >= 15 { costs[index].append(ms) }
                }
            }
            let medians = costs.map { $0.sorted()[$0.count / 2] }
            let budget = max(6, medians[0] * 1.1)
            line += String(format: " · ms bundled %.2f low %.2f high %.2f (budget %.2f)", medians[0], medians[1], medians[2], budget)
            print(line)
            #expect(medians[1] <= budget && medians[2] <= budget, "\(item.name) \(id): \(medians) ms over \(budget)")
        }
    }

    /// `definition` with one parameter at `value`.
    static func with(_ definition: MaterialDefinition, _ id: String, _ value: Float) -> MaterialDefinition {
        var result = definition
        let bundled = definition.params
        PhysicsParameters.parameter(id)?.set(value, in: &result.params, bundled: bundled)
        return result
    }
}

// MARK: - Range ends, in parts (step R1)

/// Each parameter at both ends of its range, on each material that has it: the case's gestures
/// stay finite and keep what they must within the material's limit, and a frame costs at most the
/// larger of the 6 ms budget and the bundled frame plus 10 %. Step R1: the 105 parameters took
/// about 30 minutes as one suite (up to 22.5 s each; no case waits), over the 5 minute limit, so
/// they run in 17 suites of under 3 minutes: a slice of at most 6 parameters of a slow material
/// each, and the four quick materials (marbling, suminagashi, canvas, linen) whole together.
enum PhysicsRange {
    struct Part: CustomStringConvertible, Sendable {
        let name: String
        let ids: [String]
        var description: String { "\(name) \(ids.first ?? "")…" }
    }

    static let quick: Set<String> = ["marbling", "suminagashi", "canvas", "linen"]

    static func ids(_ item: UndoTests.Case) -> [String] {
        PhysicsCatalog.parameterIDs(materialID: item.definition.id, material: item.definition.params)
            .filter { !["light.directionDegrees", "light.softStudioLight"].contains($0) }
    }

    /// The parts, in order: each slow material's parameters in even slices of at most 6, then the
    /// quick materials whole.
    static let parts: [[Part]] = {
        var result: [[Part]] = []
        for item in UndoTests.cases where !quick.contains(item.name) {
            let all = ids(item)
            let count = (all.count + 5) / 6
            for slice in 0..<count {
                let range = all.count * slice / count..<all.count * (slice + 1) / count
                result.append([Part(name: item.name, ids: Array(all[range]))])
            }
        }
        result.append(UndoTests.cases.filter { quick.contains($0.name) }.map { Part(name: $0.name, ids: ids($0)) })
        return result
    }()

    static func check(_ part: Part) throws {
        let item = try #require(UndoTests.cases.first { $0.name == part.name })
        try PhysicsGPUTests.checkEnds(item, ids: part.ids)
    }
}

/// The parts cover every material's parameters once.
@Suite("Physics range parts")
struct PhysicsRangePartsTests {
    @Test func partsCoverEveryParameterOnce() {
        #expect(PhysicsRange.parts.count == 17)
        for item in UndoTests.cases {
            let covered = PhysicsRange.parts.flatMap { $0 }.filter { $0.name == item.name }.flatMap(\.ids)
            #expect(covered == PhysicsRange.ids(item), "\(item.name)")
        }
    }
}

@Suite("Physics range ends 01", .serialized, .gpuHeavy)
struct PhysicsRange01Tests {
    @Test(arguments: PhysicsRange.parts[0]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 02", .serialized, .gpuHeavy)
struct PhysicsRange02Tests {
    @Test(arguments: PhysicsRange.parts[1]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 03", .serialized, .gpuHeavy)
struct PhysicsRange03Tests {
    @Test(arguments: PhysicsRange.parts[2]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 04", .serialized, .gpuHeavy)
struct PhysicsRange04Tests {
    @Test(arguments: PhysicsRange.parts[3]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 05", .serialized, .gpuHeavy)
struct PhysicsRange05Tests {
    @Test(arguments: PhysicsRange.parts[4]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 06", .serialized, .gpuHeavy)
struct PhysicsRange06Tests {
    @Test(arguments: PhysicsRange.parts[5]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 07", .serialized, .gpuHeavy)
struct PhysicsRange07Tests {
    @Test(arguments: PhysicsRange.parts[6]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 08", .serialized, .gpuHeavy)
struct PhysicsRange08Tests {
    @Test(arguments: PhysicsRange.parts[7]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 09", .serialized, .gpuHeavy)
struct PhysicsRange09Tests {
    @Test(arguments: PhysicsRange.parts[8]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 10", .serialized, .gpuHeavy)
struct PhysicsRange10Tests {
    @Test(arguments: PhysicsRange.parts[9]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 11", .serialized, .gpuHeavy)
struct PhysicsRange11Tests {
    @Test(arguments: PhysicsRange.parts[10]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 12", .serialized, .gpuHeavy)
struct PhysicsRange12Tests {
    @Test(arguments: PhysicsRange.parts[11]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 13", .serialized, .gpuHeavy)
struct PhysicsRange13Tests {
    @Test(arguments: PhysicsRange.parts[12]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 14", .serialized, .gpuHeavy)
struct PhysicsRange14Tests {
    @Test(arguments: PhysicsRange.parts[13]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 15", .serialized, .gpuHeavy)
struct PhysicsRange15Tests {
    @Test(arguments: PhysicsRange.parts[14]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 16", .serialized, .gpuHeavy)
struct PhysicsRange16Tests {
    @Test(arguments: PhysicsRange.parts[15]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}

@Suite("Physics range ends 17", .serialized, .gpuHeavy)
struct PhysicsRange17Tests {
    @Test(arguments: PhysicsRange.parts[16]) func rangeEndsAreStable(_ part: PhysicsRange.Part) throws { try PhysicsRange.check(part) }
}
