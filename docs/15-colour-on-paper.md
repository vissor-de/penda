# 15. Free colour on watercolour paper, rice paper and silk (step C4a, design)

Design only: no code changed. Line numbers are those of the engine at the end of step C3. Timings come from
docs/04-physics-engine.md, "Frame budget" (step 3.61, `TimingTests` protocol, per-pass averages from
`OffscreenSession`'s pass timing). Grid: 2731 × 1536 cells (4.19 M) on the 3840 × 2160 canvas
(`FluidGrids.dyeShortSide` 1536). Byte counts are unique texture bytes per cell (neighbour reads hit the cache).

## 1. How paper colour works today

- **Fields** (`SurfaceSimulation.swift:226–228`, rgba16Float ping-pong, one channel per ink slot):
  - Pigment In Water is written by `surfaceSplatWet` (Surface.metal:281), `surfaceBrush` (:399), `surfaceTransport` (:1125), `surfaceDiffuse` (:1574, 2 passes a step on both papers, none on silk), `surfaceBlot` (:2761) and `surfaceDryOut` (:2820).
  - Deposited Pigment is written by the brush (the stain share), the transport (settle, lift, backrun lift), the blot (the share it keeps) and dry-out.
  - Fixed Pigment is written by the brush, the transport (`fixedOut = min(fixedPart, settled)`) and dry-out. Only the transport reads it: the loose part is `deposit − min(fixed, deposit)`.
  - The presenter reads Pigment In Water and Deposited Pigment. Undo and save copy all three as raw bytes.
- **Where InkSlot behaviour enters.** `setInkSlots` (SurfaceSimulation.swift:328) turns `granulates` and `staining` into per-slot float4s in `SurfaceParams`.
  - Granulation: the transport's `low = 1 − 2·granulation·granulates·(height − 0.5)` scales settling per slot.
  - Staining: `fixedPart += staining·down`; the brush lays `stamp.stain` straight into deposit and fixed; the blot holds back `BlotStainHold·staining^1.5`.
  - Lifting (`up`, backrun lift) and spread are the same for every slot. InkSlot `weight` and `spread` are fluid-only.
  - Masstone and colour live only in the presenter's uniforms.
- **Presenter maths.** In InkPresenter.swift:272–294, for each absorbing slot:
  - `k = −ln(max(linearP3(colour), 0.02))` and `D = −ln(max(linearP3(masstone), 1e-4))`.
  - Slot 3 is the scatter slot: its colour and `scatter.w = strength`.
- **paperFragment** (Present.metal:576):
  - :609 `density = deposit + 1.15·pigment` (bilinear samples).
  - :611–613 `absorbance = Σ_{i<3} saturated(density_i·k_i, D_i)`, where `saturated(x, D) = x / (1 + (x/D)³)^(1/3)` (:36–39).
  - :617 adds the pen's ink.
  - :624 `colour *= exp(−absorbance)`.
  - :625 `colour = mix(colour, scatter.rgb, 1 − exp(−density.w·scatter.w))`.
  - Wet darkening, sheen and grain follow and do not depend on the slots.

## 2. Option A: carry the colour as it flows

**Layout.** Beer-Lambert absorbance is linear in K × amount, so a mixture can be carried as sums.
Per-pigment masstone, granulation and staining cannot be carried that way, so they become amount-weighted sums too.

| Field | Format | Channels | Bytes now → A |
|---|---|---|---|
| Pigment In Water: absorb | rgba16Float | rgb Σ a·k, a Σ a | 8 |
| Pigment In Water: traits | rgba16Float | rgb Σ a·D (masstone), a Σ a·staining | +8 |
| Pigment In Water: scatter | rgba16Float | rgb Σ s·colour, a Σ s | +8 |
| Pigment In Water: granulation | r16Float | Σ a·granulates | +2 |
| Deposited: absorb, masstone, scatter | 3 × rgba16Float | as above (no staining or granulation) | 8 → 24 |
| Fixed | r16Float | the fixed share of the deposit, 0…1 | 8 → 2 |

- Yes: K × amount (rgb) plus amount fits one rgba16Float.
- Behaviour needs the other fields: 26 B in water (was 8), 24 B deposited (was 8), 2 B fixed (was 8), 52 B in all (was 24).

**Kernels that change.** All six writers and the presenter:
- **Splat and brush:** add `a·k`, `a·D`, `a·stain`, `a·gran`, scatter terms of the stamp's colour (from `BrushStamp.colour`, as C2) instead of `p[slot]`.
- **Transport:** every flux, backrun and wick term moves 13 channels instead of 4.
  - Settling: `low` becomes `1 − 2·g·(G/A)·(h − 0.5)` with `G/A` the texel's granulating share.
  - Staining: `fixed share ← (f·A_dep + (S/A)·down) / A_dep'`.
  - Lifting moves `(1 − f)` of every deposited channel.
- **Spread (`surfaceDiffuse`):** 13 channels per exchange, and its threadgroup tile grows from 11 KB to about 25 KB.
- **Silk's tiled wick** holds 8 halves a cell in a 34 × 34 tile (18.5 KB). A needs 17 halves: 39.3 KB, over the 32 KB threadgroup limit. It must split into two dispatches or shorten its reach (9 → 7), which changes results.
- **Blot and dry-out:** the same sums.
- **Presenter:**
  - `absorbance = saturated(Σa·k, Σa·D / Σa)`
  - `mix(colour, Σs·c / Σs, 1 − exp(−Σs·w))`

**Mixed colours in one texel.**
- **Masstone:** the cap becomes the amount-weighted mean limit, not a cap per pigment. One colour alone is exact. Two dense colours are not:
  - Equal amounts of Payne's grey and the paper's red (#B3263E) past their masstones read sRGB (4, 0, 1) today and (50, 27, 36) under A.
  - At 1 unit each: (44, 13, 21) → (66, 36, 47).
  - At 0.3 units each it is within 2 steps.
- **Staining:** the texel's mean staining applies to everything that settles.
- **Granulation:** a granulating colour mixed 1:1 with a smooth one granulates at half strength and drags the smooth one into the valleys.
- **Lifting:** the loose share lifts every colour in the texel equally. Today a staining slot stays put while its neighbour lifts.

**float16 precision, deep Payne's grey (#3E4A57, masstone #1A2028), 5 layers.**
- Values: k = (2.961, 2.691, 2.380) and D = (4.505, 4.247, 3.885) in linear P3.
- Five layers of 1 unit: Σ a·k = 14.8 (red). The float16 ulp is 0.0078, a half-ulp relative error of 2.6e-4, the same as storing the amount (k scales both).
- After the masstone curve (slope 0.008 at x = 14.8), the absorbance error is 3e-5: invisible.
- Ten units: 29.6, ulp 0.016, error 4e-6. The range is safe too: the worst case is k 3.9 × 50 units = 196, far below 65504.
- Precision is enough. The risk is a thin glaze over a heavy colour: it is quantised by the total's ulp, not its own. `ditheredHalf` keeps the mean, at about ±0.008 absorbance of noise.

**Bytes per cell per wet-wash frame.** Watercolour paper's busy scenario has the pen and the pencil, so their channels count.

| Pass | Now | A | Change |
|---|---|---|---|
| Transport (read 40, write 32 → read 68, write 60) | 72 | 128 | +78% |
| Spread, 2 passes (28 each → 64 each) | 56 | 128 | +129% |
| Final pass (shade, water, damp, pigment, deposit, pen, graphite) | 28 | 62 | +121% |
| Silk transport (with resist, unevenness; no flow or spread) | 74 | 130 | +76% |
| Silk final pass | 30 | 64 | +113% |

The passes are bandwidth-bound: docs/04 says the spread's cost "is memory traffic". The transport moves 302 MB in 2.45 ms, about 123 GB/s. Scaling the measured per-pass times by bytes:
- **Watercolour paper**, using transport 2.45, spread 3.41, render 1.12 ms (docs/04, after 3.61):
  - Transport → 4.36 ms, spread → 7.79 ms, render → 2.48 ms: +7.65 ms.
  - p95 8.48 → about 16.1 ms (+90%).
- **Silk**, using paper water 4.45 and render 0.94 ms:
  - Transport → 7.82 ms, render → 2.01 ms: +4.44 ms.
  - p95 6.43 → about 10.9 ms (+69%).
  - This is a floor: the wick's per-pair dye work grows from 4 to 13 channels, and the tile must split.

**Pinned hashes.**
- These change: `pen`, `pencil`, `silk`, `brushtypes`, `strokes` and `blot` (PinnedHashes.swift, checked by ToolOptionsTests and PaletteTests), and every paper, rice and silk scene hash.
- A pigment's own colour cannot stay bit-identical. The state's layout and bytes differ, and the sums round differently from one channel per slot.
- Old .penda paper files fail `layoutMismatch` (ArtworkState.swift:277) unless a converter rebuilds the sums from the file's slots.

**Effort.** About 5 C2-sized steps:
1. Fields, splat, brush, blot and dry-out.
2. Transport and spread with the mixing rules.
3. Silk's split wick and the presenter.
4. File conversion, undo, and export separations by colour. The sums lose which colour is where, so this needs a dominant-colour channel.
5. Retuning, re-pinning, and recovering the frame budget.

## 3. Option B: reuse the four slots and lock dry paint

**Slots.** The presenter's four slots become general: each slot has its own absorption, saturation and scatter uniforms, in a fragment buffer of its own.
- Today's slot 3 is absorb 0 and saturation 0, so `saturated` returns exactly 0.
- Slots 0–2 have scatter 0, so `mix(c, s, 0) = c`.
- For every existing palette the maths is unchanged. The pinned picture hash and the paper scenes check that the compiled result is too.
- A picked colour's slot gets `PaintColour.inkSlot()` (C1): its own colour, the nearest pigment's mode, granulation and staining, and its masstone moved to its hue.

**Rule when a colour is picked.** Take the first that applies:
1. A slot already holding that exact colour: use it.
2. An empty slot (no pigment in water or deposit anywhere): assign it.
3. Otherwise lock one slot and reuse it.
   - Which slot: of the lockable ones, the least recently picked.
   - Lockable means no `pigment_j > 0` anywhere, and no texel with `deposit_j > 0` that has water or damp > 0.
   - A check kernel tests this over the active region's tiles only: outside them there is no water, damp or pigment in water by construction (SurfaceSimulation's region, step 3.58).
   - It runs once per pick and is read back the next frame. It ORs four flags with one atomic per threadgroup.
4. If no slot is lockable, use the fallback below.

**The locked layer.**
- **Locked Paint** (rgba16Float, 8 B): four frozen slots, each its own colour, uniforms and density.
  - Locking slot j moves `deposit_j` into a free locked channel. Since `pigment_j = 0`, that is the whole density the presenter used.
  - It then zeroes `deposit_j` and `fixed_j`.
  - The presenter adds `saturated(lockedDensity_m·k_m, D_m)` for each locked channel, through the same bilinear sample and the same function.
  - The scatter mix for locked scatter channels comes after the absorbance and before the live scatter slot, as today's order.
- **Error at the moment of locking:** the stored float16 density is copied bit for bit. The only change is the order of float32 additions in the absorbance sum, about 2⁻²³ relative: under a thousandth of an sRGB step, so not bit-exact in the picture but invisible.
- **Locked Absorbance** (rgba16Float: rgb absorbance, a the dominant colour's table index): only made at the fifth lock. When all four locked channels are full, the oldest is folded in as `saturated(d·k, D)` per cell.
  - At cell centres this is exact to float16: under 0.5 sRGB step.
  - Between centres it is saturate-then-interpolate instead of the reverse. On a hard edge of Payne's grey, the half-cell point shifts by 2 sRGB steps at half the masstone, 15 at the masstone, and 48 at twice it. This affects one pixel on the edge of only the oldest locked colours, from the ninth colour on.
- Both layers are created on first use (`prepare(forFile:)` makes them for a file that has them), so they are absent from the state until then.

**What the user loses.**
- Locked paint cannot be lifted, re-wetted, blotted or scrubbed.
- A backrun reads water standing on locked paint as standing on clean paper (`backrunOpen` sees no settled pigment there).
- A glaze over a locked white still goes under the white's scatter (as today over the live white).
- At most 4 colours are wet at once.
- **Fallback for a 5th colour** while all four are wet or damp:
  - Strokes take the live slot nearest in OKLab (C1's helper), and the colour chip says "4 colours wet: painting with the nearest until one dries".
  - At every stroke start the check runs again; once a slot is lockable, the next stroke gets the picked colour.
  - Existing paint is never recoloured: a slot's InkSlot changes only when it holds no unlocked paint.

**Cost per frame.**
- Transport, spread, flow and splats are unchanged, at 0 bytes more.
- The final pass reads Locked Paint only after the first lock (a function constant, as the pen's):
  - Watercolour paper: 28 → 36 B; render 1.12 → 1.44 ms; p95 8.48 → 8.80 ms (+3.8%).
  - Silk: 30 → 38 B; render 0.94 → 1.19 ms; p95 6.43 → 6.68 ms (+3.9%).
- With Locked Absorbance too (from the fifth lock), +16 B: +7.5% paper, +7.8% silk.
- Before any lock: +0%.
- One-off costs:
  - The check reads at most 20 B over the region: 84 MB, about 0.7 ms.
  - A lock reads and writes about 40 B over the grid: 168 MB, about 1.4 ms in that one frame.
  - Undo copies only the tiles the lock changed (the lock kernel flags them, as the brush does).

**Pinned hashes.** Every pinned hash stays unchanged:
- No simulation kernel changes.
- Palette slots run the same code with the same values.
- The new CPU state (slot colours, pick order, locked channels' colours) is left out of the state dump while unused, as C3 did with `extraColours`.
- The locked textures do not exist until a lock.

**Export.**
- The PNG, TIFF and PDF pictures go through the same presenter.
- Separations and SVG layers are per live slot (`InkView.slots`), per locked channel, and per index in Locked Absorbance. A cell shared by folded colours goes to its dominant colour, as marbling's first index does.

**Effort.** 2 C2-sized steps:
1. The slot allocator, check and lock kernels, the locked layers, and the general presenter slots.
2. CPU state, undo, the file's optional field, export, and a test suite with the C3 pattern.

## 4. Option C

None.

## 5. Recommendation

Choose Option B. It keeps every pinned hash. It changes no simulation kernel. Before the first lock it adds no per-frame cost, and after it only 8 bytes a pixel in the final pass:
- watercolour paper p95 8.48 → 8.80 ms (+3.8%);
- silk 6.43 → 6.68 ms (+3.9%).

Option A carries 52 bytes of colour state per cell instead of 24:
- the wet-wash transport goes from 72 to 128 B a cell and the spread from 56 to 128;
- watercolour paper's p95 goes from 8.48 to about 16.1 ms (+90%) and silk's from 6.43 to about 10.9 ms (+69%), on materials already over the 6 ms budget;
- silk's wick tile would be 39.3 KB, over the 32 KB limit;
- it re-pins the six paper and silk hashes, breaks old files, and still lightens dense mixes (Payne's grey with the paper's red: sRGB (4, 0, 1) → (50, 27, 36)).

B's limits are four wet colours at once and that locked paint can no longer be lifted. Both are honest, painterly limits, and it costs 2 steps against A's 5.
