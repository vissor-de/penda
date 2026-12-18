import Metal

/// Groups of GPU passes timed separately and reported in the engine log.
enum PassGroup: Int, CaseIterable, Sendable {
    case splats
    case driftBuoyancy
    case curlVorticity
    case viscosity
    case divergence
    case pressure
    case gradient
    case advectVelocity
    case advectInk
    case inkSpread
    case ripples
    case paperFlow
    case paperWater
    case inkThickness
    /// Marbling's picture: its operations evaluated, antialiased and baked (step 3.43).
    case marbling
    case render

    var logKey: String {
        switch self {
        case .splats: "splats"
        case .driftBuoyancy: "drift_buoyancy"
        case .curlVorticity: "curl_vorticity"
        case .viscosity: "viscosity"
        case .divergence: "divergence"
        case .pressure: "pressure"
        case .gradient: "gradient"
        case .advectVelocity: "advect_velocity"
        case .advectInk: "advect_ink"
        case .inkSpread: "ink_spread"
        case .ripples: "ripples"
        case .paperFlow: "paper_flow"
        case .paperWater: "paper_water"
        case .inkThickness: "ink_thickness"
        case .marbling: "marbling"
        case .render: "render"
        }
    }
}

/// Measures GPU time per pass group.
///
/// Uses timestamp counters sampled at stage boundaries when the GPU supports them. Otherwise, in
/// Debug builds only, each pass group gets its own command buffer and is timed from that buffer's
/// GPU start and end. Release builds without counter support skip per-pass timing.
///
/// Results for a frame slot are read when the slot comes round again, after the in-flight
/// semaphore guarantees that frame has completed, so nothing here crosses threads.
final class PassTimer {
    enum Method: String {
        case stageBoundaryCounters = "stage boundary counters"
        case commandBufferPerGroup = "command buffer per group"
        case unavailable = "unavailable"
    }

    /// Room for 4 simulation steps of 9 groups plus the render pass, two samples each; step 3.61:
    /// room for a paper or marbling frame's passes too (more than 48 encoders a frame).
    static let samplesPerSlot = 512

    let method: Method

    fileprivate enum Record {
        case samples(PassGroup, start: Int, end: Int)
        case commandBuffer(PassGroup, any MTLCommandBuffer)
    }

    private let device: any MTLDevice
    private let sampleBuffer: (any MTLCounterSampleBuffer)?
    private var slots: [[Record]]
    private var totalTicks = [Double](repeating: 0, count: PassGroup.allCases.count)
    private var totalSeconds = [Double](repeating: 0, count: PassGroup.allCases.count)
    private var framesMeasured = 0
    private let calibrationStart: (cpu: MTLTimestamp, gpu: MTLTimestamp)

