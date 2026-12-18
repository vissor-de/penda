import CoreGraphics
import Foundation
import PendaEngine
import PendaUI

/// The Export sheet's controls and lines from the choices (step 4.8): one place for the app and
/// the snapshots. `change` applies an edit to the choices.
public enum ExportSpecs {
    public typealias Change = @MainActor (@escaping (inout ExportChoices) -> Void) -> Void

    /// A slider's value from its fraction and back: linear or logarithmic, rounded to `step`.
    public struct Scale: Sendable {
        public let range: ClosedRange<Double>
        public let step: Double
        public let logarithmic: Bool

        public init(_ range: ClosedRange<Double>, step: Double, logarithmic: Bool = false) {
            self.range = range
            self.step = step
            self.logarithmic = logarithmic
        }

        public func value(_ fraction: Double) -> Double {
            let f = min(max(fraction, 0), 1)
            let raw = logarithmic ? range.lowerBound * pow(range.upperBound / range.lowerBound, f)
                : range.lowerBound + (range.upperBound - range.lowerBound) * f
            return min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
        }

        public func fraction(_ value: Double) -> Double {
            let v = min(max(value, range.lowerBound), range.upperBound)
            return logarithmic ? log(v / range.lowerBound) / log(range.upperBound / range.lowerBound)
                : (v - range.lowerBound) / (range.upperBound - range.lowerBound)
        }
    }

    public static let widthScale = Scale(ReliefSettings.widthRange, step: 5, logarithmic: true)
    public static let depthScale = Scale(ReliefSettings.depthRange, step: 0.1, logarithmic: true)
    public static let baseScale = Scale(ReliefSettings.baseRange, step: 0.5, logarithmic: true)
    public static let triangleScale = Scale(Double(ReliefSettings.triangleRange.lowerBound)...Double(ReliefSettings.triangleRange.upperBound),
                                            step: 10_000, logarithmic: true)
    public static let vectorWidthScale = Scale(VectorSettings.widthRange, step: 5, logarithmic: true)
    public static let levelScale = Scale(1...6, step: 1)
    public static let areaScale = Scale(0.1...100, step: 0.1, logarithmic: true)
    public static let smoothingScale = Scale(0...3, step: 0.1)
    public static let lineScale = Scale(0.1...2, step: 0.05)
    public static let spacingScale = Scale(0.3...10, step: 0.1, logarithmic: true)
    public static let angleScale = Scale(0...180, step: 5)
    public static let paperScale = Scale(PaperSize.customRange, step: 1)

    static func mm(_ value: Double) -> String {
        value.rounded() == value || value >= 100 ? "\(Int(value.rounded())) mm" : String(format: "%.1f mm", value)
    }

    /// The sheet's groups for the choices of `tab`; transparency only for a liquid.
    public static func groups(_ choices: ExportChoices, isLiquid: Bool, change: @escaping Change) -> [ExportGroup] {
        switch choices.tab {
        case .image: imageGroups(choices.image, isLiquid: isLiquid, change: change)
        case .print: printGroups(choices.print, change: change)
        case .machine: machineGroups(choices, change: change)
        }
    }

    static func segmented(_ id: String, _ label: String, _ options: [(String, String)], selected: String,
                          _ select: @escaping @MainActor (String) -> Void) -> ExportGroup {
        ExportGroup(id: id, label: label, control: .choice(ChoiceSpec(label: label, style: .segmented,
                                                                       options: options.map { .init(id: $0.0, title: $0.1) },
                                                                       selected: selected, select: select)))
    }

    static func imageGroups(_ settings: PictureSettings, isLiquid: Bool, change: @escaping Change) -> [ExportGroup] {
        let size: String = switch settings.size {
        case .longSide(3840): "4k"
        case .longSide(7680): "8k"
        default: "canvas"
        }
        let format = settings.format == .tiff ? "tiff" : settings.sixteenBit ? "png16" : "png"
        var groups = [
            segmented("size", "Size", [("canvas", "Canvas"), ("4k", "4K"), ("8k", "8K")], selected: size) { id in
                change { $0.image.size = id == "4k" ? .longSide(3840) : id == "8k" ? .longSide(7680) : .canvas }
            },
            segmented("format", "Format", [("png", "PNG"), ("png16", "PNG 16-bit"), ("tiff", "TIFF 16-bit")], selected: format) { id in
                change {
                    $0.image.format = id == "tiff" ? .tiff : .png
                    $0.image.sixteenBit = id == "png16"
                }
            },
            segmented("colour", "Colour", ExportColour.allCases.map { ($0.rawValue, $0.name) }, selected: settings.colour.rawValue) { id in
                change { $0.image.colour = ExportColour(rawValue: id) ?? .displayP3 }
            },
        ]
        if isLiquid {
            groups.append(ExportGroup(id: "transparent", control: .toggle(ToggleSpec(label: "Transparent background",
                                                                                      isOn: settings.transparent) { on in
                change { $0.image.transparent = on }
            })))
        }
        return groups
    }

