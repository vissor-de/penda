#!/usr/bin/env python3
"""Steps HR1, HR2: summarises a recorded hand session (docs/19-hand-sessions.md).

Usage:
  scripts/hand-session-summary.py                 newest session in ~/Desktop/Penda/debug/sessions
  scripts/hand-session-summary.py <folder>        newest hands-*.jsonl in the folder
  scripts/hand-session-summary.py <file.jsonl>    that session

Prints the header, the session's length, frame count and camera rate, every event in order,
then finds problems on its own and prints, for each, a table of the frames from 1.0 s before to
0.3 s after. Step HB1 (the height zones of HZ1 to HD3 are gone): prints the time each hand
spent in each mode (pointer, brush) and every mode switch; the problem tables show, for a hand
in pointer mode, its pointer's distance to the nearest target's frame ("reach", 0 inside); a
"Reach (pointer mode)" section gives the pointer's x and y range and the targets of the last
layout it never came over ("never under the pointer", with the nearest approach). HD1: prints
each hand's home (from the header), its r (size over home size: min, median, max) and its time
out of range; problem l is each spell out of range. HB1: prints each hand's vertical range
(header). PC1: a "Steadiness" section per hand: pointer jitter at rest (the RMS of the pointer's
frame-to-frame movement in pointer mode while the index knuckle moves under 0.002 image units a
frame for 10 frames or more), mode flips under 300 ms, and focus switches a second while hovering
(pointer mode, nothing pressed). MS1: a "Rails" section per hand: the time captured by each
rail (top, dock2, side, sheet), and every capture and release; problem m is a release under
300 ms after its capture. HS2: the Rails section counts "stroke ended at chrome" events, and
problem n is each frame a hand touches (a stroke) with its pointer inside a chrome region (none
since HS2). Ends with a count of each problem and the
session length. Python 3 standard library only.
"""
import json
import os
import sys

BEFORE, AFTER = 1.0, 0.3
SHORT_FLIP = 0.100
UNSEEN_GAP = 0.100
QUICK_RELEASE = 0.300
LONG_HOLD = 3.0        # s: a hold this long with the pointer still is problem k
STILL = 20.0           # pt: the pointer's whole travel during such a hold
REST_STEP = 0.002      # image units a frame: the index knuckle at rest (PC1)...
REST_FRAMES = 10       # ...for this many frames
QUICK_FLIP = 0.300     # s: a mode held less than this between two switches (PC1)
ZONE_FLIP = 0.300      # s: a zone held shorter than this between two switches
JUMP = 60.0            # pt: a pointer move between two frames in pointer mode
MOVING = 50.0          # pt/s: the hand is still moving at a release
EVENT_SLACK = 0.150    # s after a pinch ends in which its event may land
MAX_TABLES = 15        # more problems of one kind than this: only the first 5 tables
FEW_TABLES = 5

PROBLEMS = [
    ("a", "pinch did nothing"),
    ("b", "no target"),
    ("c", "pinch flip under 100 ms"),
    ("d", "focus changed while closing or held"),
    ("e", "hold ended by lost"),
    ("f", "slider let go within 300 ms while moving"),
    ("g", "hand unseen over 100 ms in pointer mode"),
    ("h", "brush touch began under the bars"),
    ("i", "pointer jump over 60 pt in pointer mode"),
    ("j", "mode flip under 300 ms"),
    ("k", "hold longer than 3 s without movement"),
    ("l", "out of range"),
    ("m", "release under 300 ms after capture"),
    ("n", "touching inside chrome"),
]


def pick(argument):
    path = argument or os.path.expanduser("~/Desktop/Penda/debug/sessions")
    if os.path.isdir(path):
        sessions = sorted(n for n in os.listdir(path) if n.startswith("hands-") and n.endswith(".jsonl"))
        if not sessions:
            sys.exit(f"no hands-*.jsonl in {path}")
        return os.path.join(path, sessions[-1])
    if not os.path.exists(path):
        sys.exit(f"no such file or folder: {path}")
    return path


