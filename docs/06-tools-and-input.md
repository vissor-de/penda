# 06 Tools and input

## The touch model

Every input device becomes the same thing for the engine: a **contact**.

| Contact field | Meaning |
|---|---|
| position | On the canvas, in canvas pixels |
| velocity | From recent positions, filtered |
| touching | true only while actually touching the material |
| pressure | 0 to 1 (mouse 0.5, Pencil real pressure, hands from the gesture) |
| tool | Which tool this contact uses |
| source | mouse, trackpad, pencil, hand-left, hand-right |

The golden rule: **a contact that is not touching never changes the material.** It is only drawn as a soft hover shadow, so you know where you are.

## Tools

| Tool | Touch does | Hover shows |
|---|---|---|
| Dropper | Releases a drop with a swirl ring. Holding grows the drop. Dragging leaves a thin trail with very little force. | Soft round shadow of the dropper tip |
| Finger | Moves the material, no ink. Force from movement only. Makes ripples. | Soft fingertip shadow |
| Brush | On paper: bristle tips laid along the stroke, each leaving water and pigment; the load runs out into dry brush. On canvas: thick paint with bristle ridges, picking up and dragging wet paint. On liquids: a soft ink trail with the brush's width. Width from pressure. Types: round, flat, mop, rigger, fan (dry brush is what any type does as it runs out). | Soft brush-shaped shadow |
| Palette knife | Canvas: a rigid blade. Loaded, it lays paint in flat smooth planes with crisp edges and thin side ridges. Clean, it scrapes wet paint thin and pushes it aside; it never scrapes dry paint. Picks up and mixes wet paint. | Thin blade outline |
| Ink pen | One pen with pressure flex: pressure and speed give thick and thin lines, like a flexible nib. On wet paper the line bleeds. | Fine nib shadow |
| Pencil | Graphite HB (watercolour and rice paper). A light touch catches only the paper's tooth; pressure fills the valleys and darkens; strokes build up toward full density, where heavy graphite burnishes to a sheen that catches an angled light. Water does not move it. The finger smudges it softly along the drag. | Fine point shadow |
| Blotting paper | A crumpled tissue or folded blotter, an organic blob about 140 × 100 px, pressed and held on wet paint (watercolour paper, rice paper, silk). It drinks the standing water and most of the pigment floating in it, leaving the paper damp and a pale tint of the colour (never bare paper) with a faint fibre texture, fading softly into the wash; the longer it is held, the more it lifts. Settled and stained pigment stays (staining inks lift less), dry paint does not lift, the pen's ink lifts while wet, graphite never. | Paper outline (a ring around the blob) |
| Resist line (silk) | Draws a line the dye cannot cross | Fine point shadow |
| Stylus (marbling) | Draws a single line through floating paint | Fine point shadow |
| Comb (marbling) | Drags a row of tines through floating paint. Patterns: free, chevron, nonpareil, bouquet. Tine spacing, tine count, depth, alternate direction. Does nothing on suminagashi (step 3.54). | Faint tine row |
| Paper press (marbling) | Lays paper on the bath and lifts the print. A second, fainter ghost print can be pulled. | Paper outline |

Every tool ships in v1. Resist line belongs to silk; stylus, comb and paper press belong to marbling. Tool options sit in a panel beside the canvas (see 07-screens.md).

## Tool settings

Every control on a tool panel drives an engine setting (step 4.3). Besides the brush (`BrushSettings`) and the material's live params, the engine takes `ToolOptions`, which `PendaRenderer.options` and `OffscreenSession.options` set. Every default is the engine's old constant, so with default settings every scene's state hash is the same as before 4.3 (tested against hashes pinned from the 4.2 engine). Sliders run from a quarter to four times the default unless noted.

| Panel | Control | Drives |
|---|---|---|
| Dropper | Drop size | The drop's size (`dropSize`; on paper the dab's) |
| Dropper | Flow | `pourRate`: how fast a held drop grows (1 = as before) |
| Dropper | Ink weight, Sinks/Floats | The current ink slot's weight on a liquid seen from the side (`PendaRenderer.setInkWeight(_:slot:)`): size = how heavy, sign = sinks (+) or floats (−). Shown only where ink sinks or floats (water, milk in tea, honey); oil on water, marbling and the surfaces have no such ink. Words: Light, Medium, Heavy by thirds |
| Brush on liquids | Softness | `brushSoftness`: the trail's Gaussian width; the ink per length stays the same |
| Palette knife | Pressure | `knifePressure`: multiplies the blade's pressure, so a mouse can press harder; harder lays a thinner plane |
| Palette knife | Pick up wet paint | `knifePickup`: off, the blade lifts no wet paint (it still lays and scrapes) |
| Pen | Width | `penWidth`: scales the nib's width (the value shows the full-pressure width) |
| Pen | Ink flow | `penInkFlow`: ink per length, and the reservoir runs down as fast |
| Pen | Pressure | `penPressureGamma`: the pressure curve (1.4 by default); right is a lighter touch |
| Pen | Bleed when wet | `penBleed`: the water the line carries with the same pigment; off carries a quarter, so the line stays crisper on wet paper |
| Resist line | Width | `resistWidth` (3 px by default) |
| Resist line | Smoothing | `resistSmoothing`, 0 to 0.95: the line follows a smoothed input path |
| Resist line | Line | `resistColour`: clear (as before), gold or black gutta, a colour drawn on the line |
| Resist line | Closed shapes | `closesResistShapes`: a line that ends within 12 pt (36 canvas px) of its start closes exactly |
| Comb | Tine spacing, Tines | The rake's spacing; Tines = the tray's short side ÷ spacing, so the two sliders move together |
| Comb | Depth | The rake's shift |
| Comb | Alternate | `combAlternate`: neighbouring tines shift the paint opposite ways (a gel-git pull) |
| Comb | Pattern | Free, Chevron, Nonpareil, Bouquet: `MarblingPattern`, a short scripted series of rake pulls added as one undoable step ("Chevron Pattern"). Chevron: an alternating rake across at 2× spacing, then a rake down at 8×; Nonpareil: the same, then a rake down at 1×; Bouquet: Nonpareil, then a wave rake (six waves) at 4×. Free adds none |

