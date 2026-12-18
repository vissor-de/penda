import CoreGraphics
import Foundation
import ImageIO
import PendaEngine
import PendaScenes
import UniformTypeIdentifiers

// Step SA1: `penda-preview script --file <scene.json> --out <folder> [--size WxH] [--seeds N]
// [--moments a,b,c]` plays a showcase scene file on the real engine. It writes each seed's frame
// at each moment (<name>_s<seed>_t<moment>.png, at --size, 1280 × 720 by default), a contact
// sheet of them all (<name>_sheet.png: a row per seed, a column per moment, at most 3840 px wide)
// and <name>_sheet.json (what was played and how long it took).

struct ScriptOptions {
    var file: URL
    var output: URL
    var width = 1280
    var height = 720
    var seeds: Int?
    var moments: [Double]?
}

func parseScriptOptions(_ arguments: [String]) throws -> ScriptOptions {
    var file: URL?, output: URL?
    var size = (1280, 720)
    var seeds: Int?
    var moments: [Double]?
    var index = 0
    while index < arguments.count {
        let flag = arguments[index]
        guard index + 1 < arguments.count else { throw PreviewError.usage("\(flag) needs a value.") }
        let value = arguments[index + 1]
        switch flag {
        case "--file": file = URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
        case "--out": output = URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
        case "--size":
            let parts = value.lowercased().split(separator: "x").compactMap { Int($0) }
            guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { throw PreviewError.usage("Bad --size \(value).") }
            size = (parts[0], parts[1])
        case "--seeds":
            guard let count = Int(value), count >= 1 else { throw PreviewError.usage("Bad --seeds \(value).") }
            seeds = count
        case "--moments":
            let values = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard !values.isEmpty, values.allSatisfy({ $0 >= 0 }) else { throw PreviewError.usage("Bad --moments \(value).") }
            moments = values
        default:
            throw PreviewError.usage("Unknown option \(flag) for script.")
        }
        index += 2
    }
    guard let file else { throw PreviewError.usage("script needs --file <scene.json>.") }
    guard let output else { throw PreviewError.usage("No --out folder given.") }
    return ScriptOptions(file: file, output: output, width: size.0, height: size.1, seeds: seeds, moments: moments)
}

struct SheetRecord: Encodable {
    var name: String
    var material: String
    var base: String?
    var seeds: Int
    var moments: [Double]
    var size: [Int]
    var sheet: String
    var sheetSize: [Int]
    var frames: [String]
    var notes: [String]
    var secondsPerSeed: [Double]
    /// Each frame's share of pixels changed from the empty canvas (any channel off by over 6/255).
    var changed: [String: Double]
}

/// The share of pixels of `bytes` that differ from `empty` by over 6/255 in any channel.
func changedShare(_ bytes: [UInt8], from empty: [UInt8]) -> Double {
    var count = 0
    let pixels = bytes.count / 4
    for index in 0..<pixels {
        let i = index * 4
        if abs(Int(bytes[i]) - Int(empty[i])) > 6 || abs(Int(bytes[i + 1]) - Int(empty[i + 1])) > 6
            || abs(Int(bytes[i + 2]) - Int(empty[i + 2])) > 6 { count += 1 }
    }
    return Double(count) / Double(max(pixels, 1))
}

/// 8-bit RGBA (alpha 255) of a rendered frame.
func encode8(_ pixels: [UInt16], count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 255, count: count * 4)
    for index in 0..<count {
        bytes[index * 4] = encodeTable[Int(pixels[index * 4])]
        bytes[index * 4 + 1] = encodeTable[Int(pixels[index * 4 + 1])]
        bytes[index * 4 + 2] = encodeTable[Int(pixels[index * 4 + 2])]
    }
    return bytes
}

/// `bytes` (width × height RGBA) shrunk by a whole `factor` (box filter).
func shrink(_ bytes: [UInt8], width: Int, height: Int, factor: Int) -> (bytes: [UInt8], width: Int, height: Int) {
    guard factor > 1 else { return (bytes, width, height) }
    let w = width / factor, h = height / factor
    var out = [UInt8](repeating: 255, count: w * h * 4)
    let area = factor * factor
    for y in 0..<h {
        for x in 0..<w {
            var sum = (0, 0, 0)
            for dy in 0..<factor {
                let row = ((y * factor + dy) * width + x * factor) * 4
                for dx in 0..<factor {
                    let i = row + dx * 4
                    sum.0 += Int(bytes[i])
                    sum.1 += Int(bytes[i + 1])
                    sum.2 += Int(bytes[i + 2])
                }
            }
            let o = (y * w + x) * 4
            out[o] = UInt8(sum.0 / area)
            out[o + 1] = UInt8(sum.1 / area)
            out[o + 2] = UInt8(sum.2 / area)
        }
    }
    return (out, w, h)
}