def load(path):
    header, layouts, frames, footer = None, [], [], None
    with open(path, encoding="utf-8") as handle:
        for number, raw in enumerate(handle, 1):
            raw = raw.strip()
            if not raw:
                continue
            try:
                line = json.loads(raw)
            except json.JSONDecodeError as error:
                if number > 1:
                    break  # a session cut short: its last line may be half written
                sys.exit(f"line {number}: not JSON ({error})")
            kind = line.get("type")
            if kind == "header":
                header = line
            elif kind == "layout":
                layouts.append(line)
            elif kind == "frame":
                frames.append(line)
            elif kind == "footer":
                footer = line
    if header is None:
        sys.exit("no header line: not a hand session")
    return header, layouts, frames, footer


def fmt(value):
    if value is None:
        return "-"
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, float):
        return f"{value:.3f}"
    if isinstance(value, list):
        return "(" + ", ".join(f"{v:.0f}" if isinstance(v, (int, float)) else str(v) for v in value) + ")"
    return str(value)


def navigating(hand):
    """In pointer mode (HB1; HZ1 to HD3 sessions recorded a zone, read the same way)."""
    zone = hand.get("zone")
    return zone == "navigate" if zone is not None else hand.get("mode") == "pointer"


def mode_of(hand):
    """A hand's mode: pointer or brush (an HZ1 to HD3 zone read as its mode)."""
    return "pointer" if navigating(hand) else "brush"


def reach(layout, point):
    """The distance from a window point to the nearest target's frame (0 inside), or None."""
    best = None
    for target in (layout or {}).get("targets", []):
        x, y, w, h = target["frame"]
        dx = max(x - point[0], 0, point[0] - (x + w))
        dy = max(y - point[1], 0, point[1] - (y + h))
        d = (dx * dx + dy * dy) ** 0.5
        best = d if best is None else min(best, d)
    return best


def steadiness(entries):
    """PC1: (jitter at rest in pt or None, rest steps, flips under 300 ms, switches, focus switches, hover s)."""
    squares, steps = 0.0, 0
    run, still = [], 0

    def close():
        nonlocal squares, steps, run, still
        if still >= REST_FRAMES:
            for a, b in zip(run, run[1:]):
                if navigating(a) and navigating(b):
                    d2 = (b["window"][0] - a["window"][0]) ** 2 + (b["window"][1] - a["window"][1]) ** 2
                    squares += d2
                    steps += 1
        run, still = [], 0

    seen = [(t, h) for t, h in entries if h["seen"] and h.get("window")]
    for (t0, a), (t1, b) in zip(seen, seen[1:]):
        ka, kb = (a.get("pose") or {}).get("indexKnuckle"), (b.get("pose") or {}).get("indexKnuckle")
        if t1 - t0 < 0.1 and ka and kb and ((kb[0] - ka[0]) ** 2 + (kb[1] - ka[1]) ** 2) ** 0.5 < REST_STEP:
            if not run:
                run = [a]
            run.append(b)
            still += 1
        else:
            close()
    close()
    flips, switches, last_switch, last_mode = 0, 0, None, None
    for t, h in entries:
        mode = mode_of(h)
        if last_mode is not None and mode != last_mode:
            switches += 1
            if last_switch is not None and t - last_switch < QUICK_FLIP:
                flips += 1
            last_switch = t
        last_mode = mode
    focus, hover = 0, 0.0
    for (t0, a), (t1, b) in zip(seen, seen[1:]):
        if t1 - t0 < 0.1 and navigating(a) and navigating(b) and not a.get("pressed") and not b.get("pressed"):
            hover += t1 - t0
            if a.get("focused") != b.get("focused"):
                focus += 1
    jitter = (squares / steps) ** 0.5 if steps else None
    return jitter, steps, flips, switches, focus, hover


