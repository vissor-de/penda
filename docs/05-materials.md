# 05 Materials

A material is a complete physical setup: the medium (liquid or surface), how it moves, how it looks, and the inks that suit it. Every material is a data definition in the engine, so adding one never needs a rebuild of the engine.

## The material definition

| Field | Meaning |
|---|---|
| id, name | Identity |
| kind | liquid, surface, paint, marbling |
| mediumColour | Colour of the liquid or paper itself |
| backgroundGradient | Strength of the soft light gradient |
| viscosity, viscosityIterations | Thickness |
| velocityFade | How quickly motion dies |
| vorticity | Amount of small swirls |
| driftStrength | Gentle background motion |
| inkWeight | Default sink (positive) or rise (negative) |
| inkSpread | Diffusion |
| dyeFade | How long ink lasts in the liquid |
| dropSwirl | Swirl ring when a drop lands |
| stirForce, stirRadius | Finger strength and size |
| rippleStrength, rippleDamping | Surface ripples |
| lightAbsorption, edgeGlow, shadingStrength | Light |
| grainAmount | Photographic grain |
| surface (surfaces only) | Texture set, absorbency, drying rate, capillary strength |
| inks | 4 default ink slots |

## Liquids

### Water (v1)
- Clear, bright, fast. Ink billows into clouds, sinks in slow tendrils and mushroom plumes.
- Low viscosity, high vorticity, gentle drift, ink lasts about a minute.
- Default inks: blue-black, crimson, ochre, white (scatter).

### Honey (v1)
- Warm amber, thick, glossy. Ink folds into heavy ribbons and layers. Nothing billows.
- High viscosity, no vorticity, tiny ripples that die fast, ink stays.
- Default inks: brown-black, deep red, cream (scatter), gold.

### Ink in water (v1)
- A tinted medium with an ink chosen for it, seen from the side: the ink blooms, curls and spreads.
- Preset **Milk in tea** (built in 3.54): transparent amber tea as the medium, deeper towards the bottom; milk, white and scattering, is its only ink (every slot). Milk is slightly denser than tea, so it sinks slowly and billows into soft clouds. Moves as Water does.

### Marbling (v1)
- A thickened bath, floating paint in up to 4 colours, comb and stylus, then press paper and lift the print.
- Preset **Suminagashi** (built in 3.54): thin ink floating on plain water, so drops spread wider than on size. Palette: sumi black, indigo, iron red and clear (a surfactant drop that pushes the rings without colour). Small default drops; alternating ink and clear drops make fine concentric rings. Each drop lands 3 to 8 px off where it was placed, fixed per drop (3.55: the hand is never exact). The water breathes in four slow, uneven swirls of different sizes, centres and speeds (about 3 px per second at most, area-preserving, 3.55), so the rings wobble and drift apart unevenly. The stylus draws through them; the rake does nothing. Lifting onto paper comes with the print step.

### Oil on water (v1, research first)
- Coloured oil drops float, bead up, merge and split, never mix with the water. See 04-physics-engine.md.

## Surfaces

### Watercolour paper (v1)
- Rough cotton fibres, high absorbency. Soft blooms, dark dried edges, granulation in the fibre texture.

### Rice paper (v1)
- Thin, very absorbent, long directional fibres. Ink feathers outward quickly, like sumi ink.

### Canvas (v1)
- Woven texture, low absorbency. Thick paint sits on top of the weave: bristle ridges, dry brush catching the weave, wet blending with pigment mixing, the palette knife.
- Texture preset **Linen** (built in 3.54): primed linen, a finer weave (threads about 5 px apart since 3.55, canvas 6), more irregular threads (wider thickness spread, more slubs), a slightly warmer off-white ground. Paint, brushes, knife and wet blending behave as on canvas, except that thin paint's catch is wider and more of it follows the brush's streaks than the threads (3.55), so the dry brush never breaks into a dot screen.

### Silk (v1)
- Dye runs along the threads, strong directional spread, bright saturated colour.
- Resist lines (gutta) drawn with the resist tool stop the dye, like real silk painting.

## Ink types

| Type | Behaviour |
|---|---|
| India ink | Dense, dark, absorb, sinks |
| Watercolour | Transparent, absorb, spreads on paper, granulates |
| Gouache | Opaque, scatter, sits on top |
| Alcohol ink | Very vivid, spreads fast with hard edges on surfaces |
| Metallic gold | Scatter with a sheen that responds to the light direction |

Each ink slot = ink type + colour. The palette editor lets you pick both.

From 4.5 the slot holds a pigment from the material's library below instead: an ink type and colour the engine supports on that material. The table above is the design's general list; on each material only its library's pigments are offered.

## Pigment libraries and palettes (4.5)

