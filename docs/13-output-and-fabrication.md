# 13 Output and fabrication

An artwork made in Penda must hold up outside the app: on a gallery wall, in a print shop, on a plotter, CNC or 3D printer. Output is a core part of the product, held to the same standard as the creating.

## Principles

1. **The artwork is resolution independent in practice.** What you see is rendered again at the output size, never an enlarged screenshot.
2. **Colour is managed end to end.** Wide gamut while creating, correct profiles in every file, soft proof before print.
3. **Every export is predictable.** Exact dimensions, exact dpi, exact file. A print shop or a machine operator should never have to ask a question.

## Output in v1

| Output | For | Detail |
|---|---|---|
| Print: PNG, TIFF, PDF | Printing at any size | High resolution at the exact size in mm, cm or inches, 300 dpi or custom, dpi written into the file. PNG 8-bit, TIFF 16-bit, PDF with optional bleed (default 3 mm) and crop marks |
| SVG | Pen plotters, CNC | Contour lines traced at chosen density levels, simplified paths, stroke order optimised for plotters, final physical size shown |
| STL relief | 3D printing | A watertight mesh of the canvas paint height on a base plate, size in mm, min and max thickness |

## Print

| Part | Detail |
|---|---|
| Large format | Tiled offline render beyond the GPU texture limit, up to A0 at 300 dpi (9933 x 14043 px) |
| Colour profiles | Embedded ICC: Display P3, sRGB, Adobe RGB. CMYK conversion for PDF with a chosen ICC profile (for example FOGRA39, FOGRA51) through ColorSync |
| Soft proof | Preview on screen how the piece will print with the chosen profile and paper white, with out-of-gamut warning |
| Paper presets | A series, US sizes, common frame sizes |

How large renders stay sharp: the simulation fields are sampled with high-quality filtering and the whole light pass (absorption, self-shadowing, edge glow, paper texture) is recomputed at the output resolution. Fine detail such as paper fibres and grain is generated at output resolution, so it never blurs.

## SVG and STL

Penda's fields are physical data: how much pigment and paint sits where. That makes them usable as geometry, not only as a picture.

- **SVG** traces contours of the ink or paint at chosen levels, for plotters and CNC routing or engraving.
- **STL** turns the canvas paint height (impasto, ridges, knife planes) into a relief mesh for 3D printing.

Each has a preview (line preview for SVG, shaded 3D view for STL) and shows the final physical size before saving.

## As built (4.8)

Export renders through an export session of its own: the canvas's state is copied at the start of a frame (as saving does), then a background thread restores it into an offscreen session and renders and writes the file. The live canvas keeps its own queue and frames; painting goes on during an export. Files are written in a hidden working folder beside the target and moved into place only when whole, so a cancelled or failed export leaves nothing; names are "<Artwork name>.<ext>", or " 2", " 3"… if taken, never overwritten.

| Output | As built |
|---|---|
| PNG | 8-bit or 16-bit RGB (RGBA with a transparent background), Display P3 or sRGB with the profile embedded, dpi written (72 at canvas size, the chosen dpi for paper). ImageIO, rows streamed |
| TIFF | 16-bit RGB(A), LZW, profile embedded, dpi written. ImageIO, rows streamed |
| PDF | PDF 1.6, one page: MediaBox the paper (plus 9 mm slug with bleed), TrimBox the paper, BleedBox 3 mm out. The picture is one 8-bit RGB image at full resolution (Flate, ICCBased Display P3 or sRGB) over its rectangle in points; with bleed, 0.25 pt crop marks 5 mm long, 3 mm off the trim. Written by Penda's own streaming writer (Core Graphics' PDF context stalled for minutes on large streamed images) |
| SVG | One Inkscape layer (`<g inkscape:groupmode="layer">`) per ink in use, named after the pigment, stroke the ink's colour; mm units (viewBox in mm, width and height in mm). Outline: closed contour paths of each ink region at N tone levels (thresholds 0.1 + 0.8·k/N). Hatch: parallel lines per level (level k at angle + k·180/N, spacing settable), alternating direction. Options: width in mm (height follows), tone levels, smallest area (mm²), smoothing (mm, a Gaussian on the density), line width (mm), hatch spacing and angle. Paths simplified at 0.05 mm, rounded to 0.01 mm, no zero-length segments or repeated nodes |
| STL | Binary, mm. A height grid on a base: top surface, four walls and a closed base (watertight, outward normals). Heights: paint thickness on canvas and linen; the sum of ink densities elsewhere (darker is higher; Lighter is higher inverts). Width (height follows the aspect), base thickness, relief depth, triangle target (the grid is sized so the count lands within 5 % of it: 2mn + 6m + 6n − 2 for an m × n grid) |

Picture sizes: the canvas, 4K or 8K long side, or paper (A4, A3, A2, Letter, custom 50–1000 mm) at 150 or 300 dpi (300 is the cap). Paper orientation follows the canvas; without bleed the picture fits inside a 20 mm margin on white paper; with bleed it covers the page plus 3 mm. Above canvas size the final render pass runs again at the output size from the simulation fields (smooth field sampling, paper and weave texture, relief lighting, grain and dither all evaluated per output pixel), in bands of about 1 M pixels, so memory stays bounded whatever the size; a band render at canvas size matches the normal render within 1/255 per channel (grain and dither take the band's offset, so bands join without seams). Transparent background (liquids, PNG and TIFF): colour to alpha against the empty liquid.

Ink separations (SVG, STL on non-paint materials): each ink is rendered alone against an empty render and its density is how far each pixel moves towards that ink at full strength; on marbling, each palette entry alone; on canvas and linen, each painted pixel goes to its nearest palette colour.

Not built in v1 (shown on the boards): video export, Adobe RGB, CMYK and soft proof, 600 dpi, separations as files, 3MF and height-map output.

Measured times and peak memory are in 14-progress.md (4.8).

## What gets stored so this is always possible

- The artwork file keeps the simulation fields at full precision (16-bit float), not a flattened image. See 09-architecture.md.
- Per-ink density and paint height stay separate, so recolouring, SVG and relief work on any saved piece, including old ones.
- Canvas size and dpi are part of the artwork from the moment it is created.

## Quality checks before launch

- Print tests on real paper at A4 and A2 with a professional printer, compared against the soft proof.
- A relief test print (3D printed) from the STL and a plotter and CNC test from the SVG.
- Files opened and verified in Photoshop, Affinity, Preview and a slicer (dimensions, dpi, profile, mesh validity).
