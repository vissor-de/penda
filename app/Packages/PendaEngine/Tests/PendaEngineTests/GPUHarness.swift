import Foundation
import Metal
import Testing
@testable import PendaEngine

/// Runs the simulation's kernels on the real GPU and reads fields back.
struct GPUHarness {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let simulation: FluidSimulation

    init(material: MaterialParams = .water, simShortSide: Int = FluidGrids.simShortSide) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        self.device = device
        queue = try #require(device.makeCommandQueue())
        let library = try EngineResources.makeLibrary(device: device)
        simulation = try FluidSimulation(device: device, library: library,
                                         canvas: GridSize(width: 3840, height: 2160), material: material,
                                         simShortSide: simShortSide)
        try run { simulation.encodeClear(into: $0) }
    }

    /// Encodes with `body`, commits and waits.
    func run(_ body: (FrameRecorder) -> Void) throws {
        let recorder = try #require(FrameRecorder(queue: queue, timer: nil, slot: 0))
        body(recorder)
        recorder.commit {}
        recorder.commandBuffer.waitUntilCompleted()
        #expect(recorder.commandBuffer.status == .completed)
    }

    /// Reads every texel of a half-float or 32-bit float texture as Float, all channels interleaved.
    func read(_ texture: any MTLTexture) throws -> [Float] {
        if texture.pixelFormat == .r32Float {
            return try readFloat32(texture)
        }
        let channels = try channelCount(texture)
        let bytesPerRow = texture.width * channels * MemoryLayout<Float16>.stride
        let buffer = try #require(device.makeBuffer(length: bytesPerRow * texture.height, options: .storageModeShared))
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                  to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * texture.height)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let count = texture.width * texture.height * channels
        let halves = buffer.contents().bindMemory(to: Float16.self, capacity: count)
        return (0..<count).map { Float(halves[$0]) }
    }

    private func readFloat32(_ texture: any MTLTexture) throws -> [Float] {
        let bytesPerRow = texture.width * MemoryLayout<Float>.stride
        let buffer = try #require(device.makeBuffer(length: bytesPerRow * texture.height, options: .storageModeShared))
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                  to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * texture.height)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let count = texture.width * texture.height
        let values = buffer.contents().bindMemory(to: Float.self, capacity: count)
        return Array(UnsafeBufferPointer(start: values, count: count))
    }

    /// Writes half-float values into a texture, all channels interleaved.
    func write(_ values: [Float], to texture: any MTLTexture) throws {
        let channels = try channelCount(texture)
        let bytesPerRow = texture.width * channels * MemoryLayout<Float16>.stride
        let halves = values.map { Float16($0) }
        let buffer = try #require(halves.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        })
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: bytesPerRow,
                  sourceBytesPerImage: bytesPerRow * texture.height,
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    private func channelCount(_ texture: any MTLTexture) throws -> Int {
        switch texture.pixelFormat {
        case .r16Float: 1
        case .rg16Float: 2
        case .rgba16Float: 4
        default: throw HarnessError.unsupportedFormat
        }
    }

    enum HarnessError: Error {
        case unsupportedFormat
    }
}


// MARK: - GPU gate and the timing suite

/// Tests share one GPU and run in parallel. GPU tests (`.gpuHeavy`) run alongside each other, at
/// most `maxHeavy` at a time: with every GPU suite at once, a long command buffer can starve past
/// the GPU watchdog ("GPU Hang"), and the recovery discards other tests' work in flight ("innocent
/// victim"), which made results drift. Timing (step 3.61) runs in its own suite after every other
/// suite has finished (`.timingLast`), so nothing measures while other work runs.
actor GPUGate {
    static let shared = GPUGate()
    static let maxHeavy = 3

    private var heavy = 0
    private var heavyWaiters: [CheckedContinuation<Void, Never>] = []

    func acquireHeavy() async {
        guard heavy >= Self.maxHeavy else {
            heavy += 1
            return
        }
        // Whoever releases counts this one in before resuming it.
        await withCheckedContinuation { heavyWaiters.append($0) }
    }

    func releaseHeavy() {
        heavy -= 1
        if !heavyWaiters.isEmpty {
            heavy += 1
            heavyWaiters.removeFirst().resume()
        }
    }
}

/// The suites of the main run that are under way (step 3.61). The timing suite starts once none
/// has been for a few seconds: every suite starts with the run, so by then all have finished.
actor MainRun {
    static let shared = MainRun()
    /// How long no suite may have run before the timing suite starts.
    static let quiet: Duration = .seconds(5)

    private var open = 0
    private var changed = ContinuousClock.now

    func enter() {
        open += 1
        changed = .now
    }

    func leave() {
        open -= 1
        changed = .now
    }

    func waitUntilFinished() async {
        while open > 0 || ContinuousClock.now - changed < Self.quiet {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

/// Runs a suite's tests as GPU work (`.gpuHeavy`: at most `GPUGate.maxHeavy` cases at a time),
/// or a suite of CPU tests (`.mainRun`); both count the suite as under way in the main run.
struct GPUGateTrait: TestTrait, SuiteTrait, TestScoping {
    let isHeavy: Bool

    var isRecursive: Bool { true }

    /// Every level: the suite and each test function (no case: counted in the main run) and each
    /// case (the heavy gate). By default a recursive suite trait scopes only the cases, so the main
    /// run never counted a suite and the timing suite started at once (found at 3.61).
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { self }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else {
            // The suite (or a test function's scope around its cases): counted while under way.
            await MainRun.shared.enter()
            let result = await Result { try await function() }
            await MainRun.shared.leave()
            return try result.get()
        }
        guard isHeavy, !GPUGateScope.holdsHeavy else {
            try await function()
            return
        }
        let gate = GPUGate.shared
        await gate.acquireHeavy()
        let result = await Result { try await GPUGateScope.$holdsHeavy.withValue(true) { try await function() } }
        await gate.releaseHeavy()
        try result.get()
    }
}

/// Which side of the gate the current test already holds, so nested scopes do not wait on
/// themselves.
enum GPUGateScope {
    @TaskLocal static var holdsHeavy = false
}

/// The timing suite (step 3.61): waits until every other suite has finished, then runs alone.
struct TimingLastTrait: SuiteTrait, TestScoping {
    var isRecursive: Bool { false }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        await MainRun.shared.waitUntilFinished()
        try await function()
    }
}

extension Result where Failure == any Error {
    init(catching body: () async throws -> Success) async {
        do {
            self = .success(try await body())
        } catch {
            self = .failure(error)
        }
    }
}

extension Trait where Self == GPUGateTrait {
    /// GPU work (usually a whole suite): at most `GPUGate.maxHeavy` cases at a time.
    static var gpuHeavy: Self { GPUGateTrait(isHeavy: true) }
    /// A suite of the main run without GPU work, so the timing suite waits for it too.
    static var mainRun: Self { GPUGateTrait(isHeavy: false) }
}

extension Trait where Self == TimingLastTrait {
    /// The timing suite: after every other suite, alone.
    static var timingLast: Self { TimingLastTrait() }
}