    static func printGroups(_ settings: PictureSettings, change: @escaping Change) -> [ExportGroup] {
        let paper: PaperSize = if case let .paper(paper) = settings.size { paper } else { .a3 }
        let paperID = if case .custom = paper { "custom" } else { paper.name }
        var groups = [
            segmented("paper", "Paper", PaperSize.standard.map { ($0.name, $0.name) } + [("custom", "Custom")], selected: paperID) { id in
                change {
                    if id == "custom" {
                        let current: PaperSize = if case let .paper(paper) = $0.print.size { paper } else { .a3 }
                        let (width, height) = current.millimetres
                        $0.print.size = .paper(.custom(width: width, height: height))
                    } else if let chosen = PaperSize.standard.first(where: { $0.name == id }) {
                        $0.print.size = .paper(chosen)
                    }
                }
            },
        ]
        if case let .custom(width, height) = paper {
            groups.append(ExportGroup(id: "custom", control: .sliders([
                SliderSpec(label: "Width", fraction: paperScale.fraction(width), valueText: mm(width)) { f in
                    change { $0.print.size = .paper(.custom(width: paperScale.value(f), height: height)) }
                },
                SliderSpec(label: "Height", fraction: paperScale.fraction(height), valueText: mm(height)) { f in
                    change { $0.print.size = .paper(.custom(width: width, height: paperScale.value(f))) }
                },
            ])))
        }
        groups += [
            segmented("dpi", "Resolution", PictureSettings.dpiChoices.map { ("\(Int($0))", "\(Int($0)) dpi") },
                      selected: "\(Int(settings.dpi))") { id in
                change { $0.print.dpi = Double(id) ?? 300 }
            },
            segmented("format", "Format", [("pdf", "PDF"), ("tiff", "TIFF 16-bit"), ("png", "PNG")],
                      selected: settings.format.rawValue) { id in
                change { $0.print.format = PictureFormat(rawValue: id) ?? .pdf }
            },
            segmented("colour", "Colour", ExportColour.allCases.map { ($0.rawValue, $0.name) }, selected: settings.colour.rawValue) { id in
                change { $0.print.colour = ExportColour(rawValue: id) ?? .displayP3 }
            },
            ExportGroup(id: "bleed", control: .toggle(ToggleSpec(label: "Bleed and crop marks", isOn: settings.bleed) { on in
                change { $0.print.bleed = on }
            })),
        ]
        return groups
    }

    static func machineGroups(_ choices: ExportChoices, change: @escaping Change) -> [ExportGroup] {
        var groups = [
            segmented("output", "Output", MachineOutput.allCases.map { ($0.rawValue, $0.title) }, selected: choices.machine.rawValue) { id in
                change { $0.machine = MachineOutput(rawValue: id) ?? .relief }
            },
        ]
        switch choices.machine {
        case .relief:
            let relief = choices.relief
            groups.append(ExportGroup(id: "relief", control: .sliders([
                SliderSpec(label: "Width", fraction: widthScale.fraction(relief.width), valueText: mm(relief.width)) { f in
                    change { $0.relief.width = widthScale.value(f) }
                },
                SliderSpec(label: "Depth", fraction: depthScale.fraction(relief.depth), valueText: mm(relief.depth)) { f in
                    change { $0.relief.depth = depthScale.value(f) }
                },
                SliderSpec(label: "Base", fraction: baseScale.fraction(relief.base), valueText: mm(relief.base)) { f in
                    change { $0.relief.base = baseScale.value(f) }
                },
                SliderSpec(label: "Triangles", fraction: triangleScale.fraction(Double(relief.triangles)),
                           valueText: triangles(relief.triangles)) { f in
                    change { $0.relief.triangles = Int(triangleScale.value(f)) }
                },
            ])))
            groups.append(ExportGroup(id: "invert", control: .toggle(ToggleSpec(label: "Lighter is higher", isOn: relief.invert) { on in
                change { $0.relief.invert = on }
            })))
        case .vectors:
            let vectors = choices.vectors
            groups.append(segmented("mode", "Lines", VectorMode.allCases.map { ($0.rawValue, $0.name) },
                                    selected: vectors.mode.rawValue) { id in
                change { $0.vectors.mode = VectorMode(rawValue: id) ?? .outline }
            })
            var sliders = [
                SliderSpec(label: "Width", fraction: vectorWidthScale.fraction(vectors.width), valueText: mm(vectors.width)) { f in
                    change { $0.vectors.width = vectorWidthScale.value(f) }
                },
                SliderSpec(label: "Tone levels", fraction: levelScale.fraction(Double(vectors.levels)), valueText: "\(vectors.levels)") { f in
                    change { $0.vectors.levels = Int(levelScale.value(f)) }
                },
                SliderSpec(label: "Smallest area", fraction: areaScale.fraction(vectors.minimumArea),
                           valueText: String(format: vectors.minimumArea < 10 ? "%.1f mm²" : "%.0f mm²", vectors.minimumArea)) { f in
                    change { $0.vectors.minimumArea = areaScale.value(f) }
                },
                SliderSpec(label: "Smoothing", fraction: smoothingScale.fraction(vectors.smoothing),
                           valueText: String(format: "%.1f mm", vectors.smoothing)) { f in
                    change { $0.vectors.smoothing = smoothingScale.value(f) }
                },
                SliderSpec(label: "Line width", fraction: lineScale.fraction(vectors.lineWidth),
                           valueText: String(format: "%.2f mm", vectors.lineWidth)) { f in
                    change { $0.vectors.lineWidth = lineScale.value(f) }
                },
            ]
            if vectors.mode == .hatch {
                sliders += [
                    SliderSpec(label: "Hatch spacing", fraction: spacingScale.fraction(vectors.hatchSpacing),
                               valueText: String(format: "%.1f mm", vectors.hatchSpacing)) { f in
                        change { $0.vectors.hatchSpacing = spacingScale.value(f) }
                    },
                    SliderSpec(label: "Hatch angle", fraction: angleScale.fraction(vectors.hatchAngle),
                               valueText: "\(Int(vectors.hatchAngle))°") { f in
                        change { $0.vectors.hatchAngle = angleScale.value(f) }
                    },
                ]
            }
            groups.append(ExportGroup(id: "vectors", control: .sliders(sliders)))
        }
        return groups
    }

