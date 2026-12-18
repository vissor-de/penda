// penda-ui-snapshot: renders Penda's SwiftUI screens offscreen at 2× with ImageRenderer (steps 4.1,
// 4.2). No window opens and the app does not launch. The canvas is a still from the engine's
// offscreen renderer: a standard scene played on the screen's material.
//
//   swift run penda-ui-snapshot <screen> --out <folder>
//   screens: see Screen below; all renders every one, all42 the step 4.2 set, all43 the step 4.3
//   set (All tools over an unchanged canvas, and every panel that gained wired controls), all44
//   the step 4.4 set (start screens, material picker, portrait and square canvases); previews
//   writes the material stills into PendaUI's resources (--out is the Previews folder)

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PendaEngine
import PendaScenes
import PendaStudio
import PendaUI
import SwiftUI
import UniformTypeIdentifiers

enum SnapshotError: Error, CustomStringConvertible {
    case usage(String)
    case render(String)

    var description: String {
        switch self {
        case let .usage(message): "\(message)\nUsage: penda-ui-snapshot <screen> --out <folder>\nScreens: \(Screen.allCases.map(\.rawValue).joined(separator: ", ")), \(StartScreen44.allCases.map(\.rawValue).joined(separator: ", ")), all, all42, all43, all44, all45 (step 4.5: \(StartScreen45.allCases.map(\.rawValue).joined(separator: ", "))), all46 (step 4.6: \(Screen46.all.map(\.file).joined(separator: ", "))), all47, all48 [--samples <folder>], all49, all410, allC6, allC6fix, allC6fix2, allM0, fix1, gallery, previews [ids]"
        case let .render(message): message
        }
    }
}

enum Screen: String, CaseIterable {
    case studio
    case studioMin = "studio-min"
    case studioMinMaterial = "studio-min-material"
    /// The smallest window with the Colour sheet open (step C6; it was the palette's).
    case studioMinColour = "studio-min-colour"
    case studioMinPhysics = "studio-min-physics"
    case tokens
    case icons
    // Step 4.2.
    case allToolsPaper = "studio-alltools-paper"
    case allToolsMarbling = "studio-alltools-marbling"
    case panelDropper = "studio-panel-dropper"
    case panelBrush = "studio-panel-brush"
    case panelFinger = "studio-panel-finger"
    case panelKnife = "studio-panel-knife"
    case panelPen = "studio-panel-pen"
    case panelPaper = "studio-panel-paper"
    case panelSilk = "studio-panel-silk"
    case panelMarbling = "studio-panel-marbling"
    case panelMarblingPrint = "studio-panel-marbling-print"
    case minTool = "studio-min-tool"

    /// The 4.1 screens, kept for `all41`.
    static let step41: [Screen] = [.studio, .studioMin, .studioMinMaterial, .studioMinColour, .tokens, .icons]
    /// The 4.3 screens: All tools floating over the canvas, and the panels whose controls 4.3 wired.
    static let step43: [Screen] = [.allToolsPaper, .panelDropper, .panelBrush, .panelKnife, .panelPen, .panelSilk, .panelMarbling]

    /// The screen's material, the scene shown on it and the tool chosen.
    var setup: (material: String, scene: String, tool: Tool) {
        switch self {
        case .panelDropper: ("water", "drops", .dropper)
        case .panelBrush: ("water", "stir", .brush(.round))
        case .panelFinger: ("water", "stir", .finger)
        case .panelKnife: ("canvas", "canvas-knife", .brush(.knife))
        case .panelPen: ("watercolour-paper", "pen", .pen)
        case .panelPaper, .allToolsPaper, .minTool, .studioMinPhysics: ("watercolour-paper", "strokes", .brush(.round))
        case .panelSilk: ("silk", "silk", .resist)
        case .panelMarbling, .panelMarblingPrint, .allToolsMarbling: ("marbling", "marbling", .comb)
        default: ("watercolour-paper", "strokes", .dropper)
        }
    }
}

/// The render scale: two pixels per point, as on a Retina display.
let scale: CGFloat = 2
/// The board's window, in points.
let boardWindow = CGSize(width: 1920, height: 1080)
/// The board's document.
let boardTitle = "Morning harbour"

// MARK: - Canvas frame

/// Linear half float to 8-bit, sRGB transfer curve (as penda-preview writes its frames).
let encodeTable: [UInt8] = (0..<65536).map { bits in
    let value = Float(Float16(bitPattern: UInt16(bits)))
    let linear = value.isNaN ? 0 : min(max(value, 0), 1)
    let encoded = linear <= 0.003_130_8 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
    return UInt8((encoded * 255).rounded())
}

