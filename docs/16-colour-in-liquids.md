# 16 · Free colour in the liquids (step C5a, design)

Scope: water, honey, ink in water (the Water material played with droppers, `UndoTests` case
"ink in water"), its milk-in-tea preset, and oil on water. No code changes in this step. Paths are
relative to `app/Packages/PendaEngine/Sources/PendaEngine/`.

## 1. How liquid colour works today

- Field: `FluidGrids.ink`, "Ink A/B", rgba16Float ping-pong on the dye grid (`FluidGrids.swift:129-131`); 2731 × 1536 = 4.19 M texels on the 3840 × 2160 canvas. Channel i holds slot i's amount.
- Writers: `splatInk` (`Shaders/Fluid.metal:295`, the drop's or trail's one-hot `value`, from `ContactProcessor.swift:278-282` and `:617-620`); `advectInk` + `correctInkMacCormack` (`:577`, `:735`, per channel, min/max clamp, then `fadedInk` `:99` with inkFade and per-channel balance scaling); `spreadInk` (`:885`); `clearField` (`:195`). On oil: `oilSharpen` / `oilSharpenTwice` / `oilTileCommit` (`Shaders/Oil.metal:126`, `:391`, `:370`).
- Readers: `bodyForces` (`Fluid.metal:665`), `inkThickness` (`Shaders/Present.metal:50-59`), `presentFragment` (`Present.metal:135`). On oil: `oilSmooth`, `oilFraction`, `oilTileFlags`, the lens pyramid and `oilFragment` (`Present.metal:362`).
- Weight: `forceParams()` (`FluidSimulation.swift:479`) makes `weights = slot.weight × gravityScale × dt × gridScale`. `bodyForces` then adds `dot(density, weights)` to each top face. Weight pushes the liquid, not the ink: ink never moves relative to the liquid.
- Spread: `SIMD4(slot.spread)` (`FluidSimulation.swift:369`) gives a per-channel alpha in `encodeSpread` (`:642`). `spreadInk` diffuses only the channels with alpha > 0, at half resolution.
- Mode: `InkPresenter.uniforms` (`InkPresenter.swift:300-302`) takes the absorption `K = -ln(colour)` of slots 0–2 and the scatter colour and strength of slot 3 only.
- Presenter maths (`Present.metal`):
  - `:164` `d = max(ink.sample(uv), 0)`
  - `:182-184` `A = d.x·K0 + d.y·K1 + d.z·K2`, then `:185` `colour *= exp(-A)`
  - `:188` `lightInk`, using the thickness `dot(d.xyz, meanK)` from `:58`
  - `:192` `colour = mix(colour, S.rgb, 1 − exp(−d.w · S.w))`

  It is linear Beer-Lambert. There is no masstone saturation in liquids.
- Oil on water is different. The four channels are immiscible oil phases with fraction `φ = Σ d` (`Oil.metal:76`). The sharpening flux carries "the colour at the face" `(inkC + inkN)/(φC + φN)` (`Oil.metal:90-101`), and only diffusion blends oil into oil. `oilFragment` (`Present.metal:376`, `:398-405`) uses the shares `d/φ` for a tint `Σ cᵢ·shareᵢ` and an absorbance `Σ Kᵢ·shareᵢ` over the lens thickness. Weight and spread are 0 for oil (top view).

## 2. Option A: carry the colour as it flows

**Layout.** Absorption is linear in K × amount, so the field can hold sums instead of slots:

