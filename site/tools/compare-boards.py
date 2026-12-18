#!/usr/bin/env python3
"""Compares the built site with the design boards, by numbers only (no screenshots).

Needs Playwright for Python and its Chromium (pip install playwright; playwright install chromium).

  python3 site/tools/compare-boards.py              # every board: desktop at 1440, mobile at 390
  python3 site/tools/compare-boards.py --only Home  # pages whose board name contains "Home"
  python3 site/tools/compare-boards.py --widths 1100,1280,1920   # no board: layout sanity only

Boards (design/site/desktop/Site*.html, 2880 px wide; design/site/mobile/Mob*.html, 780 px) are
drawn at 2x, so every board length is halved. Elements are paired by their visible text (headings,
paragraphs, buttons, labels, links), images by picture, and boxes (cards, tiles, panels) through the
text or picture they hold. For each pair: x, y, width and height (flagged over 2 px), and font-size,
line-height, font-weight, letter-spacing, colour, background, border-radius, gap and opacity
(flagged on any difference beyond rounding). Unpaired elements on either side are flagged too.

Intentional differences (true facts that replace a board's claims) are listed with their reason in
tools/board-exceptions.json; they are reported as accepted and not counted.
"""
import json, os, re, sys
from collections import defaultdict
from playwright.sync_api import sync_playwright

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SITE = os.path.join(ROOT, 'site')
BOARDS = os.path.join(ROOT, 'design', 'site')
# Board pictures (design/site/assets/<hash>.jpg) and the site's names for the same pictures.
HASH = {'189873deabb234c0cb284c7aa60f11c4': 'marbling-ebru', '28d341520a2b5baa893091d31ce3d62f': 'combed-marbling',
        '38e329b4179f0e271cad70db7e2b9489': 'ebru', '694238f54d9ceba4d0a3e18d60959b4e': 'milk-in-tea',
        '79bb4abd53217835e32f0c33f8cd0d67': 'hero-glow', '79fb45e3414649260425289d896cea16': 'honey',
        '7a5b769283f78ba377b474de1c6030f6': 'nonpareil', '7ebe479dbbf704f4d8ce47c4906e408e': 'hero-oil',
        '81c1deea39aed1ed0c827524a910217f': 'oil-on-water', '978c8308ebc31f7bfd2ef09548677ffc': 'suminagashi',
        '97c13edf56419db17add00e2dbd33187': 'paper-wash', '99d0d998b4366faf4e8ed54248081b25': 'water',
        '9b19bd2dfe5000ffe90b22596821349d': 'watercolour-glaze', 'c8b95ba9da40e037f15642b8435798aa': 'ink-in-water'}
PAGES = {'Home': 'index.html', 'Download': 'download/index.html', 'Materials': 'materials/index.html',
         'Hands': 'hands/index.html', 'Colour': 'colour/index.html', 'Export': 'export/index.html',
         'Requirements': 'requirements/index.html', 'Releases': 'releases/index.html', 'Help': 'help/index.html',
         'Privacy': 'privacy/index.html', 'Terms': 'terms/index.html'}
POS_TOL = 2.0   # px
NUM_TOL = 0.51  # px, rounding of halved board values
TRACE = []      # --trace: every pair's offset, in board order

