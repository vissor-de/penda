# Hand sessions (steps HR1, HR2)

A hand session is a recording of what the hand pipeline saw and decided: every camera frame's
joints, the pinch, the mode, the focused and pressed controls, the pointer's events, and the
interface's layout. It holds no images. A session can be read with a script and fed back
through the real `HandPipeline` in a test, so a miss found by hand becomes a test case.

## Recording happens by itself

There are no controls and nothing shows on screen; hand tracking behaves exactly the same.

- Recording is on only if `~/Desktop/Penda/debug/sessions/` exists when Penda launches. Penda
  checks the real home folder (not its sandbox container). Delete or rename the folder to stop
  recording; create it again and relaunch to start.
- A session starts when hand tracking starts (hands on) and ends when hands go off, the camera
  is lost, the studio closes, or Penda quits (the file is finished in
  `applicationWillTerminate`).
- A session under 2 seconds (first frame to last) is deleted.
- After each session the folder keeps the newest 20 `hands-*.jsonl` files; older ones are
  deleted. No other file in the folder is touched.
- Files are named `hands-YYYY-MM-DD-HHmmss.jsonl`. `debug/sessions/*.jsonl` is in `.gitignore`.

### Sandbox access

Penda is sandboxed. The folder is reached without any dialog through the entitlement
`com.apple.security.temporary-exception.files.home-relative-path.read-write` with the single
value `/Desktop/Penda/debug/sessions/` (in `app/project.yml`). It is for development only:
`docs/RELEASING.md` removes it before the public DMG is built, and without it nothing is
recorded.

## Format

JSON Lines in UTF-8: one object per line, every number rounded to 4 decimals, times in seconds
from the first frame.