- **Absorb field.** One rgba16Float: rgb = `Σ Kᵢ aᵢ` (the absorbance itself), a = `Σ wᵢ aᵢ` (each ink's weight times its amount). It fits in the existing texture.
  - `bodyForces` needs only `Σ wᵢ aᵢ`, which is exactly what `dot(density, weights)` computes today. Weight therefore stays exact for any mixture.
  - The thickness for `lightInk` is `mean(rgb)`, so nothing else is needed.
- **Scatter field.** Scattering inks need a second rgba16Float: rgb = `Σ cᵢ sᵢ aᵢ` (premultiplied scatter colour), a = `τ = Σ sᵢ aᵢ`.
  - The presenter then mixes toward `rgb/τ` by `1 − exp(−τ)`. For a single scattering ink this is today's maths.
  - A scattering ink's own weight has to go into the absorb field's alpha. That is only correct while both fields share the same spread.
- **Spread.** Diffusion is per species, so a sum of inks with different spreads cannot be diffused with one coefficient. Diffusing milk's spread into a blue that never spreads would carry the blue outwards, which is not plausible.
  - The plausible rule is one field pair per spread class.
  - The libraries use only spread 0 and 4 (milk, cream), so there are two classes. Milk-in-tea needs the spread pair; water, honey and ink in water need only the still pair.
- **Mixed texels.** A texel holding two inks with different weights moves with the liquid and pushes it with its summed weight, as now. Two spreads are kept apart by class.
  - The MacCormack clamp works per channel. It can clip K_r·a and K_g·a differently, a small hue shift at a clamp. Today it clips per slot, which shifts mixture ratios in the same way.
- **Separations and SVG.** A sum cannot be unmixed into its inks. Separations and SVG layers would have to cluster the rendered picture by colour, as canvas does in `paintFields`. They would lose today's exact per-ink layers.

**Bytes per dye texel per frame** (one 1/120 s step; reads plus writes of the ink field):

| Pass | Today (1 × rgba16F) | A, still pair (2 ×) | A, both pairs (4 ×) |
|---|---|---|---|
| Advection (MacCormack: forward R8 W8, correct R16 W8) | 40 | 80 | 160 |
| Diffusion (spreadInk, R8 W8; only if a slot spreads) | 16 (milk) | 0 | 32 (spread pair) |
| Buoyancy (bodyForces samples all dye texels) | 8 | 8 (absorb field only) | 16 |
| Present (thickness R8 W2, fragment R8) | 18 | 26 | 42 |
| **Total** | 66 (82 with spread) | 114 | 250 |

**p95 estimate.** Source: `docs/04-physics-engine.md`, step 3.61 per-pass table (oil on water) and the 3.61 p95 column.

- The measured passes are on the same dye grid all liquids share: advect ink 1.44 ms, render 0.72 ms, ink thickness 0.30 ms.
- Advection is bandwidth-bound: 40 B × 4.19 M = 168 MB in 1.44 ms is about 117 GB/s. So each extra field costs about +1.44 ms of advection, plus about +0.4 ms present and buoyancy: **+1.8 ms per extra field**.

| Liquid | p95 now | A | Verdict |
|---|---|---|---|
| Water | 4.09 | about 5.9 (2 fields) | at the 6 ms budget |
| Honey | 5.78 | about 7.6 | over |
| Ink in water | 4.98 | about 6.8 | over |
| Milk-in-tea | 4.34 | about 9.7 (4 fields, +16 B spread) | over |
| Oil on water | 8.85 | about 14 (2 fields, sharpening ×2: +3.68) | further over its open 6 ms |

**Float16 precision.**
- Half floats have a relative step of 2⁻¹¹ = 4.9e-4, the same as today's per-slot amounts. Storing K·a instead of a changes the absolute error by the factor K, so the error in A stays the same fraction of A.
- K is at most −ln 0.02 = 3.91 (the clamp in `InkPresenter.absorption`). A dense held-drop cloud of a ≈ 20 has A ≈ 78, well under 65504.
- Where A = 5 the colour is exp(−5) = 0.7 % of the light, and a 4.9e-4 relative error in A changes it by 0.24 %, under one sRGB step. Brighter texels have a smaller A and a smaller error.
- One loss: pale inks (K ≈ 0.05) reach half-float subnormals (below 6.1e-5) at a ≈ 1e-3 instead of 6e-5. Faint tails of pale inks round sooner. That is an absorbance under 6e-5, invisible, but it costs ink balance accuracy in those tails.

**Pinned hashes.**
- Every liquid state hash changes: `drops`, `stir`, `oil` and every liquid timing scenario. The field holds K·a, not a.
- The water picture hash 5ae3ffde2bdff482 changes too: `half(K·a)` rounds differently from `K × half(a)`.
- A pigment's own colour can stay bit-identical only through a hybrid:
  - Keep the slot field while every colour is a palette slot.
  - Convert at the first free colour with one pass, A = Σ Kᵢ aᵢ, rounded once (under 0.2 sRGB step).
  - Switch kernels by function constant.

  With the hybrid, all pins stay, but every free-colour frame pays the costs above.

**Effort:** about 5 C2-sized steps.
1. Fields and splats.
2. Advection, balance and spread per class.
3. Buoyancy, presenter and lighting.
4. Separations by clustering, plus SVG.
5. Undo, files and the hybrid switch.

Undo raw bytes grow by 33.6 MB per extra field per step. `FluidSimulation` is not a lean carrier, so it copies whole fields.

## 3. Option B: four live slots, recycled

C4's allocator (`PaperColour.swift`) applies, with "dry" replaced by "faded".

**Rule 1, the same colour:** the slot already holding that colour.

**Rule 2, an empty slot:** a slot whose ink is gone. The ink balance already sums each slot's total every step (`reduceInkBalance`, `Fluid.metal:542`). A total below a threshold is not enough, because a small total can sit in one visible speck. So the rule uses each slot's maximum density, found by an atomic max added to the existing per-group partials. A slot is free when `max aⱼ < 1e-4`, at which point its colour is invisible.

**Rule 3, merge, the counterpart of locking:**
- A slot j may be merged into the live slot k nearest it in OKLab once `max aⱼ · max_c |K_j,c − K_k,c| ≤ 0.004`.
- One dye-grid pass then adds aⱼ into a_k, keeping the totals and the balance, and zeroes j.
- What the merge does to the picture: every texel holding j's ink turns from exp(−K_j a) to exp(−K_k a). The change in linear light is at most 0.004 × the local light.
- Over the liquid media (all brighter than linear 0.2), that is at most 1.1 sRGB steps where the sRGB slope is steepest (at 0.2). Over the bright water medium it is 0.45 steps.
- A scattering slot merges only into a scattering slot, with the same bound on `|cⱼ sⱼ − c_k s_k|·a`.
- The app's Water has inkFade 0 (`MaterialParams.waterC`): its ink never fades, and sunk ink pools and grows denser (C5b measured a slot's largest density rising from 1.7 to 3.2 over 600 s). Only spreading or stirring brings a slot to a mergeable density.
- Correction (step C5a2): this section and section 5 first gave Water's ink fade as 0.05/s. That figure is variant A's (`MaterialParams.waterA`); the app's Water has 0.
- Honey (inkFade 0.002) and oil (0) almost never fade. There, slots free only by clearing.

