# 11 Roadmap

```mermaid
flowchart LR
  P0[0 Planning] --> P1[1 Brand foundation]
  P1 --> P2[2 App design]
  P2 --> P3[3 Engine in Metal]
  P3 --> P4[4 Studio shell]
  P4 --> P5[5 Hands]
  P5 --> P6[6 v1 polish and launch]
  P6 --> P7[7 Next]
```

Phase 3 (engine) can start while phase 2 (design) is still in progress, since the engine has no UI.

## Phase 0: Planning (done)
- This document set.

## Phase 1: Brand foundation (Visar)
- Feather symbol, wordmark, app icon, global tokens, icon direction. See 08-brand-checklist.md.

## Phase 2: App design (Visar)
- All v1 screens and states in 07-screens.md, built on the brand tokens.
- Design handed to the build through git, read by Claude Code from the repo.

## Phase 3: Engine in Metal
Small, separate build steps, each ending with a runnable app:
1. Xcode project with XcodeGen, empty window, Metal view at 120 Hz, GPU timer.
2. Fluid core: velocity, pressure, vorticity, ink advection (port of prototype-web).
3. Mouse contacts with the touch model: hover does nothing, dropper and finger.
4. Ink slots and rendering: absorption, scatter, mixing.
5. Buoyancy, drop swirl, MacCormack ink.
6. Viscosity and the material system loaded from JSON. Water and Honey.
7. Ripples, refraction, self-shadowing, edge glow, grain.
8. Brush tool with its five types.
9. Surfaces: shallow water layer, absorption, drying, edge darkening, granulation. Watercolour paper, rice paper, canvas (thick paint, wet blending), silk with resist line.
10. Palette knife (canvas).
11. Remaining liquids: oil on water, marbling (with the suminagashi preset).
12. Ink pen with pressure flex, pencil, blotting paper.
13. Presets: linen (canvas), milk in tea (ink in water).
14. Quality tiers and automatic budget; snapshots for undo and redo.

## Phase 4: Studio shell (built to the design)
1. Design tokens and components from the design.
2. Gallery and the .penda file format, autosave.
3. New canvas with sizes and material picker.
4. Workspace: zoom, pan, floating bars.
5. Full screen create.
6. Palette editor and saved palettes.
7. Export: print (high-resolution PNG, TIFF, PDF, with profiles, soft proof and bleed), SVG for plotters and CNC, STL relief from the paint height.
8. Settings.
9. First-time guide.
10. Menu bar with shortcuts, About window, problem states (camera, hand not seen, quality lowered).

## Phase 5: Hands
1. Camera and Vision hand pose, hand indicators.
2. Tool hand and free hand, pinch and pointing gestures with hysteresis.
3. Soft hand presence on the canvas.
4. Latency tuning and filters, left-handed mode.
5. Hands version of the first-time guide.

## Phase 6: v1 polish and launch
- Performance pass across Mac models, full accessibility (VoiceOver, keyboard, reduced motion), localisation readiness, crash reporting, onboarding polish.
- Every state of every screen reviewed against the design. Nothing ships unfinished.
- Distribution decision (App Store or direct), pricing decision, penda.pro landing page.

## Phase 7: Next
Everything in 05-materials, 06-tools and 13-output ships in v1. What comes after v1:
- Timeline and replay, sound, ambient mode, daily prompt.
- Apple Intelligence: mood to scene, titles.
- iPad with Apple Pencil, web share links, HDR.

## Working method
- Each build step is one small Claude Code prompt on Opus 5.5, ending with a build and run.
- Each remaining material or tool gets a budget of 3 steps (build, then at most 2 fix steps judged by eye on the previews), then it is closed; leftovers go to the polish list in 14-progress.md.
- After each step: Visar tests, Claude reads logs or reports, then the next step.
- Physics and feel are measured where possible (frame times, latency, gesture accuracy), not judged by guesswork.
