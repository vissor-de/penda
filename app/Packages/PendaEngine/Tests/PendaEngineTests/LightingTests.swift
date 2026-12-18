import Foundation
import Metal
import simd
import Testing
@testable import PendaEngine

/// Renders the final pass offscreen from a known ink field.
struct RenderHarness {
    static let width = 1600
    static let height = 900

    let gpu: GPUHarness
    let presenter: InkPresenter
    let uniforms: any MTLBuffer

    init(material: MaterialParams = RenderHarness.material) throws {
        gpu = try GPUHarness(material: material)
        let library = try EngineResources.makeLibrary(device: gpu.device)
        presenter = try InkPresenter(device: gpu.device, library: library, pixelFormat: .rgba16Float,
                                     dyeSize: gpu.simulation.grids.dyeSize)
        uniforms = try #require(gpu.device.makeBuffer(length: MemoryLayout<RenderUniforms>.stride, options: .storageModeShared))
    }

    /// Water without the vertical background gradient, so brightness compares across the picture.
    static var material: MaterialParams {
        var material = MaterialParams.water
        material.backgroundGradient = 0
        return material
    }

    var dyeSize: GridSize { gpu.simulation.grids.dyeSize }

    func uniformValues(light: LightParams, hover: InkPresenter.Hover = .init()) -> RenderUniforms {
        var material = gpu.simulation.material
        material.light = light
        return InkPresenter.uniforms(material: material, inkSlots: InkSlot.defaultPalette,
                                     canvas: GridSize(width: 3840, height: 2160), dyeSize: dyeSize,
                                     surfaceSize: gpu.simulation.grids.surfaceSize,
                                     rect: (SIMD2(-1, -1), SIMD2(1, 1)), hover: hover)
    }

    /// Mean absorption of each absorbing slot: thickness per unit of density.
    var thicknessWeights: SIMD4<Float> { uniformValues(light: LightParams()).thicknessWeights }

    /// Fills the ink field from `density` at each texel's centre (x + 0.5, y + 0.5), in dye texels,
    /// the same positions `dyePosition` gives for target pixels.
    func setInk(_ density: (SIMD2<Float>) -> SIMD4<Float>) throws {
        let dye = dyeSize
        var values = [Float](repeating: 0, count: dye.width * dye.height * 4)
        for y in 0..<dye.height {
            for x in 0..<dye.width {
                let d = density(SIMD2(Float(x) + 0.5, Float(y) + 0.5))
                let index = (y * dye.width + x) * 4
                values[index] = d.x; values[index + 1] = d.y; values[index + 2] = d.z; values[index + 3] = d.w
            }
        }
        try gpu.write(values, to: gpu.simulation.grids.ink.read)
    }