**Fallback (all 4 in use):** the nearest live colour in OKLab, with `paintColourStatus = .nearestWhileWet(…)` as in C4. Ink already in the liquid is never recoloured, so the bound is 0 sRGB steps. The rule is re-checked at each stroke start. As in C4c, a merge is an undo step of its own and happens only at a stroke's start, or while idle after a pick.

**Presenter.**
- Today's uniforms allow absorbing inks in slots 0–2 and a scattering ink in slot 3 only.
- A free scattering colour in slots 0–2, or an absorbing one in slot 3, needs the general path. That is C4b's `PaperGeneral` idea: per-slot absorption and scatter in a fragment buffer, compiled in only when used.
- Weight and spread are per slot already, from `inkSlots` (`setInkSlots`), so a recycled slot simply takes the new ink's weight and spread.

**Cost per frame.**
- Advection, spread, buoyancy and present are unchanged: 0 extra bytes per texel.
- The max reduction adds a few hundred atomics per step (under 0.01 ms).
- The merge pass costs about 16 B per texel, about 0.5 ms, only in the frame it runs.
- p95 is unchanged for every liquid.

**Pinned hashes:** all unchanged (`drops`, `stir`, `oil`, water 5ae3ffde2bdff482). The palette path is untouched, and the allocator's state hash is left out while it is unused, as in C3 and C4c.

**Undo, files and export:**
- Undo and files carry the slot table and pick order, the C4c pattern.
- Separations keep exact per-slot layers, named by hex for free colours, the C3 naming.

**Effort:** 2 C2-sized steps.
1. Allocator, max reduction, merge pass, and the general presenter path.
2. Undo, files and export, plus tests.

## 4. Option C: oil on water carries its colour in the same texture

Oil's channels are phases, and both its renderer and its sharpening are linear in them:
- the sharpening flux is per channel times "the colour at the face";
- `oilFragment` uses only `φ` and the shares.

So oil can carry a premultiplied absorbance in the one rgba16Float it has now: rgb = `Σ Kᵢ φᵢ`, a = `φ`.

- **Sharpening.** It runs unchanged on 4 channels. `oilOf` becomes `.a` (`Oil.metal:76-79`), and the flux formula `(inkC + inkN)/(φC + φN)` is the face's mean absorbance per unit oil.
- **Surface tension, the tile flags and the lens pyramid** read φ only.
- **Renderer** (`Present.metal:398-405`):
  - The absorbance `Σ Kᵢ·shareᵢ` is `rgb/φ`, exact for any mixture, blends included.
  - The tint becomes `exp(−rgb/φ)`. That is exact in single-colour oil; where oil meets oil it is a geometric rather than arithmetic mean, and enters only through the `lensBody` mix.
