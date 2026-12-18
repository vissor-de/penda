// penda-preview: runs the real Penda engine offscreen and writes PNG frames for review.
//
// Usage: penda-preview <scene> --out <folder> [--seconds N] [--size WxH] [--material water|honey|watercolour-paper]
//        [--variant A|B|C] [--gravity G] [--quality high|balanced|efficient]
// Scenes: drops, stir, sink, drift, light, droplanding, ripples, fold, all, compare; `measure` prints
// drift and sink numbers only; `thick` prints the stir band, drop shape and sinking (no images).
// Brush scenes (step 3.17, with --material watercolour-paper): brushtypes, load, flatangle, pressure,
// wetblend; `brush` prints the brush measures.
// Paper scenes (with --material watercolour-paper): wash, wetonwet, strokes, dab; `paper` prints
// the dab's spread and drying and the wash's pigment and edge (no images).
// `--set key=value` overrides a material field by its JSON key (light fields as light.key, paper
// fields as paper.key, the surface's engine constants as tuning.key).

import CoreGraphics
import Foundation
import ImageIO
import simd
import PendaEngine
import PendaScenes
import UniformTypeIdentifiers

/// The Water variants of step 3.8.
let variants: [String: MaterialParams] = ["A": .waterA, "B": .waterB, "C": .waterC]
/// The bundled materials.
let library = MaterialLibrary()
let defaultVariant = "C"

struct Options {
    var scene: String
    var output: URL
    var seconds: Double?
    var width = 1920
    var height = 1080
    /// Water variant of step 3.8; C is the app's Water.
    var variant = defaultVariant
    /// Bundled material id; variants apply to water only.
    var material = "water"
    /// Overrides gravityScale, for calibration.
    var gravity: Float?
    /// Overrides any material field by its JSON key (`--set key=value`), for calibration; paper
    /// fields as paper.key, the surface's engine constants as tuning.key.
    var overrides: [String: Double] = [:]
    /// A crop at the canvas's own resolution (step 3.47): its top left corner in canvas px; the
    /// crop is --size big.
    var crop: (x: Int, y: Int)?
    /// The quality tier the scene steps and draws at (step 3.60, `--quality high|balanced|efficient`).
    var quality: QualityTier = .high
}

enum PreviewError: Error, CustomStringConvertible {
    case usage(String)
    case imageWrite(String)

    var description: String {
        switch self {
        case let .usage(message): "\(message)\nUsage: penda-preview <drops|stir|sink|drift|light|droplanding|ripples|fold|all|compare|measure|thick|wash|wetonwet|strokes|glaze|stroke1|dab|paper|look|brushtypes|load|flatangle|pressure|wetblend|brush> --out <folder> [--seconds N] [--size WxH] [--material water|honey|watercolour-paper] [--variant A|B|C] [--gravity G] [--set key=value] [--crop X,Y]"
        case let .imageWrite(path): "Could not write \(path)"
        }
    }
}

/// The material each command that is not a scene works on (step 3.56). Commands that measure
/// several materials name them in their own code and ignore --material; theirs here is the first.
/// `thick`, `measure`, `compare` and `all` measure the current liquid: water unless --material.
let commandMaterials: [String: String] = [
    "all": "water", "compare": "water", "measure": "water", "thick": "water",
    "paper": "watercolour-paper", "look": "watercolour-paper", "wash-water": "watercolour-paper",
    "backrun-measure": "watercolour-paper", "granulation-measure": "watercolour-paper", "edges": "watercolour-paper",
    "masstone": "watercolour-paper", "pools": "watercolour-paper", "ends": "watercolour-paper", "brush": "watercolour-paper",
    "pen-measure": "watercolour-paper", "pencil-measure": "watercolour-paper", "blot-measure": "watercolour-paper",
    "deep-wash-measure": "watercolour-paper", "deep-wash-flow": "watercolour-paper",
    "rice-measure": "rice-paper", "halo-measure": "rice-paper", "silk-measure": "silk",
    "oil-look": "oil-on-water", "oil-measure": "oil-on-water", "marbling-measure": "marbling",
    "canvas-measure": "canvas", "knife-measure": "canvas",
    "preset-measure": "linen", "linen-measure": "linen", "sumi-measure": "suminagashi",
]

func parseOptions(_ arguments: [String]) throws -> Options {
    guard let scene = arguments.first, !scene.hasPrefix("--") else { throw PreviewError.usage("No scene given.") }
    guard ["all", "compare", "measure", "thick", "paper", "look", "dab", "stroke1"].contains(scene) || Scenes.names.contains(scene)
        || Scenes.paperNames.contains(scene) || Scenes.riceNames.contains(scene) || Scenes.silkNames.contains(scene) || scene == "silk-measure" || Scenes.oilNames.contains(scene) || scene == "oil-measure" || scene == "oil-look" || Scenes.marblingNames.contains(scene) || Scenes.penNames.contains(scene) || scene == "pen-measure" || Scenes.pencilNames.contains(scene) || scene == "pencil-measure" || Scenes.blotNames.contains(scene) || scene == "blot-measure" || Scenes.deepWashNames.contains(scene) || scene == "deep-wash-measure" || scene == "deep-wash-flow" || scene == "marbling-measure" || Scenes.canvasNames.contains(scene) || scene == "canvas-measure" || scene == "knife-measure" || scene == "rice-measure" || scene == "halo-measure" || Scenes.brushNames.contains(scene) || scene == "brush" || scene == "ends" || scene == "pools" || scene == "masstone" || scene == "edges" || scene == "granulation-measure" || scene == "backrun-measure" || scene == "wash-water" || Scenes.presetNames.contains(scene) || scene == "preset-measure" || scene == "linen-measure" || scene == "sumi-measure" || Scenes.colourNames.contains(scene) || Scenes.p1Names.contains(scene) || Scenes.p2Names.contains(scene) || Scenes.p3Names.contains(scene) || Scenes.s0Names.contains(scene) || Scenes.m0Names.contains(scene) || Scenes.mk1Names.contains(scene) || Scenes.mk2Names.contains(scene) || Scenes.bc1Names.contains(scene) else { throw PreviewError.usage("Unknown scene \(scene).") }
    var output: URL?
    var seconds: Double?
    var size = (1920, 1080)
    var variant = defaultVariant
    var variantGiven = false
    var explicitMaterial: String?
    var gravity: Float?
    var overrides: [String: Double] = [:]
    var crop: (x: Int, y: Int)?
    var quality = QualityTier.high
    var index = 1
    while index < arguments.count {
        let flag = arguments[index]
        guard index + 1 < arguments.count else { throw PreviewError.usage("\(flag) needs a value.") }
        let value = arguments[index + 1]
        switch flag {
        case "--out":
            output = URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
        case "--seconds":
            guard let number = Double(value), number >= 0 else { throw PreviewError.usage("Bad --seconds \(value).") }
            seconds = number
        case "--size":
            let parts = value.lowercased().split(separator: "x").compactMap { Int($0) }
            guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { throw PreviewError.usage("Bad --size \(value).") }
            size = (parts[0], parts[1])
        case "--variant":
            guard variants[value.uppercased()] != nil else { throw PreviewError.usage("Bad --variant \(value).") }
            variant = value.uppercased()
            variantGiven = true
        case "--material":
            guard library.materials.contains(where: { $0.id == value.lowercased() }) else {
                throw PreviewError.usage("Unknown --material \(value).")
            }
            explicitMaterial = value.lowercased()
        case "--gravity":
            guard let number = Float(value) else { throw PreviewError.usage("Bad --gravity \(value).") }
            gravity = number
        case "--crop":
            let parts = value.split(separator: ",").compactMap { Int($0) }
            guard parts.count == 2, parts[0] >= 0, parts[1] >= 0 else { throw PreviewError.usage("Bad --crop \(value).") }
            crop = (parts[0], parts[1])
        case "--quality":
            guard let tier = QualityTier(rawValue: value) else { throw PreviewError.usage("Bad --quality \(value).") }
            quality = tier
        case "--set":
            let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let number = Double(parts[1]) else { throw PreviewError.usage("Bad --set \(value).") }
            overrides[parts[0]] = number
        default:
            throw PreviewError.usage("Unknown option \(flag).")
        }
        index += 2
    }
    guard let output else { throw PreviewError.usage("No --out folder given.") }
    // The scene's own material (step 3.56); --material only when given, with a warning if it differs.
    let declared = Scenes.materialID(ofScene: scene) ?? commandMaterials[scene] ?? "water"
    let material = explicitMaterial ?? declared
    if let explicitMaterial, explicitMaterial != declared {
        print("Warning: --material \(explicitMaterial) overrides \(scene)'s own material \(declared).")
    }
    if variantGiven, material != "water" { throw PreviewError.usage("--variant is for water only.") }
    return Options(scene: scene, output: output, seconds: seconds, width: size.0, height: size.1,
                   variant: material == "water" ? variant : material, material: material, gravity: gravity,
                   overrides: overrides, crop: crop, quality: quality)
}

// MARK: - Images

/// Linear half float to 8-bit Display P3 (sRGB transfer curve), for every half bit pattern.
let encodeTable: [UInt8] = (0..<65536).map { bits in
    let value = Float(Float16(bitPattern: UInt16(bits)))
    let linear = value.isNaN ? 0 : min(max(value, 0), 1)
    let encoded = linear <= 0.003_130_8 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
    return UInt8((encoded * 255).rounded())
}

func writePNG(_ pixels: [UInt16], width: Int, height: Int, to url: URL) throws {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for index in 0..<(width * height) {
        bytes[index * 4] = encodeTable[Int(pixels[index * 4])]
        bytes[index * 4 + 1] = encodeTable[Int(pixels[index * 4 + 1])]
        bytes[index * 4 + 2] = encodeTable[Int(pixels[index * 4 + 2])]
    }
    guard let space = CGColorSpace(name: CGColorSpace.displayP3),
          let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                              space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw PreviewError.imageWrite(url.path)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw PreviewError.imageWrite(url.path) }
}