    func makeTarget(width: Int = RenderHarness.width, height: Int = RenderHarness.height) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        return try #require(gpu.device.makeTexture(descriptor: descriptor))
    }

    static func pass(_ target: any MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    /// Renders with the final pass and returns RGBA per pixel, row by row.
    func render(light: LightParams, hover: InkPresenter.Hover = .init()) throws -> [Float] {
        var values = uniformValues(light: light, hover: hover)
        withUnsafeBytes(of: &values) { uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let target = try makeTarget()
        try gpu.run { recorder in
            presenter.encode(into: recorder, ink: gpu.simulation.grids.ink.read, surface: gpu.simulation.grids.surface.read, uniforms: uniforms, offset: 0,
                             light: light, pass: Self.pass(target))
        }
        return try gpu.read(target)
    }

    /// Renders with another present pipeline (same uniforms, ink at texture 0).
    func render(pipeline: any MTLRenderPipelineState, light: LightParams, hover: InkPresenter.Hover) throws -> [Float] {
        var values = uniformValues(light: light, hover: hover)
        withUnsafeBytes(of: &values) { uniforms.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let target = try makeTarget()
        try gpu.run { recorder in
            recorder.render(.render, descriptor: Self.pass(target)) { encoder in
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(uniforms, offset: 0, index: 0)
                encoder.setFragmentBuffer(uniforms, offset: 0, index: 0)
                encoder.setFragmentTexture(gpu.simulation.grids.ink.read, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        return try gpu.read(target)
    }

    /// Where pixel (px, py) of the target looks on the dye grid, in dye texels.
    func dyePosition(_ px: Int, _ py: Int) -> SIMD2<Float> {
        SIMD2((Float(px) + 0.5) / Float(Self.width) * Float(dyeSize.width),
              (Float(py) + 0.5) / Float(Self.height) * Float(dyeSize.height))
    }

    static func luminance(_ image: [Float], _ px: Int, _ py: Int) -> Float {
        let i = (py * width + px) * 4
        return 0.2290 * image[i] + 0.6917 * image[i + 1] + 0.0793 * image[i + 2]   // Display P3 luminance
    }
}

private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
}

@Suite("Ink lighting", .gpuHeavy)
struct LightingTests {
    /// Toward the light, on screen (+y down).
    static func toLight(_ degrees: Float) -> SIMD2<Float> {
        SIMD2(cos(degrees * .pi / 180), sin(degrees * .pi / 180))
    }

    /// Mean luminance over target pixels where `include(dye position)` holds.
    static func meanLuminance(_ image: [Float], _ harness: RenderHarness, where include: (SIMD2<Float>) -> Bool) -> Float {
        var sum: Float = 0
        var count = 0
        for py in 0..<RenderHarness.height {
            for px in 0..<RenderHarness.width where include(harness.dyePosition(px, py)) {
                sum += RenderHarness.luminance(image, px, py)
                count += 1
            }
        }
        return count > 0 ? sum / Float(count) : 0
    }

    @Test func offIsBitIdenticalToStep35() throws {
        let harness = try RenderHarness(material: .water)
        let options = MTLCompileOptions()
        let library = try harness.gpu.device.makeLibrary(source: Self.step35PresentSource, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "presentVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "presentFragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        let reference = try harness.gpu.device.makeRenderPipelineState(descriptor: descriptor)

        // Every slot, sharp and soft structure, and the hover ring.
        let dye = harness.dyeSize
        try harness.setInk { p in
            let u = p.x / Float(dye.height), v = p.y / Float(dye.height)
            return SIMD4(max(0, 1.4 * sin(u * 7 + 2 * sin(v * 5))),
                         (Int(u * 12) + Int(v * 12)) % 2 == 0 ? 0.9 : 0,
                         max(0, 0.8 * cos(v * 9 + 3 * sin(u * 4))),
                         max(0, 0.6 * sin((u + v) * 6)))
        }
        let hover = InkPresenter.Hover(ring: SIMD4(1900, 1000, 90, 0.28), lineWidth: SIMD2(1.5, 2.4),
                                       color: SIMD3(0.3, 0.3, 0.32))
        let new = try harness.render(light: .off, hover: hover)
        let old = try harness.render(pipeline: reference, light: .off, hover: hover)
        let different = zip(new, old).filter { $0.0.bitPattern != $0.1.bitPattern }.count
        print("Lighting off: \(different) of \(new.count) values differ from the step 3.5 render")
        #expect(different == 0)
    }

    @Test func shadingFollowsTheLight() throws {
        let harness = try RenderHarness()
        let centre = SIMD2<Float>(Float(harness.dyeSize.width) / 2, Float(harness.dyeSize.height) / 2)
        let radius: Float = 160
        // A round blob with a soft rim (about 24 dye texels wide).
        try harness.setInk { p in
            let r = simd_distance(p, centre)
            return SIMD4(1.2 * (1 - smoothstep(radius - 12, radius + 12, r)), 0, 0, 0)
        }
        func rimContrast(_ degrees: Float) throws -> (lit: Float, away: Float) {
            let image = try harness.render(light: LightParams(directionDegrees: degrees, shading: 0.55, selfShadow: 0,
                                                              edgeGlow: 0, grain: 0, softStudioLight: false))
            let topLeft = Self.toLight(225)
            func rim(_ p: SIMD2<Float>) -> Bool { abs(simd_distance(p, centre) - radius) < 12 }
            let tl = Self.meanLuminance(image, harness) { rim($0) && simd_dot($0 - centre, topLeft) > 0 }
            let br = Self.meanLuminance(image, harness) { rim($0) && simd_dot($0 - centre, topLeft) < 0 }
            return (tl, br)
        }
        let from225 = try rimContrast(225)
        let from45 = try rimContrast(45)
        print(String(format: "Shading: rim luminance top-left %.4f vs bottom-right %.4f with light from 225°; %.4f vs %.4f from 45°",
                     from225.lit, from225.away, from45.lit, from45.away))
        #expect(from225.lit > from225.away)
        #expect(from45.lit < from45.away)
    }

    @Test func selfShadowDarkensTheSideAwayFromTheLight() throws {
        let harness = try RenderHarness()
        let centre = SIMD2<Float>(Float(harness.dyeSize.width) / 2, Float(harness.dyeSize.height) / 2)
        let sigma: Float = 70
        // A dense, round dome of ink.
        try harness.setInk { p in
            let r = simd_distance(p, centre)
            return SIMD4(3 * exp(-r * r / (2 * sigma * sigma)), 0, 0, 0)
        }
        func light(_ selfShadow: Float) -> LightParams {
            LightParams(shading: 0, selfShadow: selfShadow, edgeGlow: 0, grain: 0, softStudioLight: false)
        }
        let shadowed = try harness.render(light: light(1))
        let plain = try harness.render(light: light(0))
        let toLight = Self.toLight(225)
        func inBlob(_ p: SIMD2<Float>) -> Bool { simd_distance(p, centre) < 2 * sigma }
        func darkening(facing: Bool) -> Float {
            let include: (SIMD2<Float>) -> Bool = { inBlob($0) && (simd_dot($0 - centre, toLight) > 0) == facing }
            return 1 - Self.meanLuminance(shadowed, harness, where: include) / Self.meanLuminance(plain, harness, where: include)
        }
        let away = darkening(facing: false)
        let facing = darkening(facing: true)
        print(String(format: "Self shadow: side away from the light %.1f%% darker, side facing it %.1f%%", away * 100, facing * 100))
        #expect(away >= 0.08)
        #expect(facing < 0.02)
    }

    @Test func edgeGlowBrightensThinInkButNeverPassesTheBackground() throws {
        let harness = try RenderHarness()
        let centre = SIMD2<Float>(Float(harness.dyeSize.width) / 2, Float(harness.dyeSize.height) / 2)
        let sigma: Float = 90
        let weight = harness.thicknessWeights.x
        let peak: Float = 0.6
        func density(_ p: SIMD2<Float>) -> Float {
            let r = simd_distance(p, centre)
            return peak * exp(-r * r / (2 * sigma * sigma))
        }
        func light(_ edgeGlow: Float) -> LightParams { LightParams(edgeGlow: edgeGlow, grain: 0) }

        // The background alone, with every other effect as it will be, for the per-pixel limit.
        try harness.setInk { _ in .zero }
        let background = try harness.render(light: light(1))
        try harness.setInk { p in SIMD4(density(p), 0, 0, 0) }
        let glowing = try harness.render(light: light(1))
        let plain = try harness.render(light: light(0))

        func thin(_ p: SIMD2<Float>) -> Bool {
            let t = density(p) * weight
            return t > 0.05 && t < 0.5
        }
        let withGlow = Self.meanLuminance(glowing, harness, where: thin)
        let without = Self.meanLuminance(plain, harness, where: thin)
        let above = zip(glowing, background).enumerated().filter { $0.offset % 4 != 3 && $0.element.0 > $0.element.1 }.count
        print(String(format: "Edge glow: thin ring luminance %.4f with glow 1 vs %.4f with 0 (%+.2f%%); %d values above the background",
                     withGlow, without, (withGlow / without - 1) * 100, above))
        #expect(withGlow > without)
        #expect(above == 0)
    }

    @Test func grainIsZeroMeanAndFixed() throws {
        let harness = try RenderHarness(material: .water)
        let dye = harness.dyeSize
        try harness.setInk { p in
            let u = p.x / Float(dye.height), v = p.y / Float(dye.height)
            return SIMD4(max(0, sin(u * 5 + v * 3)), max(0, 0.7 * cos(v * 6)), 0, 0)
        }
        func light(_ grain: Float) -> LightParams { LightParams(grain: grain) }
        let grainy = try harness.render(light: light(1))
        let again = try harness.render(light: light(1))
        let clean = try harness.render(light: light(0))
        let all: (SIMD2<Float>) -> Bool = { _ in true }
        let withGrain = Self.meanLuminance(grainy, harness, where: all)
        let without = Self.meanLuminance(clean, harness, where: all)
        let change = abs(withGrain / without - 1)
        let differences = zip(grainy, again).filter { $0.0.bitPattern != $0.1.bitPattern }.count
        let grainValues = InkPresenter.makeGrain(seed: 0x9E3779B9)
        print(String(format: "Grain: mean luminance %.5f with grain 1 vs %.5f without (%.3f%%); %d values differ between two frames; texture mean %.2e, peak %.2f",
                     withGrain, without, change * 100, differences,
                     grainValues.reduce(0, +) / Float(grainValues.count), grainValues.map(abs).max() ?? 0))
        #expect(change < 0.003)
        #expect(differences == 0)
        #expect(grainy != clean)
    }

    /// Shaders/Present.metal as it was at the end of step 3.5, verbatim.
    static let step35PresentSource = #"""
// The final picture: the liquid's medium with a soft vertical light, seen through the inks.

#include <metal_stdlib>
using namespace metal;

// Must match ShaderTypes.swift.
struct RenderUniforms {
    float4 absorption0;   // ink slot 1, per channel
    float4 absorption1;   // ink slot 2
    float4 absorption2;   // ink slot 3
    float4 scatter;       // ink slot 4: colour (linear Display P3), w = strength
    float4 medium;        // medium colour (linear Display P3), w = background gradient
    float2 rectMin;       // canvas corners on screen, normalised device coordinates
    float2 rectMax;
    float4 hover;         // ring centre (canvas px), radius (canvas px), opacity
    float4 hoverStyle;    // half line width, one screen pixel (both canvas px), canvas size
    float4 hoverColor;    // display-encoded: linear Display P3 raised to 1/2.2
};

struct PresentVertex {
    float4 position [[position]];
    float2 uv;   // canvas 0...1, origin top left
};

// Four-vertex triangle strip covering the fitted canvas rectangle.
vertex PresentVertex presentVertex(uint vid [[vertex_id]],
                                   constant RenderUniforms &u [[buffer(0)]])
{
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    PresentVertex out;
    out.position = float4(mix(u.rectMin, u.rectMax, corner), 0.0f, 1.0f);
    out.uv = float2(corner.x, 1.0f - corner.y);
    return out;
}

// Interleaved gradient noise: a stable per-pixel value in [0, 1).
static float gradientNoise(float2 pixel)
{
    return fract(52.9829189f * fract(dot(pixel, float2(0.06711056f, 0.00583715f))));
}

fragment half4 presentFragment(PresentVertex in [[stage_in]],
                               constant RenderUniforms &u [[buffer(0)]],
                               texture2d<float> ink [[texture(0)]])
{
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float4 density = max(ink.sample(linearClamp, in.uv), 0.0f);

    // Medium with a soft light from above. The prototype's gradient was in display-encoded
    // values; raising the factor to 2.2 applies the same brightening in linear light.
    float lift = 1.0f + u.medium.w * (1.0f - 2.0f * in.uv.y);
    float3 colour = u.medium.rgb * pow(lift, 2.2f);

    // Absorbing inks: Beer-Lambert, so overlapping inks mix like pigment.
    float3 absorbance = density.x * u.absorption0.rgb
                      + density.y * u.absorption1.rgb
                      + density.z * u.absorption2.rgb;
    colour *= exp(-absorbance);

    // Scattering ink: blends toward its own colour.
    colour = mix(colour, u.scatter.rgb, 1.0f - exp(-density.w * u.scatter.w));
    colour = saturate(colour);

    float3 encoded = pow(colour, 1.0f / 2.2f);

    // Hover ring: drawn on the picture only, never part of the material. Blended in display-encoded
    // values, so its opacity reads as it does in a design tool. Antialiased over one screen pixel.
    if (u.hover.w > 0.0f) {
        float2 canvasPixel = in.uv * u.hoverStyle.zw;
        float fromLine = fabs(distance(canvasPixel, u.hover.xy) - u.hover.z);
        float cover = saturate(0.5f + (u.hoverStyle.x - fromLine) / u.hoverStyle.y);
        encoded = mix(encoded, u.hoverColor.rgb, u.hover.w * cover);
    }

    // Triangular dither of about one 8-bit step in perceptual space,
    // so smooth gradients stay free of banding on 8-bit panels.
    float2 pixel = in.position.xy;
    float noise = gradientNoise(pixel) + gradientNoise(pixel + float2(47.0f, 17.0f)) - 1.0f;
    colour = pow(max(encoded + noise / 255.0f, 0.0f), 2.2f);

    return half4(half3(colour), 1.0h);
}
"""#
}
