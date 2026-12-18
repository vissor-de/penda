# 04 Physics engine

The engine is a GPU simulation and renderer written in Metal (compute and render shaders), wrapped in a Swift package with no UI code so it runs on Mac and iPad alike. The browser prototype in prototype-web/ is the reference for the solver passes and the first tuning values.

## Layers of state

| Field | Grid | Format | Purpose |
|---|---|---|---|
| Velocity | sim grid (default 384 on the short side) | RG16F | Liquid motion |
| Pressure, divergence | sim grid | R16F | Incompressibility solve |
| Curl | sim grid | R16F | Vorticity confinement |
| Ink | dye grid (default 1536 on the short side) | RGBA16F | Density of up to 4 ink slots |
| Temperature | sim grid | R16F | Buoyancy from heat |
| Surface height | half sim grid | R16F x2 | Ripples (wave equation, current and previous) |
| Wetness (surfaces) | dye grid | R16F | Where the surface is wet |
| Deposited pigment (surfaces) | dye grid | RGBA16F | Ink that has soaked in and stays |
| Paper texture (surfaces) | dye grid | R8 + RG8 | Fibre height and fibre direction |

Grid sizes scale with the quality setting and the GPU budget (see Performance).

## Frame order (liquids)

```mermaid
flowchart TD
  I[Input contacts] --> F[Add forces, ink, ripples]
  F --> B[Buoyancy from ink weight and temperature]
  B --> V[Vorticity confinement]
  V --> VI[Viscosity: implicit diffusion]
  VI --> P[Pressure solve and projection]
  P --> AV[Advect velocity]
  AV --> AD[Advect ink: MacCormack with clamp]
  AD --> DS[Ink spread: diffusion]
  DS --> W[Ripple wave step]
  W --> S[Surface step: wetting, absorption, drying]
  S --> R[Render]
```

- Pressure: Jacobi, 25 iterations default. A multigrid solver is an upgrade if pressure becomes the bottleneck.
- Viscosity: implicit Jacobi diffusion, skipped when viscosity is 0, 20 to 60 iterations for thick liquids.
- Ink advection: MacCormack (BFECC style) with min/max clamp, which keeps thin threads sharp.
- Fixed simulation time step (1/120 s), with substeps when the display rate is lower, so behaviour is identical on 60 Hz and 120 Hz screens.

## Ink slots and mixing

- An artwork has 4 ink slots, stored in the RGBA channels of the ink field.
- Each slot has a type:
  - **Absorb**: removes light per colour channel. Final colour = background x exp(-sum of density x absorption). This gives real subtractive mixing: blue and yellow make green.
  - **Scatter**: adds light toward the ink's colour (white, cream, milk, gold). Blended after absorption by 1 - exp(-density x strength).
- Each slot also carries behaviour: weight (sinks or rises), spread (diffusion), and fade.
- Changing a slot's colour in the palette editor recolours that ink everywhere instantly, because the field stores density, not colour.

## Rendering

All in one final pass plus helpers, in Display P3:

1. **Background**: the material's medium colour with a soft vertical light gradient.
2. **Refraction**: the lookup is offset by the ripple gradient and slightly by the ink density gradient.
3. **Absorption** for absorb inks (Beer-Lambert).
4. **Self-shadowing**: 6 to 8 samples marched toward the light through the ink, darkening dense cores and lower parts of clouds.
5. **Edge glow**: thin ink lets more light through and brightens slightly, like backlit ink in a photograph.
6. **Scatter and emit inks** on top.
7. **Specular**: a very faint highlight from the ripple normals.
8. **Grain**: barely visible photographic grain.
9. **Surfaces**: paper texture lighting, deposited pigment, wet sheen.

Export renders the same pass at the canvas resolution, sampling the simulation fields with high-quality filtering. HDR on XDR displays comes after v1.

## Surfaces (watercolour paper, rice paper, silk)