COLLECT = r"""
(scale) => {
  const root = document.querySelector('#page') || document.body;
  const ox = root.getBoundingClientRect().left + scrollX;
  const items = [];
  const norm = s => s.replace(/\s+/g, ' ').trim();
  const visible = el => {
    const r = el.getBoundingClientRect();
    if (r.width < 0.5 || r.height < 0.5) return false;
    for (let e = el; e && e !== document.documentElement; e = e.parentElement) {
      const cs = getComputedStyle(e);
      if (cs.visibility === 'hidden' || cs.display === 'none' || parseFloat(cs.opacity) === 0) return false;
    }
    return true;
  };
  const box = (r) => [(r.left + scrollX - ox) / scale, (r.top + scrollY) / scale, r.width / scale, r.height / scale];
  // Transforms (the boards draw some art scaled) do not show in computed styles: apply them.
  const tscale = el => { let k = 1; for (let e = el; e && e !== document.documentElement; e = e.parentElement) { const t = getComputedStyle(e).transform; if (t && t !== 'none') { const m = t.match(/matrix\(([^,]+),\s*([^,]+)/); if (m) k *= Math.hypot(parseFloat(m[1]), parseFloat(m[2])); } } return k; };
  const style = (el, withBox) => {
    const cs = getComputedStyle(el);
    const k = tscale(el);
    const px = v => (v === 'normal' ? v : Math.round(parseFloat(v) * k / scale * 100) / 100);
    // Geist's normal line height is 1.3 em, which Chromium rounds to whole pixels.
    const lh = cs.lineHeight === 'normal' ? Math.round(Math.round(parseFloat(cs.fontSize) * 1.3) * k / scale * 100) / 100 : px(cs.lineHeight);
    const s = {fs: px(cs.fontSize), lh, fw: cs.fontWeight, ls: cs.letterSpacing === 'normal' ? 0 : px(cs.letterSpacing),
               color: cs.color, opacity: cs.opacity};
    if (withBox) Object.assign(s, {bg: cs.backgroundColor, bgi: cs.backgroundImage === 'none' ? '' : 'image',
      radius: px(cs.borderTopLeftRadius), gap: (cs.display.includes('flex') || cs.display.includes('grid')) ? px(cs.columnGap === 'normal' ? '0' : cs.columnGap) + '/' + px(cs.rowGap === 'normal' ? '0' : cs.rowGap) : ''});
    return s;
  };
  const isBox = el => {
    const cs = getComputedStyle(el);
    return (cs.backgroundColor !== 'rgba(0, 0, 0, 0)' || cs.backgroundImage !== 'none' || parseFloat(cs.borderTopLeftRadius) > 0) && el !== root && el !== document.body;
  };
  const boxOf = el => { for (let e = el.parentElement; e && e !== root; e = e.parentElement) if (isBox(e)) return e; return null; };
  const ids = new Map(); let next = 0;
  const idOf = el => { if (!ids.has(el)) ids.set(el, next++); return ids.get(el); };
  const boxes = {};
  const addBox = el => { if (!el) return null; const id = idOf(el); if (!boxes[id] && visible(el)) { const st = style(el, true); for (const k of ['fs', 'lh', 'fw', 'ls', 'color']) delete st[k]; boxes[id] = {id, rect: box(el.getBoundingClientRect()), style: st, tag: el.tagName.toLowerCase()}; } return boxes[id] ? id : null; };
  for (const el of root.querySelectorAll('*')) {
    if (el.closest('svg') || el.closest('style') || el.closest('script') || el.closest('[aria-hidden="true"] svg')) continue;
    if (el.tagName === 'IMG') {
      if (!visible(el)) continue;
      const src = el.currentSrc || el.src;
      const st = style(el, true); for (const k of ['fs', 'lh', 'fw', 'ls', 'color', 'bg', 'bgi', 'gap']) delete st[k];
      items.push({kind: 'img', key: src.split('/').pop(), rect: box(el.getBoundingClientRect()), style: st, box: addBox(boxOf(el)), tag: 'img'});
      continue;
    }
    const own = [...el.childNodes].filter(n => n.nodeType === 3).map(n => n.textContent).join('');
    if (!norm(own)) continue;
    if (!visible(el)) continue;
    const key = norm(el.innerText || el.textContent);
    if (!key) continue;
    // The text's own glyph box: the union of its text nodes, leaving out icons and hidden spans.
    let L = Infinity, T = Infinity, R = -Infinity, B = -Infinity;
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (!norm(n.textContent) || n.parentElement.closest('svg')) continue;
      const range = document.createRange(); range.selectNodeContents(n);
      for (const r of range.getClientRects()) { if (r.width < 0.1) continue; L = Math.min(L, r.left); T = Math.min(T, r.top); R = Math.max(R, r.right); B = Math.max(B, r.bottom); }
    }
    if (L === Infinity) continue;
    items.push({kind: 'text', key, rect: box({left: L, top: T, width: R - L, height: B - T}), style: style(el, false), box: addBox(boxOf(el)), tag: el.tagName.toLowerCase()});
  }
  return {items, boxes, width: root.getBoundingClientRect().width / scale, scrollWidth: document.documentElement.scrollWidth};
}
"""

def img_name(src):
    m = re.search(r'([0-9a-f]{32})', src)
    if m and m.group(1) in HASH: return HASH[m.group(1)]
    return re.sub(r'(@2x)?(\.[0-9a-f]{8})?\.(jpg|webp|png)$', '', src)

def keyed(data):
    out = defaultdict(list)
    for it in data['items']:
        k = ('img', img_name(it['key'])) if it['kind'] == 'img' else ('text', it['key'])
        out[k].append(it)
    return out

def colour(v):
    m = re.findall(r'[\d.]+', v or '')
    return [float(x) for x in m] + ([1.0] if len(m) == 3 else [])

