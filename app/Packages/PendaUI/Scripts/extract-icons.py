#!/usr/bin/env python3
"""Extracts the inline SVG icons of the design boards into Icons.xcassets (step 4.1).

Each icon is found on its source board by a fragment of its first path, written as a template SVG
(every stroke and fill black, opacities kept) and given a vector-preserving imageset.
Run: python3 -I Scripts/extract-icons.py <design/boards> <Sources/PendaUI/Resources/Icons.xcassets>
"""
import json, os, re, shutil, sys

boards, catalog = sys.argv[1], sys.argv[2]

# name: (board, fragment of the SVG's markup that identifies it)
ICONS = {
    "brand.penda": ("Studio", 'M26.59,48.46c17.17'),
    "nav.back": ("Studio", 'M15 6l-6 6l6 6'),
    "action.undo": ("Studio", 'M9 14l-4 -4l4 -4'),
    "action.redo": ("Studio", 'M15 14l4 -4l-4 -4'),
    "zoom.out": ("Studio", '<path d="M5 12l14 0"></path></svg>'),
    "zoom.in": ("Studio", 'M12 5l0 14"></path><path d="M5 12l14 0"></path></svg>'),
    "panel.physics": ("Studio", 'M14 6m-2 0a2 2 0 1 0 4 0'),
    "action.export": ("Studio", 'M7 9l5 -5l5 5'),
    "tool.dropper": ("Studio", 'M7.502 19.423'),
    "tool.finger": ("Studio", 'M8 13v-8.5a1.5'),
    "tool.brush": ("Studio", 'M3 21v-4a4 4 0 1 1 4 4h-4'),
    "tool.pen": ("Studio", 'M19 4c-7 1 -11 6 -12 12'),
    "dock.allTools": ("Studio", 'M4 4h6v6h-6z'),
    "dock.slowMotion": ("Studio", 'M12 7v5l3 3'),
    "dock.pause": ("Studio", 'M6 5m0 1a1 1 0 0 1 1 -1h2'),
    "dock.fullScreen": ("Studio", 'M16 4l4 0l0 4'),
    "canvas.landscape": ("Studio", 'M3 5m0 2a2 2 0 0 1 2 -2h14'),
    "status.hand": ("Studio", 'M8 13v-7.5a1.5'),
    "tool.pencil": ("Tools", 'M4 20h4l10.5 -10.5'),
    "tool.knife": ("Tools", 'M4 20l9 -9'),
    "tool.blot": ("Tools", 'M5 4h14v16h-14z'),
    "tool.resist": ("Tools", 'M3 12c3 -4 6 -4 9 0s6 4 9 0'),
    "tool.comb": ("Tools", 'M4 6h16"></path><path d="M6 6v12'),
    "tool.straw": ("Tools", 'M5 8h8.5a2.5'),
    "tool.stylus": ("StudioMarbling", 'M5 19l14 -14'),
    "tool.press": ("Tools", 'M4 5h16v4h-16z'),
    "action.search": ("Gallery", 'M10 10m-7 0a7 7 0 1 0 14 0'),
    "action.save": ("Export", 'M7 11l5 5l5 -5'),
    "action.reset": ("Components", 'M20 11a8.1 8.1'),
    "action.close": ("Export", 'M18 6l-12 12'),
    "action.folder": ("ExportDone", 'M5 4h4l3 3h7'),
    "action.bookmark": ("PhysicsWater", 'M18 7v14l-6 -4l-6 4'),
    "action.more": ("PhysicsPresets", 'M5 12m-1 0a1 1 0 1 0 2 0'),
    "action.reorder": ("PhysicsPresets", 'M9 5m-1 0a1 1 0 1 0 2 0'),
    "control.chevronDown": ("Settings", 'M6 9l6 6l6 -6'),
    "status.camera": ("NoCamera", 'M5 7h1a2 2 0 0 0 2 -2'),
    "status.done": ("ExportDone", 'M5 12l5 5l10 -10'),
    "status.error": ("ExportFailed", 'M12 8v4'),
    "status.quality": ("SlowMac", 'M13.41 11.59'),
    "canvas.portrait": ("NewCanvas", 'M5 3m0 2a2 2 0 0 1 2 -2h10'),
    "light.sun": ("PhysicsLight", 'M12 12m-4 0a4 4 0 1 0 8 0'),
    "guide.arrowDown": ("Guide3", 'M18 13l-6 6'),
    "brushType.round": ("StudioPaper", 'M6 34 C 18 14'),
    "brushType.flat": ("StudioPaper", 'M6 16 L58 12'),
    "brushType.fan": ("StudioPaper", 'M32 40 L8 15'),
    "brushType.dry": ("StudioPaper", 'M6 12 L30 11'),
    "brushType.mop": ("StudioPaper", 'rx="27" ry="14"'),
    "pattern.free": ("StudioMarbling", 'M6 30 C 18 8'),
    "pattern.chevron": ("StudioMarbling", 'M6 10 L32 4 L58 10'),
    "pattern.nonpareil": ("StudioMarbling", 'M6 8 L6 36'),
    "pattern.bouquet": ("StudioMarbling", 'M10 36 C 4 22'),
}

svg_re = re.compile(r'<svg\b([^>]*)>(.*?)</svg>', re.S)

def find(board, fragment):
    text = open(os.path.join(boards, board + ".dc.html"), encoding="utf-8").read()
    for match in svg_re.finditer(text):
        if fragment in match.group(0):
            return match
    raise SystemExit(f"icon fragment not found on {board}: {fragment}")

def template(attrs, inner):
    view_box = re.search(r'viewBox="([^"]*)"', attrs).group(1)
    _, _, w, h = view_box.split()
    keep = []
    for name in ("fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin"):
        m = re.search(rf'\s{name}="([^"]*)"', attrs)
        if m:
            keep.append(f'{name}="{m.group(1)}"')
    root = " ".join(keep)
    body = re.sub(r'(fill|stroke)="#[0-9A-Fa-f]{3,6}"', r'\1="#000000"', inner)
    root = re.sub(r'(fill|stroke)="#[0-9A-Fa-f]{3,6}"', r'\1="#000000"', root)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{view_box}" {root}>'
            f'{body}</svg>\n')

if os.path.isdir(catalog):
    shutil.rmtree(catalog)
os.makedirs(catalog)
json.dump({"info": {"author": "xcode", "version": 1}}, open(os.path.join(catalog, "Contents.json"), "w"), indent=2)
for name, (board, fragment) in ICONS.items():
    match = find(board, fragment)
    folder = os.path.join(catalog, name + ".imageset")
    os.makedirs(folder)
    open(os.path.join(folder, name + ".svg"), "w").write(template(match.group(1), match.group(2)))
    json.dump({"images": [{"filename": name + ".svg", "idiom": "universal"}],
               "info": {"author": "xcode", "version": 1},
               "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}},
              open(os.path.join(folder, "Contents.json"), "w"), indent=2)
print(f"{len(ICONS)} icons written to {catalog}")
