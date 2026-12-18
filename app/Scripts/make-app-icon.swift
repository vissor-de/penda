// Renders Penda's macOS app icon from design/boards/AppIcon.dc.html (the black tile with the
// gradient mark, the one DockIcon shows in the Dock) at every size macOS needs.
//
//   swift Scripts/make-app-icon.swift   (from ~/Desktop/Penda/app)
//
// Taken from the board exactly: a 256 px tile, #000000, corner radius 57.6 px (22.5 %); the Penda
// symbol (viewBox 0 0 69.63 72.4) fitted into a centred 163.8 px square (64 %); inside the
// symbol a #6A2CF0 fill under nine circles blurred with a Gaussian of standard deviation 6.5
// (in the symbol's units), clipped to the symbol's path.

import AppKit
import CoreImage
import CoreText
import Foundation

let symbolPath = "M26.59,48.46c17.17-2.06,28.61-9.2,36.85-21.54,3.8-5.68,7.85-16.59,5.49-26.78-9.7-.79-20.51,1.86-29.36,5.5C11.75,17.09-.59,42.42.02,72.4l.91-.02c1.68-11.22,10.46-22.1,25.66-23.92Z"
let viewBox = CGSize(width: 69.63, height: 72.4)
let board = (tile: 256.0, radius: 57.6, symbol: 163.8, background: 0x000000, fill: 0x6A2CF0)
let blur = 6.5
let circles: [(x: Double, y: Double, r: Double, colour: Int)] = [
    (4, 66, 16, 0x00C2D1), (8, 44, 15, 0x2747FF), (22, 26, 15, 0x7B2FF7), (30, 44, 12, 0xC026D3), (44, 30, 14, 0xFF2E7E),
    (40, 10, 13, 0x5B5BFF), (58, 22, 12, 0xFF7A1A), (66, 4, 11, 0xFFD21F), (54, 6, 8, 0xFF4FA3),
]

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func colour(_ hex: Int) -> CGColor {
    CGColor(colorSpace: sRGB, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
                                           CGFloat(hex & 255) / 255, 1])!
}

/// The SVG path data as a CGPath (M, L, C, Z, absolute and relative, with implicit repeats).
func parse(_ d: String) -> CGPath {
    var tokens: [String] = []
    var number = ""
    func flush() { if !number.isEmpty { tokens.append(number); number = "" } }
    for ch in d {
        if ch.isLetter && ch != "e" {
            flush(); tokens.append(String(ch))
        } else if ch == "," || ch == " " {
            flush()
        } else if ch == "-" {
            if let last = number.last, last == "e" { number.append(ch) } else { flush(); number.append(ch) }
        } else if ch == "." {
            if number.contains(".") { flush() }
            number.append(ch)
        } else {
            number.append(ch)
        }
    }
    flush()
    let path = CGMutablePath()
    var current = CGPoint.zero, start = CGPoint.zero
    var command = ""
    var i = 0
    func next() -> CGFloat { defer { i += 1 }; return CGFloat(Double(tokens[i])!) }
    while i < tokens.count {
        if let c = tokens[i].first, c.isLetter { command = tokens[i]; i += 1 }
        let relative = command == command.lowercased()
        let base = relative ? current : .zero
        switch command.uppercased() {
        case "M":
            current = CGPoint(x: base.x + next(), y: base.y + next())
            start = current
            path.move(to: current)
            command = relative ? "l" : "L"
        case "L":
            current = CGPoint(x: base.x + next(), y: base.y + next())
            path.addLine(to: current)
        case "C":
            let c1 = CGPoint(x: base.x + next(), y: base.y + next())
            let c2 = CGPoint(x: base.x + next(), y: base.y + next())
            current = CGPoint(x: base.x + next(), y: base.y + next())
            path.addCurve(to: current, control1: c1, control2: c2)
        case "Z":
            path.closeSubpath()
            current = start
        default:
            fatalError("Unsupported path command \(command)")
        }
    }
    return path
}

let symbol = parse(symbolPath)