def style_diffs(a, b):
    """a: board, b: site. Returns a list of 'prop board->site'."""
    out = []
    for k in ('fs', 'lh', 'fw', 'ls', 'color', 'opacity', 'bg', 'bgi', 'radius', 'gap'):
        if k not in a or k not in b: continue
        x, y = a[k], b[k]
        if k in ('color', 'bg'):
            cx, cy = colour(x), colour(y)
            if len(cx) != len(cy) or any(abs(p - q) > (0.02 if i == 3 else 1.5) for i, (p, q) in enumerate(zip(cx, cy))):
                if not (k == 'bg' and cx[3:4] == [0] and cy[3:4] == [0]):
                    out.append('%s %s->%s' % (k, x, y))
        elif k == 'gap':
            if x != y and not (x == '' or y == ''):
                xs = [float(v) for v in x.split('/')]; ys = [float(v) for v in y.split('/')]
                if any(abs(p - q) > NUM_TOL for p, q in zip(xs, ys)): out.append('gap %s->%s' % (x, y))
        elif isinstance(x, (int, float)) and isinstance(y, (int, float)):
            if abs(x - y) > (0.01 if k == 'opacity' else NUM_TOL): out.append('%s %s->%s' % (k, x, y))
        elif str(x) != str(y):
            if k == 'opacity' and abs(float(x) - float(y)) <= 0.01: continue
            out.append('%s %s->%s' % (k, x, y))
    return out

def rect_diff(a, b):
    names = ('x', 'y', 'w', 'h')
    return ['%s %.0f->%.0f' % (n, p, q) for n, p, q in zip(names, a, b) if abs(p - q) > POS_TOL]

def short(s, n=48):
    s = s if len(s) <= n else s[:n - 1] + '…'
    return '"%s"' % s

def shifted(rect, shifts):
    """The board rect moved by the accepted shifts above it (an accepted text that is a line longer or shorter)."""
    dy = sum(e['dy'] for e in shifts if rect[1] >= e['from_y'])
    return [rect[0], rect[1] + dy, rect[2], rect[3]]

def compare(board, site, exceptions):
    shifts = [e['shift'] for e in exceptions if 'shift' in e]
    exceptions = [e for e in exceptions if 'match' in e]
    bk, sk = keyed(board), keyed(site)
    lines, accepted = [], []
    box_pairs = {}
    for k in list(bk) + [k for k in sk if k not in bk]:
        bl, sl = bk.get(k, []), sk.get(k, [])
        label = ('img ' + k[1]) if k[0] == 'img' else short(k[1])
        for i in range(max(len(bl), len(sl))):
            if i >= len(sl): lines.append((label, 'missing on page')); continue
            if i >= len(bl): lines.append((label, 'not on board')); continue
            a, b = bl[i], sl[i]
            if TRACE: TRACE.append((a['rect'][1], b['rect'][1] - shifted(a['rect'], shifts)[1], b['rect'][0] - a['rect'][0], label))
            d = rect_diff(shifted(a['rect'], shifts), b['rect']) + style_diffs(a['style'], b['style'])
            if d: lines.append((label, ', '.join(d)))
            if a['box'] is not None and b['box'] is not None: box_pairs.setdefault((a['box'], b['box']), label)
    seen_b, seen_s = set(), set()
    for (ba, sa), label in box_pairs.items():
        if ba in seen_b or sa in seen_s: continue
        seen_b.add(ba); seen_s.add(sa)
        A, B = board['boxes'][str(ba)], site['boxes'][str(sa)]
        d = rect_diff(shifted(A['rect'], shifts), B['rect']) + style_diffs(A['style'], B['style'])
        if d: lines.append(('box of ' + label, ', '.join(d)))
    kept = []
    for label, what in lines:
        reason = next((e['reason'] for e in exceptions if e['match'] in label and e.get('only', what) in what), None)
        (accepted if reason else kept).append((label, what, reason))
    return kept, accepted