def rail_spells(entries):
    """MS1: (capture t, release t or None, rail) for each spell a hand was captured by a rail."""
    spells, current = [], None
    for t, hand in entries:
        rail = hand.get("rail")
        if current is not None and rail != current[2]:
            spells.append((current[0], t, current[2]))
            current = None
        if rail is not None and current is None:
            current = (t, None, rail)
    if current is not None:
        spells.append(current)
    return spells


def table(frames, start, end, layouts=()):
    columns = ["t", "hand", "pinchRatio", "pinch", "held", "mode", "focused", "pressed", "window", "reach", "events"]
    rows = []
    for frame in frames:
        if not start - 1e-9 <= frame["t"] <= end + 1e-9:
            continue
        events = ", ".join(frame["events"] + [f"gesture {g}" for g in frame.get("gesture", [])])
        for hand in frame["hands"] or [None]:
            if hand is None:
                rows.append([f"{frame['t']:.3f}", "-", "-", "-", "-", "-", "-", "-", "-", "-", events])
            else:
                rows.append([f"{frame['t']:.3f}", hand["hand"] + ("" if hand["seen"] else " (unseen)"),
                             fmt(hand.get("pinchRatio")), hand["pinch"], fmt(hand["held"]), hand["mode"],
                             fmt(hand["focused"]), fmt(hand["pressed"]), fmt(hand["window"]),
                             distance(layout_at(layouts, frame["t"]), hand), events])
    widths = [max([len(c)] + [len(r[i]) for r in rows]) for i, c in enumerate(columns)]
    out = ["    " + "  ".join(c.ljust(w) for c, w in zip(columns, widths)).rstrip()]
    out.append("    " + "  ".join("-" * w for w in widths))
    out += ["    " + "  ".join(v.ljust(w) for v, w in zip(row, widths)).rstrip() for row in rows]
    return "\n".join(out)


def distance(layout, hand):
    if not hand["seen"] or not navigating(hand) or not hand.get("window"):
        return "-"
    d = reach(layout, hand["window"])
    return "-" if d is None else f"{d:.0f}"


def empty_pinches(frames):
    """Pinches that began in NAVIGATE with nothing focused or pressed (HZ2: they do nothing)."""
    count, was = 0, {}
    for frame in frames:
        for hand in frame["hands"]:
            name, pinched = hand["hand"], hand["seen"] and hand["pinch"] == "pinched"
            if pinched and not was.get(name) and navigating(hand) and not hand["focused"] and not hand["pressed"]:
                count += 1
            if hand["seen"]:
                was[name] = pinched
    return count


def layout_at(layouts, t):
    current = layouts[0] if layouts else None
    for layout in layouts:
        if layout["t"] <= t + 1e-9:
            current = layout
    return current


def inside(point, rect):
    x, y = point
    return rect[0] <= x <= rect[0] + rect[2] and rect[1] <= y <= rect[1] + rect[3]