Based on the classic watercolour model (Curtis et al., "Computer-Generated Watercolor", 1997), adapted to the GPU:

- A **shallow water layer** moves on top of the surface (the same fluid solver, very viscous and thin).
- Pigment in the water **deposits** into the surface over time; deposition is stronger where the fibres are high and the water is slowing.
- **Capillary flow** spreads water through the fibres along the fibre direction (strongly directional on silk).
- **Edge darkening**: as a wet area dries from its edges, pigment is carried outward and settles in a darker rim.
- **Drying**: wetness evaporates at the material's rate. Once dry, an area is fixed and only changes if wetted again.
- Each surface is a texture set (fibre height, fibre direction, absorbency) plus parameters.
- **Silk** has no flow: water wicks between cells, driven by saturation, along lines of wet cells up to 9 cells along the axes in even steps and 7 along the diagonals in odd steps (step 3.59; isotropic over two steps), carrying its dye a little slower than the water. The pigment spread runs in the same pairs. Resist lines stop both.

## Canvas paint

- Thick opaque paint on a generated canvas weave (linen is a weave preset): paint height and colour per cell, lit as a relief, drying slowly.
- Brushes lay paint tip by tip with bristle ridges; the palette knife lays flat planes and scrapes wet paint.
- Brush and knife pick up wet paint, carry it along the stroke and mix it as pigment (two-constant Kubelka-Munk). Dried paint is never picked up.
- The paint height is what the STL relief export uses.

## Marbling

- Paint floats on a thick liquid surface layer and does not sink (weight 0, no spread).
- New drops push older paint outward into rings, the signature marbling look.
- Combs and rakes move the surface as rigid lines of tines, giving clean patterns.
- Suminagashi is a marbling preset: thin ink rings floating on water.
- **Press**: the floating paint layer is transferred onto a paper surface in one animated gesture, then the print is shown on its own, and the bath is left with the faint remainder.

## Oil on water (research step first)

- Two-phase model: an oil fraction field advected with the fluid, plus a surface tension force at the oil-water boundary (colour-gradient method). Oil beads up into drops and floats.
- This is the hardest physics item. It ships in v1 and gets a dedicated research step before its build step.

## Undo

Undo works on snapshots, not by replaying input (step 3.57).

