# 17. Showcase artworks for penda.pro

Goal: a set of artworks so good that people want the app the moment they see them. Every image comes out of the real Penda engine. Nothing is painted over, retouched or generated. The only edits allowed are cropping and resizing.

The hero image with a person painting by hand is rendered separately by Visar in Google Flow. This plan covers everything else.

## 1. Rules for every piece

- **One idea per piece.** Each artwork shows one thing a material does better than anything else: a bloom, a ring, a fold, a granulation.
- **Curated palettes, never primaries.** 3 to 5 colours per piece, chosen as a set (see section 3). No pure RGB red, blue or yellow.
- **Composition first.** Every scene is scripted to a sketch: where the focal point sits, where the empty space is, where text will go on the site. Hero and page-header pieces keep one calm third free of paint.
- **The best moment, not the last frame.** Liquids are rendered as a time sweep, and we pick the frame where the motion looks most alive.
- **The best variation.** Every scene runs with 6 seeds (small random differences in drop position, timing and flow). We pick the best.
- **Full resolution.** Final renders at 7680 × 4320 (8K, 16:9). Crops for the site and social come from that master, never from an upscale.
- **Honest.** Every final file keeps its scene `.json` beside it, so any image can be rendered again exactly.

## 2. Process

```mermaid
flowchart LR
  A[Scene sketch] --> B[Scripted scene .json]
  B --> C[Contact sheet: 6 seeds x 8 moments, low res]
  C --> D[Pick seed and moment]
  D --> E[Master render 7680x4320]
  E --> F[Crops: 16:9, 4:5, 1:1, detail]
  F --> G[Review against the checklist]
```

1. **Sketch.** Each piece below has a written recipe: material, palette, tools, order, timing, focal point and empty space.
2. **Script.** Claude Code turns the recipe into a `penda-preview` scene, placing every drop, stroke and comb pass exactly with coordinates and times. No randomness except the seed.
3. **Contact sheet.** One low-resolution sheet per piece: 6 seeds across, 8 moments down. Claude reviews it, picks one seed and one moment, and explains why.
4. **Master.** That seed and moment rendered at 8K, at High quality.
5. **Crops.**
   - 16:9 for page headers
   - 4:5 for material cards
   - 1:1 for social
   - one detail crop at 100% pixels, to show texture (granulation, marbling edges, oil lenses)
6. **Review** against the checklist in section 5. Anything that fails is re-scripted, never retouched.

## 3. Palettes

| Name | Colours | Mood |
|---|---|---|
| Indigo and ember | #1D2B64, #C2412D, #E8A33D, #F3EDE2 | deep, warm, classic ink |
| Harbour | #12355B, #3D8F86, #C9D6DF, #E07A5F | cool, calm, one warm accent |
| Saffron ebru | #23395B, #B5452B, #E3A72F, #F1E9DA, #2F6F6A | Turkish marbling tradition |
| Rose and slate | #3A3F58, #B5536C, #E7B7A4, #F4EEE8 | soft, modern |
| Honey | #7A3B12, #C77B30, #F0C26B, #2A1A10 | amber, heavy, rich |
| Sumi | #14171F plus clear water | black ink only, pure |
| Meadow | #2E5E4E, #8FB996, #E9C46A, #F4F1EA | fresh, light, paper |

## 4. The pieces

| # | Title | Material | Recipe | Used on |
|---|---|---|---|---|
| 1 | Indigo bloom | Water | 3 droppers of #1D2B64 at the upper right, one #C2412D drop between them 2 s later, one ochre thread last. Ink sinks and curls into plumes; the left 40% stays clear water. Sweep from 4 to 14 s. | Home header |
| 2 | Milk tide | Milk in tea | Two cream pours from the top edge, one slow spiral stir. Capture when the cream folds into a double spiral. | Materials: liquids |
| 3 | Constellation | Oil on water | 28 drops in Harbour colours, clustered in three groups, then one slow drag through the middle so the drops merge into lens shapes. | Materials: oil |
| 4 | Amber fold | Honey | Honey palette, 6 drops in an arc, one slow S drag. Capture while the folds are still crisp. | Materials: honey |
| 5 | Ebru stone | Marbling | Saffron ebru, about 160 drops on a planned grid with jitter, finishing with large cream drops that push everything into rings. Edge to edge, no empty tray. | Materials: marbling, Home |
| 6 | Nonpareil | Marbling | Ebru stone, then gel-git at 40 px rows, then the fine comb. A full-bleed fine pattern. | Materials: marbling |
| 7 | Peacock | Marbling | Nonpareil, then a bouquet stylus pass of loops along 3 rows. | Home gallery |
| 8 | Breath | Suminagashi | 24 alternating rings of Sumi ink and clear water, 12 s of the bath's drift, then one fan-like stylus curve. Capture when the rings bend into a wave. | Materials: suminagashi |
| 9 | Horizon | Watercolour paper | Meadow and Harbour: a graded sky in 6 wet strokes, a thirsty-brush cloud lift, wet-in-wet ochre at the horizon, and a hill glaze when dry. | Materials: paper, Home |
| 10 | Glaze study | Watercolour paper | Rose and slate: 5 overlapping transparent rectangles, each glazed when the last is dry. Shows transparency and granulation. | Materials: paper |
| 11 | Brush and ink | Rice paper | Sumi: 7 confident abstract brush strokes (no letters), fast and slow, wet and dry brush, with halos. | Materials: rice paper |
| 12 | Knife | Canvas | Indigo and ember: palette knife passes building thick, layered colour. | Materials: canvas |

## 5. Review checklist

A piece only ships if every answer is yes:

- [ ] Would a painter stop scrolling for it?
- [ ] One clear focal point, and calm space where the site needs it.
- [ ] Palette is the planned one; no muddy greys where colours meet.
- [ ] No artefacts: no bubbly ends, no hairy fringes, no grid patterns, no hard caps. These are the known After launch issues, so scenes avoid them.
- [ ] Sharp at 100% in the detail crop.
- [ ] Its scene `.json` renders it again identically.

## 6. App screenshots

Real Studio screenshots made with `penda-ui-snapshot`, using the masters as canvases. They show the current UI only: window buttons in the bar, one colour swatch, the colour sheet, hands on.

1. Studio with Indigo bloom, hands chip on.
2. Studio with Horizon and the Colour sheet, Field tab.
3. Studio with Ebru stone and the Pigments tab.
4. Gallery full of the 12 pieces.
5. Export sheet over Nonpareil.

## 7. Motion loops (if time allows)

`penda-preview` frame sequences encoded to short silent MP4 loops of 6 to 8 s, 1920 px wide, H.264: Indigo bloom, Constellation drag, Breath. These are real engine motion for the site, rendered offline at full quality.

## 8. Order of work

1. Pieces 1, 5 and 9 first (Home), then 6, 3 and 8, then the rest.
2. App screenshots after the masters exist.
3. Motion loops last.