`PigmentLibrary` (engine, `Palettes.swift`) gives each material the pigments its engine supports and a few built-in palettes. A palette fills the material's slots: four, or six on the marbling bath (its dock has six paints). The default palette comes first in each list. It holds the material's bundled inks exactly, so choosing it changes nothing and every pinned hash stays. Custom palettes are saved per material (07, Palette editor).

Rules come from the engine. Liquids seen from the side: slots 1 to 3 absorb (or repeat slot 4's ink), and slot 4 scatters (the opaque ink). Paper and silk: scatter only in slot 4. Oil, marbling, suminagashi and paint take any of their pigments in any slot. A swatch shows the pigment at full strength: on paper its masstone (the deepest it lays), elsewhere its colour; a clear drop shows the water.

| Material | Pigments (default first) | Built-in palettes |
|---|---|---|
| Water (and Ink in water) | Penda blue, Penda pink, Amber, Pearl white; India ink (heavy), Cyan, Violet, Orange, Emerald, Crimson, Graphite, Slate, Mist (light), Umber, Rust, Straw, Milk | Penda, Lagoon, Mono, Earth |
| Honey | Deep chocolate, Deep red, Warm gold, Cream; Plum, Raspberry, Caramel, Olive, Milk | Honeycomb, Orchard |
| Milk in tea | Milk; Cream (opaque, light), Cinnamon, Honey, Cocoa, Matcha | Milk, Chai |
| Oil on water | Amber, Teal, Rose, Violet; Emerald, Cobalt, Gold, Crimson | Lamp oil, Jewel |
| Watercolour paper | Ultramarine, Alizarin crimson, Raw sienna, Chinese white; Burnt sienna, Cerulean (both granulate), Phthalo blue, Sap green, Quinacridone rose, Cadmium yellow, Payne's grey, Titanium white (opaque) | Classic, Landscape, Botanical |
| Rice paper | Sumi black, Indigo, Vermilion, Shell white; Light sumi, Burnt umber, Gamboge, Malachite (granulates) | Sumi, Gongbi |
| Silk | Crimson, Cobalt blue, Golden yellow, White; Turquoise, Magenta, Emerald, Violet, Black (all stain) | Silk, Peacock |
| Canvas, Linen | Titanium white, Ultramarine, Cadmium red, Yellow ochre; Burnt umber, Cadmium yellow, Viridian, Ivory black, Cerulean, Alizarin | Studio, Earth, Seascape |
| Marbling bath | Indigo, Turkey red, Ochre, Chalk white, Lamp black, Olive; Ultramarine, Turquoise, Rose, Saffron, Clear | Traditional, Ebru |
| Suminagashi | Sumi, Indigo, Iron red, Clear; Light sumi, Safflower, Pale indigo | Sumi, Ai |

Paper pigments carry their granulation and staining (the line under the picker says "Granulates, Stains", "Half lifts" or "Lifts"); liquid inks their weight ("Heavy, sinks fast", "Light, lingers"); oil colours float as lenses; marbling paints float and spread, and Clear opens rings. The engine colours a slot's paint when it draws it, so a new ink in a slot would recolour what is already painted. That is why a slot with paint on the canvas keeps its ink (07).

## Physics presets (4.6)

Six per material, from the boards, as positions of the panel's sliders over the bundled values (`PhysicsCatalog.panel(for:)`; parameters and ranges in docs/04):

- Water: Still pond, Gentle stream, Ink bloom, Deep and slow, Stormy, Rainy window.
- Honey: Warm honey, Cold honey, Syrup, Molasses, Caramel fold, Golden pour.
- Milk in tea: Morning cup, Strong brew, Slow cloud, Cream swirl, Iced tea, Spiced chai.
- Oil on water: Puddle, Lava lamp, Tiny beads, Big drops, Rainbow slick, Salad bowl.
- Marbling: Turkish ebru, Italian stone, Chevron, Gel bath, Feathered, Loose float.
- Suminagashi: Still pond, Breath ripples, Concentric, Drifting, Two inks, River.
- Watercolour paper: Wet on wet, Damp wash, Dry brush, Fast drying, Granulating, Bleeding edges.
- Rice paper: Thirsty, Feathered, Sumi wash, Soft bleed, Crisp, Raw xuan.
- Silk: Fine habotai, Heavy crepe, Salt bloom, Wet silk, Steamed set, Watercolour silk.
- Canvas: Fresh paint, Impasto, Thin glaze, Dry scrape, Wet blend, Primed smooth.
- Linen: Raw linen, Primed, Coarse weave, Soft wash, Dyed cloth, Old sail.

Every material panel board shows six, while the All presets board shows fewer chips for some (milk in tea, oil, rice paper and canvas 5; linen 4; marbling 5 with no Chevron; suminagashi 4); the six of each material's own board are used everywhere. Linen, milk in tea and suminagashi stay materials (presets of a parent's material in 3.54, each with its own medium, paint or bath), not physics presets.

