# 18 · UI audit (step UP1)

A consistency and polish pass over every SwiftUI and AppKit view: PendaUI (Design, Studio, Start),
PendaStudio's specs and the app's views (`StudioView`, `CanvasView`, `PendaApp`, `PendaCommands`).
The engine and the snapshot tool (`penda-ui-snapshot`, a developer tool that only renders boards)
are out of scope. Each view was checked against rules a to n of UP1, by reading it and by sweeping
the sources for each rule's patterns (colour and number literals, `.shadow`, `systemName`,
`textCase`/`tracking`, `Divider`, animation curves, `minWidth`, em dashes).

Behaviour is unchanged: every action, shortcut, hand target and pin stays. Only visuals and layout
moved.

## Findings per rule

| Rule | Findings |
|---|---|
| a. Tokens only | 10 |
| b. Lifted dark surfaces | 12 |
| c. No drop shadows | 1 |
| d. Nested radius | 10 |
| e. Text keeps the card's padding | 2 |
| f. Same outer margin | 0 |
| g. Filled items never touch | 2 |
| h. No divider under the last row | 0 |
| i. Sentence case, no wide tracking | 0 |
| j. One icon family | 1 |
| k. One family of control states | 4 |
| l. Minimum window and sheet sizes | 2 |
| m. Spring motion, Reduce Motion | 6 |
| n. No em dashes | 0 |
| **Total** | **50** |

## Findings

| View | Rule | Problem | Fix |
|---|---|---|---|
| WindowButtons | a | The traffic-light colours were hex literals turned into `Color(red:green:blue:)` in the view. | `T.Window.close`, `.minimise`, `.zoom` colour tokens. |
| StudioState (StudioLayout) | a | The default ink was the hex literal `0x3050AA`. | `T.CanvasBase.defaultInk`. |
| ColourViews, canvas base list | a | The canvas base presets were hex literals in the view. | `T.CanvasBase.presets`, in the token file. |
| NewCanvasForm (StartViews) | a | The default canvas base was the hex literal `0xF7F5F0`. | `T.CanvasBase.paperWhite`. |
| HandQuickMenuView | a | Ring radius, item, icon and swatch sizes, the picked scale and the badge timings were local numbers. | `T.QuickMenu` tokens. |
| HandBadgeView | a | The icon gap of 8 and the side padding of 14 were literals. | `T.QuickMenu.badgeGap`, `.badgePadding`. |
| HandQuickMenuView | a | A disabled item used a literal 0.4 opacity. | `T.State.disabledOpacity`. |
| HandMarker (HandsViews) | a | The glow's radii and opacities were literals. | `T.Hands.glowWidth`, `.glowBlur`, `.glowOpacity`. |
| SecondarySwatchButton (ColourViews) | a | The ring gap of 2 and the overhang of 2 were literals. | `T.Layout.secondaryGap`, `.secondaryOverhang`. |
| PendaApp | a | The default window size of 1920 × 1080 was a literal. | `T.Layout.defaultWindow`. |
| RootView, Loading, Welcome, New canvas, Gallery | b | The window background was Base `#050506`, near-black. | `T.Surface.window` `#1C1D21`. |
| StudioLayout | b | The canvas surround was `#050506`, black around the canvas. | `T.Surface.window`. The canvas base itself is exempt and unchanged. |
| Bars, dock, chips, navigator | b | The bars used Raised `#191A1E`, while panels were darker than bars. | `T.Surface.panel` `#25262B`. |
| Tool, All tools, Colour, Physics, Material panels | b | The panel fill ran from `#151619` to `#0E0F11`: near-black at the bottom, and below the bars. | `T.Surface.panel`, solid. |
| Confirm, Physics save, Export, Export status, Settings, About, Camera, All presets | b | Sheets used the same fill as panels, so a sheet did not stand off a panel. | `T.Surface.sheet` `#2D2F35`, one step up. |
| PopoverMenu, GalleryMenuSheet | b | Menus used the panel fill, or `#24252A`, close to the panels. | `T.Surface.hud` `#36383E`, one step up. |
| Glass (full-screen bars, pills, guide, notice, quick menu, badge) | b | The HUD glass was `#16171B` at 52 %: black-on-black over a dark canvas. | `T.Surface.hud` at the glass opacity. |
| HandMarker | b | The marker fill was `#16171B`. | `T.Surface.hud`. |
| Wells in the tool panel, Physics, Settings, form fields, Export, rename field, New canvas | b | Inactive fills used Base `#050506`: black wells inside dark panels. | `T.Surface.field`, a translucent white lift that reads on any surface. |
| Selected and secondary fills | b | Control `#26282E` and Surface `#111215` would vanish on the lifted surfaces. | `T.Surface.selected` and `T.Surface.field`, translucent lifts. |
| Scrim (dialogs, Settings, About) | b | The scrim was `#050506`. | `T.Surface.scrim`, the window grey. |
| New canvas size tiles | b | Tiles used the near-black panel gradient. | `T.Surface.panel`. |
| PendaRenderer (on-screen view) | b | The Metal view cleared its 48 pt canvas margin to #050506, a black band between the window surround and the canvas. | The on-screen clear is T.Surface.window; offscreen and pinned renders keep #050506. |
| HandMarker | c | The focus glow used two `.shadow`s. | A ring stroke in the hand's colour, blurred (`T.Hands.glow*`). No shadow is left anywhere. |
| Hand focus outline | c | The outline was drawn inside the control's clip, so on sliders it was cut and missed the border. | Hand targets attach to the finished control; bordered controls draw the outline on their own border (.onBorder). |
| PopoverMenu, GalleryMenuSheet | d | A radius of 28 around rows of 18, 14 in. | The container takes the row's radius plus the inset: `T.Radius.menu` 32. |
| ToolPanelView | d | A radius of 56 around controls of 30, 42 in. | `T.Radius.toolPanel` 72. |
| AllToolsSheet | d | A radius of 56 around tiles of 38, 50 in. | `T.Radius.allTools` 88. |
| ColourSheet | d | A radius of 56; its inner boxes were 56 − 40 = 16, ignoring the 2 px stroke, beside cards of 30. | `T.Radius.colour` 72. The inner boxes use Control 30 = 72 − 42. |
| PhysicsPanel | d | A radius of 56 around controls of 30, 46 in. | `T.Radius.physics` 76. |
| MaterialPickerView | d | A radius of 56 around rows of 38, 26 in. | `T.Radius.material` 64. |
| Confirm, Physics save, Export status, Camera dialogs | d | A radius of 56 around buttons of 30, 64 in: the inset exceeded the radius. | `T.Radius.dialog` 94. |
| ExportSheet, SettingsDialog, AllPresetsSheet | d | A radius of 56 around controls of 30, 56 in. | `T.Radius.sheet` 86. |
| Navigator | d | The picture's radius of 32 sat inside a 44 chip, 14 in. | `T.Status.navigatorRadius` = 44 − 14 = 30. |
| MaterialPickerView rows | d | The picture's radius of 22 sat in a 38 row, 12 in. | `T.Picker.pictureRadius` = 38 − 12 = 26. |
| PresetCard (Physics) | e | The name and line had 26 at the sides but 22 at the top and bottom. | 22 on every side. |
| AllToolsSheet tile | e | The icon and name had 28 at the sides but 24 at the top and bottom. | 24 on every side. |
| PopoverMenu | g | Rows had no gap, so a hovered row and a hand-focused row touched. | `T.Menu.rowSpacing` 4 between rows. |
| GalleryMenuSheet | g | The same: rows touched. | `T.Menu.rowSpacing`. |
| Pattern glyphs (Marbling comb tiles) | j | The bouquet, chevron and free strokes were 3 while nonpareil was 2.4, mixed in one tile set. | All 2.4, as the brush-type glyphs. The 45 interface icons are Tabler at 24 / 1.75, with no SF Symbols. |
| Every button | k | No mouse hover state. | `PendaButtonStyle`: hover adds a `T.State.hover` fill in the control's shape, with no scale. |
| Every button | k | No pressed state for the mouse; the plain style only dims the label. | Pressed is a `T.State.pressed` fill. |
| IconButton (undo, redo) | k | A disabled button looked the same as an enabled one. | The style dims disabled controls to `T.State.disabledOpacity`. |
| Form controls, Physics buttons, Colour save, quick menu | k | Disabled opacity was 0.35 in some places and 0.4 in others. | One `T.State.disabledOpacity`, applied by the style. Hands keep their HC1/HC2 hover scale. |
| Studio window | l | The minimum covered the bars, dock and panels but not the sheets. | Every sheet (Export, Export status, Settings tabs, About, Confirm, Physics save, Camera) is measured. The minimum is the largest, plus margins (`StudioMetrics.minimumWindowSize`): 1148 × 906 pt, up from 1098 × 906, set by the 1100 pt Export sheet. |
| NewCanvasView | l | It scaled to the window's width only, so at the minimum height the block could clip. | It scales to fit both width and height between the bars. |
| All panels, sheets, HUD and notices | m | `Motion.panel` was a 0.25 s ease-out, not a spring. | `T.Motion.panel` is a spring (`response` 0.32, `dampingFraction` 0.88). |
| HandTarget | m | The hover motion was a 0.12 s ease-out. | `T.Motion.quick` spring. |
| HandTargetRegistry | m | The focus motion was a spring with literal numbers. | `T.Motion.focus`. |
| HandQuickMenuView | m | It opened with a literal `.spring(duration: 0.15)`. | `T.Motion.quick`. |
| HandBadgeView | m | It came in and out with `easeOut` and `easeIn` curves. | `T.Motion.quick` in, `T.Motion.panel` out. |
| HandPointers | m | A lost pointer faded with `easeOut(0.12)`. | `T.Motion.quick`. |

