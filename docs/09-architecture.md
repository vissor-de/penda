# 09 Architecture

## Stack

| Area | Choice |
|---|---|
| Language | Swift 6 |
| UI | SwiftUI, with AppKit where SwiftUI falls short (canvas view, input, windows) |
| GPU | Metal: compute shaders for simulation, render pipeline for display |
| Display | MTKView (or CAMetalLayer) with Display P3, ProMotion up to 120 Hz |
| Hand tracking | Vision (human hand pose), AVFoundation camera capture |
| Export | Core Graphics and ImageIO for PNG, TIFF and PDF; own SVG writer; Model I/O for STL |
| Sound (Next) | AVAudioEngine |
| On-device AI (Next) | Foundation Models framework |
| Project generation | XcodeGen (project.yml), so the Xcode project is reproducible |
| Minimum OS | macOS 26 on Apple silicon (needed for Foundation Models; earlier Macs are not targeted) |
| Bundle id | pro.penda.app |

## Modules

```mermaid
flowchart TD
  App[PendaApp: macOS app, SwiftUI screens] --> Studio[PendaStudio: workspace, documents, undo, export]
  Studio --> Engine[PendaEngine: Metal simulation and rendering]
  Studio --> Input[PendaInput: contacts from mouse, trackpad, Pencil, hands]
  Input --> Hands[PendaHands: camera, Vision, gesture recognition, filters]
  Studio --> Store[PendaStore: gallery, files, thumbnails]
  Studio --> Output[PendaOutput: print, SVG, STL relief]
```

- **PendaEngine** is a Swift package with no UI and no platform UI imports, so the iPad app reuses it unchanged. It takes contacts and a material, steps the simulation, and renders into a texture.
- **PendaInput** turns every device into contacts (see 06-tools-and-input.md).
- **PendaHands** owns the camera and Vision and outputs hand states. It runs off the main thread.
- **PendaStudio** holds the open artwork, tool state, undo and export.
- **PendaStore** manages the gallery on disk.
- **PendaApp** is the SwiftUI shell built to the design.

## Folder

```
~/Desktop/Penda/app
  project.yml
  Packages/PendaEngine/      Swift package: Sources, Shaders (.metal), Tests
  Packages/PendaInput/
  Packages/PendaHands/
  Sources/PendaApp/          app target: screens, design tokens, assets
  Sources/PendaStudio/
  Sources/PendaStore/
  Sources/PendaOutput/
  Resources/                 materials (JSON), surface textures, app icon
```

## Data model

```
Artwork
  id (UUID)
  name
  created, modified
  canvas: width px, height px, dpi
  material: id plus any overrides
  inks: 4 slots (type, colour, behaviour)
  state: simulation snapshot reference
  thumbnail
```

Materials are JSON files in Resources, so new materials and tuning ship without code changes.

## File format

Each artwork is a package folder with the extension .penda:

```
Name.penda/
  manifest.json        artwork fields above, format version
  state/               latest simulation snapshot (compressed fields)
  undo/                undo snapshots (see below)
  thumbnail.png        512 px
  events.bin (Next)    input log for replay and timeline
```

Stored in the app's Application Support folder under Gallery. iCloud sync comes after v1.

## Undo and redo

- A snapshot of the simulation state is taken at the end of every stroke (contact released).
- Snapshot = ink field and surface fields at full resolution plus velocity at half resolution, compressed with LZFSE on a background queue.
- The newest 20 snapshots stay in memory, older ones up to 100 move to the undo folder on disk.
- Undo restores the previous snapshot and the motion continues naturally from there.

## Timeline and replay (Next)

- The input log (contacts with timestamps) plus snapshots every 2 seconds.
- Replay re-runs input from the nearest snapshot. GPU floating-point results can differ slightly between runs, so replay is "faithful", not bit-exact.

## Export

- **Print**: render the final pass at the print size, tiled when larger than the GPU texture limit. High-resolution PNG, 16-bit TIFF and PDF through Core Graphics, dpi written into the file, ICC profiles and soft proofing through ColorSync.
- **SVG**: contour tracing for plotters and CNC as its own module.
- **STL relief**: a watertight mesh from the canvas paint height through Model I/O.
- Full detail in 13-output-and-fabrication.md.
- A separate **PendaOutput** module owns all of this, so output quality can be tested by itself.
- Exports run with progress and never block creating.

## Performance and quality

- GPU timing every frame, automatic quality reduction as in 04-physics-engine.md ("Quality tiers").
- Tier API (PendaEngine, step 3.60):
  - `QualityTier` (`.high`, `.balanced`, `.efficient`): `displayRate`, `stepsPerSecond`, `stepSeconds`, `stepsPerFrame`, `renderScale`, `fullLighting`, `frameBudgetMs`, `lower`, `higher`; `simulation(for:)` gives the step length and steps a frame for a material (watercolour paper runs substeps at Efficient, `needsSubsteps`).
  - `PendaRenderer.qualityTier`: the tier in use. `isAutoQuality`: true while the engine picks it. `lockedQualityTier`: the locked tier, or nil in auto mode.
  - `PendaRenderer.lockQuality(_:)`: lock a tier, or pass nil to return to auto (the default). A lock applies at once and is logged (`quality lock=...`).
  - `PendaRenderer.preferredDisplayRate` (120 or 60) and `onQualityTierChange`: the view restarts its display link at the tier's rate when the tier changes.
  - `AutoQuality`: the auto rules on their own, fed frame times (`record(frameMs:at:gestureActive:)`), for tests and the debug overlay. `lowPower` caps it at Balanced.
  - Every change is a line in engine.log: `quality tier=<new> from=<old> reason=<slow_frames|quick_frames|low_power|locked|auto> auto=<bool> p95_ms=<value>`; the frame line carries `quality=<tier>`.
  - Headless: `OffscreenSession.quality` and `penda-preview --quality high|balanced|efficient`.
- Hands processing capped so it never takes GPU time from the simulation (Vision runs on the Neural Engine where available).

## Distribution

Two options, a business decision to make before launch:
- Mac App Store: simplest for users, sandboxed, Apple handles payment.
- Direct download with notarization from penda.pro: full control, own payment provider.
Both are possible from the same code if the app stays sandbox-compatible from day one, which it will.
