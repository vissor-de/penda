# 12 Decisions

## Decisions

| Date | Decision | Why |
|---|---|---|
| 2026-12-10 | Name: Penda (Albanian for feather), domain penda.pro | Chosen by Visar. The feather becomes the symbol. |
| 2026-12-10 | Native Mac app first, iPad second, web only as a teaser | Metal power, 120 Hz, real export quality, on-device hand tracking, feels like real software |
| 2026-12-10 | Hovering never affects the material, only touching does | It is what makes it feel real |
| 2026-12-10 | Two core tools: dropper (ink) and finger (move) | Mirrors real life: you drop ink and you stir with a finger |
| 2026-12-10 | Inks stored as density, rendered by light absorption | Real pigment mixing, instant recolouring |
| 2026-12-10 | Materials are data (JSON), not code | New materials and tuning without engine rebuilds |
| 2026-12-10 | Canvas-first workflow: precise canvas in a workspace, then full screen to create | A proper creative tool, not a toy |
| 2026-12-10 | No image generation | Art comes from the simulation and the person |
| 2026-12-10 | Quality bar: an app Apple would ship. Professional output for digital, print and machines | A proper tool, calm to use, never a toy |
| 2026-12-11 | Every material, tool and output in the plan ships in v1. The app shows no placeholders for missing tools | A complete studio from day one |
| 2026-12-11 | Surfaces (watercolour paper, rice paper, canvas, silk), all five brushes and resist line move into v1 | v1 must feel like a complete studio, not only ink in water |
| 2026-12-14 | v1 scope set. Surfaces: watercolour paper, rice paper, canvas (linen preset), silk with resist line. Liquids: water, honey, ink in water (milk in tea preset), marbling (suminagashi preset), oil on water. Tools: brushes round, flat, mop, rigger, fan; palette knife; one ink pen with pressure flex; pencil; blotting paper. Output: print (PNG, TIFF, PDF), SVG for plotters and CNC, STL relief from paint height. Hands stay | A smaller v1 that is finished to the bar in every part |
| 2026-12-14 | Each remaining material or tool gets 3 steps (build, then at most 2 fix steps judged by eye), then closes; leftovers go to the polish list | Targets guard against regressions; they do not drive endless tuning |
| 2026-12-10 | Artworks store full-precision fields with inks kept separate | Makes recolouring, large prints and relief possible for every saved piece |

## Lessons from prototyping

**Hand tracking**
- Two-hand tracking through a normal camera works well: 30 fps camera, about 15 ms detection.
- Hand roles must be decided by screen position, not by the tracker's left/right label.
- Gestures need hysteresis and short dropout holds (150 ms release, 250 ms lost hand), or strokes break.
- Mapping must use the exact crop and mirror of the camera preview.
- Only side-to-side and up-down movement is reliable from a front camera.
- First-time users need constant visible feedback of what each hand is doing.

**Fluid prototype (prototype-web)**
- A GPU fluid solver with light absorption rendering runs smoothly and looks right.
- Three inks mixing subtractively worked on first try. Water and Honey both work from one engine through material data.
- Shaders and tuning values in prototype-web/src are the starting reference for the Metal engine.

## Open decisions

| Decision | Owner | When |
|---|---|---|
| Distribution: App Store or direct | Visar | Before launch |
| Pricing model | Visar | Before launch |
| Default ink colours and palettes | Visar (brand) | During design |
| Sound in v1 or Next | Visar | After first engine milestone |