/// The surface height as greyscale (mid grey is flat, ±heightImageRange black and white), scaled
/// bilinearly to `width` × `height`.
let heightImageRange: Float = 0.25

func writeHeightPNG(_ field: (width: Int, height: Int, heights: [Float]), width: Int, height: Int, to url: URL) throws {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    func at(_ x: Int, _ y: Int) -> Float {
        field.heights[min(max(y, 0), field.height - 1) * field.width + min(max(x, 0), field.width - 1)]
    }
    for py in 0..<height {
        let fy = (Float(py) + 0.5) / Float(height) * Float(field.height) - 0.5
        let y0 = Int(fy.rounded(.down)), ty = fy - Float(y0)
        for px in 0..<width {
            let fx = (Float(px) + 0.5) / Float(width) * Float(field.width) - 0.5
            let x0 = Int(fx.rounded(.down)), tx = fx - Float(x0)
            let top = at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx
            let bottom = at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx
            let h = top * (1 - ty) + bottom * ty
            let grey = UInt8((min(max(0.5 + 0.5 * h / heightImageRange, 0), 1) * 255).rounded())
            let index = (py * width + px) * 4
            bytes[index] = grey; bytes[index + 1] = grey; bytes[index + 2] = grey
        }
    }
    guard let space = CGColorSpace(name: CGColorSpace.displayP3),
          let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                              space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw PreviewError.imageWrite(url.path)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw PreviewError.imageWrite(url.path) }
}

// MARK: - Running scenes

struct SceneRecord: Encodable {
    var scene: String
    var materialID: String
    var inks: [InkSlot]
    var variant: String
    var seconds: Double
    var size: [Int]
    var timeStep: Double
    var frames: [String]
    var material: MaterialParams
    var light: LightParams
    var events: [ScriptEvent]
    var markers: [Marker]
    var lightVariants: [String: LightParams]?
    /// Step BC1: the scene's base colour ("#RRGGBB"), absent for the material's own.
    var base: String?
}

/// Light directions of the `light` scene, then LightParams.off.
let lightVariants: [(name: String, light: LightParams)] = [225, 315, 45, 135].map { degrees -> (String, LightParams) in
    var light = LightParams()
    light.directionDegrees = Float(degrees)
    return ("light_\(degrees)", light)
} + [("light_off", LightParams.off)]
let lightSceneTime = 10.0

/// The blue drop of `sink` is released at 1 s; its travel is measured from there.
let sinkRelease = 1.0

final class Runner {
    let options: Options
    var written: [URL] = []

    init(options: Options) {
        self.options = options
    }

    /// The current material's ink slots.
    var inks: [InkSlot] { library.material(id: options.material).inks }

    func material(variant: String) -> MaterialParams {
        var material = options.material == "water" ? variants[variant] ?? .water
                                                    : library.material(id: options.material).params
        if let gravity = options.gravity { material.gravityScale = gravity }
        guard !options.overrides.isEmpty else { return material }
        // Through JSON, so every field is reachable by its file key; light fields as light.key.
        do {
            let data = try JSONEncoder().encode(material)
            guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return material }
            for (key, value) in options.overrides {
                if key.hasPrefix("tuning.") {
                    continue
                } else if key.hasPrefix("light.") || key.hasPrefix("paper.") {
                    let group = key.hasPrefix("light.") ? "light" : "paper"
                    var fields = object[group] as? [String: Any] ?? [:]
                    fields[String(key.dropFirst(group.count + 1))] = value
                    object[group] = fields
                } else {
                    object[key] = key == "viscosityIterations" ? Int(value) as Any : value as Any
                }
            }
            return try JSONDecoder().decode(MaterialParams.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Bad --set: \(error)")
        }
    }

    /// The surface's engine constants, with any `--set tuning.key=value`.
    var tuning: SurfaceTuning {
        let overrides = options.overrides.filter { $0.key.hasPrefix("tuning.") }
        guard !overrides.isEmpty else { return .standard }
        do {
            let data = try JSONEncoder().encode(SurfaceTuning.standard)
            guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .standard }
            for (key, value) in overrides {
                let field = String(key.dropFirst(7))
                object[field] = field == "blurRadius" ? Int(value) as Any : value as Any
            }
            return try JSONDecoder().decode(SurfaceTuning.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            fatalError("Bad --set tuning: \(error)")
        }
    }

    func image(_ session: OffscreenSession, name: String, light: LightParams? = nil) throws {
        var pixels: [UInt16]
        if let crop = options.crop {
            // The whole canvas at its own resolution, cut to the crop.
            let canvas = OffscreenSession.canvas
            guard crop.x + options.width <= canvas.width, crop.y + options.height <= canvas.height else {
                throw PreviewError.usage("The crop does not fit the canvas.")
            }
            let whole = try session.render(width: canvas.width, height: canvas.height, light: light)
            pixels = []
            pixels.reserveCapacity(options.width * options.height * 4)
            for y in crop.y..<(crop.y + options.height) {
                let start = (y * canvas.width + crop.x) * 4
                pixels += whole[start..<(start + options.width * 4)]
            }
        } else {
            pixels = try session.render(width: options.width, height: options.height, light: light)
        }
        let url = options.output.appendingPathComponent("\(name).png")
        try writePNG(pixels, width: options.width, height: options.height, to: url)
        written.append(url)
    }

    func writeRecord(_ record: SceneRecord, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = options.output.appendingPathComponent("\(name).json")
        try encoder.encode(record).write(to: url)
        written.append(url)
    }

    /// Runs `scene` in `material`, calling `stop` at each of `times` (ascending). Each step uses
    /// the ink of the newest dropper press up to its end, as the app's selected ink.
    func simulate(_ scene: Scene, material: MaterialParams, markers: Bool = true, times: [Double],
                  stop: (Double, OffscreenSession) throws -> Void) throws {
        let session = try OffscreenSession(material: material, inks: inks, surfaceTuning: tuning,
                                           canvas: scene.canvas ?? OffscreenSession.canvas)
        session.quality = options.quality
        try SceneMeasures.play(scene, on: session, markers: markers, times: times, stop: stop)
        if Scenes.colourNames.contains(scene.name), let counts = session.paperColourCounts {
            print("Paper colour: \(counts.locks) locks, \(counts.folds) folds")
        }
        if Scenes.colourNames.contains(scene.name), let counts = session.liquidColourCounts {
            print("Liquid colour: \(counts.merges) merges, \(counts.reused) faded slots reused, \(counts.fallbacks) fallbacks; slots \(session.inks.map { String(format: "%06X", $0.colorHex) }.joined(separator: " ")); status \(session.paintColourStatus); carried \(session.liquidColourCarried); scatter slots \(session.liquidScatterColours.map { String(format: "%06X", $0) }.joined(separator: " "))")
        }
    }

    func record(_ scene: Scene, variant: String, seconds: Double, frames: [String], material: MaterialParams,
                lightVariants: [String: LightParams]? = nil) -> SceneRecord {
        SceneRecord(scene: scene.name, materialID: options.material, inks: inks, variant: variant, seconds: seconds, size: [options.width, options.height],
                    timeStep: OffscreenSession.timeStep, frames: frames, material: material, light: material.light,
                    events: scene.events.sorted { $0.time < $1.time }, markers: scene.markers, lightVariants: lightVariants,
                    base: scene.base)
    }

    /// One scene: frames at its times up to `seconds` (and at `seconds`), named `<prefix><scene>_t<s>`.
    /// With `lightFrames`, also the light variants at 10 s.
    func run(_ scene: Scene, variant: String, prefix: String = "", times: [Double]? = nil, seconds: Double,
             lightFrames: Bool = false) throws {
        let material = material(variant: variant)
        var frameTimes = (times ?? scene.frameTimes).filter { $0 <= seconds + 1e-9 }
        if times == nil, !frameTimes.contains(where: { abs($0 - seconds) < 1e-9 }) {
            frameTimes.append(seconds)
        }
        var stops = frameTimes + scene.heightFrames.filter { $0 <= seconds + 1e-9 }
        if lightFrames { stops.append(lightSceneTime) }
        var frames: [String] = []
        try simulate(scene, material: material, times: stops) { time, session in
            if frameTimes.contains(time) {
                let name = String(format: "%@%@_t%.2f", prefix, scene.name, time)
                if Scenes.pencilNames.contains(scene.name) {
                    // The pencil (step 3.49): the default light, and again at 45° elevation.
                    try image(session, name: name)
                    frames.append("\(name).png")
                    let lit = String(format: "%@%@_light45_t%.2f", prefix, scene.name, time)
                    try image(session, name: lit, light: PencilMeasures.angled(session.material.light))
                    frames.append("\(lit).png")
                } else {
                    try image(session, name: name)
                    frames.append("\(name).png")
                }
                if scene.name == "impasto", session.material.isPaint {
                    // The same impasto lit from 45° (step 3.28).
                    var light = session.material.light
                    light.directionDegrees = 45
                    let lit = String(format: "%@%@_light45_t%.2f", prefix, scene.name, time)
                    try image(session, name: lit, light: light)
                    frames.append("\(lit).png")
                }
                if scene.reportsVelocity {
                    let speed = try session.velocityStats()
                    print(String(format: "  %@%@ t=%5.2f s: mean speed %.2f canvas px/s, max %.2f",
                                 prefix, scene.name, time, speed.mean, speed.max))
                }
            }
            if scene.heightFrames.contains(time), let fields = try session.surfaceFields(pigments: false) {
                // On a surface: the standing water as greyscale, black dry, white at full depth (1).
                let name = String(format: "%@%@_water_t%.2f", prefix, scene.name, time)
                let url = options.output.appendingPathComponent("\(name).png")
                let values = fields.water.map { ($0 - 0.5) * 2 * heightImageRange }
                print(String(format: "  %@ t=%.2f s: standing water up to %.3f, total water %.0f", scene.name, time,
                             fields.water.max() ?? 0, fields.totalWater))
                try writeHeightPNG((fields.width, fields.height, values), width: options.width, height: options.height, to: url)
                written.append(url)
                frames.append("\(name).png")
            } else if scene.heightFrames.contains(time) {
                let name = String(format: "%@%@_height_t%.2f", prefix, scene.name, time)
                let url = options.output.appendingPathComponent("\(name).png")
                let field = try session.surfaceField()
                print(String(format: "  %@ t=%.2f s: surface height %.4f to %+.4f", scene.name, time,
                             field.heights.min() ?? 0, field.heights.max() ?? 0))
                try writeHeightPNG(field, width: options.width, height: options.height, to: url)
                written.append(url)
                frames.append("\(name).png")
            }
            if lightFrames, abs(time - lightSceneTime) < 1e-9 {
                for variant in lightVariants {
                    try image(session, name: prefix + variant.name, light: variant.light)
                }
                try writeRecord(record(Scenes.drops, variant: options.variant, seconds: lightSceneTime,
                                       frames: lightVariants.map { "\(prefix)\($0.name).png" }, material: material,
                                       lightVariants: Dictionary(uniqueKeysWithValues: lightVariants.map { ($0.name, $0.light) })),
                                name: prefix + "light")
            }
        }
        if !frames.isEmpty {
            try writeRecord(record(scene, variant: variant, seconds: seconds, frames: frames, material: material),
                            name: prefix + scene.name)
        }
    }