/// A scene's still from the engine: played on its material (or `material`) on a canvas of `size`
/// (step 4.4: the scene, laid out for landscape, fitted into the middle of another shape), at
/// `time` (default 5 s), drawn at `output` px (default the canvas's).
@MainActor
func canvasFrame(scene name: String = "strokes", material: String? = nil, size: GridSize = CanvasSize.landscape,
                 time: Double = 5, output: GridSize? = nil) throws -> CGImage {
    let library = MaterialLibrary()
    guard var scene = Scenes.scene(named: name) else { throw SnapshotError.render("No \(name) scene.") }
    if size != CanvasSize.landscape { scene = fitted(scene, to: size) }
    let session = try OffscreenSession(definition: library.material(id: material ?? scene.materialID), canvas: size)
    try SceneMeasures.play(scene, on: session, times: [time]) { _, _ in }
    let out = output ?? size
    return try image(session.render(width: out.width, height: out.height), width: out.width, height: out.height)
}

/// A landscape scene placed in the middle of a `size` canvas at the scale that fits it.
func fitted(_ scene: PendaScenes.Scene, to size: GridSize) -> PendaScenes.Scene {
    let landscape = CanvasSize.landscape
    let k = min(Float(size.width) / Float(landscape.width), Float(size.height) / Float(landscape.height))
    let offset = SIMD2(Float(size.width) - Float(landscape.width) * k, Float(size.height) - Float(landscape.height) * k) / 2
    func place(_ point: SIMD2<Float>) -> SIMD2<Float> { point * k + offset }
    var scene = scene
    scene.events = scene.events.map { event in
        var event = event
        let point = place(SIMD2(event.x, event.y))
        event.x = point.x
        event.y = point.y
        event.velocityX *= k
        event.velocityY *= k
        return event
    }
    scene.markers = scene.markers.map { marker in
        var marker = marker
        let point = place(SIMD2(marker.x, marker.y))
        marker.x = point.x
        marker.y = point.y
        marker.radius *= k
        return marker
    }
    scene.washes = scene.washes.map { ($0.time, place($0.centre), $0.radius * k, $0.water, $0.ink, $0.pigment) }
    scene.paperDrying = scene.paperDrying.map { item in
        let low = place(SIMD2(item.box.x, item.box.y)), high = place(SIMD2(item.box.z, item.box.w))
        return (item.time, SIMD4(low.x, low.y, high.x, high.y))
    }
    return scene
}

/// Linear half floats to an 8-bit Display P3 image.
func image(_ pixels: [UInt16], width: Int, height: Int) throws -> CGImage {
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
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
        throw SnapshotError.render("Could not make the canvas image.")
    }
    return image
}

// MARK: - Rendering

@MainActor
func write<V: View>(_ view: V, size: CGSize?, to url: URL) throws {
    let content = view
        .frame(width: size?.width, height: size?.height)
        .environment(\.displayScale, scale)
        .environment(\.colorScheme, .dark)
        // AppKit's window buttons do not render offscreen: snapshots draw them (fix-1).
        .environment(\.windowButtonsAsPicture, true)
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale
    if let size { renderer.proposedSize = ProposedViewSize(size) }
    guard let image = renderer.cgImage else { throw SnapshotError.render("ImageRenderer gave no image for \(url.lastPathComponent).") }
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw SnapshotError.render("Cannot write \(url.path).")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw SnapshotError.render("Cannot write \(url.path).") }
    print("\(url.path)  \(image.width) × \(image.height) px")
}

/// Material names as the document bar shows them.
let materialNames = ["water": "Water", "watercolour-paper": "Watercolour paper", "silk": "Silk", "canvas": "Canvas",
                     "marbling": "Marbling bath"]