- **Colours and cost.** The number of oil colours is unlimited: every drop keeps its own colour for ever, and oil never fades, so Option B would starve. Bytes per texel are unchanged: 66 today, 66 after. So p95 stays at 8.85 ms, plus at most one ALU divide per read.
- **Separations** quantise `rgb/φ` to the artwork's colour table (cells in a blend go to the dominant colour, as in C4c).
- **Pins.**
  - Use the hybrid: keep the slot field until the first free colour, then convert in one pass and switch the Oil kernels by function constant. The `oil` pin then stays.
  - The conversion changes single-colour oil by half rounding only (under 0.2 sRGB step).
  - Blend bands change only in the body tint, whose weight is `lensBody × thickness`.

  Effort: 2 C2-sized steps.

A marbling-style colour index was considered for oil and rejected. The design blends oil where oil meets oil (`Oil.metal`, header comment), and an index cannot blend. It would also need a separate φ channel and an index-aware sharpening flux, for no gain over C.

## 5. Recommendation

- **Water:** B. p95 stays 4.09 ms (A: about 5.9 ms at the 6 ms limit); pins and water hash 5ae3ffde unchanged; inkFade is 0, so a slot frees only by an invisible merge (≤ 1.1 sRGB steps) or by clearing. Superseded by section 6.
- **Honey:** B. 5.78 ms stays under 6 (A: about 7.6 ms, over); inkFade 0.002 means a fifth colour mostly paints with the nearest live colour (0 steps of recolouring) until the canvas is cleared.
- **Ink in water:** B. Same material as Water; 4.98 ms stays (A: about 6.8 ms, over); separations stay exact per colour.
- **Milk-in-tea preset:** B. All four slots start as one milk, so 3 slots are free at once; A would need both field pairs for milk's spread 4 (about 9.7 ms against 4.34).
- **Oil on water:** C. Unlimited colours in the same 8 bytes per texel (p95 8.85 ms unchanged; A about 14 ms); oil never fades, so B would starve; the hybrid conversion keeps the `oil` pin.

**Overall.** The liquids differ from paper in one way that decides this: ink never dries, so nothing can be locked. Carrying colour as it flows (A) is physically clean for weight, because weight pushes the liquid by `Σ wᵢ aᵢ` and one channel holds that exactly. But it costs about 1.8 ms per extra field on the shared 4.19 M-texel dye grid, breaks today's exact per-ink separations, and changes every liquid pin unless it runs as a hybrid. That puts honey, ink in water and milk-in-tea over budget. Recycled slots (B) cost nothing per frame, keep every pin and the exact separations, and are mostly C4's allocator again. Its limit is honest and visible: when four colours are in a liquid that does not fade, a fifth paints with the nearest live colour, reported by `paintColourStatus`. Oil is the exception. Its phases already carry their colour linearly through the one rgba16Float, so C gives unlimited colours there at no cost. I recommend C5b = B for water, honey, ink in water and milk-in-tea (2 steps), then C5c = C for oil on water (2 steps).

## 6. Option D: carried absorbance for water and honey (step C5a2)

Idea: Beer-Lambert and buoyancy are both linear in amount, so one rgba16Float can hold rgb = `Σ Kᵢ aᵢ` and a = `Σ wᵢ aᵢ` for every absorbing ink at today's 8 B per texel. Scattering inks are not linear in that way (section 2) and stay in slots. References are to `Shaders/Fluid.metal` and `Shaders/Present.metal` unless named.

**1. Every reader and writer of the four channels**