def find_problems(layouts, frames):
    problems = []  # (t, code, detail)
    events_at = [(f["t"], e) for f in frames for e in f["events"]]

    def events_between(start, end):
        return [e for t, e in events_at if start - 1e-9 <= t <= end + 1e-9]

    by_hand = {}
    for frame in frames:
        for hand in frame["hands"]:
            by_hand.setdefault(hand["hand"], []).append((frame["t"], hand))

    for name, entries in sorted(by_hand.items()):
        # a, h: each hold (the pinch as the pointer sees it).
        start = None
        for index, (t, hand) in enumerate(entries):
            if hand["held"] and start is None:
                start = index
            ended = start is not None and (not hand["held"] or index == len(entries) - 1)
            if ended:
                t0, first = entries[start]
                t1 = entries[index][0]
                if first["mode"] == "pointer":
                    found = events_between(t0, t1 + EVENT_SLACK)
                    if not any(e.split(" ")[0] in ("tap", "grab", "release", "lost") or e == "no target" for e in found):
                        problems.append((t0, "a", f"{name}, held {(t1 - t0) * 1000:.0f} ms on {first['focused'] or 'nothing'}"))
                else:
                    layout = layout_at(layouts, t0)
                    if layout and any(inside(first["window"], r) for r in layout.get("regions", [])):
                        problems.append((t0, "h", f"{name} at {fmt(first['window'])}"))
                start = None

        # c: a pinch state that flips away and back within 100 ms.
        runs = []
        for t, hand in entries:
            if not hand["seen"]:
                continue
            if runs and runs[-1][0] == hand["pinch"]:
                continue
            runs.append((hand["pinch"], t))
        for index in range(1, len(runs) - 1):
            state, t0 = runs[index]
            length = runs[index + 1][1] - t0
            if runs[index - 1][0] == runs[index + 1][0] and length < SHORT_FLIP:
                problems.append((t0, "c", f"{name}: {runs[index - 1][0]} -> {state} for {length * 1000:.0f} ms"))

        # d: focus moved while the pinch was closing or held.
        previous = None
        for t, hand in entries:
            if previous is not None and hand["focused"] != previous["focused"]:
                if previous["pinch"] == "closing" or previous["held"] or previous["pressed"]:
                    why = "held" if (previous["held"] or previous["pressed"]) else "closing"
                    problems.append((t, "d", f"{name}: {previous['focused'] or '-'} -> {hand['focused'] or '-'} while {why}"))
            previous = hand

        # i: the pointer jumping between two seen frames in pointer mode (not right after the
        # hand was unseen, nor on the first frame after a brush-to-pointer switch).
        previous = None
        for t, hand in entries:
            if previous is not None and previous["seen"] and hand["seen"] and previous["mode"] == "pointer" and hand["mode"] == "pointer":
                a, b = previous["window"], hand["window"]
                jump = ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5
                if jump > JUMP:
                    problems.append((t, "i", f"{name}: {jump:.0f} pt ({hand['pinch']}, held {fmt(hand['held'])})"))
            previous = hand

        # j: a mode held under 300 ms between two switches.
        switches = zone_switches(entries)
        for (t0, _, _), (t1, before, after) in zip(switches, switches[1:]):
            if t1 - t0 < ZONE_FLIP - 1e-9:
                problems.append((t0, "j", f"{name}: {before} for {(t1 - t0) * 1000:.0f} ms, then {after}"))

        # k (HZ3): a control held over 3 s with the pointer moving under 20 pt in all.
        hold = None  # (start t, id, points)
        for t, hand in entries + [(None, None)]:
            pressed = hand and hand.get("pressed")
            if hold is not None and (pressed != hold[1]):
                points = hold[2]
                span = max((max(p[i] for p in points) - min(p[i] for p in points) for i in (0, 1)), default=0)
                if hold[3] - hold[0] > LONG_HOLD and span < STILL:
                    problems.append((hold[0], "k", f"{name}: {hold[1]} held {hold[3] - hold[0]:.1f} s, moving {span:.0f} pt"))
                hold = None
            if pressed:
                if hold is None:
                    hold = [t, pressed, [], t]
                hold[3] = t
                if hand["seen"] and hand.get("window"):
                    hold[2].append(hand["window"])

        # l (HD1): each spell out of the working distance (range close or far).
        out = None
        for t, hand in entries:
            current = hand.get("range")
            if current in ("close", "far"):
                if out is None:
                    out = (t, current)
            elif out is not None:
                problems.append((out[0], "l", f"{name}: {out[1]} for {(t - out[0]) * 1000:.0f} ms"))
                out = None
        if out is not None:
            problems.append((out[0], "l", f"{name}: {out[1]} to the end"))

        # g: unseen over 100 ms while in pointer mode.
        last_seen = None
        gone = None
        for t, hand in entries:
            if hand["seen"]:
                if gone is not None and last_seen is not None and last_seen[1]["mode"] == "pointer" and t - last_seen[0] > UNSEEN_GAP:
                    problems.append((gone, "g", f"{name}: unseen {(t - last_seen[0]) * 1000:.0f} ms"))
                gone, last_seen = None, (t, hand)
            elif gone is None:
                gone = t
        if gone is not None and last_seen is not None and last_seen[1]["mode"] == "pointer" and entries[-1][0] - last_seen[0] > UNSEEN_GAP:
            problems.append((gone, "g", f"{name}: unseen {(entries[-1][0] - last_seen[0]) * 1000:.0f} ms, to the end"))

    # b, e: from the events.
    for t, event in events_at:
        if event == "no target":
            problems.append((t, "b", "a pinch with nothing focused"))
        elif event.startswith("lost "):
            problems.append((t, "e", event))

    # f: a slider grabbed and let go within 300 ms while the hand still moved.
    grabs = {}
    for frame in frames:
        layout = layout_at(layouts, frame["t"])
        kinds = {target["id"]: target["kind"] for target in (layout or {}).get("targets", [])}
        for event in frame["events"]:
            word, _, target = event.partition(" ")
            if word == "grab" and kinds.get(target.split(" ")[0], "").startswith("slider"):
                grabs[target] = frame["t"]
            elif word == "release" and target in grabs:
                t0 = grabs.pop(target)
                if frame["t"] - t0 < QUICK_RELEASE:
                    speed = hand_speed(frames, frame["t"], target)
                    if speed > MOVING:
                        problems.append((frame["t"], "f", f"{target} after {(frame['t'] - t0) * 1000:.0f} ms, moving {speed:.0f} pt/s"))
    # MS1: m, a release under 300 ms after its capture (a hand-over to another rail is not a release).
    for name, entries in hands_by_name(frames).items():
        spells = rail_spells(entries)
        for index, (t0, t1, rail) in enumerate(spells):
            handed = index + 1 < len(spells) and spells[index + 1][0] == t1
            if t1 is not None and not handed and t1 - t0 < QUICK_RELEASE:
                problems.append((t0, "m", f"{name}: {rail} for {(t1 - t0) * 1000:.0f} ms"))
    # HS2: n, a hand touching (a stroke) with its pointer inside a chrome region.
    for frame in frames:
        layout = layout_at(layouts, frame["t"])
        if not layout:
            continue
        for hand in frame["hands"]:
            if hand.get("seen", True) and hand.get("touching") and hand.get("window") \
                    and any(inside(hand["window"], r) for r in layout.get("regions", [])):
                problems.append((frame["t"], "n", f"{hand['hand']} at {fmt(hand['window'])}"))
    return sorted(problems)


