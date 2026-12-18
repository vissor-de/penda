# Penda

Penda is a calm painting studio for the Mac where the materials behave like the real thing. Drop ink into water, pull honey across a page, comb marbling colours into patterns, or brush paint onto watercolour paper, rice paper, canvas and silk, and watch the physics carry it. You can paint with a mouse, a trackpad, an Apple Pencil, or your own hands in front of the camera. When you are done, export a print-ready image at any size, an SVG for pen plotters and CNC, or an STL relief for 3D printing.

## Download

Get the latest version from the [releases page](https://github.com/vissor-de/penda/releases/latest). Open the DMG and drag Penda to Applications. Penda checks for updates once a day, and you can check yourself with Penda, Check for Updates.

## First launch

Penda is signed but not notarised by Apple, so macOS stops it the first time you open it. To open it anyway:

1. Open Penda once. macOS says it cannot check the app. Click Done.
2. Open System Settings, then Privacy and Security.
3. Scroll down to the message about Penda and click Open Anyway.
4. Confirm with your password or Touch ID. Penda opens, and from then on it opens like any other app.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- A camera, only if you want to paint with your hands

## Painting with your hands

Hand control is experimental: it works, and it is still being tuned. Mouse, trackpad and Pencil are the steady way to paint.

Turn hands on with the hands chip in the studio, or in Settings, allow the camera, and hold a hand up to it. The camera picture is read on your Mac and never recorded or sent anywhere.

- **Point** with your index finger to move the marker over the canvas. Pointing alone never paints.
- **Pinch** your index finger and thumb to touch the canvas: a drop, a dab, a tap on a button.
- **Pinch and move** to paint a stroke, stir the liquid or drag a slider.
- **Tap** your middle finger and thumb to swap between your last two tools.
- **Hold** your middle finger and thumb to open the quick menu around your hand: undo, redo, four colours and your main tools. Move to an item and let go to pick it.
- **Two hands, two colours.** With both hands up, your right hand paints the main colour and your left hand a second one, set in the colour sheet. It is on by default; turn it off in Settings if both hands should paint the same colour.

## Build from source

You need Xcode 27 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
cd app
xcodegen generate
xcodebuild -project Penda.xcodeproj -scheme Penda -configuration Release -destination 'platform=macOS' -derivedDataPath build build
```

The app is written to `app/build/Build/Products/Release/Penda.app`. To make the DMG as it is released, run `scripts/make-dmg.sh`, which writes `dist/Penda-1.0.0.dmg`.

## Licence

Penda is free software under the [GNU General Public License v3.0](LICENSE). The Geist typeface is by Vercel, under the SIL Open Font License 1.1.

Copyright © 2026 Vissor UG (haftungsbeschränkt)

## Made by Vissor

Penda is made by [Vissor](https://vissor.de). Questions, ideas and bug reports are welcome at [hi@vissor.de](mailto:hi@vissor.de).