| type | when | fields |
|---|---|---|
| `header` | first line | `version` (1), `app` ("1.0.0 (100)"), `date` (ISO 8601), `settings` {`activeArea`, `pinchSensitivity`, `enter`, `leave`, `holdRelease` (HS1), `releaseAfter`, `holdLostAfter`, `dragDeadZone`, and since HB1 `regionGrowth` (24 pt), `leaveDelay` (0.15 s; 0.2 s in PC1, 0.3 s since PC2), `dropoutHold` (0.25 s), and since PC1 `regionLeave` (72 pt; 96 pt since PC2)}, `display` {`scale`}, and since HD1 `home` {`left`/`right`: {`size`, `position` [x,y]}} (the saved homes the session starts with), and since HB1 `vertical` {`left`/`right`: [bottom, top]} (each hand's vertical range at the start, raw image y). Sessions from HZ1 to HD3 carry `navEnter`, `navExit`, `paintLow`, `paintHigh`, `navSpanX`, `navSpanY`, `navShiftHands` and `heights` instead; the replay ignores them; since HS3 `camera` {`width`, `height`, `fps`}, the format and rate as set |
| `layout` | at the start and on every change | `t`, `window` [w,h], `canvas` [x,y,w,h], `handArea` [x,y,w,h], `view` [x,y,w,h], `zoomPercent`, `targets` [{`id`, `kind`, `frame`}], `regions` [[x,y,w,h]], `menus` [{`id`, `frame`, `items`}] |
| `frame` | every camera frame | `t`, `hands` (below), `events` (strings), `gesture` (middle-finger events as strings), and since QL1 `quality` {`tier` (high, balanced, efficient), `scale` (the live view's render scale: the tier's own since QL2)} on the first frame and whenever either changes |
| `footer` | at the end | `t`, `frames` |

Each hand in a frame: `hand` (left/right, as the pipeline assigned it), `seen`, `pose`
{`chirality` (Vision's guess), `thumbTip`, `indexTip`, `indexKnuckle`, `littleKnuckle`, `wrist`,
`middleTip`, `middleKnuckle`: [x,y] in Vision's raw image space, null when missing; the whole
pose is null when unseen}, `pinchRatio`, `pinch` (open/closing/pinched), `held` (the pinch as
the pointer sees it, with the 100 ms release grace), `mode` (brush/pointer), `window` [x,y],
`canvas` [x,y] (share of the shown canvas), `focused`, `pressed`, `dragging`. Since HD1:
`size` (the smoothed hand size, `handUnit`), `r` (size over home size), `range` (`close`,
`good` or `far`) and `touching` (whether the hand touches the canvas this frame, so a recording
shows its strokes). Since MS1: `rail` (the rail the hand is captured by: `top`, `dock2`, `side`,
`sheet`, or null) and `pull` (its pull toward the canvas, hand units; null when free). `held` is never true in brush mode: a painting hand holds nothing; its pinch
is a stroke. Sessions from HZ1 to HD3 also carry `zone` (`navigate` or `paint`), `knuckleY` and
`heights`; HB1 removed them, the replay ignores them and the summary reads `zone` as the mode
where it is present.

Target kinds: `tap`, `sliderH`, `sliderV`, `area2D`, `scroll`. Events: `tap id`, `grab id`,
`slider id offset`, `area id x y`, `scroll id dx dy`, `release id`, `closeMenu id`, plus
`no target` (a pinch over the bars with nothing focused) and `lost id` (a hold ended by the
hand going), and since HD1 `calibration start hand` and `calibration end hand size … at x,y`. Gesture: `swapTools hand`, `menuOpened hand x y`, `menuPicked hand item`,
`menuCancelled hand`.

When recording is off, the camera queue pays one lock check a frame. When on, it appends a
value to a lock-protected buffer; a serial queue of its own encodes and writes every second.
Nothing blocks the camera queue or the main thread.

## Reading one

```bash
scripts/hand-session-summary.py
```

With no argument it reads the newest session in `~/Desktop/Penda/debug/sessions`; it also takes
a folder (its newest `hands-*.jsonl`) or a file. It prints the header, the length, the frame
count and camera rate, and every event with its time. Then it looks for problems by itself and,
for each, prints its time and a table of the frames from 1.0 s before to 0.3 s after (t, hand,
pinchRatio, pinch, held, mode, focused, pressed, window point, events):

| | problem |
|---|---|
| a | a pinch in pointer mode that ended with no tap, grab or release ("pinch did nothing") |
| b | a pinch with no focused target ("no target"; since HZ2, a pinch in empty space while navigating) |
| c | a pinch state that flips away and back within 100 ms |
| d | focus changing while the pinch is closing or held |
| e | a hold ended by "lost" |
| f | a slider grab released within 300 ms while the hand was still moving (over 50 pt/s) |
| g | the hand unseen for over 100 ms while in pointer mode |
| h | a brush-mode touch that begins inside a chrome region (paint under the bars) |
| i | a pointer jump over 60 pt between two seen frames in pointer mode |
| j | a mode held under 300 ms between two switches ("mode flip under 300 ms") |
| k | a control held over 3 s with the pointer moving under 20 pt in all (HZ3) |
| l | a spell out of the working distance (HD1), "out of range", with its side and length |
| m | a rail release under 300 ms after its capture (MS1) |
| n | a frame where a hand touches (a stroke) with its pointer inside a chrome region (HS2; none since); the Rails section also counts "stroke ended at chrome" events |

If more than 15 problems of one kind are found, only the first 5 tables of that kind are shown,
with the count. Before the problems a "Modes" section prints each hand's time in pointer and
brush mode and every switch with its time (the zone, for sessions that recorded one). The
tables add a `reach` column: in pointer mode, the pointer's distance to the nearest target's
frame (0 inside), and the count adds "pinch in empty space" (a pinch begun in pointer mode
with nothing focused or pressed). A "Reach (pointer mode)" section gives the pointer's x and y
range and the targets of the last layout it never came over ("never under the pointer", with
the nearest approach). A "Vertical range (bottom, top)" section gives each hand's range from
the header ("not recorded (before HB1)" for older sessions). Since QL1 a "Quality (tier,
render scale)" section lists each recorded change with its time ("not recorded (before QL1)"
for older sessions). A "Distance" section gives each
hand's home from the header, its r (min, median, max) and its time out of range. It ends with
a count of each problem and the session length.