    init(device: any MTLDevice, slotCount: Int) {
        self.device = device
        slots = Array(repeating: [], count: slotCount)
        calibrationStart = Self.sampleTimestamps(device)

        if device.supportsCounterSampling(.atStageBoundary),
           let timestampSet = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) {
            let descriptor = MTLCounterSampleBufferDescriptor()
            descriptor.counterSet = timestampSet
            descriptor.storageMode = .shared
            descriptor.sampleCount = Self.samplesPerSlot * slotCount
            descriptor.label = "Pass Timestamps"
            if let buffer = try? device.makeCounterSampleBuffer(descriptor: descriptor) {
                sampleBuffer = buffer
                method = .stageBoundaryCounters
                return
            }
        }
        sampleBuffer = nil
        #if DEBUG
        method = .commandBufferPerGroup
        #else
        method = .unavailable
        #endif
    }

    private static func sampleTimestamps(_ device: any MTLDevice) -> (cpu: MTLTimestamp, gpu: MTLTimestamp) {
        device.sampleTimestamps()
    }

    /// Adds the finished results of the frame that last used `slot`. Call only once that frame has completed.
    func collect(slot: Int) {
        let records = slots[slot]
        guard !records.isEmpty else { return }
        slots[slot] = []

        switch method {
        case .stageBoundaryCounters:
            guard let sampleBuffer else { return }
            let base = slot * Self.samplesPerSlot
            let used = records.reduce(0) { count, record in
                if case let .samples(_, _, end) = record { return max(count, end + 1) }
                return count
            }
            guard used > 0,
                  let data = try? sampleBuffer.resolveCounterRange(base..<(base + used)) else { return }
            data.withUnsafeBytes { raw in
                let timestamps = raw.bindMemory(to: MTLCounterResultTimestamp.self)
                // A pass's start sample is taken when the GPU begins the pass, which can be before it
                // has waited for the passes it depends on (the render pass's vertex stage reads no ink
                // and starts with the frame). End samples are reliable, so each pass is measured from
                // the later of its own start and the previous pass's end.
                var previousEnd: UInt64?
                for case let .samples(group, start, end) in records {
                    let begin = timestamps[start].timestamp
                    let finish = timestamps[end].timestamp
                    guard begin != MTLCounterErrorValue, finish != MTLCounterErrorValue else { continue }
                    let effectiveStart = max(begin, previousEnd ?? begin)
                    if finish > effectiveStart {
                        totalTicks[group.rawValue] += Double(finish - effectiveStart)
                    }
                    previousEnd = max(previousEnd ?? finish, finish)
                }
            }
        case .commandBufferPerGroup:
            for case let .commandBuffer(group, buffer) in records where buffer.status == .completed {
                totalSeconds[group.rawValue] += max(0, buffer.gpuEndTime - buffer.gpuStartTime)
            }
        case .unavailable:
            return
        }
        framesMeasured += 1
    }

    /// Average milliseconds per frame for each group since the last call, or nil if nothing was measured.
    func takeAveragesMs() -> [PassGroup: Double]? {
        defer {
            totalTicks = totalTicks.map { _ in 0 }
            totalSeconds = totalSeconds.map { _ in 0 }
            framesMeasured = 0
        }
        guard framesMeasured > 0 else { return nil }

        // GPU timestamp ticks to nanoseconds, from the CPU and GPU clocks sampled together.
        let now = Self.sampleTimestamps(device)
        let gpuTicks = Double(now.gpu &- calibrationStart.gpu)
        let nanosecondsPerTick = gpuTicks > 0 ? Double(now.cpu &- calibrationStart.cpu) / gpuTicks : 1

        var averages: [PassGroup: Double] = [:]
        for group in PassGroup.allCases {
            let seconds = totalTicks[group.rawValue] * nanosecondsPerTick / 1e9 + totalSeconds[group.rawValue]
            averages[group] = seconds * 1000 / Double(framesMeasured)
        }
        return averages
    }

    // MARK: - Recording

    fileprivate func nextSampleIndices(slot: Int) -> (start: Int, end: Int)? {
        guard sampleBuffer != nil else { return nil }
        let used = slots[slot].count * 2
        guard used + 2 <= Self.samplesPerSlot else { return nil }
        let start = slot * Self.samplesPerSlot + used
        return (start, start + 1)
    }

    fileprivate func append(_ record: Record, slot: Int) {
        slots[slot].append(record)
    }

    fileprivate var counterSampleBuffer: (any MTLCounterSampleBuffer)? { sampleBuffer }
}

/// Encodes one frame's GPU work, with every pass inside a named, timed group.
final class FrameRecorder {
    /// A viewport for every render pass (step 4.8: an export band is a window onto the whole
    /// output, so its pixels see exactly the geometry a whole render would); nil, the target.
    var viewport: MTLViewport?
    private let queue: any MTLCommandQueue
    private let timer: PassTimer?
    private let slot: Int
    /// The buffer that is committed last and carries the render pass and the frame's completion.
    let commandBuffer: any MTLCommandBuffer
    /// Every buffer this frame commits, in order.
    private(set) var commandBuffers: [any MTLCommandBuffer] = []

    /// - Parameter timer: nil records without timing (tests, export).
    init?(queue: any MTLCommandQueue, timer: PassTimer?, slot: Int) {
        guard let buffer = queue.makeCommandBuffer() else { return nil }
        buffer.label = "Frame"
        self.queue = queue
        self.timer = timer
        self.slot = slot
        commandBuffer = buffer
    }