/// The icon at `size` px square.
func render(_ size: Int) -> CGImage {
    let n = CGFloat(size)
    let s = n / board.tile
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    // Top-left origin, like the board.
    context.translateBy(x: 0, y: n)
    context.scaleBy(x: 1, y: -1)

    // The tile.
    let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: n, height: n), cornerWidth: board.radius * s,
                      cornerHeight: board.radius * s, transform: nil)
    context.addPath(tile)
    context.setFillColor(colour(board.background))
    context.fillPath()

    // The symbol: viewBox fitted (xMidYMid meet) into the centred 163.8 px square.
    let box = board.symbol * s
    let k = box / max(viewBox.width, viewBox.height)
    let origin = CGPoint(x: (n - viewBox.width * k) / 2, y: (n - viewBox.height * k) / 2)
    var toPixels = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: k, y: k)

    // The blurred circles, drawn on a padded layer in pixels so nothing is cut before the blur.
    let pad = 40.0 * k
    let layerSize = CGSize(width: viewBox.width * k + 2 * pad, height: viewBox.height * k + 2 * pad)
    let layer = CGContext(data: nil, width: Int(layerSize.width.rounded(.up)), height: Int(layerSize.height.rounded(.up)),
                          bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    layer.translateBy(x: 0, y: CGFloat(layer.height))
    layer.scaleBy(x: 1, y: -1)
    for circle in circles {
        layer.setFillColor(colour(circle.colour))
        let centre = CGPoint(x: pad + circle.x * k, y: pad + circle.y * k)
        let r = circle.r * k
        layer.fillEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
    }
    let sharp = CIImage(cgImage: layer.makeImage()!)
    let blurred = sharp.applyingGaussianBlur(sigma: blur * k).cropped(to: sharp.extent)
    let ci = CIContext(options: [.workingColorSpace: sRGB, .outputColorSpace: sRGB])
    let glow = ci.createCGImage(blurred, from: sharp.extent, format: .RGBA8, colorSpace: sRGB)!

    context.saveGState()
    context.addPath(symbol.copy(using: &toPixels)!)
    context.clip()
    context.setFillColor(colour(board.fill))
    context.fill(CGRect(x: origin.x - 5 * k, y: origin.y - 5 * k, width: 80 * k, height: 83 * k))
    // The layer is drawn with a flip so its top-left origin matches the context's.
    context.saveGState()
    let layerRect = CGRect(x: origin.x - pad, y: origin.y - pad, width: layerSize.width, height: layerSize.height)
    context.translateBy(x: 0, y: layerRect.maxY + layerRect.minY)
    context.scaleBy(x: 1, y: -1)
    context.draw(glow, in: CGRect(x: layerRect.minX, y: layerRect.minY, width: CGFloat(glow.width), height: CGFloat(glow.height)))
    context.restoreGState()
    context.restoreGState()
    return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(url.path)") }
}

let app = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconSet = app.appendingPathComponent("Resources/Assets.xcassets/AppIcon.appiconset")
let penda = app.deletingLastPathComponent()

// The asset catalog: 16, 32, 128, 256 and 512 pt at 1x and 2x.
var images: [[String: String]] = []
var rendered: [Int: CGImage] = [:]
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let image = rendered[pixels] ?? render(pixels)
        rendered[pixels] = image
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        writePNG(image, to: iconSet.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: iconSet.appendingPathComponent("Contents.json"))

// For checking: the 1024 px icon, and every size side by side at its own pixels.
writePNG(rendered[1024]!, to: penda.appendingPathComponent("design/app-icon-1024.png"))
let sizes = [16, 32, 64, 128, 256, 512, 1024]
let gap = 48, label = 40, margin = 64
let sheetWidth = sizes.reduce(0, +) + gap * (sizes.count - 1) + 2 * margin
let sheetHeight = 1024 + label + 2 * margin
let sheet = CGContext(data: nil, width: sheetWidth, height: sheetHeight, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(colour(0xE9E9E7)) // the board's backdrop
sheet.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))
var x = margin
let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
for size in sizes {
    let image = rendered[size] ?? render(size)
    // Bottom-aligned along a baseline above the labels (CG's origin is bottom left).
    let y = margin + label
    sheet.draw(image, in: CGRect(x: x, y: y, width: size, height: size))
    let text = NSAttributedString(string: "\(size)", attributes: [.font: font, .foregroundColor: colour(0x16171A)])
    let line = CTLineCreateWithAttributedString(text)
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    sheet.textPosition = CGPoint(x: Double(x) + (Double(size) - width) / 2, y: Double(margin))
    CTLineDraw(line, sheet)
    x += size + gap
}
writePNG(sheet.makeImage()!, to: app.appendingPathComponent("ui-snapshots/app-icon-sizes.png"))
print("Wrote \(images.count) icon images to \(iconSet.path)")