@MainActor
func studio(canvas: CGImage, panel: StudioPanel, material: String = "watercolour-paper", tool: Tool = .dropper,
            print: Bool = false, colourSheet: ColourSheetSpec? = nil) -> some View {
    let definition = MaterialLibrary().material(id: material)
    let name = materialNames[material] ?? definition.id
    var settings = ToolSettings(material: definition.params)
    settings.select(tool)
    if ToolSettings.hasInkWeight(definition.params) {
        settings.bundledInkWeight = definition.inks[definition.dropSlot(0)].weight
        settings.inkWeight = settings.bundledInkWeight
    }
    let toolPanel = ToolPanels.panel(for: settings, defaults: definition.params) { _ in }
    var printSpec = PrintSpec()
    printSpec.keepPrint = { Swift.print("Keep print (stub)") }
    let state = StudioState(title: boardTitle, materialName: name, dock: ToolCatalog.dock(for: definition.params),
                            activeTool: print ? ToolCatalog.Entry.press.rawValue : ToolCatalog.activeEntry(settings).rawValue,
                            colour: colourSheet?.colour ?? PaintColour.defaultColour(for: material).hex, canUndo: true, canRedo: true,
                            leftHandSeen: true, rightHandSeen: true, panel: panel,
                            toolPanel: toolPanel, allTools: ToolCatalog.allTools(for: definition.params, materialName: name),
                            print: print ? printSpec : nil, colourSheet: colourSheet)
    let image = Image(decorative: canvas, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
    return StudioLayout(state: state, canvas: { image }, printImage: { image })
}

@MainActor
func run() throws {
    var arguments = Array(CommandLine.arguments.dropFirst())
    guard let outIndex = arguments.firstIndex(of: "--out"), outIndex + 1 < arguments.count else {
        throw SnapshotError.usage("No --out folder given.")
    }
    let output = URL(fileURLWithPath: (arguments[outIndex + 1] as NSString).expandingTildeInPath)
    arguments.removeSubrange(outIndex...(outIndex + 1))
    guard let name = arguments.first else { throw SnapshotError.usage("No screen given.") }
    if name == "previews" {
        try writePreviews(to: output, only: Array(arguments.dropFirst()))
        return
    }
    if name == "gallery" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try renderGallery(to: output.appendingPathComponent("gallery.png"))
        return
    }
    if name == "fix1" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try renderFix1(to: output)
        return
    }
    if name == "allC6" || name == "allC6fix" || name == "allC6fix2" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try renderC6(to: output, fix: name == "allC6fix", fix2: name == "allC6fix2")
        return
    }
    if name == "allM0" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try renderM0(to: output)
        return
    }
    if name == "all410" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try render410(to: output)
        return
    }
    if name == "all49" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try render49(to: output)
        return
    }
    if name == "all48" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        let samples = arguments.firstIndex(of: "--samples").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? output.appendingPathComponent("samples")
        try render48(to: output, samples: samples)
        return
    }
    if name == "all47" {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        print(PendaFont.register() ? "Font: Geist" : "Font: Geist unavailable, system font")
        try render47(to: output)
        return
    }
    let screens: [Screen]
    var screens44: [StartScreen44] = []
    var screens45: [StartScreen45] = []
    var screens46: [Screen46] = []
    if name == "all46" {
        screens = []
        screens46 = Screen46.all
    } else if name == "all45" {
        screens = []
        screens45 = StartScreen45.allCases
    } else if name == "all44" {
        screens = []
        screens44 = StartScreen44.allCases
    } else if let screen = StartScreen44(rawValue: name) {
        screens = []
        screens44 = [screen]
    } else if name == "all" {
        screens = Screen.allCases
    } else if name == "all42" {
        screens = Screen.allCases.filter { !Screen.step41.contains($0) }
    } else if name == "all43" {
        screens = Screen.step43
    } else if let screen = Screen(rawValue: name) {
        screens = [screen]
    } else {
        throw SnapshotError.usage("Unknown screen \(name).")
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

    _ = NSApplication.shared
    let geist = PendaFont.register()
    print(geist ? "Font: Geist" : "Font: Geist unavailable, system font")
    let minimum = StudioMetrics.minimumWindowSize(title: boardTitle)
    print("Minimum window: \(Int(minimum.width)) × \(Int(minimum.height)) pt")

    try render44(screens44, to: output)
    try render45(screens45, to: output)
    try render46(screens46, to: output)
    var canvases: [String: CGImage] = [:]
    func canvas(_ screen: Screen) throws -> CGImage {
        let scene = screen.setup.scene
        if let image = canvases[scene] { return image }
        let image = try canvasFrame(scene: scene)
        canvases[scene] = image
        return image
    }
    for screen in screens {
        let url = output.appendingPathComponent("\(screen.rawValue).png")
        let setup = screen.setup
        switch screen {
        case .studio: try write(studio(canvas: canvas(screen), panel: .tool), size: boardWindow, to: url)
        case .studioMin: try write(studio(canvas: canvas(screen), panel: .tool), size: minimum, to: url)
        case .studioMinMaterial: try write(studio(canvas: canvas(screen), panel: .material), size: minimum, to: url)
        case .studioMinColour:
            try write(studio(canvas: canvas(screen), panel: .colour, colourSheet: colourSheetC6(material: "watercolour-paper", hex: 0x3050AA)),
                      size: minimum, to: url)
        case .studioMinPhysics:
            try write(studio(canvas: canvas(screen), panel: .physics, material: setup.material, tool: setup.tool), size: minimum, to: url)
        case .tokens: try write(TokenSheet(), size: nil, to: url)
        case .icons: try write(IconSheet(), size: nil, to: url)
        case .allToolsPaper, .allToolsMarbling:
            try write(studio(canvas: canvas(screen), panel: .allTools, material: setup.material, tool: setup.tool),
                      size: boardWindow, to: url)
        case .panelDropper, .panelBrush, .panelFinger, .panelKnife, .panelPen, .panelPaper, .panelSilk, .panelMarbling:
            try write(studio(canvas: canvas(screen), panel: .tool, material: setup.material, tool: setup.tool),
                      size: boardWindow, to: url)
        case .panelMarblingPrint:
            try write(studio(canvas: canvas(screen), panel: .none, material: setup.material, tool: setup.tool, print: true),
                      size: boardWindow, to: url)
        case .minTool:
            try write(studio(canvas: canvas(screen), panel: .tool, material: setup.material, tool: setup.tool), size: minimum, to: url)
        }
    }
}

do {
    try MainActor.assumeIsolated { try run() }
} catch {
    FileHandle.standardError.write(Data("penda-ui-snapshot: \(error)\n".utf8))
    exit(1)
}