def sanity(data, width):
    """Without a board: elements crossing the page edge, text crossing its box, text closer than 16 px to a card edge, and overlapping text."""
    out = []
    if data['scrollWidth'] > width + 0.5: out.append(('page', 'scrolls sideways: %d > %d' % (data['scrollWidth'], width)))
    texts = [it for it in data['items'] if it['kind'] == 'text']
    for it in data['items']:
        x, y, w, h = it['rect']
        if x < -0.5 or x + w > width + 0.5:
            out.append((short(it['key']) if it['kind'] == 'text' else 'img', 'crosses the page edge (x %.0f..%.0f)' % (x, x + w)))
        if it['kind'] == 'text' and it['box'] is not None:
            bx, by, bw, bh = data['boxes'][str(it['box'])]['rect']
            if bw < width - 1 and (x < bx - 0.5 or y < by - 0.5 or x + w > bx + bw + 0.5 or y + h > by + bh + 0.5):
                out.append((short(it['key']), 'crosses its card'))
    for i, a in enumerate(texts):
        for b in texts[i + 1:]:
            ax, ay, aw, ah = a['rect']; bx, by, bw, bh = b['rect']
            if min(ax + aw, bx + bw) - max(ax, bx) > 2 and min(ay + ah, by + bh) - max(ay, by) > 2:
                if a['key'] in b['key'] or b['key'] in a['key']: continue  # one holds the other
                out.append((short(a['key'], 30) + ' / ' + short(b['key'], 30), 'overlap'))
    return out

def main():
    args = sys.argv[1:]
    only = args[args.index('--only') + 1] if '--only' in args else ''
    widths = [int(w) for w in args[args.index('--widths') + 1].split(',')] if '--widths' in args else None
    exc_path = os.path.join(SITE, 'tools', 'board-exceptions.json')
    exceptions = json.load(open(exc_path)) if os.path.exists(exc_path) else []
    total = 0
    with sync_playwright() as p:
        try:
            browser = p.chromium.launch()
        except Exception:
            # Fall back to the newest headless shell already in Playwright's cache.
            import glob
            shells = sorted(glob.glob(os.path.expanduser('~/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell')))
            if not shells: raise
            browser = p.chromium.launch(executable_path=shells[-1])
        def measure(url, vw, scale, vh=900):
            page = browser.new_page(viewport={'width': vw, 'height': vh})
            page.goto(url); page.evaluate('document.fonts.ready')
            page.evaluate("""() => document.querySelectorAll('img[loading=lazy]').forEach(i => i.loading = 'eager')""")
            page.wait_for_load_state('load'); page.wait_for_timeout(150)
            data = page.evaluate(COLLECT, scale); page.close(); return data
        if widths:
            for w in widths:
                for name, path in PAGES.items():
                    if only and only not in name: continue
                    found = sanity(measure('file://' + os.path.join(SITE, path), w, 1), w)
                    # What the board itself shows (a number's font box reaching into its label, a caption
                    # set under its print) is the design, not a fault: only report what the board lacks.
                    folder, prefix, bw, vw = ('desktop', 'Site', 2880, 1440) if w >= 768 else ('mobile', 'Mob', 780, 390)
                    bpath = os.path.join(BOARDS, folder, prefix + name + '.html')
                    if not os.path.exists(bpath): bpath = os.path.join(BOARDS, 'desktop', 'Site' + name + '.html'); bw, vw = 2880, 1440
                    on_board = set(sanity(measure('file://' + bpath, bw, 2), vw)) if os.path.exists(bpath) else set()
                    same = [f for f in found if f in on_board]
                    found = [f for f in found if f not in on_board]
                    total += len(found)
                    print('%s @%d: %d%s' % (name, w, len(found), ', %d as on the board' % len(same) if same else ''))
                    for label, what in found: print('  %s: %s' % (label, what))
        else:
            for kind, folder, prefix, bw, vw in (('desktop', 'desktop', 'Site', 2880, 1440), ('mobile', 'mobile', 'Mob', 780, 390)):
                for name, path in PAGES.items():
                    bpath = os.path.join(BOARDS, folder, prefix + name + '.html')
                    if not os.path.exists(bpath) or (only and only not in prefix + name): continue
                    board = measure('file://' + bpath, bw, 2)
                    site = measure('file://' + os.path.join(SITE, path), vw, 1)
                    page_exc = [e for e in exceptions if e['page'] in (prefix + name, '*', name + '/' + kind)]
                    if '--trace' in args: TRACE[:] = [None]
                    kept, accepted = compare(board, site, page_exc)
                    if '--trace' in args:
                        for y, dy, dx, label in sorted(t for t in TRACE if t): print('  trace y %7.1f dy %+6.1f dx %+6.1f %s' % (y, dy, dx, label))
                        TRACE[:] = []
                    total += len(kept)
                    print('%s%s @%d: %d mismatches%s' % (prefix, name, vw, len(kept), ', %d accepted' % len(accepted) if accepted else ''))
                    for label, what, _ in kept: print('  %s: %s' % (label, what))
                    if '--accepted' in args:
                        for label, what, reason in accepted: print('  accepted %s: %s (%s)' % (label, what, reason))
        browser.close()
    print('total:', total)
    return 0 if total == 0 else 1

if __name__ == '__main__':
    sys.exit(main())