    /// Flow speed with no ink at all (no markers), at `times`.
    func inklessDrift(variant: String, times: [Double]) throws -> [(Double, Float, Float)] {
        var results: [(Double, Float, Float)] = []
        try simulate(Scenes.drift, material: material(variant: variant), markers: false, times: times) { time, session in
            let speed = try session.velocityStats()
            results.append((time, speed.mean, speed.max))
        }
        return results
    }

    /// The blue drop's centre of mass (canvas px) at release and `after` seconds later, in `sink`.
    func sinkTravel(variant: String, after: [Double]) throws -> [(Double, Float)] {
        var start: SIMD2<Float>?
        var results: [(Double, Float)] = []
        try simulate(Scenes.sink, material: material(variant: variant),
                     times: [sinkRelease] + after.map { sinkRelease + $0 }) { time, session in
            guard let centre = try session.inkCentre(slot: 0)?.position else { return }
            if let start {
                results.append((time - sinkRelease, centre.y - start.y))
            } else {
                start = centre
            }
        }
        return results
    }

    /// 10%-to-90% edge width, in canvas px, of the radially averaged density of ink 1 around its
    /// centre of mass in `droplanding`, 0.1 s after the drop is released.
    func dropEdgeWidth(variant: String) throws -> Float {
        var width: Float = 0
        try simulate(Scenes.droplanding, material: material(variant: variant), times: [Scenes.droplandingRelease + 0.1]) { _, session in
            let field = try session.inkField(slot: 0)
            var total = 0.0, sx = 0.0, sy = 0.0
            for y in 0..<field.height {
                for x in 0..<field.width {
                    let value = Double(field.density[y * field.width + x])
                    total += value; sx += value * (Double(x) + 0.5); sy += value * (Double(y) + 0.5)
                }
            }
            let cx = sx / total, cy = sy / total
            // Radial bins of a quarter dye texel out to 200 texels.
            let binsPerTexel = 4.0
            var sums = [Double](repeating: 0, count: 800), counts = [Double](repeating: 0, count: 800)
            for y in max(0, Int(cy) - 200)..<min(field.height, Int(cy) + 200) {
                for x in max(0, Int(cx) - 200)..<min(field.width, Int(cx) + 200) {
                    let r = ((Double(x) + 0.5 - cx) * (Double(x) + 0.5 - cx) + (Double(y) + 0.5 - cy) * (Double(y) + 0.5 - cy)).squareRoot()
                    let bin = Int(r * binsPerTexel)
                    guard bin < sums.count else { continue }
                    sums[bin] += Double(field.density[y * field.width + x]); counts[bin] += 1
                }
            }
            let profile = zip(sums, counts).map { $1 > 0 ? $0 / $1 : 0 }
            let peak = profile.prefix(40).max() ?? 0
            func radius(at level: Double) -> Double {
                // Outermost crossing from above `level` to below it.
                for bin in stride(from: profile.count - 1, to: 0, by: -1) where profile[bin - 1] >= level * peak {
                    return Double(bin) / binsPerTexel
                }
                return 0
            }
            let canvasPerDye = Double(OffscreenSession.canvas.width) / Double(field.width)
            width = Float((radius(at: 0.1) - radius(at: 0.9)) * canvasPerDye)
        }
        return width
    }

    /// High-frequency energy of the ink in `drift` at `time`: sum over every slot of the squared
    /// 5-point Laplacian, over the total ink, per dye texel.
    func driftHighFrequency(variant: String, time: Double) throws -> Double {
        var energy = 0.0
        try simulate(Scenes.drift, material: material(variant: variant), times: [time]) { _, session in
            var laplacian = 0.0, total = 0.0
            for slot in 0..<4 {
                let field = try session.inkField(slot: slot)
                let w = field.width, d = field.density
                for value in d { total += Double(value) }
                for y in 1..<(field.height - 1) {
                    for x in 1..<(w - 1) {
                        let i = y * w + x
                        let l = Double(d[i - 1] + d[i + 1] + d[i - w] + d[i + w] - 4 * d[i])
                        laplacian += l * l
                    }
                }
            }
            energy = total > 0 ? laplacian / total : 0
        }
        return energy
    }

    /// Prints the inkless drift and sink travel of `variant`, writing nothing.
    func measure(variant: String) throws {
        print(String(format: "  %@ drop edge width 0.1 s after release: %.1f canvas px", variant, try dropEdgeWidth(variant: variant)))
        print(String(format: "  %@ drift ink high-frequency energy at 30 s: %.5f", variant,
                     try driftHighFrequency(variant: variant, time: 30)))
        for (time, mean, peak) in try inklessDrift(variant: variant, times: [10, 30]) {
            print(String(format: "  %@ drift without ink, t=%2.0f s: mean %.2f canvas px/s, max %.2f", variant, time, mean, peak))
        }
        for (after, travel) in try sinkTravel(variant: variant, after: [8, 16]) {
            print(String(format: "  %@ sink: blue drop's centre of mass %.0f canvas px lower %2.0f s after release",
                         variant, travel, after))
        }
    }

    func compare() throws {
        let plan: [(Scene, [Double])] = [
            (Scenes.drops, [1.5, 6, 15]), (Scenes.sink, [3, 8, 16]), (Scenes.stir, [4, 7, 10]), (Scenes.drift, [10, 30]),
        ]
        for variant in ["A", "B", "C"] {
            let start = Date()
            for (scene, times) in plan {
                try run(scene, variant: variant, prefix: "\(variant)_", times: times, seconds: times.max() ?? 0)
            }
            try measure(variant: variant)
            print(String(format: "%@: %.1f s", variant, Date().timeIntervalSince(start)))
        }
    }

    /// Stir band, drop shape and sinking of the current material (no images): calibrates thick liquids.
    func measureThick() throws {
        let material = material(variant: options.variant)
        let stir = try SceneMeasures.stir(OffscreenSession(material: material, inks: inks))
        func line(_ name: String, _ r: SceneMeasures.Ribbon) -> String {
            String(format: "%@: length %.0f px, width %.0f px, edge %.1f px, ink %.0f (%.2f%% of before)", name, r.length, r.width, r.edge,
                   r.ink, (r.ink / stir.before.ink - 1) * 100)
        }
        print(String(format: "stir before: drop diameter %.0f px (equivalent circle), edge %.1f px, ink %.0f", stir.before.equivalentDiameter,
                     stir.beforeEdge, stir.before.ink))
        for time in stir.after.keys.sorted() {
            let r = stir.after[time]!
            print(line(String(format: "stir t%.0f", time), r) + String(format: "; length %.2f× the drop, edge %.2f× the drop's", r.length / stir.before.equivalentDiameter, r.edge / stir.beforeEdge))
        }
        let layers = try SceneMeasures.layers(OffscreenSession(material: material, inks: inks))
        print(String(format: "fold t14: overlap %.1f%% / %.1f%% / %.1f%%, %d crossings down x = %.0f (%d and %d 40 px either side)", layers.overlap[0] * 100,
                     layers.overlap[1] * 100, layers.overlap[2] * 100, layers.crossings, layers.middle, layers.nearby[0], layers.nearby[1]))
        let shapes = try SceneMeasures.dropShapes(OffscreenSession(material: material, inks: inks), times: [0.6, 1, 2])
        for time in shapes.keys.sorted() {
            let shape = shapes[time]!
            print(String(format: "droplanding t%.1f: %.0f × %.0f px (aspect %.2f), top %.0f bottom %.0f, %d piece(s), stray %.2f%%",
                         time, shape.width, shape.height, shape.aspect, shape.top, shape.bottom, shape.pieces, shape.strayArea * 100))
        }
        let travel = try SceneMeasures.sinkTravel(OffscreenSession(material: material, inks: inks), after: [8, 16])
        print(String(format: "sink: %.0f px in 8 s, %.0f px in 16 s", travel[8] ?? .nan, travel[16] ?? .nan))
    }