- One gesture is one step: a stroke of the brush, knife, pen or pencil, a dropper drop or held pour, a finger drag, a resist line, a blot press, a stylus or rake pull, an oil drop. Undo brings back the active material's whole simulation state from just before the gesture began, time included: drying, flow and drift since then are undone too. Redo brings back the state current when Undo was pressed.
- A snapshot is every texture and buffer the simulation carries from frame to frame, found by walking its stored properties, plus its CPU state: time and step counters, operation lists and bake progress (marbling), pending brush, pen and pencil tails (the contact processor), which side of each ping-pong pair is read. Left out: fields every step writes before it reads them (projection scratch, upload rings, the wet area's coarse fields) and fields made again from values the snapshot holds (the paper's tooth and fibres, the canvas weave). Of a ping-pong pair only the read side is kept; a restore copies it into the write side (outside a step's region the step changes nothing, so the two sides hold the same values there).
- Capture: on the frame a gesture starts, the GPU copies the state into a staging buffer before the frame's own work. Once that frame is done, the copy is compressed (LZ4, 4 MiB chunks in parallel) on a background queue. The newest step also keeps its uncompressed bytes, so an undo copies them straight back; after an undo the next step's bytes are made ready in the background.
- Lean captures on the papers (step 3.58): a capture copies only what changed since the last one, into a staging that already holds that one (the last capture's own bytes once compressed, a restore's bytes, or a capture made right after the canvas is cleared). The grid fields change only in the 64×64 tiles the steps ran over or that splats, stamps, blots and drying touched; a flag per tile marks them, and a capture copies those tiles and clears the flags. The graphite is copied whole if it changed. The pen's ink and the resist lines are not copied while none has been laid since the clear (they are zero). If the last capture is not ready (gestures less than about 50 ms apart), everything is copied. Restores copy everything back, as before. Tests check every lean capture against a full copy, byte for byte.
- Restore: the state current now is captured for redo and the step's state copied back, in one frame.
- A new gesture after Undo clears Redo. Switching material clears both (document history comes in Phase 4). History holds at most 50 steps or 1.5 GB of compressed states; the oldest drop off.
- State per material (uncompressed): liquids 36 MB, oil on water 61 MB (its sharpening tiles, rewritten every step, are left out since step 3.58), marbling and suminagashi 105 MB, paper and silk 201 MB, canvas and linen 76 MB. Compressed, a step is 0.5 to 2 MB after small gestures and about 8 MB after full-canvas watercolour work.
- Cost: the gesture's first frame pays for the copy. On paper (step 3.58) it copies about 7 MB on a fresh canvas (+0.1 ms) and 134 MB under a full-canvas wet wash, where every wet field changes every step (+2.3 ms); the other materials copy their whole state. Undo takes 9 to 20 ms to the restored frame.

## Physics panel parameters (step 4.6)

The physics panel changes the material's own parameters while people paint (`PendaEngine/Physics.swift`). Each control maps to one parameter (`PhysicsParameters`). A change applies at once and is one undo step named "Change <control>"; a slider's drag joins one step while its changes come under 0.8 s apart. Presets are "Apply <preset>" and Reset is "Reset physics", one step each. Undo puts back the canvas as it was and the values before; redo puts back the values after. The values are part of the canvas's material, so 4.8 saves them with the artwork. Untouched, every value is the bundled one: setting them is the identity (tested on every material), and water 5ae3ffde2bdff482 and the pinned hashes are unchanged.

Safe ranges were derived per parameter, not by the quarter-to-four rule, by running each end (`PhysicsGPUTests.rangeEndsAreStable`). At both ends, each material that has the parameter plays its three undo-case gestures. Its fields and picture stay finite, it keeps what it must within its own limit (1 %; honey, oil and suminagashi 2 %; canvas and linen 3 %), and a frame costs at most the larger of the 6 ms 120 Hz budget and the bundled frame plus 10 %. Ink fading is meant to lose ink, so its conservation is not checked. Ends that failed were brought in toward the bundled value. Log ranges step evenly in the logarithm. "Inverted" means the slider runs against the value: faster drying is a shorter drying time, and warmer honey damps less.

| Material | Control | Parameter | Bundled | Safe range |
|---|---|---|---|---|
| Water | Thickness | viscosity | 0 | 0–150 |
| | Swirl | vorticity | 3 | 0–12 |
| | Drift | driftStrength | 0.06 | 0–0.3 |
| | Settling | gravityScale | 11 | 0–30 |
| Honey | Thickness | viscosity | 60 | 0–150 |
| | Temperature (inverted) | velocityFade | 2.5 | 0.05–6, log |
| | Folding | stirDrag | 0.5 | 0–1 |
| | Gloss | light.edgeGlow | 0.8 | 0–1 |
| | Settling | gravityScale | 2.5 | 0–30 |
| Milk in tea | Tea strength | tea: the tea colour's depth (1 − colour) × this | 1 | 0.3–1.4 |
| | Warmth | driftStrength | 0.06 | 0–0.3 |
| | Bloom | dropSwirl | 40 | 0–120 |
| | Swirl | vorticity | 3 | 0–12 |
| Oil on water | Surface tension | oil.surfaceTension | 1 000 000 | 200 000–5 000 000, log |
| | Oil thickness | oil.lensDepth | 1.6 | 0.4–4 |
| | Merge | oil.interfaceWidth | 0.5 | 0.5–1 (at 2 the oil went non-finite and the frame cost 13 ms) |
| | Shimmer | oil.rimBrightness | 0.6 | 0–1 |
| | Drift | driftStrength | 0 | 0–0.3 |
| Marbling | Bath thickness | marbling.falloffLength | 40 | 10–160, log |
| | Paint spread | marbling.spread | 1 | 0.5–3 |
| | Comb drag | marbling.combShift | 72 | 8–200, log |
| | Surface tension (inverted) | marbling.spreadTime | 0.4 | 0.1–2, log |
| Suminagashi | Ring spread | marbling.spread | 1.6 | 0.5–3 |
| | Drift | marbling.drift | 3 | 0–12 |
| | Breath strength | marbling.stylusShift | 30 | 5–120, log |
| Watercolour paper | Wetness | paper.dabWater | 10 | 2–30, log |
| | Drying speed | paper.dryingRate | 0.038 | 0.003–0.3, log |
| | Absorbency | paper.absorbency | 0.2 | 0.05–10, log |
| | Edge darkening | paper.edgeDarkening | 0.6 | 0–1.5 |
| | Paper grain | paper.toothStrength | 0.5 | 0–1 |
| Rice paper | Absorbency | paper.absorbency | 1.5 | 0.05–10, log |
| | Fibre bleed | paper.fibreLayer | 0.6 | 0–1 |
| | Drying speed | paper.dryingRate | 0.08 | 0.003–0.3, log |
| | Ink pooling | paper.edgeDarkening | 0.1 | 0–1.5 |
| | Paper grain | paper.toothStrength | 0.2 | 0–1 |
| Silk | Flow along threads | paper.wicking | 10 | 2–20, log |
| | Bleed | paper.dampSpread | 900 | 100–2000, log |
| | Drying speed | paper.dryingRate | 0.01 | 0.003–0.3, log |
| | Weave | paper.weave | 4 | 0–12 |
| Canvas | Paint thickness | paint.thickness | 9.5 | 2–20, log |
| | Wetness | paint.depositWetness: how wet fresh paint is laid (1 until 4.6, in the shader) | 1 | 0.2–1 |
| | Blending | paint.pickupRate: the wet pickup of 3.35/3.36 (0.8 until 4.6, a shader constant `PickupRate`); 0.8 is the most, where the heaviest bristle lifts all the paint under it | 0.8 | 0–0.8 |
| | Drying speed (inverted) | paint.dryingTime | 240 | 30–2000, log |
| | Weave | paint.weaveStrength | 0.12 | 0–0.5 |
| Linen | Weave | paint.weaveStrength | 0.12 | 0–0.5 |
| | Drying speed (inverted) | paint.dryingTime | 240 | 30–2000, log |

No dead controls (step 4.6): every board control is wired, links to where its setting lives, or is gone. Removed, with no physics behind them: Water's Ripples (seen from the side, water has none), Water's light Sheen (it shows only on ripples), Marbling's and Suminagashi's Floats for (paint on the bath never fades or sinks), Silk's and Linen's Thread angle (the weave runs along the canvas axes), Suminagashi's Ink weight (sumi floats as an operation with no weight, so there is no Weight to open), and Linen's Absorbency and Bleed (the paint model sits on the weave; nothing soaks in or bleeds). Linked: Milk in tea's Milk weight is a row showing Sinks or Floats that opens the Inks tab's Weight. The Inks tab's Behaviour (Absorbs or Scatters) and Spread (None, Soft up to 8 texels² a second, Wide) are read-only rows from the chosen pigment that open the palette. Wired: Canvas's Wetness and Blending (table). Their defaults are the old constants, so every pinned hash is unchanged.

Inks tab (PhysicsInks). Weight is the Dropper's ink weight from 4.3, the same setting per slot, not a copy: the slider's left half floats, the right half sinks. It shows on the side-view liquids. Lasts (inkFade, inverted, 0–0.05; water 0, honey 0.002) and Drop swirl (dropSwirl, 0–120) show on the side-view liquids; milk in tea's drop swirl stays on the Material tab as Bloom. Strength (paper.pigmentLoad, 0.3–3 log; watercolour 1.05, rice 1.6, silk 1.05) shows on paper and silk. Granulation (paper.granulation, 0–1) shows on paper without a weave.

Light tab (PhysicsLight). Each material shows only what its render reads, and the defaults are the material's light as before. The dial sets the light's direction (light.directionDegrees, 0–360°, from the right counter-clockwise; named "Top left" and so on); it shows on all but marbling, whose paint is lit from overhead. Elevation (light.elevationDegrees, 10–80°, bundled 35°) shows with the dial. Liquids seen from the side have Shading, Self shadow, Edge glow and Grain. Paper, silk, canvas and linen have Shading, which is their relief's intensity, plus Sheen and Grain. Oil on water and marbling have Grain. Each is 0–1. Soft studio light shows everywhere but the top-view liquids. Light values only change the picture, never the simulation, so their whole range is safe.

Presets (PhysicsPresets). Each material has its six board presets, as slider positions over the bundled values: parameters a preset does not set stay at their bundled values (docs/05 lists them). Linen, milk in tea and suminagashi stay materials of their own with their own presets, since each has a different medium, paint or bath that no parameter set reproduces. The person's presets live in `~/Library/Application Support/Penda/physics-presets.json`, next to the palettes. Each holds the material's values, the ink colours and weights if chosen, and the light if chosen.

## Performance

- Silk frame (step 3.59): the transport loads each 16×16 block and 9 cells around it into threadgroup memory once; the wicking alternates axes and diagonals (36 or 28 pairs a cell, not 56), the silk's unevenness is a texture made once, and the spread and flow passes do not run. Silk's transport always reads the resist channel: built without it, it rounds differently while no line is laid. Fast stroke over a full wash: 28.7 → 5.8 ms p95.
- Paper frame (step 3.58): flow, transport and pigment spread run over the 64×64 tiles near water (listed blocks, one threadgroup each), not the bounding box of the wet area. While no pen ink, resist line or graphite has been laid since the last clear, the transport and spread are built without the pen and resist channels and the final pass without all three (function constants). Both are bit-identical to running everything over the whole grid, checked on every paper scene, state and picture.

- Target: 120 fps on ProMotion Macs, 60 fps minimum everywhere on Apple silicon.
- GPU budget per frame: 6 ms for simulation plus rendering at 120 Hz, 12 ms at 60 Hz.

### Timing (step 3.61)

Every timing measure is in one suite, `TimingTests` ("Timing"), which waits until every other suite has finished (no suite open or closed for 5 s) and runs its cases one at a time, so nothing else uses the GPU. No other suite asserts a time. Each case: 2 s of warm-up frames, then 600 frames at 120 Hz (one 1/120 s step and the final pass into a 3024×1964 drawable, waited for); median, p95 and max; up to 3 attempts, the lowest p95 kept. A frame's GPU time is the union of its command buffers' spans (3.60 summed each buffer's span, counting queued buffers' overlap twice, so its frame costs read about 2.5 ms high).

Busy scenarios (`TimingScenarios.busy` in `Sources/PendaScenes/BusyScenes.swift`), all at High:

| Materials | Scenario | Measured from |
|---|---|---|
| Water, honey, ink in water, milk in tea | Finger stir across the middle (x ± 1100 px every 4 s, y ± 160 px every 1.3 s) from 0.5 s, plus 3 drops a second (radius 60 to 110 px) | 10 s |
| Oil on water | 12 lenses (40 to 90 px) in a 4 × 3 grid, a continuous S-shaped stir (x ± 1300 px every 6 s, y ± 450 px every 3 s) from 1 s | 10 s |
| Marbling | The 3.44 scene (400 stones, gel-git, rake), then a curved comb (12 to 20 s) and a burst of 20 drops at 14 s | 14 s |
| Suminagashi | The 3.55 scene, then a stylus loop (31 to 39 s) and a burst of 20 drops at 33 s | 33 s |
| Watercolour paper, rice paper, silk | Pen strokes (and pencil, on watercolour and rice paper) 0.2 to 6 s, a full-canvas wet wash at 7.5 s (water 0.2), a round brush at 3000 px/s zigzagging over it from 8 s | 10 s |
| Canvas, linen | 9 flat strokes covering the left half, then a fast flat stroke (3000 px/s) through the wet paint from 8 s | 10 s |

Tool scenarios (`TimingScenarios.tools`): mop over wet paper, pen, pencil, blotting, deep wash drying, knife on canvas, marbling rake pull, marbling 40 drops, suminagashi drift. Pass micro-measures (final pass, ink spread, ripples), undo frame costs and the tiers' frame costs run on the same protocol.

High frame times in the busy scenarios (ms; before: 3.60's engine with the corrected frame timing, the busy cases alone; after: step 3.61, the full `swift test` run with the timing suite last). The p95 of one run varies by up to about 1 ms between runs on the heavy materials; per-pass averages are steadier.

| Material | Before median | Before p95 | Before max | After median | After p95 | After max | Budget 6 ms |
|---|---|---|---|---|---|---|---|
| Water | 3.32 | 3.67 | 4.26 | 3.36 | 4.09 | 5.99 | met |
| Honey | 3.87 | 4.22 | 4.80 | 4.61 | 5.78 | 7.58 | met |
| Ink in water | 3.31 | 3.59 | 4.16 | 3.96 | 4.98 | 9.19 | met |
| Milk in tea | 3.94 | 4.27 | 5.08 | 3.87 | 4.34 | 4.86 | met |
| Oil on water | 9.47 | 10.12 | 11.34 | 8.24 | 8.85 | 10.78 | open |
| Marbling | 4.38 | 5.86 | 6.32 | 4.48 | 6.16 | 8.43 | open (at the limit) |
| Suminagashi | 1.95 | 10.75 | 10.96 | 1.93 | 10.84 | 11.65 | open |
| Watercolour paper | 2.30 | 9.88 | 10.38 | 2.22 | 8.48 | 10.10 | open |
| Rice paper | 1.81 | 2.25 | 2.40 | 1.82 | 2.54 | 4.09 | met |
| Silk | 6.22 | 7.05 | 8.38 | 6.16 | 6.43 | 7.65 | open |
| Canvas | 1.46 | 2.12 | 3.58 | 1.47 | 1.59 | 3.13 | met |
| Linen | 1.47 | 1.89 | 3.08 | 1.48 | 1.69 | 3.30 | met |

Per-pass costs of the open materials (ms a frame, averaged over the measured frames, after 3.61):

- Oil on water: ink spread (sharpening, 8 passes) 3.68 (was 4.94), advect ink 1.44, drift and buoyancy (with surface tension) 1.03, render 0.72, pressure 0.66, ink thickness 0.30, viscosity 0.29. Everything but the sharpening is about 5 ms on its own.
- Marbling: marbling 3.62 (evaluation over all operations while the comb and drops move), render 0.79.
- Suminagashi: marbling 3.02 on average, but every half px of drift re-evaluates the whole picture (a quarter each frame, 12 frames a second at about 11 ms) through every operation, with eight swirl turns (exp, sin, cos) per operation per px.
- Watercolour paper: paper water 2.70 (was 3.31), paper flow 0.57, splats 0.26, render 1.12. During the wet wash (2.5 s of the 5): transport 2.45 and pigment spread 3.41 (was 4.95) a step over the whole grid.
- Silk: paper water (tiled wicking with the spread) 4.45, render 0.94, paper flow 0.34, splats 0.27; the axis steps (36 pairs a cell) cost more than the diagonal ones (28), so every other frame is over 6 ms.

Optimisations at 3.61 (bit-identical: the full state hash at the end of every scene of every material and of every timing scenario, 70 in all, equal before and after; water's pinned picture hash unchanged):

- Pigment spread on paper (`surfaceDiffuse`): the threadgroup tile holds halves (every value comes from a 16-bit texture, so exactly), 11 KB instead of 22, so twice the threadgroups run at once: 4.95 → 3.41 ms over a full wet wash.
- Oil sharpening (`oilSharpenTwice`): each pass's results wait in registers and replace the pass's input in the one ink tile (16 KB instead of 29); the four pairs alternate between the ink and the scratch field instead of copying every pair's tiles back. 4.94 → 3.68 ms.

What would bring the open ones under 6 ms changes results (not done at 3.61):

- Oil on water: fewer sharpening passes a step (8 → 4 saves about 2 ms; the interface is wider and softer), or sharpening every other step; surface tension and curvature on the sim grid instead of the dye grid.
- Watercolour paper (and deep wash drying): fewer spread passes or a shorter reach (the spread per step falls), or the spread at half resolution; a transport that fuses the flow.
- Silk: a shorter wicking reach (9 → 7 cells): fewer pairs a cell, but water runs less far each step. Its tile (18.5 KB, eight halves a cell) leaves room for one threadgroup per GPU core; no exact packing makes it smaller.
- Suminagashi and marbling: the drift's re-evaluation spread over eight frames instead of four (pixels update a frame later), more frequent bakes (fewer live operations; the bake's sampling differs by under a px), or approximate exp/sin/cos in the swirl turns.

## Quality tiers

Step 3.60. Three tiers; the canvas state's resolution never changes with the tier.

| Tier | Display | Simulation | Final pass | Lighting |
|---|---|---|---|---|
| High | 120 Hz | 120 steps/s | native resolution | all |
| Balanced | 60 Hz | 120 steps/s, two a frame | 0.85 scale, smooth upscale | all |
| Efficient | 60 Hz | 60 steps/s (dt 1/60) | 0.7 scale | no self-shadow march, no sheen; one-sided relief differences for ink |

- Balanced is High's simulation exactly: each of a frame's two steps takes only its own input (the contact processor splits the frame's events at the step boundary and merges the brush tips), and marbling handles, advances and evaluates each step on its own. Every material's state after the same gestures is bit-identical to High (test `balancedMatchesHigh`).
- Efficient runs one step of 1/60 s. Watercolour paper is not stable there (its water went non-finite in 8 of its scenes within 2 to 6 s), so it runs two 1/120 s steps a frame at Efficient (substeps, `QualityTier.simulation(for:)`). The other eleven materials are stable at 1/60.
- The final pass at a reduced scale draws into a smaller texture and a bilinear pass scales it to the drawable (`Upscaler`).
- Auto mode (default): starts at High. Steps down to Balanced when the frame p95 over the last 2 s is over 7.5 ms, and from Balanced to Efficient when over 15 ms. Steps up one tier after 30 s with the p95 under half the current tier's frame budget (8.3 ms at Balanced and at Efficient, both 60 Hz); the 30 s start at the first full 2 s window under that limit. Changes wait for the end of a gesture. In Low Power Mode never above Balanced. A tier can be locked instead; every change is logged in engine.log.
- Measured (3.60, 3024×1964 drawable, standard scenes at 5 s): Efficient keeps every conservation limit and stays within SSIM 0.90 to 0.997 of High. Balanced frame p95: water 11.4 ms, paper, rice, silk, canvas, linen 2 to 5 ms, suminagashi 7.4 ms; honey 15.4, ink in water 12.1, milk in tea 16.7, oil on water 22.1, marbling 44.5 (two High steps a frame: open). Efficient GPU per second of painting: water 50% of High, canvas 58%, marbling 72%, watercolour paper 77% (its substeps).