The pencil panel shows only its type tiles: the pencil has no nib or ink settings.

## Mouse and trackpad

- Press on the canvas = touching. Release = not touching.
- Moving without pressing = hover only.
- Trackpad with Force Touch: click pressure maps to tool pressure where available.
- Scroll and pinch on the trackpad always mean pan and zoom, never material input.
- Settings (4.9) can make two-finger scroll zoom (Command-scroll then moves) and can turn Force Touch pressure off (every click is then the mouse's 1.0×).

## Settings (step 4.9)

Kept in UserDefaults (`SettingsStore`, key `settings`, JSON; a setting added later reads as its default). Every row changes something real; nothing is a dead control.

| Section | Setting | Choices (default first) | What it does |
|---|---|---|---|
| General | Quality | Auto, High, Balanced, Efficient | Auto follows the frame times (3.60). A tier chosen here is held by `PendaRenderer.lockQuality`, whatever the frame times; it takes effect between gestures. The row's line says which tier Auto chose. |
| General | Show performance | Off, on | The frame rate and GPU time readout (View > Performance ⇧⌘D is the same setting). |
| General | First steps | Replay guide | Starts the first-run guide on the open canvas, or on the next new one. |
| Input | Two-finger scroll | Move canvas, Zoom | What scrolling does on the canvas; Command-scroll does the other. Pinch always zooms. |
| Input | Trackpad pressure | On, off | Force Touch click pressure scales strength 0.6× to 1.4×; off, every click is 1.0×. |
| Hands | Hands | Off, on | Hands turn on when Penda opens a canvas. The hands chip and View > Hands (H) turn them on and off at any time. |
| Hands | Left-handed | Off, on | The left hand leads: it sits by the corner in the hands chip, and HandNotSeen asks for it. |
| Hands | Camera | The Mac's default, any camera | The camera hands use; changing it while hands are on switches at once. With none the menu says No camera. |
| Hands | Active area | 70 %, 50 to 90 % | The centred share of the camera's view that covers the whole canvas. Smaller needs less reach. |
| Hands | Pinch sensitivity | Medium, Low, High | Scales the pinch thresholds: Low 0.8× (a firmer pinch), High 1.25× (a lighter pinch touches). |
| Canvas | New canvas material | Water, any material | New canvas opens on it. |
| Canvas | New canvas size | Landscape, any New canvas size | New canvas opens on it. Autosave is always on, so there is no switch; the row's line says so. |
| Export | Export folder | Pictures › Penda, Change… | Every format exports there until another folder is chosen for it in Export (choosing one here lets go of the per-format folders). |
| Export | Colour | Display P3, sRGB | New exports (Image and Print) start in it. |
| Interface | Hide interface | Tab, ⇧⌘H | View > Hide interface's key. ⇧⌘H also works while a name field has the keyboard. |
| Interface | Reduce motion | Off, on | Panels, bars and dialogs appear without animating. Also on while macOS reduces motion. |
| Interface | Hide bars in full screen | On, off | In full screen the bars rest as small pills and return when the pointer nears an edge (docs/07, Full screen). |

The pressure curve per device is not on the Settings board, so it is not built. Hands has its own section (step 4.10). The board's Sound row is left out: Penda makes no sound.

## Apple Pencil (iPad, after v1)

- Real pressure, tilt (brush angle) and hover (shadow before touching, on supported iPads).

## Hands (camera)

### As built (step 4.10)

Frames are read in memory as they arrive and let go: never recorded, saved or sent anywhere. The camera runs only while the Studio shows and hands are on.

**Pipeline** (`HandCamera` in the app, `HandPipeline` in PendaStudio):
1. `AVCaptureSession` on the chosen camera (Settings > Hands > Camera, else the Mac's default), on its own queue: off the main thread and off the render path. The format is the largest at or under 1280 × 720 that runs at 60 fps; else 30 fps. Late frames are dropped.
2. Vision `VNDetectHumanHandPoseRequest`, up to 2 hands, on each frame. The pipeline reads 5 joints with confidence over 0.3: thumb tip, index tip, index and little knuckles (MCP) and the wrist.
3. Which hand: Vision's chirality, else by side of the screen.
4. **Mapping**: the image is mirrored (the screen acts as a mirror). The centred active box (Active area, 70 % by default) maps to the whole canvas, so the hand never has to reach the frame's edge.
5. **Smoothing**: One Euro filter on each pointer, run in points of a 1280 pt canvas. Min cutoff 1.0 Hz, beta 0.02, derivative cutoff 1.0 Hz.
6. **Touch**: a pinch is the thumb tip to the index tip over the palm's width (index knuckle to little knuckle).
   - Touch down below 0.25; touch up above 0.38. The gap stops flicker.
   - Pinch sensitivity scales both thresholds (Low 0.8×, High 1.25×).
   - Pinch depth is pressure: 0.2 at the moment of the pinch, rising to 1 with the fingers together (the Force Touch trackpad's range; step H1).
7. **Contacts**: each hand's index fingertip is a pointer.
   - Pinching inside the active box: a touching contact with the current tool, source `handLeft` or `handRight`, pushed straight into the engine's `ContactQueue`. Two hands give two contacts at once.
   - Outside the box: hover only. A touch holds on 0.02 of the canvas past the edge so it does not flicker there.
   - Each pinch is a new contact id.
   - Between camera frames a touching hand's path is filled in every millisecond along the filtered fingertip's line (step H1), so velocity comes from the same `VelocityEstimator` as the mouse and every tool sees the same samples as a mouse drag along that path.
   - Touch up sends a last sample that does not touch, then the end.
   - Hovering sends nothing to the engine: the Studio draws the hand's marker.
8. **Lost hand**: a hand not seen ends no later than 150 ms after it was last seen. The pipeline ends it on the last frame before 150 ms passes: at 133 ms at both 60 and 30 fps. It ends with a clean touch up and never draws a stray line. Turning hands off, leaving the Studio or losing the camera ends every hand at once.

**Measured** (fixtures, `HandsTests`; no camera opened):
- Pipeline cost: about 5 µs a frame.
- Still-hand jitter: 0.59 pt RMS, from ±2.7 pt raw.
- Lag: 0.57 frames at a moderate 550 pt/s, 0.23 frames when fast, 1.2 frames when slow.

**Expected end to end** (not measured here, the app is not run):
- Vision on a 720p frame: a few milliseconds on Apple silicon.
- Contact to pixel: the next display frame, up to 17 ms at 60 Hz.
- About 40 to 60 ms in all, inside the 80 ms target.
- Show performance reads it live: hands fps, "vision ms" (capture to Vision's result) and "contact ms" (Vision's result to the contact pushed).

**The Studio**:
- Hands chip, bottom right: each hand white with a green dot when seen, green while pinching, dim (Border) when not seen or off. A click turns hands on or off, as do View > Hands and H.
- Markers: a 48 pt glass circle with a dot, or a pill with two dots while pinching.
- HandNotSeen: after 3 s with no hand, "Raise your right hand into view" (left with Left-handed).
- The camera's states and the hands guide are described in docs/07, sections 2 and 7.

### Earlier design notes (superseded by 4.10 where they differ)
- The notes planned a tool hand and a free hand (the free hand always the finger, pointing to touch, a fist to pan). In 4.10 both hands use the current tool and only the pinch touches; Left-handed orders the chip and the guide.
- The notes said Vision's left/right label was unreliable. 4.10 uses it, and falls back to the side of the screen when Vision gives none.
- A 250 ms grace for a lost hand became 150 ms, as the step decided.
- No skeleton lines: still true. The markers are the boards' glass circles, not silhouettes.

### More gestures (Next)
- Flick: fast open-hand flick splashes droplets.
- Cupped hand: slow broad current.
- Sweep: open hand sweeping across clears the surface (with undo).
- Two hands pulling apart: stretch the material. Rotating: whirlpool.
- Open both palms for 1 second: enter or leave full screen.

## Keyboard

| Key | Action |
|---|---|
| A / S / B / K | Dropper / Finger / Brush / Palette knife |
| R | Resist line (silk only) |
| P | Pen (paper, rice paper and silk only; step 3.46) |
| G | Pencil, graphite HB (watercolour and rice paper only; step 3.48) |
| L | Blotting paper (watercolour paper, rice paper and silk; steps 3.51 to 3.53) |
| Shift-1 to Shift-5 (Brush active) | Brush type: round, flat, mop, rigger, fan |
| 1 to 4 | Ink slot |
| Space | Slow motion (a tap toggles it) |
| Shift Space | Pause (moved from P, which is the pen since step 3.46) |
| F | Full screen create |
| H | Hands on or off |
| Cmd Z / Cmd Shift Z | Undo / Redo the last gesture; the Edit menu names it ("Undo Brush Stroke"). One gesture is one step (step 3.57) |
| Cmd E | Export |
| Cmd 0 / Cmd 1 | Fit / 100% |
| Cmd N | New canvas |
| Tab | Hide or show the interface (focus mode) |
