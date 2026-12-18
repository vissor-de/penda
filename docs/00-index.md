# Penda

Penda is a professional native Mac app (iPad second) for creating art with real liquids, inks and surfaces, using the mouse, the trackpad, Apple Pencil or your bare hands in front of the camera. It is calm to use and uncompromising in quality: every artwork can be kept digital, printed at gallery size, or sent to a machine.

Penda means feather in Albanian. Domain: penda.pro.

## The idea in one paragraph

You open a new canvas, choose a material (water, honey, ink in water, marbling, oil on water, watercolour paper, rice paper, canvas or silk) and start creating. Ink sinks, swirls, mixes like real pigment, soaks into paper and dries. Hovering does nothing, touching acts, exactly like real life. It is calm, precise and beautiful, a place to relax into the act of making something, and every piece can be saved and exported at print quality, as vectors for plotters and CNC, or as a relief for 3D printing.

## Documents

| File | What it covers |
|---|---|
| 01-product.md | Vision, principles, audience, positioning, what Penda is not |
| 02-features.md | The full feature catalogue with priorities (v1, Next, After v1) |
| 03-canvas-and-workflow.md | Canvases, workspace, full screen, the life of an artwork |
| 04-physics-engine.md | Simulation and rendering architecture in Metal |
| 05-materials.md | Every liquid, ink and surface in v1, how each behaves |
| 06-tools-and-input.md | Tools, the touch model, mouse, trackpad, Pencil, hands |
| 07-screens.md | Every screen and state the design phase needs to cover |
| 08-brand-checklist.md | Brand deliverables needed before and during app design |
| 09-architecture.md | Swift project structure, data model, file format, export |
| 10-apple-intelligence.md | Where on-device Apple Intelligence adds real value |
| 11-roadmap.md | Phases, milestones and build order |
| 12-decisions.md | Decisions made so far and what the prototype taught us |
| 13-output-and-fabrication.md | Print, SVG and STL relief output: the standard an artwork must meet outside the app |
| 14-progress.md | Where the build stands, working rules, polish list and next steps |

## Folder layout

```
~/Desktop/Penda
  docs/                 this document set
  prototype-web/        the browser fluid prototype, kept as a reference for shaders and tuning values
  app/                  the native Penda app (created in the build phase)
```

## The bar

Penda is built to the standard of an app Apple would ship: native, fast, precise, complete in every state, and beautiful without decoration. Nothing in it may feel like a demo.

## Status

Brand and design done. The engine is being built (Phase 3); see 14-progress.md.