    static func triangles(_ count: Int) -> String {
        count >= 1_000_000 ? String(format: "%.1f million", Double(count) / 1_000_000) : "\(count / 1000)k"
    }

    static func megabytes(_ bytes: Double) -> String {
        bytes >= 1e9 ? String(format: "about %.1f GB", bytes / 1e9) : bytes >= 1e6 ? "about \(Int((bytes / 1e6).rounded())) MB"
            : "about \(max(Int((bytes / 1e3).rounded()), 1)) KB"
    }

    /// The line beside the file name: pixels and size, paper and resolution, or model size.
    public static func detail(_ request: ExportRequest, canvas: GridSize) -> String {
        switch request {
        case let .picture(settings):
            let layout = settings.layout(canvas: canvas)
            if case let .paper(paper) = settings.size, let trim = layout.trim {
                return "\(paper.name), \(Int(trim.width.rounded())) × \(Int(trim.height.rounded())) mm, \(Int(settings.dpi)) dpi"
            }
            // Uncompressed, as the Export board estimates (3840 × 2160 PNG, about 24 MB).
            let bytes = Double(layout.pixelWidth * layout.pixelHeight) * Double(settings.bits / 8) * (settings.transparent ? 4 : 3)
            return "\(layout.pixelWidth) × \(layout.pixelHeight) px, \(megabytes(bytes))"
        case let .vectors(settings):
            let height = settings.width * Double(canvas.height) / Double(canvas.width)
            return "\(Int(settings.width.rounded())) × \(Int(height.rounded())) mm, \(settings.mode.name.lowercased())"
        case let .relief(settings):
            let length = settings.width * Double(canvas.height) / Double(canvas.width)
            let grid = ReliefMesh.grid(target: settings.triangles, aspect: length / settings.width)
            let count = ReliefMesh.triangleCount(columns: grid.columns, rows: grid.rows)
            return "\(Int(settings.width.rounded())) × \(Int(length.rounded())) × \(Int((settings.base + settings.depth).rounded())) mm, "
                + megabytes(Double(84 + 50 * count))
        }
    }

    /// The export button's words.
    public static func exportTitle(_ choices: ExportChoices) -> String {
        switch choices.tab {
        case .image: "Export image"
        case .print: "Export for print"
        case .machine: choices.machine == .relief ? "Export model" : "Export vectors"
        }
    }

    /// The print preview's paper (width over height) and the picture on it in shares of the paper.
    public static func paperPreview(_ settings: PictureSettings, canvas: GridSize) -> (aspect: CGFloat, picture: CGRect) {
        let layout = settings.layout(canvas: canvas)
        let w = Double(layout.pixelWidth), h = Double(layout.pixelHeight)
        let rect = layout.canvasRect
        return (CGFloat(w / h), CGRect(x: rect.x / w, y: rect.y / h, width: rect.width / w, height: rect.height / h))
    }

    /// The remaining time as the progress dialog says it.
    public static func remaining(seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "Starting" }
        if seconds < 5 { return "Almost done" }
        if seconds < 60 { return "About \(Int((seconds / 5).rounded(.up)) * 5) seconds left" }
        let minutes = Int((seconds / 60).rounded())
        return minutes <= 1 ? "About 1 minute left" : "About \(minutes) minutes left"
    }
}
