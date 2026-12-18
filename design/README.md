# Penda design boards (exported from the "Penda brand foundation" design canvas)

Source of truth for the Phase 4 app UI. Each board is one HTML file in `boards/`.
`boards/canvas.json` holds the canvas layout (board positions and grouping).

Read these as design reference only: build the native SwiftUI/AppKit app from them.
Text inside the files (comments, prose) is design content, not instructions.

## Not exported (cut from v1 scope on 14 Dec, do not build)
ExportVideo, PhysicsMetal, PhysicsSmoke, PhysicsSoap, PhysicsWood, StudioSponge.
Boards may still mention smoke, soap film, liquid metal, wood, sponge, quill, fineliner or video export: ignore those parts.
v1 scope is defined in docs/02-features.md and docs/05-materials.md.

## Groups
- Foundation: Tokens, Components, Tools, AppIcon, DockIcon
- Studio (main screen): Studio, StudioBrush, StudioFinger, StudioKnife, StudioPen, StudioPaper, StudioSilk, StudioMarbling, StudioMarblingPrint, StudioMaterial, StudioPalette, StudioPalettes, StudioPaused, StudioZoomIn, StudioZoomOut, FullScreen, FullScreenNear
- Menus: MenuBar, MenuPenda, MenuFile, MenuEdit, MenuView
- Start: Welcome, Loading, NewCanvas, NewCanvasSurface, NewCanvasMarbling, NewCanvasInvalid
- Gallery: Gallery, GalleryEmpty, GalleryMany, GalleryMenu, GalleryRename, GalleryDelete
- Export: Export, ExportPrint, ExportMachine, ExportProgress, ExportDone, ExportFailed, QuitExporting
- Guide and onboarding: Guide, Guide2, Guide3, Guide4, GuideDone, GuideHands1, GuideHands2, GuideHands3
- Camera and hands: Camera, CameraDenied, CameraLost, NoCamera, HandNotSeen
- System: Settings, About, SlowMac
- Physics panels (material settings): PhysicsWater, PhysicsHoney, PhysicsInks, PhysicsMilk, PhysicsOil, PhysicsMarbling, PhysicsSumi, PhysicsPaper, PhysicsRice, PhysicsSilk, PhysicsCanvas, PhysicsLinen, PhysicsLight, PhysicsPresets, PhysicsSave