    /// Spread and drying of a 0.5 s dab, and the wash's water, pigment and edge (no images):
    /// calibrates surface materials.
    func measurePaper() throws {
        let material = material(variant: options.variant)
        let dab = try PaperMeasures.drying(Scenes.dab, session: OffscreenSession(material: material, inks: inks, surfaceTuning: tuning),
                                           hold: Scenes.dabHold, until: 16)
        print(String(format: "dab 0.5 s: released at radius %.0f px, wet radius up to %.0f px (%.2f×); standing water gone at %@ s, total water under 2%% of its peak at %@ s; lowest value %.4f",
                     dab.releaseRadius, dab.maxWetRadius, dab.spread, dab.standingGone.map { String(format: "%.2f", $0) } ?? "never",
                     dab.under2Percent.map { String(format: "%.2f", $0) } ?? "never", dab.minimumWater))
        for sample in dab.samples where sample.time.truncatingRemainder(dividingBy: 1) == 0 {
            print(String(format: "  dab t=%4.1f: wet radius %.0f px, standing water %.0f, total %.0f", sample.time, sample.wetRadius,
                         sample.standing, sample.water))
        }
        let session = try OffscreenSession(material: material, inks: inks, surfaceTuning: tuning)
        var pigment: [Double: Double] = [:]
        var peak = 0.0, under: Double?, lowest: Float = 0
        let times = stride(from: 0.5, through: 20, by: 0.5).map { $0 }
        try SceneMeasures.play(Scenes.wash, on: session, times: times) { time, session in
            let pigments = [1.0, 5.0, 10.0, 15.0, 20.0].contains(time)
            guard let fields = try session.surfaceFields(pigments: pigments) else { return }
            let water = fields.totalWater
            peak = max(peak, water)
            lowest = min(lowest, fields.water.min() ?? 0)
            if time > Scenes.washHold, under == nil, water < 0.02 * peak { under = time }
            if pigments {
                pigment[time] = PaperMeasures.totalPigment(fields)
                let totals = fields.pigmentTotals
                print(String(format: "  wash t=%4.1f: water %.0f, wet radius %.0f px, pigment %.1f (in water %.1f, settled %.1f)", time, water,
                             PaperMeasures.wetRadius(fields), pigment[time]!, totals.inWater.sum(), totals.settled.sum()))
            }
            if time == 20 {
                let edge = PaperMeasures.edge(fields)
                print(String(format: "wash edge at 20 s: radius %.0f px, outer 15%% %.4f, inner 50%% %.4f, ratio %.3f",
                             edge.radius, edge.outer, edge.inner, edge.ratio))
            }
        }
        let change = (pigment[20]! / pigment[1]! - 1) * 100
        print(String(format: "wash: pigment 1 s → 20 s %+.3f%%; total water under 2%% of its peak at %@ s; lowest standing water %.4f",
                     change, under.map { String(format: "%.1f", $0) } ?? "never", lowest))
    }

    /// The step 3.16 look measures: edges, rim, interior noise, strength (wash at 20 s), a stroke's
    /// edge (stroke1 at 20 s) and the ink 2 bloom (wetonwet at 8 s), plus pigment kept over 20 s.
    func measureLook() throws {
        let material = material(variant: options.variant)
        func run(_ scene: Scene, at times: [Double], _ body: (Double, OffscreenSession.SurfaceFields) -> Void) throws {
            let session = try OffscreenSession(material: material, inks: inks, surfaceTuning: tuning)
            try SceneMeasures.play(scene, on: session, times: times) { time, session in
                guard let fields = try session.surfaceFields(pigments: true) else { return }
                body(time, fields)
            }
        }
        var kept: [String: [Double]] = [:]
        try run(Scenes.wash, at: [1, 20]) { time, fields in
            kept["wash", default: []].append(PaperMeasures.totalPigment(fields))
            guard time == 20 else { return }
            let grid = PaperMeasures.settled(fields)
            let rim = PaperMeasures.rim(grid)
            print(String(format: "wash 20 s: irregularity %.3f; rim band %.1f px (peak %.1f px in), rim/interior %.3f (peak %.3f, interior %.4f); interior noise %.5f; inner optical density %.3f",
                         PaperMeasures.irregularity(grid), rim.band, rim.peakDepth, rim.ratio, rim.peak / rim.interior, rim.interior,
                         PaperMeasures.interiorNoise(grid), PaperMeasures.innerOpticalDensity(fields, inks: inks)))
            print(String(format: "  angular variation at 30%% of the radius %.4f, at 15%% %.4f, at 50%% %.4f",
                         PaperMeasures.angularVariation(grid, at: 0.3), PaperMeasures.angularVariation(grid, at: 0.15),
                         PaperMeasures.angularVariation(grid, at: 0.5)))
            print("  rim profile: " + rim.profile.prefix(24).map { String(format: "%.3f", $0) }.joined(separator: " "))
        }
        try run(Scenes.stroke1, at: [20]) { _, fields in
            print(String(format: "stroke 20 s: irregularity against a stadium %.3f", PaperMeasures.strokeIrregularity(PaperMeasures.settled(fields))))
        }
        try run(Scenes.wetonwet, at: [3, 8, 20]) { time, fields in
            kept["wetonwet", default: []].append(PaperMeasures.totalPigment(fields))
            guard time == 8 else { return }
            let cloud = PaperMeasures.cloud(fields, slot: 1)
            let dab = material.dropRadius(heldTime: Float(Scenes.inkTap)) * 2160 // fraction of the canvas short side
            print(String(format: "wetonwet 8 s: ink 2 (total %.0f) 90%% radius %.0f px, dab radius %.0f px, ratio %.2f; edge 10–90%% %.0f px",
                         cloud.total, cloud.radius90, dab, cloud.radius90 / dab, cloud.softness))
        }
        try run(Scenes.strokes, at: [8.5, 20]) { _, fields in kept["strokes", default: []].append(PaperMeasures.totalPigment(fields)) }
        for (name, totals) in kept.sorted(by: { $0.key < $1.key }) {
            print(String(format: "%@ pigment %+.4f%%", name, (totals.last! / totals.first! - 1) * 100))
        }
    }

    /// Brush marks (step 3.17): widths, gaps, the load and dry brush, pigment laid against kept.
    func measureBrush() throws {
        let library = MaterialLibrary()
        let definition = library.material(id: "watercolour-paper")
        let inks = definition.inks
        func play(_ scene: Scene, at time: Double, _ body: (OffscreenSession, OffscreenSession.SurfaceFields) -> Void) throws {
            let session = try OffscreenSession(definition: definition)
            try SceneMeasures.play(scene, on: session, times: [time]) { _, session in
                guard let fields = try session.surfaceFields(pigments: true) else { return }
                body(session, fields)
            }
        }
        // One type at a time, along the brushtypes scene's S-curves.
        for (index, type) in BrushType.brushes.enumerated() {
            let path = Scenes.brushtypesPath(index)
            let scene = Scene(name: "one", frameTimes: [20], events: Scenes.brushStroke(
                id: 1, from: 0, type: type, ink: 1, length: 1400, speed: Scenes.brushSpeed, path: path))
            try play(scene, at: 20) { session, fields in
                let samples = BrushMeasures.profile(fields, path: path, reach: type.defaultSize * 1.5)
                let gap = BrushMeasures.lowestCentre(samples, in: 0.08...0.92)
                let laid = session.brushLaid!
                let kept = fields.pigmentTotals
                print(String(format: "%@: OD %.3f; taper %.2f; pool %.2f; streaks %.3f; width %.1f px; centre lowest %.0f%% of median; pigment %+.4f%%",
                             type.rawValue,
                             BrushMeasures.centreOpticalDensity(fields, path: path, range: 0...0.6, inks: inks),
                             BrushMeasures.taper(samples), BrushMeasures.endPool(samples),
                             BrushMeasures.streaks(fields, path: path, reach: type.defaultSize * 1.5),
                             BrushMeasures.width(samples, in: 0.1...0.5), gap.lowest / gap.median * 100,
                             ((kept.inWater[0] + kept.settled[0]) / laid.pigment[0] - 1) * 100))
            }
        }
        let zigzag = Scenes.loadPath
        try play(Scenes.load, at: 30) { _, fields in
            let dry = BrushMeasures.dryBrush(fields, path: zigzag.path, range: 0.8...1, halfWidth: 20)
            let samples = BrushMeasures.profile(fields, path: zigzag.path, count: 800, reach: 40)
            print(String(format: "load: last 20%% covered %.3f, contrast %.1f; per length by fifths %@", dry.covered, dry.contrast,
                         BrushMeasures.perLength(samples, parts: 5).map { String(format: "%.2f", $0) }.joined(separator: " ")))
        }
        try play(Scenes.drybrush, at: 20) { _, fields in
            let dry = BrushMeasures.dryBrush(fields, path: Scenes.drybrushPath, range: 0.05...0.95, halfWidth: 20)
            print(String(format: "drybrush: covered %.3f, contrast %.1f", dry.covered, dry.contrast))
        }
        try play(Scenes.flatangle, at: 20) { _, fields in
            let widths = Scenes.flatStarts.map { start, direction in
                BrushMeasures.width(BrushMeasures.profile(fields, path: { s in start + direction * 900 * Float(s) }, reach: 90), in: 0.2...0.8)
            }
            print(String(format: "flat: along %.1f px, sideways %.1f px (%.1f×), diagonal %.1f px", widths[0], widths[1], widths[1] / widths[0], widths[2]))
        }
        try play(Scenes.pressure, at: 20) { _, fields in
            let samples = BrushMeasures.profile(fields, path: Scenes.pressurePath, count: 400, reach: 60)
            let light = BrushMeasures.width(samples, in: 0.01...0.06), firm = BrushMeasures.width(samples, in: 0.94...0.99)
            print(String(format: "pressure: %.1f px at 0.2, %.1f px at 1.0 (%.2f×)", light, firm, firm / light))
        }
        try play(Scenes.wetblend, at: 20) { _, fields in
            let bleed = BrushMeasures.bleed(fields, path: Scenes.wetblendRoundPath, range: Scenes.wetblendCrossing, slot: 2, reach: 200)
            print(String(format: "wetblend: ink 3 width %.1f px, %.2f× the brush; edges %.1f px", bleed.width,
                         bleed.width / BrushType.round.defaultSize, bleed.softness))
        }
    }