func writePNG8(_ bytes: [UInt8], width: Int, height: Int, to url: URL) throws {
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

/// The widest a contact sheet gets, px, and the gap between its cells.
let sheetMaxWidth = 3840
let sheetGap = 8

func runScript(_ options: ScriptOptions) throws -> [URL] {
    let script = try ShowcaseScript.load(options.file)
    let (material, notes) = try script.material(in: library)
    for note in notes { print("Note: \(note)") }
    let seeds = options.seeds ?? max(script.seeds, 1)
    let moments = (options.moments ?? script.moments).sorted()
    let inks = library.material(id: script.material).inks
    let columns = moments.count
    let factor = max(1, Int((Double(options.width * columns + sheetGap * (columns + 1)) / Double(sheetMaxWidth)).rounded(.up)))
    let cellWidth = options.width / factor, cellHeight = options.height / factor
    let sheetWidth = columns * cellWidth + (columns + 1) * sheetGap
    let sheetHeight = seeds * cellHeight + (seeds + 1) * sheetGap
    var sheet = [UInt8](repeating: 0, count: sheetWidth * sheetHeight * 4)
    for index in 0..<(sheetWidth * sheetHeight) {
        sheet[index * 4] = 24
        sheet[index * 4 + 1] = 24
        sheet[index * 4 + 2] = 26
        sheet[index * 4 + 3] = 255
    }
    var written: [URL] = []
    var frames: [String] = []
    var timings: [Double] = []
    var changed: [String: Double] = [:]
    for seed in 0..<seeds {
        let start = Date()
        let session = try OffscreenSession(material: material, inks: inks, canvas: OffscreenSession.canvas)
        session.quality = .high
        if let base = script.base, let hex = BaseColour.parse(base) { session.setBaseColour(hex) }
        let empty = encode8(try session.render(width: options.width, height: options.height), count: options.width * options.height)
        try script.play(seed: seed, on: session, times: moments) { time, session in
            let pixels = try session.render(width: options.width, height: options.height)
            let bytes = encode8(pixels, count: options.width * options.height)
            let name = String(format: "%@_s%d_t%.2f", script.name, seed, time)
            let url = options.output.appendingPathComponent("\(name).png")
            try writePNG8(bytes, width: options.width, height: options.height, to: url)
            written.append(url)
            frames.append("\(name).png")
            let share = changedShare(bytes, from: empty)
            changed[name] = (share * 1000).rounded() / 1000
            print(String(format: "  %@: %.1f%% changed", name, share * 100))
            let cell = shrink(bytes, width: options.width, height: options.height, factor: factor)
            let column = moments.firstIndex(of: time) ?? 0
            let left = sheetGap + column * (cellWidth + sheetGap), top = sheetGap + seed * (cellHeight + sheetGap)
            for y in 0..<cell.height {
                let from = y * cell.width * 4
                let to = ((top + y) * sheetWidth + left) * 4
                sheet.replaceSubrange(to..<(to + cell.width * 4), with: cell.bytes[from..<(from + cell.width * 4)])
            }
        }
        let seconds = Date().timeIntervalSince(start)
        timings.append(seconds)
        print(String(format: "%@ seed %d: %.1f s", script.name, seed, seconds))
    }
    let sheetName = "\(script.name)_sheet"
    let sheetURL = options.output.appendingPathComponent("\(sheetName).png")
    try writePNG8(sheet, width: sheetWidth, height: sheetHeight, to: sheetURL)
    written.append(sheetURL)
    let record = SheetRecord(name: script.name, material: script.material, base: script.base, seeds: seeds, moments: moments,
                             size: [options.width, options.height], sheet: "\(sheetName).png", sheetSize: [sheetWidth, sheetHeight],
                             frames: frames, notes: notes, secondsPerSeed: timings, changed: changed)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let recordURL = options.output.appendingPathComponent("\(sheetName).json")
    try encoder.encode(record).write(to: recordURL)
    written.append(recordURL)
    return written
}
