# 03 Canvas and workflow

Penda works like a proper creative tool: you open a precise canvas inside a calm workspace, then go full screen to create with mouse, trackpad or hands.

## The life of an artwork

```mermaid
flowchart LR
  A[Gallery] --> B[New canvas]
  B --> C[Workspace]
  C --> D[Full screen create]
  D --> C
  C --> E[Export]
  C --> A
```

1. **Gallery.** Your artworks. Open one or start a new canvas.
2. **New canvas.** Choose a size and a material.
3. **Workspace.** The canvas sits centred in a quiet workspace with floating controls. Zoom and pan. Precise work happens here.
4. **Full screen.** One key or gesture: the canvas fills the screen, the interface disappears, and you create, including with hands. Leave full screen to get the controls back.
5. **Export.** Print-ready PNG, TIFF or PDF, SVG for plotters and CNC, or an STL relief for 3D printing. See 13-output-and-fabrication.md.

## Canvas sizes

The canvas size is the artwork's real size. The simulation runs at a resolution suited to the GPU and is rendered up to the canvas size on export.

| Preset | Size |
|---|---|
| Square | 2880 x 2880 px |
| Landscape 16:9 | 3840 x 2160 px |
| Portrait 9:16 (stories, phone wallpaper) | 2160 x 3840 px |
| Mac wallpaper | 3456 x 2234 px |
| Print A4 | 2421 x 3424 px: 210 x 297 mm at 293 dpi |
| Print A3 | 2421 x 3424 px: 297 x 420 mm at 207 dpi |
| Custom | width and height in px, plus dpi |

Orientation can be flipped for every preset.

Limits (step 4.4, `CanvasSize`): each side 1024 to 4096 px and at most 8 294 400 px in all (3840 x 2160, the 4K area, so the frame budget holds at every size). Square is the largest square inside that, 2880 px (the boards say 2048). A4 and A3 at 300 dpi (2480 x 3508 and 3508 x 4961 px) are past it. Each is the largest size of its paper's shape allowed, and the tile states the resolution that gives on the paper; printing larger waits for export upscaling. Mac wallpaper is the boards' 3456 x 2234 (a 16-inch MacBook Pro), not the current display's size. Units are px only; mm and cm are not built yet.

Simulation grids scale with the canvas's short side at the landscape canvas's cell size: a grid side of base B is round(B x short side / 2160). Fluid is 384 cells on the short side and ink and surface are 1536, so landscape is exactly as before (683 x 384 and 2731 x 1536) and portrait is its transpose. Square gets 512 and 2048. Material sizes are fractions of the short side, as before.

Frame cost (GPU ms, step and final pass for a 3024 x 1964 view, median of 120 frames after the same short scene, interleaved across sizes; limit: landscape x area ratio + 10 %). Portrait and square have the same area as landscape, and custom 3200 x 2400 has 0.93 of it.

| Material | Landscape | Portrait | Square | Custom 3200 x 2400 |
|---|---|---|---|---|
| Water | 3.24 | 3.21 | 3.28 | 3.11 |
| Honey | 3.99 | 3.95 | 4.05 | 3.80 |
| Ink in water | 3.47 | 3.38 | 3.46 | 3.28 |
| Milk in tea | 4.07 | 4.06 | 4.08 | 3.86 |
| Oil on water | 5.36 | 5.02 | 5.28 | 5.07 |
| Marbling bath | 0.77 | 0.37 | 0.60 | 0.77 |
| Suminagashi | 0.77 | 0.41 | 0.60 | 0.77 |
| Watercolour paper | 1.54 | 1.51 | 1.52 | 1.45 |
| Rice paper | 2.82 | 2.39 | 2.66 | 2.56 |
| Silk | 1.62 | 1.59 | 1.60 | 1.48 |
| Canvas | 0.53 | 0.49 | 0.51 | 0.51 |
| Linen | 0.54 | 0.49 | 0.51 | 0.52 |

## Workspace