| Place | Today | Works on (ΣKa, Σwa)? | Needs |
|---|---|---|---|
| `splatInk` (:295-325) | adds `value × profile`; reads the texel only for oilDisc (:310) | yes, linear | `FluidSimulation.encodeSplats` maps the one-hot slot value of `ContactProcessor.swift:278-282`, `:617-620` to `(K·v, w·v)` on the CPU |
| `DemoEmitter` (`InkDrop.slot`, `DemoEmitter.swift:5-32`) | slot 0–3 via `dropSplats` | yes | the same mapping |
| `advectInk` (:601-638), `correctInkMacCormack` (clamp :817-821), `fadedInk` (:99) | per channel, linear sample, min/max clamp, dithered half | yes | none (the clamp acts per channel, as it does per slot today) |
| Ink balance (`inkBalanceScale` :493, `reduceInkBalance`) | holds each channel's total; skips a channel whose total is ≤ 1e-3 | rgb yes; a no | a's total can be near 0 or negative (point 3): a takes the mean rgb scale |
| `bodyForces` (:698-706) | `v.y += dot(density, weights)` | yes | weights = (0, 0, 0, g·dt·gridScale), plus the scatter field's slots |
| `spreadInk` (:885) | per-channel alpha | not needed | every absorbing ink has spread 0 (point 2), so it never runs on this field |
| `inkThickness` (:50-59) | `dot(d.xyz, meanK)` | yes | weights (⅓, ⅓, ⅓, 0): the same number |
| `presentFragment` (:191-234) | `Σ dᵢ Kᵢ`, then scatter from `.w` | yes | absorbance = d.rgb; scatter from the scatter field (point 5); a function constant, as C5b's general path |
| C5b peak readback (`addInkBalance`) | per slot | — | used for the scatter slots only |
| Blot or lift | none in liquids (blot is paper, step 3.51) | — | — |
| Export `ExportRunner.inkFields` (:297-349, `render(.only(slot))`), vectors | per slot | no | quantised layers (point 8) |
| `OffscreenSession.inkField`/`inkCentre`/`inkTotal` (:1162-1189), Undo, `FileState` | per slot; state is the texture's bytes | bytes yes | after conversion the tests read colours, not slots; the file adds a mode flag, the colour table and the scatter field |

Buoyancy cannot come from elsewhere: absorbing weights differ per pigment (India 1.4, crimson 1.2, slate 0.8, mist 0.6; `Palettes.swift:174-186`), so a = `Σ wᵢ aᵢ`. No reader needs the amount itself. One behaviour changes: `setInkWeight` (`PendaRenderer.swift:121-128`) re-weights a slot's ink already in the liquid. With D, weight is fixed when the ink is laid, so a change applies to new ink only.

**2. Spread.** Diffusion is per species, so a per-texel amount-weighted rate is not honest: a sum would carry a non-spreading ink outward. One rate per material is honest when all of its carried inks share it. They do: every absorbing ink in the water, honey and milk-in-tea libraries has spread 0 (`absorbing(...)`, `Palettes.swift:165`; `defaultPalette`, `honeyPalette`, `MaterialParams.swift:572-590`). Only milk and cream spread (4), and they scatter, so they stay in slots. The visible difference in `drops` and `stir` is 0 sRGB steps: both drop slots 1–3 only (`Scenes.swift:497`, `:507`), none of which spreads. An absorbing ink with spread > 0 would need a slot.

**3. Weight sign.** `bodyForces` adds the linear `dot(density, weights)`, so `Σ wᵢ aᵢ` with mixed signs gives exactly the net force today's four slots give. No kernel branches on a slot's sign. Three places treat signs:
- `max(ink, 0)` in `inkThickness` and `presentFragment`: harmless, since D reads only rgb ≥ 0 there.
- The MacCormack clamp: it is sign-neutral.
- The balance gate `before > 1e-3 && after > 1e-3`: it skips a near-neutral or negative a total. Then a drifts from rgb by the MacCormack gain, up to 98% in a stir (section 1). Hence a takes the mean rgb scale.

Every library weight is positive today; a negative one comes only from the ink weight control.