Reduce Motion: RootView already drops every animation when Reduce Motion is on, in Settings or in
macOS. Because all motion now goes through the tokens inside that root, every spring respects it.

## Rules with no findings

- **f.** The bars, dock, chips, navigator and status pills all sit `T.Layout.windowMargin` from
  every edge. The HUDs (notice, guide, hands target) are centred, and All presets keeps one inset
  on each side.
- **h.** Separators only fall between menu groups, never after the last row. The Gallery's item
  menu is a native menu. No bordered list or card draws a divider.
- **i.** No `textCase`, `uppercased()` or positive tracking on labels. The type tokens only tighten
  tracking. The one `uppercased()` is the key glyph in menu shortcuts.
- **n.** No em dash in any UI string, in PendaUI, PendaStudio or the app.

## Surface ladder (rule b)

| Token | Hex | Used for |
|---|---|---|
| `Surface.window` | `#1C1D21` | Window background, canvas surround |
| `Surface.panel` | `#25262B` | Bars, dock, chips, panels, tiles |
| `Surface.sheet` | `#2D2F35` | Dialogs and sheets |
| `Surface.hud` | `#36383E` | Menus, popovers, HUD glass, hand markers |
| `Surface.field` | white 5 % | Inactive wells and fields, on any surface |
| `Surface.selected` | white 12 % | Selected and secondary fills, on any surface |

The board's Neutral tokens are unchanged (TokenBoardTests pins them) and keep their roles as text
and icon colours.

## Guard

`ViewLiteralTests` fails if any view file outside `PendaTokens.swift` contains
`Color(red:green:blue:)`, `NSColor(red:…)` or a six-digit hex literal.
