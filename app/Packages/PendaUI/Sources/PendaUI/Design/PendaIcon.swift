import AppKit
import SwiftUI

/// Every icon of the design boards (step 4.1), as vector template images in the package's asset
/// catalog, named by function. Extracted by `Scripts/extract-icons.py`.
public enum PendaIcon: String, CaseIterable, Sendable {
    case brandPenda = "brand.penda"
    case navBack = "nav.back"
    case undo = "action.undo"
    case redo = "action.redo"
    case zoomOut = "zoom.out"
    case zoomIn = "zoom.in"
    case physics = "panel.physics"
    case export = "action.export"
    case save = "action.save"
    case reset = "action.reset"
    case close = "action.close"
    case add = "action.add"
    case download = "action.download"
    case search = "action.search"
    case folder = "action.folder"
    case bookmark = "action.bookmark"
    case more = "action.more"
    /// Pick from canvas (Colour sheet; Tabler color-picker).
    case pickColour = "action.pickColour"
    case reorder = "action.reorder"
    case chevronDown = "control.chevronDown"
    case dropper = "tool.dropper"
    case finger = "tool.finger"
    case brush = "tool.brush"
    case pen = "tool.pen"
    case pencil = "tool.pencil"
    case knife = "tool.knife"
    case blot = "tool.blot"
    case resist = "tool.resist"
    case comb = "tool.comb"
    case straw = "tool.straw"
    case stylus = "tool.stylus"
    case press = "tool.press"
    case allTools = "dock.allTools"
    case slowMotion = "dock.slowMotion"
    case pause = "dock.pause"
    case fullScreen = "dock.fullScreen"
    case canvasLandscape = "canvas.landscape"
    case canvasPortrait = "canvas.portrait"
    case hand = "status.hand"
    case handPoint = "status.handPoint"
    case camera = "status.camera"
    case done = "status.done"
    case error = "status.error"
    case quality = "status.quality"
    case sun = "light.sun"
    case arrowDown = "guide.arrowDown"
    case brushRound = "brushType.round"
    case brushFlat = "brushType.flat"
    case brushFan = "brushType.fan"
    case brushDry = "brushType.dry"
    case brushMop = "brushType.mop"
    case patternFree = "pattern.free"
    case patternChevron = "pattern.chevron"
    case patternNonpareil = "pattern.nonpareil"
    case patternBouquet = "pattern.bouquet"

    /// The asset name.
    public var name: String { rawValue }

    /// The icon as a template image (tint it with `foregroundStyle`).
    public var image: Image { Image(rawValue, bundle: .module).renderingMode(.template) }

    /// The AppKit image, or nil if the catalog lacks it.
    public var nsImage: NSImage? { Bundle.module.image(forResource: rawValue) }
}