    /// The flat's stamp pattern and the flat's and fan's stroke ends (step 3.19).
    func measureEnds() throws {
        let definition = MaterialLibrary().material(id: "watercolour-paper")
        // The stamp pattern on a straight 1400 px flat stroke pulled sideways (down).
        let straight: (Double) -> SIMD2<Float> = { s in SIMD2(1920, 380 + 1400 * Float(s)) }
        let flat = Scene(name: "flat", frameTimes: [20], events: Scenes.brushStroke(
            id: 1, from: 0, type: .flat, ink: 1, length: 1400, speed: Scenes.brushSpeed, path: straight))
        let session = try OffscreenSession(definition: definition)
        try SceneMeasures.play(flat, on: session, times: [20]) { _, session in
            guard let fields = try session.surfaceFields(pigments: true) else { return }
            print(String(format: "flat straight: periodic peak %.4f", BrushMeasures.periodicPeak(fields, path: straight, length: 1400)))
        }
        // Along the sketch's land band, 1400 px of its centre line.
        let band: (Double) -> SIMD2<Float> = { s in SIMD2(300 + 1400 * Float(s), Scenes.sketchLandCentre) }
        let sketch = try OffscreenSession(definition: definition)
        try SceneMeasures.play(Scenes.sketch, on: sketch, times: [30]) { _, session in
            guard let fields = try session.surfaceFields(pigments: true) else { return }
            print(String(format: "sketch land band: periodic peak %.4f", BrushMeasures.periodicPeak(fields, path: band, length: 1400)))
        }
        for (index, type) in BrushType.brushes.enumerated() where type == .flat || type == .fan {
            let path = Scenes.brushtypesPath(index)
            let scene = Scene(name: "one", frameTimes: [20], events: Scenes.brushStroke(
                id: 1, from: 0, type: type, ink: 1, length: 1400, speed: Scenes.brushSpeed, path: path))
            let session = try OffscreenSession(definition: definition)
            try SceneMeasures.play(scene, on: session, times: [20]) { _, session in
                guard let fields = try session.surfaceFields(pigments: true) else { return }
                let samples = BrushMeasures.profile(fields, path: path, reach: type.defaultSize * 1.5)
                print(String(format: "%@: periodic peak %.4f; pool edge %.1f px; pool %.2f×", type.rawValue,
                             BrushMeasures.periodicPeak(fields, path: path, length: 1400),
                             BrushMeasures.poolEdge(fields, path: path, length: 1400), BrushMeasures.endPool(samples)))
            }
        }
    }

    /// Pools (step 3.20): spill past each type's silhouette at its end, the end's darkness, and
    /// nine flat strokes ending at one point.
    func measurePools() throws {
        let definition = MaterialLibrary().material(id: "watercolour-paper")
        for (index, type) in BrushType.brushes.enumerated() {
            let path = Scenes.brushtypesPath(index)
            let scene = Scene(name: "one", frameTimes: [20], events: Scenes.brushStroke(
                id: 1, from: 0, type: type, ink: 1, length: 1400, speed: Scenes.brushSpeed, path: path))
            let session = try OffscreenSession(definition: definition)
            try SceneMeasures.play(scene, on: session, times: [20]) { _, session in
                guard let fields = try session.surfaceFields(pigments: true) else { return }
                let samples = BrushMeasures.profile(fields, path: path, reach: type.defaultSize * 1.5)
                print(String(format: "%@: spill %.1f%%; end %.2f× median", type.rawValue,
                             BrushMeasures.poolSpill(fields, path: path, halfWidth: type.defaultSize / 2) * 100,
                             BrushMeasures.endPool(samples)))
            }
        }
        let session = try OffscreenSession(definition: definition)
        try SceneMeasures.play(Scenes.stack, on: session, times: [30]) { _, session in
            guard let fields = try session.surfaceFields(pigments: true) else { return }
            let samples = BrushMeasures.profile(fields, path: Scenes.stackPath, reach: 90)
            print(String(format: "stack: end %.2f× median", BrushMeasures.endPool(samples)))
        }
    }