## A real session as a test fixture (HT1)

**Reports and tests (RP1).** A replay feeds a recorded hand, which moved under an older build's
feedback, into today's pipeline, so closed-loop targets on it measure tuning, not correctness. In
`HandSessionRealTests` these are printed reports that never fail, each line `REPORT MET` or
`REPORT MISSED` with its numbers: `reachCapture`, `controlStability` (stroke loss, jitter, lag,
flips, focus), `holdReleaseReplay` (slider events and each grab's match), `strokeStabiliser`,
`steadinessReplay`, and the information-only `railReport`, `stickinessSweep`, the filter sweeps
and `report100531`. Failing tests there are only the deterministic ones: `paintPinchPaints`,
`strokesStopAtChrome`, and the fixture sanity checks (`sessionIsTheRealOne`). Every unit suite
(HandRailTests, HandPointerTests, HandsTests and the rest) stays a real test.

The first real session, `hands-2026-12-17-230144.jsonl` (114 s, 3426 frames, 30 fps), showed
pointer jumps at release and a flickering "closing" state. It became a fixture like this:

1. The file was copied unchanged to
   `app/Packages/PendaUI/Tests/PendaUITests/Fixtures/hand-session-2026-12-17.jsonl`. The test
   target copies the `Fixtures` folder as a resource (`resources: [.copy("Fixtures")]` in
   `Package.swift`), and tests find it with
   `Bundle.module.url(forResource:withExtension:subdirectory: "Fixtures")`.
2. Since HB1 there are seven fixtures: that one, `hand-session-2026-12-17-231849`,
   `-234043`, `2026-12-18-080250` (the Brush panel's sliders out of reach), `-080957` (paint
   pinches that seemed not to paint), `-083634` (the first with HD2) and `-084159` (the session
   where the zones' switching line was never reached). From HZ1 to HD3 `HandSessionRealTests`
   replayed them under the zone model and guarded the zones (time in NAVIGATE at the top bars,
   PAINT while painting, no switch inside a stroke, the reach and the heights); HB1 removed
   those guards with the zones. What stays: `sessionIsTheRealOne`; `paintPinchPaints` on every
   fixture (every pinch closing in brush mode with its point 40 pt inside the shown canvas and
   the hand area touches on its first pinched frame, and no brush-mode frame is held; at 150 %
   the canvas runs past the window, and a pinch off the window rightly paints nothing);
   `distanceReport` (information); and `reachCapture` (MS2, replacing HB1's `reachVertical`)
   on 083634, 084159, 093319 and 100531: with the home each replay learns, the right knuckle's
   98th percentile y maps inside the top row's capture zone (at most 100 pt under the row) and
   its 2nd percentile to the canvas bottom or lower. MS2 added `-100531`, the first session
   recorded with MS1's rails (eleven fixtures); `report100531` prints the knuckle span needed to
   cross its top row and its free pointer's speed under the old mapping and MS2's.
   HS1 added `-101439` (twelve fixtures), where the side panel's slider kept moving after a
   half-open release: `holdReleaseReplay` counts slider events while the holding hand's ratio
   is over 0.30 (recorded 228, replay at most 5) and checks every recorded slider grab still
   grabs and lasts until the ratio first stays over 0.30 for 100 ms. `strokeFilterSweep`
   (information) tried stroke stabilisers on every fixture's strokes; `strokeStabiliser` checks
   the chosen one in the pipeline: rest jitter mid-stroke at most 1.5 pt, lag over 1500 pt/s at
   most 2 frames.
   HS2 added `-102656` (thirteen fixtures), where a stroke dragged onto the side panel painted on
   under it: `strokesStopAtChrome` checks no replayed frame in any fixture touches with its
   pointer inside a chrome region, and prints the 10:26 session's side-zone frames and the share
   the replay captures.
   HS3 added `-104003` (fourteen fixtures; camera at about 30 fps), where the side rail's focus
   flickered with hand tremor: `steadinessReplay` prints focus switches a second while hovering in
   a rail (target at most 0.5/s), the brush-mode hover's rest jitter (at most 2 pt) and the
   stroke's (at most 1.5 pt), rest being the knuckle under 0.003 a frame for 5 frames, before and
   after; `hoverFilterSweep` (information) tried brush-mode filters on every fixture's hovering.
   PC1 added `-090616` (brush/pointer flipping), `-091740` and `-093319` (pointer jumps,
   toolbar buttons never under the pointer): ten fixtures. `controlStability` replays all ten
   and measures, per session (`HandStability`): pointer jitter at rest (pointer mode, the raw
   knuckle moving under 0.002 a frame for 10 frames or more), mode flips under 300 ms, focus
   switches a second while hovering and pointer jumps over 60 pt; `FilterMeasure` runs the
   pointer filter over every frame's unfiltered point for rest jitter and the lag over
   1500 pt/s. Its guards: rest jitter at most 4 pt, lag at most 1.5 frames, quick flips at most
   a third and focus switches at most half of the pre-PC1 replay (41 and 1.324/s).
   `pointerFilterSweep` and `stickinessSweep` print the same measures for other values. PC2
   adds `StrokeLoss`: the recorded strokes (where the recording's hand starts touching; before
   HD1, a pinch closing in brush mode) whose replay is in pointer mode at that frame; guard at
   most 5 %.
3. `replay.replayedLines(frames)` writes a replay as a session of its own (the recording's
   header and layouts, the replay's frames), so `scripts/hand-session-summary.py` can read the
   replay's modes the same way.

A recording is a person reacting to the pointer they saw. When the pointer changes, their hand
does not: a tap the person steered onto a control with the old pointer may land elsewhere in the
replay. Such a difference is reported with its numbers, never hidden by loosening the test.

## Rails (MS1)

Bars and panels are magnetic rails. Outside them nothing changes: the HB1 mapping, the PC1
filter, painting, HP3's grab and release, HZ3's dropout hold and HD1's distance.

- **Built from the layout** (`HandRail.build`, again whenever the chrome changes). Each region's
  targets, those whose centre is inside it, make a row when their centres' y agree within 12 pt.
  A small target mostly inside a larger one, such as the secondary swatch's badge, does not
  decide this. Rows at one height join, so the document bar, dock and action bar on one row are
  one rail. The highest row in the upper half is `top`; any other row (a dock on DK1's second
  row, a bottom dock) is `dock2`. Targets in one column make a vertical rail, `side` (a side
  panel such as the Brush sliders). Any other grid is a free `sheet` (the Colour sheet). An open
  menu is a free `sheet` too.
- **Capture.** The absolute pointer enters a rail's capture zone while not drawing a stroke.
  HS2: a stroke whose pointer runs onto a chrome region (a bar, the dock, a panel, a sheet) ends
  there, at its last point outside (a normal up; the session records "stroke ended at chrome
  <rail>", or "region" when no rail takes it), and the rail whose zone holds the pointer
  captures the hand in that frame. That pinch is spent: no press, grab or paint until it opens
  (over `holdRelease`, 0.30, for 100 ms); a new pinch under `enter` then presses or grabs. A
  stroke only near a region (in a capture zone, not over the chrome) keeps painting.
  MS2's zones (MS1: 24 pt round each): the top row to 100 pt under its bottom edge and anywhere
  above; a second dock row 60 pt above and below; a bottom dock to 100 pt over it and anywhere
  below; a side panel to 60 pt out from its canvas-side edge and anywhere over it; a sheet 24 pt
  round it. Along a row and down a panel, the zone runs 24 pt past the ends. Where zones overlap,
  the rail whose own regions are nearest captures. The pointer snaps to the nearest target: along the axis to its zone's middle, across
  onto the rail's line (a free rail: its centre). That target takes the focus.
- **Movement** is relative: the raw index knuckle's movement divided by the hand unit (HD1's
  smoothed size). MS2: it moves 500 pt per hand unit at 0.5 hu/s or slower, rising linearly to
  2000 at 2.5 hu/s and above (MS1: 200 to 400, which needed three image widths to cross the
  10:05 session's row). A 48 pt button is about 0.1 hu when slow; a flick of 1 hu crosses a
  row. HS3: vertical rails (side panels, controls about 60 pt apart) run 300 to 1500 pt per hand
  unit over the same speeds; the slider grab keeps 1.5 hu for its range. Along the axis it is kept from the first target to the last plus 8 pt; across it
  stays on the line (a free rail moves both ways inside its frame). The result is smoothed by
  the PC1 pointer filter. The same movement in hand units moves the pointer the same at any
  distance from the camera.
- **Focus** along a row or column: the target whose zone holds the pointer. A zone is the
  target's extent, with overlapping neighbours split at the midpoint of their centres. The
  focused target keeps the focus 16 pt past its zone; in gaps the focus stays. HS3: another
  target takes the focus only once the (filtered) rail pointer is 8 pt inside its zone and stays
  there 80 ms, so a tremor of 15 pt across an edge never moves it; meanwhile the highlight leans
  up to 6 pt toward the candidate with the focus spring. In a free rail, PC2's frame rule
  applies. Focus is frozen while the fingers close or pinch.
- **Release** (unchanged by MS2). Movement across the rail toward the canvas adds to a pull; as the hand moves
  back, the pull decays at 1 hu/s. At 0.30 hu the hand is released to the brush with the
  absolute pointer. Movement away from the canvas (above the top row) never releases. A free
  rail releases when pushed 0.30 hu past its frame's edge. Nothing releases while the fingers
  close or pinch or a press is held, and no pull builds then. A released rail captures again
  only once the absolute pointer has left its capture zone (MS2's larger zone). A rail under the absolute pointer at the release
  takes the hand at once (a pull down from the top row onto an open side panel).
- **Menus.** A menu opened from a captured hand takes it, on its first item. When the menu
  closes, the hand returns to the rail it came from.
- **Presses.** HP3 applies. A horizontal slider grabbed in a vertical rail moves its whole range
  in 1.5 hu across, with HP3's fine control below 60 pt/s at 200 pt per hand unit (unchanged by
  MS2). The rail holds
  still while a press is held on a vertical rail or a tap target.
- **Switch.** `HandPipeline.railsEnabled` turns the rails off, back to PC2's pointer. Tests use
  it to compare the two.

The summary prints a "Rails (MS1)" section: time per rail, and each capture with its release or
hand-over. Problem m is a release under 300 ms after its capture. `HandRailTests` cover capture,
gain, hand units, pull, the hand-over, the slider and the free rail. `HandSessionRealTests.railReport`
replays every fixture with the rails and with PC2's pointer (closed loop, information only).
`controlStability` keeps guarding PC2's pointer with the rails off.

## Hand concept

Hands are being rebuilt around the hand itself, in four steps:

1. Home and distance (HD1). Penda measures each hand's size (wrist to middle knuckle in Vision's
   raw image space; 1.6 times index to little knuckle when the middle knuckle is missing;
   smoothed over 0.5 s; `handUnit` in the pipeline). Each time hands turn on, the first 2 s a hand
   is held still (the knuckle within 0.15 hand units) inside the active area, not painting,
   pointing or holding, and not over the chrome becomes its home (size and knuckle position),
   saved per hand in AppSettings (`handHomes`). Until then the saved home is used, else the
   median of the first 2 s the hand is seen. A pill reads "Hold your hand where it feels
   natural" with a ring filling over 2 s, then "Ready" for 1 s. The working distance is r = size
   / home size: over 1.35 is too close (back under 1.28), under 0.70 too far (back over 0.75).
   Out of range the hand's input pauses: a stroke ends, a hold is let go as a normal release,
   focus clears, and a pinch closed then does nothing until it opens. After 300 ms out, the pill
   reads "Move your hand a little back" or "Bring your hand a little closer", and hides as soon
   as the hand is back. The hands chip shows three dots per tracked hand (close, good, far), the
   hand's own filled in its colour.
2. Hover a bar (HB1). One mapping (HM4) for painting and pointing: the index tip, filtered (at
   half the minimum cutoff in pointer mode), maps across from the centred active area (0.85 since
   HS1; 0.8 in MS2, 0.7 before; a saved 0.7 from before MS2 or 0.8 from before HS1 reads as
   0.85) and up from a vertical range
   fitted round the home, homeY − 0.60 hu (the window's bottom) to homeY + 0.60 hu (its top;
   ±0.45 in HB1, ±0.49 in QL1, ±0.60 in MS2 for a calmer pointer, the rails' capture zones
   making the bars easy to reach), the bottom at least 0.12 and the top at most 0.92; with no
   home, 0.12 to 0.66 (0.15 to 0.63 before MS2). The home is the one learned this session, else the saved one. A hand points
   (HC1) once its point is inside a chrome region grown by 24 pt and it is not drawing a stroke;
   since PC2 it paints again only after 300 ms outside every region grown by 96 pt (PC1: 200 ms,
   72 pt), never while a press is held, and a pinch closed while pointing never paints. Focus
   (PC1, replacing HC2's 0.8 ratio and 12 pt travel): on entry the target whose frame is
   nearest; kept while the point is within 16 pt of the focused frame (PC1: 10); another takes
   it only inside its own frame (PC2; PC1: within 4 pt); between
   targets it stays; frozen while the fingers close or pinch. The pointer-mode filter is the
   one-euro filter at minCutoff 0.3, beta 0.002 (PC1; HP3: 0.5 / 0.02). Controls take HP3's grab and release (taps on release, sliders grab at once, 100 ms
   release grace) and HZ3's dropout grace (a closed pinch holds through up to 250 ms unseen).
   HS1: a held control is let go once the ratio stays over `holdRelease` (0.30 × sensitivity)
   for the 100 ms grace, not `leave` (0.38): a natural half-open release sits at 0.30 to 0.38,
   real holds at 0.09 to 0.26. While that grace runs the dragged control holds still. Once let
   go with the pinch still in, it grabs nothing until the ratio is back under `enter` (0.25), as
   any new grab needs. Strokes keep their pinch rule. While the hand touches (brush mode), the
   point that feeds the stroke and the marker goes through a stabiliser of its own (one-euro,
   minCutoff 0.1, beta 0.002; hover keeps the brush filter). HS3: the brush (hover) filter is
   minCutoff 0.3, beta 0.01 (1.0 / 0.02 before; the middle pinch keeps that), the calmest that
   keeps a slow move under 2 frames of lag. The camera asks for 60 fps at 720p or more (the
   smallest such format), else 30 fps; the session header records the format and rate as set
   (`camera` {`width`, `height`, `fps`}). Every timing is in seconds; a scroll's fling velocity
   was the one per-frame smoothing and now uses a 48 ms time constant.
   A touch paints only on the shown canvas. The HB1 request gave −1.0 / +0.72 hu; the replays
   showed that too wide: the right knuckle's 98th percentile mapped to window y 115 (08:36) and
   216 (08:41), under the top bars, and its 2nd percentile above the canvas bottom at 08:41
   (that session's knuckle 2nd to 98th percentile is homeY − 0.51 hu to + 0.43 hu), so ±0.45 hu.
   Tried and removed: height zones (HZ1 to HZ4, HD2, HD3), where the knuckle's height chose
   between navigating (above a line) and painting (below), with a relative navigation pointer
   entered on the top bar row. The switching line moved with posture: real sessions missed it by
   about 1 cm (at 08:41 the right knuckle peaked at 0.532 with navEnter at 0.541), so the
   controls were never reached. The Navigation height setting went with it.
3. Step-by-step focus navigation: moving focus between controls one step at a time.
4. Painting in hand units around home: a stroke's movement scaled by the hand's size, centred on home.