def hand_speed(frames, t, target):
    """The speed (pt/s) over the last 50 ms of the hand that held `target`, or of any hand."""
    recent = [f for f in frames if t - 0.05 - 1e-9 <= f["t"] <= t + 1e-9]
    if len(recent) < 2:
        return 0.0
    def point(frame):
        hands = frame["hands"]
        held = [h for h in hands if h.get("pressed") == target or h.get("focused") == target]
        hand = (held or hands or [None])[0]
        return hand["window"] if hand else None
    a, b = point(recent[0]), point(recent[-1])
    span = recent[-1]["t"] - recent[0]["t"]
    if not a or not b or span <= 0:
        return 0.0
    return ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5 / span


def main():
    if len(sys.argv) > 2:
        sys.exit("usage: hand-session-summary.py [file.jsonl | folder]")
    path = pick(sys.argv[1] if len(sys.argv) == 2 else None)
    header, layouts, frames, footer = load(path)
    settings = header.get("settings", {})
    length = frames[-1]["t"] - frames[0]["t"] if frames else 0
    fps = (len(frames) - 1) / length if length > 0 else 0
    print(f"Hand session  {path}")
    print(f"  app {header.get('app')}, recorded {header.get('date')}, format {header.get('version')}")
    print("  settings " + ", ".join(f"{k} {v}" for k, v in settings.items()))
    print(f"  display scale {header.get('display', {}).get('scale')}")
    print(f"  length {length:.3f} s, {len(frames)} frames, camera {fps:.1f} fps, {len(layouts)} layout(s)")
    if footer is None:
        print("  no footer: the session did not end cleanly")
    elif footer.get("frames") != len(frames):
        print(f"  footer says {footer.get('frames')} frames")

    print("\nEvents")
    lines = [f"  {f['t']:8.3f}  {e}" for f in frames for e in f["events"] + [f"gesture {g}" for g in f.get("gesture", [])]]
    print("\n".join(lines) if lines else "  none")

    print("\nModes")
    for name, entries in hands_by_name(frames).items():
        times, switches = zone_times(entries), zone_switches(entries)
        if not times:
            continue
        print(f"  {name}: pointer {times.get('pointer', 0):.3f} s, brush {times.get('brush', 0):.3f} s, "
              f"{len(switches)} switch(es)")
        for t, before, after in switches:
            print(f"    {t:8.3f}  {before} -> {after}")

    print("\nSteadiness (PC1)")
    for name, entries in hands_by_name(frames).items():
        jitter, steps, flips, switches, focus, hover = steadiness(entries)
        rest = f"{jitter:.2f} pt ({steps} steps)" if jitter is not None else "no rest in pointer mode"
        rate = f"{focus / hover:.2f}/s ({focus} in {hover:.1f} s)" if hover > 0 else "no hovering"
        print(f"  {name}: pointer jitter at rest {rest}; mode flips under 300 ms {flips} of {switches}; "
              f"focus switches while hovering {rate}")

    print("\nRails (MS1)")
    recorded = False
    for name, entries in hands_by_name(frames).items():
        spells = rail_spells(entries)
        if not any("rail" in h for _, h in entries):
            continue
        recorded = True
        end = entries[-1][0]
        times = {}
        for t0, t1, rail in spells:
            times[rail] = times.get(rail, 0) + ((t1 if t1 is not None else end) - t0)
        listed = ", ".join(f"{rail} {seconds:.3f} s" for rail, seconds in sorted(times.items())) or "never captured"
        print(f"  {name}: {listed}; {len(spells)} capture(s)")
        for index, (t0, t1, rail) in enumerate(spells):
            handed = index + 1 < len(spells) and spells[index + 1][0] == t1
            after = "to the end" if t1 is None else ("handed over" if handed else "released") + f" at {t1:.3f}"
            print(f"    {t0:8.3f}  captured by {rail}, {after}")
    if not recorded:
        print("  not recorded (before MS1)")
    ended = [e for f in frames for e in f["events"] if e.startswith("stroke ended at chrome")]
    by_place = {}
    for event in ended:
        place = event.rsplit(" ", 1)[-1]
        by_place[place] = by_place.get(place, 0) + 1
    listed = ", ".join(f"{place} {count}" for place, count in sorted(by_place.items()))
    print(f"  strokes ended at chrome (HS2): {len(ended)}" + (f" ({listed})" if listed else ""))

    print("\nVertical range (bottom, top)")
    vertical = header.get("vertical") or {}
    for name in ("left", "right"):
        if name in vertical:
            print(f"  {name}: {vertical[name][0]:.3f}, {vertical[name][1]:.3f}")
    if not vertical:
        print("  not recorded (before HB1)")

    # QL1: the renderer's quality tier and render scale, as each change was recorded.
    print("\nQuality (tier, render scale)")
    timeline = [(f["t"], f["quality"]) for f in frames if f.get("quality")]
    for t, quality in timeline:
        print(f"  {t:8.3f}  {quality['tier']} {quality['scale']:.3f}")
    if not timeline:
        print("  not recorded (before QL1)")

    print("\nDistance")
    homes = header.get("home") or {}
    for name in ("left", "right"):
        if name in homes:
            home = homes[name]
            print(f"  {name} home: size {home['size']:.4f} at ({home['position'][0]:.3f}, {home['position'][1]:.3f})")
    measured = False
    for name, entries in hands_by_name(frames).items():
        ratios = sorted(h["r"] for _, h in entries if h["seen"] and h.get("r") is not None)
        if not ratios:
            continue
        measured = True
        out = sum(t1 - t0 for (t0, h), (t1, _) in zip(entries, entries[1:]) if h.get("range") in ("close", "far"))
        print(f"  {name}: r min {ratios[0]:.2f}, median {ratios[len(ratios) // 2]:.2f}, max {ratios[-1]:.2f}; "
              f"out of range {out:.3f} s")
    if not measured and not homes:
        print("  not recorded (before HD1)")

    print("\nReach (pointer mode)")
    points = [h["window"] for f in frames for h in f["hands"] if h["seen"] and navigating(h) and h.get("window")]
    if not points:
        print("  no pointer-mode frames")
    else:
        xs, ys = [p[0] for p in points], [p[1] for p in points]
        print(f"  pointer x {min(xs):.0f} to {max(xs):.0f}, y {min(ys):.0f} to {max(ys):.0f}, {len(points)} frames")
        last = layouts[-1] if layouts else {}
        never = []
        for target in last.get("targets", []):
            nearest = min(reach({"targets": [target]}, p) for p in points)
            if nearest > 0:
                never.append(f"{target['id']} ({nearest:.0f} pt)")
        print("  never under the pointer: " + (", ".join(never) if never else "none"))

    problems = find_problems(layouts, frames)
    labels = dict(PROBLEMS)
    counts = {code: sum(1 for p in problems if p[1] == code) for code, _ in PROBLEMS}
    print("\nProblems")
    if not problems:
        print("  none")
    shown = {code: 0 for code in counts}
    for t, code, detail in problems:
        limit = FEW_TABLES if counts[code] > MAX_TABLES else counts[code]
        if shown[code] >= limit:
            continue
        shown[code] += 1
        print(f"\n{t:8.3f}  {code}) {labels[code]}: {detail}")
        print(table(frames, t - BEFORE, t + AFTER, layouts))
    for code, _ in PROBLEMS:
        if counts[code] > MAX_TABLES:
            print(f"\n  {code}) {labels[code]}: {counts[code]} found, the first {FEW_TABLES} shown")

    print("\nCount")
    for code, label in PROBLEMS:
        print(f"  {code}) {label}: {counts[code]}")
    runs = closing_runs(frames)
    print(f"  pinch in empty space: {empty_pinches(frames)}")
    print(f"  closing runs: {len(runs)}, under 100 ms: {sum(1 for r in runs if r < SHORT_FLIP)}")
    print(f"  session length {length:.3f} s")