**4. Precision.** Rounding to the nearest half has a relative error of at most 2⁻¹² = 2.4e-4, as for today's per-slot amounts.
- **Densest pool:** C5b's water readings put a fresh drop's peak at 1.7–1.8 and pooled ink at 3.2 after 600 s; `stir` runs 10 s, so 3.2 bounds it. With K ≤ −ln 0.02 = 3.91, A ≤ 12.5 per ink, and about 50 if four dark inks pooled in one texel. That is far below 65504.
- **Visible error:** ΔL = L·ΔA, at most 0.368 × 2.4e-4 × medium ≈ 9e-5 (worst at A = 1). At L ≈ 0.35, where the sRGB slope is 206 steps per unit, that is 0.02 sRGB steps. Where A > 5 the light is below 0.7% and the error is lower still.
- **Σwa:** at most 1.4 × 3.2 × 4 ≈ 18; the relative force error is 2.4e-4.
- **Pale tails:** the palest absorbing channel (K ≈ 0.2, straw's red) reaches subnormals (below 6.1e-5) at a ≈ 3e-4 instead of 6e-5. That is an absorbance under 6e-5, invisible.

**5. Milk in tea (scatter).** Scatter blends toward `Σ cᵢsᵢaᵢ / τ` by `1 − exp(−τ)`, so carrying it needs four more numbers, and milk's spread 4 and weight 0.4 must move with it. The simplest exact choice is C5b's slots for scattering inks only, in a scatter field: one r16Float slot while one scatter colour is live (Pearl white, honey's cream, milk), rgba16Float with C5b's allocator from the second. Milk keeps its own spread and weight per slot exactly as today; its weight is added in `bodyForces` from the scatter field.

**6. Pins.** A hybrid keeps everything:
- The slot path runs until the first pick of an absorbing colour no slot holds (C5b rule 1 still seats palette colours).
- Then one pass writes rgb = half(`Σ Kᵢ aᵢ`) and a = `Σ wᵢ aᵢ` from the absorbing slots, and moves the scattering slot into the scatter field unchanged.
- `drops`, `stir` and 5ae3ffde2bdff482 never pick a free colour, so they stay bit-identical.
- The conversion rounds A once: at most 0.02 sRGB steps (point 4), and 0 for the scatter slot.

**7. Cost** (bytes per dye texel per step, the section 2 convention; p95 from 3.61 plus about 0.45 ms for a 2 B field, scaled from the 1.8 ms an 8 B field costs).

| Case | Bytes | Water p95 | Ink in water p95 | Honey p95 |
|---|---|---|---|---|
| Today | 66 | 4.09 | 4.98 | 5.78 |
| D, no scattering ink live | 66 | 4.09 | 4.98 | 5.78 |
| D + one scatter slot (r16F) | 80 | about 4.5 | about 5.4 | about 6.2 |
| D + four scatter slots (rgba16F) | 122 | about 5.9 | about 6.8 | about 7.6 |

Milk in tea always has milk live: about 4.8 ms with one scatter slot, plus 16 B for its spread on that field.

**8. Separations.** The artwork keeps a colour table of every absorbing colour laid (CPU, as C3's table, up to 255). Each cell goes to the table colour whose K direction is nearest A's (largest cosine), with amount `A·K/|K|²`: the dominant colour per cell, as C4c's folded layer. The error has three parts:
- **One-colour cells:** exact up to half rounding, 0.02 sRGB steps.
- **Overlaps:** the mixture goes whole into one layer. For a 50/50 overlap of #3050AA and #E8B62A at a = 0.3 each, that layer redraws the cell as (134, 159, 212) instead of (150, 161, 132): up to 80 sRGB steps, only where colours overlap.
- **Colours whose K vectors are parallel:** they cannot be told apart and fall into one layer, though the picture is the same.

The full picture export itself is exact.

**9. Verdict**
- **Water:** D with B for scatter only. Unlimited absorbing colours at 66 B; p95 4.09 ms (about 4.5 with Pearl white live); pins kept by the hybrid; conversion ≤ 0.02 sRGB steps.
- **Honey:** D with B for scatter only. p95 5.78 ms unchanged until cream is live (about 6.2, 0.2 over the 6 ms budget), since honey never frees a slot under B.
- **Ink in water:** D with B for scatter only. The Water material; p95 4.98 ms (about 5.4 with Pearl white).
- **Milk in tea:** D with B for scatter only. Milk stays exact in its own slot (spread 4, weight 0.4); unlimited absorbing colours; about 4.8 ms.

**Step plan (C2-sized, reusing C5b)**
1. **D1, carried core.** Mode flag and conversion pass (hybrid trigger in `LiquidSlotAllocator.resolve`). Splat and DemoEmitter mapping. `bodyForces` weights. a tied to the mean rgb balance scale. D present and thickness by function constant. One r16Float scatter slot. Tests: pins, conversion ≤ 0.02 steps, buoyancy equal to slots, 20 colours.
2. **D2, scatter slots.** The scatter field grows to 4 slots under C5b's allocator (peaks, merge, fallback) with per-slot spread for milk. Tests for milk in tea and honey's cream.
3. **D3 (C5c, revised).** Undo (the conversion is its own step, "Carry Colour"), the `.penda` mode, colour table and scatter field, separations by quantisation (point 8), and the ink weight control acting on new ink only.