- The canvas floats centred with even margins on every side. Nothing touches the window edge.
- Floating top bar: artwork name, material, undo and redo, zoom, export, settings.
- Floating bottom dock: tools, then ink palette.
- Zoom: pinch on trackpad, Cmd plus and minus, fit to window (Cmd 0), 100% (Cmd 1).
- Pan: two-finger scroll, or space plus drag.
- Interaction with the material only happens on the canvas. Outside it, the pointer is a normal pointer.
- Minimum window size: 1024 x 700 pt, so nothing squashes or clips.

## Full screen create mode

- Enter: F key, the full screen button, or a two-hand open-palm gesture held for 1 second.
- The canvas fills the screen, fit without cropping. Leftover space around it is a neutral surround.
- All interface hides. A small dock appears only when the pointer rests at the bottom edge for half a second, or the hands show the "open menu" gesture (Next).
- Hand tracking is available in the workspace too, but full screen is where it shines.
- Exit: Escape, F, or the dock button.

## States an artwork can be in

| State | Meaning |
|---|---|
| Live | Simulation running, you are creating |
| Paused | Simulation time frozen, nothing moves; touches are ignored, hover and the panels still work; resuming continues with no jump |
| Slow | Simulation time at 0.25×; deterministic (the same gestures at the same simulation times give the same state) |
| Drying (surfaces) | Wet areas still moving, dry areas fixed |
| Saved | Stored in the gallery, with thumbnail |

## Saving

- Artworks save automatically: 2 s after the last gesture ends (an undo or redo counts), on leaving the Studio, when the app goes to the background, and on quit (the app waits for the save, at most 2 s). There is no Save command. Saving runs off the render path: the frame only queues a copy of the state into a staging buffer, and compressing and writing run on a utility queue.
- Names: "Untitled 1", "Untitled 2"… (the lowest number not in use; the boards show only named artworks), renamable in the Gallery. Apple Intelligence title suggestions are Next.
- Reopening resumes exactly: the state hash after opening equals the saved one, and the canvas keeps simulating from there, giving the same result as if it had never been closed. Undo history is not saved.

### The .penda file (4.7)

A `.penda` artwork is a package (a folder Finder shows as one file; UTI `pro.penda.artwork`, exported by the app, so a double-click opens it in Penda). The app's own artworks live in `~/Library/Application Support/Penda/Artworks/<uuid>.penda`; File > Export Artwork File… writes a copy anywhere, and opening an outside file copies it into the store with a new id.

| File | Content |
|---|---|
| `Artwork.json` | Format version 1, id, name, material id, canvas width and height, the palette (pigment ids and ink weights), the physics parameters (`MaterialParams`, which holds the light), the tool, ink slot, brush settings and tool options, the marbling pattern, created and modified dates |
| `State.bin` | The full simulation state: magic `PNDS`, UInt32 version, UInt64 header length, a JSON header (canvas, simulation time, raw length, the CPU state of every simulation by place, ping-pong orientation, host tool settings), then the GPU resources in the undo snapshot's layout, LZFSE in 4 MiB chunks (a chunk that does not shrink is stored raw) |
| `Thumbnail.png` | The canvas at 512 px on the long side, Display P3, 8 bit |

Resources are named by place (r<i>, and w<i> for a ping-pong pair's write side), not by address, so a file reopens in a fresh session. Opening checks the layout (resource sizes and formats) against the material and canvas; a mismatch or a damaged file is refused and nothing changes. Writes are atomic: a staging folder replaces the package in one step.

Typical sizes (each material's preview scene on a 3840 × 2160 canvas, thumbnail included): water 16.3 MB, milk in tea 7.1, honey 9.6, oil on water 20.4, watercolour paper 19.9, rice paper 4.3, canvas 3.2, linen 3.0, silk 20.0, marbling 2.6, suminagashi 2.4 MB. A busy artwork's state is mostly dye and pigment detail; a fresh canvas is far smaller (0.07–2.2 MB).