def hands_by_name(frames):
    """Each hand's (t, record) entries, in order."""
    result = {}
    for frame in frames:
        for hand in frame["hands"]:
            result.setdefault(hand["hand"], []).append((frame["t"], hand))
    return result


def zone_switches(entries):
    """(t, from, to) for each change of a hand's mode."""
    switches, zone = [], None
    for t, hand in entries:
        current = mode_of(hand)
        if current is None:
            continue
        if zone is not None and current != zone:
            switches.append((t, zone, current))
        zone = current
    return switches


def zone_times(entries):
    """Seconds a hand spent in each mode (each frame counts until the next)."""
    times = {}
    for (t, hand), (t_next, _) in zip(entries, entries[1:]):
        mode = mode_of(hand)
        times[mode] = times.get(mode, 0) + (t_next - t)
    return times


def closing_runs(frames):
    """How long each run of "closing" lasted (to the next frame not closing), every hand."""
    runs, since = [], {}
    for frame in frames:
        for hand in frame["hands"]:
            if not hand["seen"]:
                continue
            name = hand["hand"]
            if hand["pinch"] == "closing":
                since.setdefault(name, frame["t"])
            elif name in since:
                runs.append(frame["t"] - since.pop(name))
    return runs


if __name__ == "__main__":
    main()