    /// Encodes a compute pass in `group`.
    func compute(_ group: PassGroup, _ encode: (any MTLComputeCommandEncoder) -> Void) {
        guard let timer else {
            encodeCompute(into: commandBuffer, descriptor: MTLComputePassDescriptor(), group: group, encode)
            return
        }
        switch timer.method {
        case .stageBoundaryCounters:
            let descriptor = MTLComputePassDescriptor()
            if let indices = timer.nextSampleIndices(slot: slot), let sampleBuffer = timer.counterSampleBuffer {
                let attachment = descriptor.sampleBufferAttachments[0]!
                attachment.sampleBuffer = sampleBuffer
                attachment.startOfEncoderSampleIndex = indices.start
                attachment.endOfEncoderSampleIndex = indices.end
                timer.append(.samples(group, start: indices.start - slot * PassTimer.samplesPerSlot,
                                      end: indices.end - slot * PassTimer.samplesPerSlot), slot: slot)
            }
            encodeCompute(into: commandBuffer, descriptor: descriptor, group: group, encode)
        case .commandBufferPerGroup:
            guard let groupBuffer = queue.makeCommandBuffer() else {
                encodeCompute(into: commandBuffer, descriptor: MTLComputePassDescriptor(), group: group, encode)
                return
            }
            groupBuffer.label = group.logKey
            encodeCompute(into: groupBuffer, descriptor: MTLComputePassDescriptor(), group: group, encode)
            groupBuffer.commit()
            commandBuffers.append(groupBuffer)
            timer.append(.commandBuffer(group, groupBuffer), slot: slot)
        case .unavailable:
            encodeCompute(into: commandBuffer, descriptor: MTLComputePassDescriptor(), group: group, encode)
        }
    }

    /// Encodes copies (undo's captures and restores, step 3.57) in order with the frame's passes:
    /// `encode` gets the command buffer to encode them into and may add completion handlers.
    func copies(_ encode: (any MTLCommandBuffer) -> Void) {
        if let timer, timer.method == .commandBufferPerGroup, let buffer = queue.makeCommandBuffer() {
            // The groups before went to buffers committed already; this one follows them.
            buffer.label = "undo"
            encode(buffer)
            buffer.commit()
            commandBuffers.append(buffer)
        } else {
            encode(commandBuffer)
        }
    }

    /// Encodes the render pass. Timed only with stage boundary counters.
    func render(_ group: PassGroup, descriptor: MTLRenderPassDescriptor, _ encode: (any MTLRenderCommandEncoder) -> Void) {
        if let timer, timer.method == .stageBoundaryCounters,
           let indices = timer.nextSampleIndices(slot: slot), let sampleBuffer = timer.counterSampleBuffer {
            let attachment = descriptor.sampleBufferAttachments[0]!
            attachment.sampleBuffer = sampleBuffer
            attachment.startOfVertexSampleIndex = indices.start
            attachment.endOfVertexSampleIndex = MTLCounterDontSample
            attachment.startOfFragmentSampleIndex = MTLCounterDontSample
            attachment.endOfFragmentSampleIndex = indices.end
            timer.append(.samples(group, start: indices.start - slot * PassTimer.samplesPerSlot,
                                  end: indices.end - slot * PassTimer.samplesPerSlot), slot: slot)
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = group.logKey
        if let viewport { encoder.setViewport(viewport) }
        encode(encoder)
        encoder.endEncoding()
    }

    /// Commits the frame's last buffer. `completion` runs when the whole frame has finished on the GPU.
    func commit(completion: @escaping @Sendable () -> Void) {
        commandBuffer.addCompletedHandler { _ in completion() }
        commandBuffer.commit()
        commandBuffers.append(commandBuffer)
        if let timer, timer.method == .commandBufferPerGroup {
            // Every compute group went to its own buffer, so this one holds only the render pass.
            timer.append(.commandBuffer(.render, commandBuffer), slot: slot)
        }
    }

    private func encodeCompute(into buffer: any MTLCommandBuffer, descriptor: MTLComputePassDescriptor,
                               group: PassGroup, _ encode: (any MTLComputeCommandEncoder) -> Void) {
        descriptor.dispatchType = .serial
        guard let encoder = buffer.makeComputeCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = group.logKey
        encode(encoder)
        encoder.endEncoding()
    }
}