    /// The sketch's land block at 30 s (step 3.21): mean CIE L*, C* and hue over its inner part,
    /// against raw sienna's masstone hue.
    func measureMasstone() throws {
        let definition = MaterialLibrary().material(id: "watercolour-paper")
        func lab(_ c: SIMD3<Double>) -> SIMD3<Double> {
            let x = 0.4865709 * c.x + 0.2656677 * c.y + 0.1982173 * c.z
            let y = 0.2289746 * c.x + 0.6917385 * c.y + 0.0792869 * c.z
            let z = 0.0451134 * c.y + 1.0439444 * c.z
            func f(_ t: Double) -> Double { t > 0.008856 ? Foundation.pow(t, 1.0 / 3) : 7.787 * t + 16.0 / 116 }
            let fx = f(x / 0.95047), fy = f(y), fz = f(z / 1.08883)
            return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
        }
        func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : Foundation.pow((v + 0.055) / 1.055, 2.4) }
        let r = decode(0x6B / 255.0), g = decode(0x3A / 255.0), b = decode(0x12 / 255.0)
        let mass = lab(SIMD3(0.8224621 * r + 0.177538 * g, 0.0331941 * r + 0.9668058 * g,
                             0.0170827 * r + 0.0723974 * g + 0.9105199 * b))
        let massHue = atan2(mass.z, mass.y) * 180 / .pi
        let session = try OffscreenSession(definition: definition)
        let width = 1920, height = 1080
        try SceneMeasures.play(Scenes.sketch, on: session, times: [30]) { _, session in
            let pixels = try session.render(width: width, height: height)
            var sum = SIMD3<Double>.zero, count = 0.0
            for y in 1000 / 2..<1280 / 2 {
                for x in 1800 / 2..<2040 / 2 {
                    let i = (y * width + x) * 4
                    let c = SIMD3((0..<3).map { Double(Float(Float16(bitPattern: pixels[i + $0]))) })
                    sum += lab(SIMD3(max(c[0], 0), max(c[1], 0), max(c[2], 0)))
                    count += 1
                }
            }
            let mean = sum / count
            let hue = atan2(mean.z, mean.y) * 180 / .pi
            print(String(format: "land block: L* %.1f, C* %.1f, hue %.1f° (masstone hue %.1f°, off by %.1f°)",
                         mean.x, (mean.y * mean.y + mean.z * mean.z).squareRoot(), hue, massHue, abs(hue - massHue)))
        }
    }

    /// The dried glaze washes' edges by direction (step 3.22).
    func measureEdges() throws {
        let definition = MaterialLibrary().material(id: "watercolour-paper")
        let session = try OffscreenSession(definition: definition)
        try SceneMeasures.play(Scenes.glaze, on: session, times: [32]) { _, session in
            guard let fields = try session.surfaceFields(pigments: true) else { return }
            for slot in [0, 2] {
                let grid = PaperMeasures.settled(fields, slot: slot)
                let edge = PaperMeasures.directionalIrregularity(grid)
                print(String(format: "glaze ink %d: sides %.3f, top and bottom %.3f, ratio %.3f; outline %.3f", slot + 1,
                             edge.sides, edge.ends, edge.sides / edge.ends, PaperMeasures.irregularity(grid)))
            }
        }
    }

    /// The `granulation` scene at 20 s (step 3.22) with the paper's granulation `value`: each
    /// wash's correlation of settled pigment with the paper's valleys, and its inside noise.
    func measureGranulation(_ value: Float) throws {
        var definition = MaterialLibrary().material(id: "watercolour-paper")
        definition.params.paper!.granulation = value
        let session = try OffscreenSession(definition: definition)
        try SceneMeasures.play(Scenes.granulation, on: session, times: [20]) { _, session in
            guard let fields = try session.surfaceFields(pigments: true), let paper = try session.paperHeight() else { return }
            var line = String(format: "granulation %.2f:", value)
            for (slot, centre) in Scenes.granulationCentres.enumerated() {
                let correlation = PaperMeasures.granulation(fields, heights: paper.heights, slot: slot, centre: centre, radius: 150)
                let noise = PaperMeasures.interiorNoise(PaperMeasures.settled(fields, slot: slot))
                line += String(format: " ink %d correlation %.3f noise %.5f;", slot + 1, correlation, noise)
            }
            print(line)
        }
    }

    /// Backruns (step 3.23): the bloom at 30 s from a clear dab at 6 s and, as a control, at 1.5 s.
    func measureBackrun() throws {
        var definition = MaterialLibrary().material(id: "watercolour-paper")
        for strength in (ProcessInfo.processInfo.environment["PENDA_BACKRUN"] ?? "").split(separator: ",") {
            definition.params.paper!.backrunStrength = Float(strength)!
            print("backrunStrength \(strength)")
            try measureBackrun(definition)
        }
        if ProcessInfo.processInfo.environment["PENDA_BACKRUN"] == nil { try measureBackrun(definition) }
    }

    func measureBackrun(_ definition: MaterialDefinition) throws {
        // The control is measured over the area the backrun's water reached: in a wash still wet,
        // the wash's own flow makes "where the new water reached" meaningless.
        var backrunReached: [Bool] = []
        for (name, dab) in [("backrun", Scenes.backrunDab), ("control", Scenes.backrunControlDab)] {
            let session = try OffscreenSession(definition: definition)
            let scene = Scenes.backrun(at: dab, name: name, frames: [30])
            var times = stride(from: dab + 0.05, through: dab + 6, by: 0.1).map { $0 }
            times.insert(dab - 0.05, at: 0)
            times.append(Scenes.backrunEnd)
            var reached: [Bool] = [], before: [Float] = [], standingBefore = 0
            try SceneMeasures.play(scene, on: session, times: times) { time, session in
                guard let fields = try session.surfaceFields(pigments: time >= Scenes.backrunEnd) else { return }
                if time < dab {
                    standingBefore = fields.water.filter { $0 > 0 }.count
                    before = fields.water
                    reached = fields.water.map { _ in false }
                    return
                }
                if time < Scenes.backrunEnd {
                    // The new water reached a cell where its water stands 0.02 deeper than before the dab.
                    for index in fields.water.indices where fields.water[index] > before[index] + 0.02 { reached[index] = true }
                    return
                }
                if name == "backrun" { backrunReached = reached }
                let bloom = PaperMeasures.bloom(fields, reached: name == "backrun" ? reached : backrunReached)
                print(String(format: "%@: standing water cells before the dab %d; bloom area %.0f px², inside %.3f, edge %.3f, outline %.3f",
                             name, standingBefore, bloom.area, bloom.inside, bloom.edge, bloom.outline))
            }
        }
    }

    func runScenes() throws {
        if options.scene == "wash-water" {
            let session = try OffscreenSession(definition: MaterialLibrary().material(id: "watercolour-paper"))
            let scene = Scenes.backrun(at: 100, name: "w", frames: [])
            try SceneMeasures.play(scene, on: session, times: [10, 12, 13, 14, 15, 17]) { time, session in
                guard let f = try session.surfaceFields(pigments: false) else { return }
                let standing = f.water.filter { $0 > 0 }
                let deep = f.water.filter { $0 > 0.02 }.count
                let wet = f.damp.indices.filter { f.damp[$0] >= f.wetThreshold }.count
                let dampCells = f.damp.filter { $0 > 0.05 }
                print(String(format: "t %.1f: standing %d cells, mean %.4f, max %.4f, over 0.02: %d; damp ≥ wet threshold (%.2f) %d cells, damp > 0.05 %d cells, mean %.3f", time, standing.count,
                             standing.reduce(0, +) / Float(max(standing.count, 1)), standing.max() ?? 0, deep, f.wetThreshold, wet,
                             dampCells.count, dampCells.reduce(0, +) / Float(max(dampCells.count, 1))))
            }
            return
        }
        if options.scene == "backrun-measure" {
            try measureBackrun()
            return
        }
        if options.scene == "halo-measure" {
            let definition = library.material(id: "rice-paper")
            let session = try OffscreenSession(material: material(variant: options.variant), inks: definition.inks,
                                               surfaceTuning: tuning)
            let result = try PaperMeasures.riceHalo(session)
            for (index, halo) in result.halos.enumerated() {
                print(String(format: "%.0f px/s: centre L* %.1f, core %.3f, halo width %.1f px, density %.2f",
                             Scenes.haloSpeeds[index], result.lightness[index], halo.core, halo.width, halo.density))
            }
            return
        }
        if options.scene == "pen-measure" {
            let paper = library.material(id: "watercolour-paper"), rice = library.material(id: "rice-paper")
            let r = try PenMeasures.pen(paper: OffscreenSession(definition: paper), rice: OffscreenSession(definition: rice))
            print(String(format: "pen A: light %.2f px, full %.2f px (%.2fx); largest step %.2f px; mid steady %.2f px, fast %.2f px (%.2fx); edge RMS %.3f px",
                         r.lightWidth, r.fullWidth, r.flex, r.largestStep, r.steadyMidWidth, r.fastMidWidth, r.speedRatio, r.edgeRMS))
            print(String(format: "pen B: pools start %.2f / %.2f px (%.2fx), stop %.2f / %.2f px (%.2fx); run start density %.3f, skipping from s %.3f, density before %.0f%%, last 15%% coverage %.0f%%; press centre %.0f%% of edge peaks, gap %.2f px; outline paper %.3f, rice %.3f (%.2fx)",
                         r.startPool, r.startSteady, r.startPoolRatio, r.stopPool, r.stopSteady, r.stopPoolRatio,
                         r.runStartDensity, r.skipStart, r.densityBeforeSkip * 100, r.endCoverage * 100, r.railCentre * 100, r.railGap,
                         r.paperOutline, r.riceOutline, r.outlineRatio))
            print(String(format: "pen 3.47 A: ink L* %.1f, chroma %.1f (a* %.1f, b* %.1f); halo band %.1f%% of the line",
                         r.inkLightness, r.inkChroma, r.inkAB.x, r.inkAB.y, r.haloShare * 100))
            print(String(format: "pen 3.47 B: blob aspect start %.2f, stop %.2f; axis low start %.2f, stop %.2f of the line; run-out lightest %+.2f%% vs bare paper",
                         r.startAspect, r.stopAspect, r.startDip, r.stopDip, r.runOutLighter * 100))
            return
        }
        if options.scene == "deep-wash-measure" {
            for rice in [false, true] {
                let washes = try DeepWashMeasures.measure(on: OffscreenSession(definition: library.material(id: rice ? "rice-paper" : "watercolour-paper")), rice: rice)
                for (index, w) in washes.enumerated() {
                    print(String(format: "deep wash %@ %d: radius %.0f px; 4th harmonic %.1f%% (%d inner edge px); longest straight %.0f px",
                                 rice ? "rice" : "paper", index + 1, w.radius, w.harmonic4 * 100, w.innerEdgePixels, w.longestStraight))
                }
            }
            return
        }
        if options.scene == "deep-wash-flow" {
            for id in ["watercolour-paper", "rice-paper"] {
                let session = try OffscreenSession(definition: library.material(id: id))
                print(String(format: "flow %@: 4th harmonic %.2f%%", id, try DeepWashMeasures.flowHarmonic(on: session) * 100))
            }
            return
        }
        if ["preset-measure", "linen-measure", "sumi-measure"].contains(options.scene) {
            // Steps 3.54, 3.55: the presets against their parents and targets.
            let all = options.scene == "preset-measure"
            if all || options.scene == "linen-measure" {
                for id in ["canvas", "linen"] {
                    let w = try PresetMeasures.weave(OffscreenSession(definition: library.material(id: id)))
                    print(String(format: "weave %@: dominant %.2f px; thread peak %.2f px at %.2f of it; crest variation %.3f; slubs %.1f%% of crests; ground L* %.1f a* %.1f b* %.1f",
                                 id, w.period, w.threadPeriod, w.threadPower, w.crestVariation, w.slubShare * 100, w.ground.x, w.ground.y, w.ground.z))
                }
                let d = try PresetMeasures.linenDrag(OffscreenSession(definition: library.material(id: "linen")))
                print(String(format: "linen dry brush: weave peak %.5f over bare %.5f = %.2fx (limit 4.42); partial coverage %.1f%% (target 60%%); along/across %.2f; largest jump %.1f%%",
                             d.weavePeak, d.bareWeavePeak, d.weavePeak / max(d.bareWeavePeak, 1e-9), d.partial * 100, d.ratio, d.largestJump * 100))
            }
            if all {
                let milk = try PresetMeasures.milk(OffscreenSession(definition: library.material(id: "milk-in-tea")))
                for m in milk {
                    print(String(format: "milk t=%4.1f s: centre (%.0f, %.0f), total %.1f, area %.0f px2, ink in slots 1-3 %.3f",
                                 m.time, m.centre.x, m.centre.y, m.total, m.area, m.otherInk))
                }
            }
            if all || options.scene == "sumi-measure" {
                let sumi = library.material(id: "suminagashi")
                for r in try PresetMeasures.rings(OffscreenSession(definition: sumi)) {
                    print(String(format: "suminagashi %2.0f s: %d sumi rings expected, %d regions, %d all round; bend least %.2f%% median %.2f%% outermost %.2f%%; spacing CV %.1f%% (pair median %.1f%%); median ring width %.1f px; sumi area %.4f, indigo %.4f; boundary sumi %.2f indigo %.2f px; pattern %.1f%% of tray; top speed %.2f px/s",
                                 r.time, r.expected, r.regions, r.rings, r.leastBend * 100, r.medianBend * 100, r.outerBend * 100,
                                 r.spacingVariation * 100, r.pairSpacingVariation * 100, r.medianWidth,
                                 r.sumiArea, r.indigoArea, r.sumiBoundary, r.indigoBoundary, r.pattern * 100, r.topSpeed))
                }
                let t = try PresetMeasures.tools(alone: OffscreenSession(definition: sumi), rake: OffscreenSession(definition: sumi),
                                                 stylus: OffscreenSession(definition: sumi))
                print(String(format: "suminagashi tools: rake changed %d px, added %d operations; stylus changed %d px",
                             t.rakePixels, t.rakeOperations, t.stylusPixels))
            }
            return
        }
        if options.scene == "blot-measure" {
            let r = try BlotMeasures.blot(on: OffscreenSession(definition: library.material(id: "watercolour-paper")))
            print(String(format: "blot: water lift %.1f%% at release; staining %.2fx; dry wash %+.2f%%", r.waterLift * 100, r.stainingRatio, (r.dryChange - 1) * 100))
            print(String(format: "blot A: tint %.1f%%; edge 10-90%% %.1f px (%d profiles); beads p95 %.3fx",
                         r.tint * 100, r.edgeTransition, r.edgeProfiles, r.beads))
            print(String(format: "blot B: radius SD %.1f%% (off the ellipse %.1f%%); longest straight %.1f px; texture %.4f vs %.4f (%.2fx)",
                         r.radiusSD * 100, r.radiusSDOffEllipse * 100, r.longestStraight, r.liftSD, r.washSD, r.textureRatio))
            return
        }
        if options.scene == "pencil-measure" {
            let paper = library.material(id: "watercolour-paper"), rice = library.material(id: "rice-paper")
            let r = try PencilMeasures.pencil(paper: OffscreenSession(definition: paper), rice: OffscreenSession(definition: rice))
            print(String(format: "pencil 3.48: tooth correlation %.2f (rice %.2f); L* lightest %.1f, full %.1f; smudge conserved %.4f",
                         r.lightCorrelation, r.riceLightCorrelation, r.lightTone, r.fullTone, r.smudgeConserved))
            print(String(format: "pencil A: axis/diagonal gradient energy %.2f; dense SD %.1f%% of mean; autocorrelation along %.3f, across %.3f (%.2fx)",
                         r.axisEnergyRatio, r.denseSD * 100, r.denseAlong, r.denseAcross, r.denseAutocorrelationRatio))
            print(String(format: "pencil B: smudge lightest %+.2f%% vs bare paper, mean %+.1f%%; dense at 35° %+.1f%%, at 45° %+.1f%% vs head-on",
                         r.smudgeLightest * 100, (r.smudgeMean - 1) * 100, r.sheenDefault * 100, r.sheen45 * 100))
            print(String(format: "pencil 3.50 A: hatch width %.2f px, edge 10-90%% %.2f px, 5 px from the ends %.0f%% / %.0f%% of mid (%d strokes)",
                         r.hatchWidth, r.hatchEdge, r.hatchStartWidth * 100, r.hatchEndWidth * 100, r.hatchLinesMeasured))
            print("pencil 3.50 B: dense outline SD per side (left, right, top, bottom) " + r.outlineSD.map { String(format: "%.1f px", $0) }.joined(separator: ", ")
                  + String(format: "; hatch darkness variation %.1f%% of mean", r.hatchDarknessVariation * 100))
            return
        }
        if options.scene == "marbling-measure" {
            let definition = library.material(id: "marbling")
            var tuned = definition.params
            if let value = ProcessInfo.processInfo.environment["COMB_SHIFT"].flatMap(Float.init) { tuned.topView?.marbling?.combShift = value }
            if let value = ProcessInfo.processInfo.environment["COMB_FALLOFF"].flatMap(Float.init) { tuned.topView?.marbling?.combFalloff = value }
            if let value = ProcessInfo.processInfo.environment["STYLUS_FALLOFF"].flatMap(Float.init) { tuned.topView?.marbling?.falloffLength = value }
            if let value = ProcessInfo.processInfo.environment["STYLUS_SHIFT"].flatMap(Float.init) { tuned.topView?.marbling?.stylusShift = value }
            let result = try MarblingMeasures.marbling(OffscreenSession(material: tuned, inks: definition.inks))
            print(String(format: "marbling A: roughness %.3f px RMS over %d points; boundary width widest %.2f px, mean %.2f px",
                         result.roughness, result.roughnessPoints, result.boundaryWidth, result.meanBoundaryWidth))
            print(String(format: "marbling B: coverage %.2f%% at 3 s; period %.2f px (8-128), %.2f px (8-1024)",
                         result.coverage * 100, result.period, result.widePeriod))
            print(String(format: "marbling turning: 7 s largest %.1f deg (99.9%% %.1f, %d points); 12 s largest %.1f deg (99.9%% %.1f, %d points)",
                         result.turningAt7.largest, result.turningAt7.p999, result.turningAt7.points,
                         result.turningAt12.largest, result.turningAt12.p999, result.turningAt12.points))
            print(String(format: "marbling areas: before %@, after %@, largest change %.3f%%",
                         result.areasBefore.map { String(format: "%.0f", $0) }.joined(separator: "/"),
                         result.areasAfter.map { String(format: "%.0f", $0) }.joined(separator: "/"), result.areaChange * 100))
            let strokes = try MarblingMeasures.strokeTurning(OffscreenSession(material: tuned, inks: definition.inks))
            print(String(format: "marbling A (strokes over smooth rings): 7 s largest %.1f deg (99.9%% %.1f, %d points); 12 s largest %.1f deg (99.9%% %.1f, %d points)",
                         strokes.at7.largest, strokes.at7.p999, strokes.at7.points, strokes.at12.largest, strokes.at12.p999, strokes.at12.points))
            let curved = try MarblingMeasures.curvedRake(OffscreenSession(material: tuned, inks: definition.inks))
            print(String(format: "marbling curved rake: live vs fresh %.4f%% px differ; area change %.3f%%; widest boundary %.2f px; roughness %.3f px",
                         curved.mismatch * 100, curved.areaChange * 100, curved.boundaryWidth, curved.roughness))
            let rings = try MarblingMeasures.rings(OffscreenSession(definition: definition))
            print("marbling rings: " + rings.areas.map { String(format: "%.4f", $0) }.joined(separator: ", ") + ", \(rings.runs) runs")
            for item in try MarblingMeasures.rakeFalloff(OffscreenSession(material: tuned, inks: definition.inks)) {
                print(String(format: "marbling rake: %.0f px from a tine: shift %.2f px, model %.2f px", item.distance, item.measured, item.model))
            }
            let baked = try MarblingMeasures.baked(OffscreenSession(material: tuned, inks: definition.inks))
            print(String(format: "marbling baked: %d operations, %d bakes, area error %.3f%%, widest boundary %.2f px",
                         baked.operations, baked.bakes, baked.areaError * 100, baked.boundaryWidth))
            return
        }
        if options.scene == "oil-look" {
            let oil = library.material(id: "oil-on-water")
            let drops = try OilLook.oil(OffscreenSession(material: material(variant: options.variant), inks: oil.inks))
            for drop in drops {
                print(String(format: "drop r%.0f at %.0f,%.0f: chroma inner/outer %.2f, densest/colour %.2f, rim/tray %.2f, see-through %.2f, offset at half %.2f px",
                             drop.radius, drop.centre.x, drop.centre.y, drop.chromaRatio, drop.chromaOfColour, drop.rimRatio,
                             drop.seeThrough, drop.offsetAtHalf))
            }
            return
        }
        if options.scene == "oil-measure" {
            let oil = library.material(id: "oil-on-water")
            var params = oil.params
            for (key, value) in options.overrides {
                switch key {
                case "surfaceTension": params.topView?.oil?.surfaceTension = Float(value)
                case "interfaceWidth": params.topView?.oil?.interfaceWidth = Float(value)
                case "sharpening": params.topView?.oil?.sharpening = Float(value)
                case "sharpeningPasses": params.topView?.oil?.sharpeningPasses = Int(value)
                case "surfaceDrag": params.topView?.surfaceDrag = Float(value)
                case "velocityFade": params.velocityFade = Float(value)
                case "stirStrength": params.stirStrength = Float(value)
                case "stirRadius": params.stirRadius = Float(value)
                case "pressureCycles": params.pressureCycles = Int(value)
                case "viscosity": params.viscosity = Float(value)
                default: throw PreviewError.usage("Unknown oil key \(key).")
                }
            }
            let result = try OilMeasures.oil(OffscreenSession(material: params, inks: oil.inks))
            print(String(format: "A: volume error %.3f%%, interface 10-90%% %.2f px, residue %.4f%% (with up to %d micro-droplets %.4f%%), min circularity (<60 px) %.3f of %d drops",
                         result.volumeError * 100, result.interfaceWidth, result.residue * 100, result.specks, result.residueWithSpecks * 100,
                         result.minimumCircularity, result.smallDrops))
            for (index, merge) in result.merges.enumerated() {
                print(String(format: "B: pair %d merged at %@ s, area %.3f at merge, %.3f at 6 s", index + 1,
                             merge.time.map { String(format: "%.2f", $0) } ?? "never", merge.areaAtMerge, merge.areaAt6))
            }
            print("B: stirred drops \(result.stirredBefore) before the stir, \(result.stirredAfter) at 6 s")
            for snapshot in result.snapshots where [0.5, 1.5, 2, 3, 6].contains(where: { abs($0 - snapshot.time) < 1e-3 }) {
                let drops = snapshot.drops.map { String(format: "r%.0f c%.2f", $0.radius, $0.circularity) }.joined(separator: ", ")
                print(String(format: "t %.1f: volume %.4f, width %.2f px, residue %.4f%% at %.0f,%.0f, specks %d; drops: %@", snapshot.time, snapshot.volume / result.snapshots[0].volume, snapshot.interfaceWidth,
                             snapshot.residue * 100, snapshot.residueAt.x, snapshot.residueAt.y, snapshot.specks, drops))
            }
            return
        }
        if options.scene == "silk-measure" {
            let silk = library.material(id: "silk"), paper = library.material(id: "watercolour-paper")
            let wicking = try SilkMeasures.wicking(silk: OffscreenSession(material: silk.params, inks: silk.inks),
                                                   paper: OffscreenSession(material: paper.params, inks: paper.inks))
            func line(_ name: String, _ spread: SilkMeasures.Spread) -> String {
                String(format: "%@: radius %.1f px, diagonal/axes %.3f, 4th harmonic %.2f%%, irregularity %.2f%%, edge 10-90%% %.1f px, tide %.2fx",
                       name, spread.radius, spread.diagonalOverAxes, spread.harmonic4 * 100, spread.irregularity * 100, spread.edgeWidth, spread.tide)
            }
            print(line("red", wicking.silk) + String(format: "; paper %.1f px, ratio %.2f", wicking.paper.radius,
                                                         wicking.silk.radius / max(wicking.paper.radius, 1e-9)))
            let resist = try SilkMeasures.resist(OffscreenSession(material: silk.params, inks: silk.inks))
            if let yellow = resist.yellow { print(line("yellow (below)", yellow)) }
            print(String(format: "resist: red inside/outside %.4f%%, blue fills the 4 px band %.1f%%, blue near line / mean inside %.3f",
                         resist.redInside * 100, resist.blueFill * 100, resist.bluePool))
            return
        }
        if options.scene == "knife-measure" {
            let definition = library.material(id: "canvas")
            let body = try CanvasMeasures.body(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            let knife = try CanvasMeasures.knife(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "knife: plane height sd %.4f px (mean %.3f), red body sd %.4f px, ratio %.3f; ridges per line %@; side ridges %.2fx; "
                         + "edge sd %.2f px; end coverage %.1f%%; wet scrape %.3f -> %.3f px (drop %.1f%%), residue-valley correlation %.3f, "
                         + "scrape edge sd %.2f px, conservation error %.2f%%; dry %.3f -> %.3f px (change %.2f%%)",
                         knife.planeDeviation, knife.planeMean, body.interiorDeviation, knife.planeDeviation / max(body.interiorDeviation, 1e-9),
                         knife.ridges.map(String.init).joined(separator: " "), knife.sideRatio, knife.edgeDeviation, knife.endCoverage * 100,
                         knife.wetBefore, knife.wetAfter, knife.wetDrop * 100, knife.residueCorrelation, knife.scrapeEdgeDeviation,
                         knife.conservationError * 100, knife.dryBefore, knife.dryAfter, knife.dryChange * 100))
            return
        }
        if options.scene == "canvas-measure" {
            let definition = library.material(id: "canvas")
            let ridges = try CanvasMeasures.ridges(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "white flat: ridges per line %@, mean thickness %.3f px, peak-to-valley %.2f of it; luminance sd lit %.4f, flat %.4f, ratio %.1f",
                         ridges.ridges.map(String.init).joined(separator: " "), ridges.meanThickness, ridges.peakToValley,
                         ridges.litVariation, ridges.flatVariation, ridges.ratio))
            let dry = try CanvasMeasures.dryBrush(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "dry brush: %.3f of the coverage on weave peaks, band covered %.3f, luminance-weave correlation %.3f",
                         dry.onPeaks, dry.covered, dry.correlation))
            let body = try CanvasMeasures.body(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "red round: first 20%% %.3f px, at 10%% %.3f, at 80%% %.3f (%.2f of it), outline %.3f",
                         body.startThickness, body.at10, body.at80, body.thinning, body.outline))
            let bare = try CanvasMeasures.bare(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "bare canvas: luminance sd %.5f, strongest periodic peak %.5f", bare.deviation, bare.peak))
            let tracks = try CanvasMeasures.ridgeTracks(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "flat ridges: counts %@, drift over 500 px %.2f px, spacing variation %.3f",
                         tracks.counts.map(String.init).joined(separator: " "), tracks.drift, tracks.spacingVariation))
            let thin = try CanvasMeasures.thinPaintPeaks(red: OffscreenSession(material: material(variant: options.variant), inks: definition.inks),
                                                         dry: OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "thin paint periodic peak (3-40 px): red end %.5f, dry brush %.5f", thin.red, thin.dry))
            let drag = try CanvasMeasures.thinDrag(red: OffscreenSession(material: material(variant: options.variant), inks: definition.inks),
                                                   dry: OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            for (name, d) in [("red end", drag.red), ("dry brush", drag.dry)] {
                print(String(format: "thin paint drag, %@: along %.1f px, across %.1f px (ratio %.2f), largest 50 px jump %.1f%%, peak 3-10 px %.5f",
                             name, d.along, d.across, d.ratio, d.largestJump * 100, d.finePeak))
                print(String(format: "thin paint soft catch, %@: partial coverage %.1f%% of painted, weave peak %.5f (bare beside %.5f, %.2fx)",
                             name, d.partial * 100, d.weavePeak, d.bareWeavePeak, d.weavePeak / max(d.bareWeavePeak, 1e-9)))
            }
            let blend = try CanvasMeasures.wetBlend(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "wet blend: red share 30 px past wet crossing %.1f%%, half by %.0f px, past dry crossing %.1f%%; "
                         + "mix L* %.1f C %.1f h %.0f (red %.1f/%.1f/%.0f, blue %.1f/%.1f/%.0f): chroma %.0f%% of mean, hue between %@, L* margin %.1f; "
                         + "streaks along %.1f px across %.1f px (ratio %.2f), across CV %.2f; conservation error %.2f%% of %.0f lifted",
                         blend.wetAt30 * 100, blend.halfDistance, blend.dryAt30 * 100, blend.mixed.x, blend.mixed.y, blend.mixed.z,
                         blend.red.x, blend.red.y, blend.red.z, blend.blue.x, blend.blue.y, blend.blue.z, blend.chromaShare * 100,
                         blend.hueBetween ? "yes" : "no", blend.lightnessMargin, blend.streakAlong, blend.streakAcross, blend.streakRatio,
                         blend.acrossVariation, blend.conservationError * 100, blend.lifted))
            let knife = try CanvasMeasures.knife(OffscreenSession(material: material(variant: options.variant), inks: definition.inks))
            print(String(format: "knife: plane height sd %.4f px (mean %.3f), red body sd %.4f px, ratio %.3f; ridges per line %@; side ridges %.2fx; "
                         + "edge sd %.2f px; end coverage %.1f%%; wet scrape %.3f -> %.3f px (drop %.1f%%), residue-valley correlation %.3f, "
                         + "scrape edge sd %.2f px, conservation error %.2f%%; dry %.3f -> %.3f px (change %.2f%%)",
                         knife.planeDeviation, knife.planeMean, body.interiorDeviation, knife.planeDeviation / max(body.interiorDeviation, 1e-9),
                         knife.ridges.map(String.init).joined(separator: " "), knife.sideRatio, knife.edgeDeviation, knife.endCoverage * 100,
                         knife.wetBefore, knife.wetAfter, knife.wetDrop * 100, knife.residueCorrelation, knife.scrapeEdgeDeviation,
                         knife.conservationError * 100, knife.dryBefore, knife.dryAfter, knife.dryChange * 100))
            return
        }
        if options.scene == "rice-measure" {
            let definition = library.material(id: "rice-paper")
            let session = try OffscreenSession(material: material(variant: options.variant), inks: definition.inks,
                                               surfaceTuning: tuning)
            let dab = try PaperMeasures.riceDab(session)
            print(dab.areas.map { String(format: "%.2fs %.0f", $0.time, $0.area) }.joined(separator: ", "))
            print("wet " + dab.wet.map { String(format: "%.0f/%.3f", $0.area, $0.deepest) }.joined(separator: ", "))
            print(String(format: "90%% at %.2f s; standing cells at 3 s %d; outline %.3f; near fibre %.3f (paper %.3f)",
                         dab.ninetyPercentTime, dab.standingAt3, dab.feathering.outline, dab.feathering.nearFibre,
                         dab.feathering.paperNearFibre))
            return
        }
        if options.scene == "granulation-measure" {
            for value in (ProcessInfo.processInfo.environment["PENDA_GRANULATION"] ?? "0").split(separator: ",") {
                try measureGranulation(Float(value)!)
            }
            return
        }
        if options.scene == "edges" {
            try measureEdges()
            return
        }
        if options.scene == "masstone" {
            try measureMasstone()
            return
        }
        if options.scene == "pools" {
            try measurePools()
            return
        }
        if options.scene == "ends" {
            try measureEnds()
            return
        }
        if options.scene == "brush" {
            try measureBrush()
            return
        }
        if options.scene == "look" {
            try measureLook()
            return
        }
        if options.scene == "paper" {
            try measurePaper()
            return
        }
        if options.scene == "compare" {
            try compare()
            return
        }
        if options.scene == "measure" {
            try measure(variant: options.variant)
            return
        }
        if options.scene == "thick" {
            try measureThick()
            return
        }
        let requested = options.scene == "all" ? ["drops", "stir", "sink", "drift", "droplanding"] : [options.scene]
        for name in requested {
            guard let scene = Scenes.scene(named: name) else { continue }
            let start = Date()
            if name == "light" {
                // The drops scene at 10 s, lit from four sides and unlit.
                try run(scene, variant: options.variant, times: [], seconds: lightSceneTime, lightFrames: true)
            } else {
                let seconds = options.seconds ?? scene.defaultSeconds
                // In `all`, the drops run also writes the light frames when it passes 10 s.
                let lightFrames = options.scene == "all" && name == "drops" && seconds >= lightSceneTime
                try run(scene, variant: options.variant, seconds: seconds, lightFrames: lightFrames)
                if name == "sink" {
                    for (after, travel) in try sinkTravel(variant: options.variant, after: [8, 16]) {
                        print(String(format: "  sink: blue drop's centre of mass %.0f canvas px lower %2.0f s after release",
                                     travel, after))
                    }
                }
            }
            print(String(format: "%@: %.1f s", name, Date().timeIntervalSince(start)))
        }
    }
}

do {
    // Step SA1: a showcase scene file.
    if CommandLine.arguments.dropFirst().first == "script" {
        let options = try parseScriptOptions(Array(CommandLine.arguments.dropFirst(2)))
        try FileManager.default.createDirectory(at: options.output, withIntermediateDirectories: true)
        let start = Date()
        let written = try runScript(options)
        for url in written {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            print(String(format: "%9d  %@", size, url.path))
        }
        print(String(format: "Total: %.1f s, %d files", Date().timeIntervalSince(start), written.count))
        exit(0)
    }
    let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
    try FileManager.default.createDirectory(at: options.output, withIntermediateDirectories: true)
    let start = Date()
    let runner = Runner(options: options)
    try runner.runScenes()
    for url in runner.written {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        print(String(format: "%9d  %@", size, url.path))
    }
    print(String(format: "Total: %.1f s, %d files", Date().timeIntervalSince(start), runner.written.count))
} catch {
    FileHandle.standardError.write(Data("penda-preview: \(error)\n".utf8))
    exit(1)
}

