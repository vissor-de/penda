import Foundation
@testable import PendaEngine
import Testing

/// Step 4.7: pause and slow motion run the simulation on its own clock.
@Suite("Simulation clock")
struct SimulationClockTests {
    @Test func normalSpeedIsTheWallClock() {
        var clock = SimulationClock()
        for index in 1...10 {
            let now = 100 + Double(index) / 120
            let frame = clock.frame(now: now, elapsed: 1.0 / 120, speed: .normal)
            #expect(frame.start == now - 1.0 / 120 && frame.end == now, "no change for a canvas that never paused")
            #expect(frame.time(ofWall: now - 0.001) == now - 0.001)
        }
        #expect(clock.lag == 0)
    }

    @Test func pauseFreezesAndResumesWithoutAJump() {
        var clock = SimulationClock()
        var now = 10.0
        let step = 1.0 / 120
        var last = clock.frame(now: now, elapsed: step, speed: .normal)
        for _ in 0..<120 {
            now += step
            let frame = clock.frame(now: now, elapsed: step, speed: .paused)
            #expect(frame.elapsed == 0, "paused: time stands still")
            #expect(frame.start == last.end)
            last = frame
        }
        now += step
        let resumed = clock.frame(now: now, elapsed: step, speed: .normal)
        #expect(resumed.start == last.end, "resume carries on from where it stopped")
        #expect(abs(resumed.elapsed - step) < 1e-12)
        #expect(abs(clock.lag - 1) < 1e-9, "the second paused is the lag behind the wall")
    }

    @Test func slowMotionRunsAQuarter() {
        var clock = SimulationClock()
        var now = 5.0
        var simulated = 0.0
        for _ in 0..<240 {
            now += 1.0 / 120
            simulated += clock.frame(now: now, elapsed: 1.0 / 120, speed: .slow).elapsed
        }
        #expect(abs(simulated - 0.5) < 1e-9, "2 s of wall time is 0.5 s of simulation")
        let frame = clock.frame(now: now + 0.01, elapsed: 0.01, speed: .slow)
        #expect(abs(frame.time(ofWall: now + 0.004) - (frame.start + 0.001)) < 1e-12)
    }

    /// Paused, contacts on the canvas wait; hovers and ends pass.
    @Test func pausedDropsTouches() {
        var clock = SimulationClock()
        let frame = clock.frame(now: 2, elapsed: 0.01, speed: .paused)
        let touch = Contact(id: 1, position: .zero, velocity: .zero, touching: true, pressure: 1, tool: .dropper, source: .mouse,
                            timestamp: 1.995)
        var hover = touch
        hover.touching = false
        let events = PendaRenderer.simulationEvents([.update(touch), .update(hover), .ended(id: 1, timestamp: 1.996)],
                                                    frame: frame, speed: .paused)
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.timestamp == frame.start })
    }

    /// The same gestures at the same simulation times give the same state, whatever the wall
    /// clock did: one run at normal speed, one that pauses for a second and draws its stroke in
    /// slow motion (four times as long on the wall).
    @Test(.gpuHeavy) func pauseAndSlowMotionAreDeterministic() throws {
        let plain = try OffscreenSession(definition: .water, canvas: OffscreenSession.canvas)
        let timed = try OffscreenSession(definition: .water, canvas: OffscreenSession.canvas)
        // A stroke at simulation times 0.5 ... 0.75 s (half a step in, as the undo tests', so no
        // sample sits on a step's edge).
        let start = 0.5 + OffscreenSession.timeStep / 2, seconds = 0.25, samples = 30
        func contact(_ index: Int, time: Double, touching: Bool) -> ContactEvent {
            let share = Float(index) / Float(samples)
            return .update(Contact(id: 7, position: SIMD2(1500, 900) + SIMD2(600, 200) * share, velocity: SIMD2(2400, 800),
                                   touching: touching, pressure: 0.8, tool: .finger, source: .pencil, timestamp: time))
        }
        // Normal speed: the wall is simulation time.
        var stroke: [ContactEvent] = (0...samples).map { contact($0, time: start + seconds * Double($0) / Double(samples), touching: true) }
        stroke.append(contact(samples, time: start + seconds + 0.001, touching: false))
        stroke.append(.ended(id: 7, timestamp: start + seconds + 0.001))
        for event in stroke { plain.push(event) }
        try plain.run(until: 2)

        // The other: paused for the wall's 0.2 ... 1.2 s, then slow motion from wall 1.4 s, where
        // simulation time is 0.4; its samples come four times slower on the wall.
        var clock = SimulationClock()
        var mapped: [Double] = []
        let frameStep = 1.0 / 120
        var wall = 0.0
        var waiting: [ContactEvent] = (0...samples).map {
            contact($0, time: 1.4 + 4 * (start - 0.4 + seconds * Double($0) / Double(samples)), touching: true)
        }
        let release = 1.4 + 4 * (start - 0.4 + seconds + 0.001)
        waiting.append(contact(samples, time: release, touching: false))
        waiting.append(.ended(id: 7, timestamp: release))
        while true {
            wall += frameStep
            let speed: SimulationClock.Speed = wall > 0.2 && wall <= 1.2 ? .paused : wall > 1.4 && wall <= release + 0.05 ? .slow : .normal
            let frame = clock.frame(now: wall, elapsed: frameStep, speed: speed)
            let arrived = waiting.filter { $0.timestamp <= wall }
            waiting.removeAll { $0.timestamp <= wall }
            for event in PendaRenderer.simulationEvents(arrived, frame: frame, speed: speed) {
                timed.push(event)
                mapped.append(event.timestamp)
            }
            try timed.run(until: frame.end)
            if frame.end >= 2 - frameStep / 4 { break }
        }
        try timed.run(until: 2)
        let expected = stroke.map(\.timestamp)
        #expect(mapped.count == expected.count)
        #expect(zip(mapped, expected).allSatisfy { abs($0 - $1) < 1e-9 }, "the same simulation times")
        #expect(abs(timed.time - plain.time) < 1e-9)
        #expect(try timed.stateHash() == plain.stateHash())
    }
}
