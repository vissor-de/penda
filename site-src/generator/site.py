"""Writes penda.pro's pages and stylesheet from the boards' values. Run through site-src/build.py."""
import os, re, board, illus, lib
from html import escape
from lib import picture

SITE = lib.OUT
D = board.page(lib.D + 'desktop/SiteHome.html')

# ---------- SVG pieces from the boards ----------
def svg_copy(node, cls=None, keep_size=False):
    def attrs(n):
        out = []
        for k, v in n.attrs:
            if k == 'style': continue
            if n is node and k in ('width', 'height') and not keep_size: continue
            if n is node and k in ('role', 'aria-label', 'aria-hidden', 'xmlns'): continue
            out.append((k, v))
        if n is node:
            if cls: out.insert(0, ('class', cls))
            out.append(('aria-hidden', 'true'))
        return out
    return re.sub(r'>\s+<', '><', board.serialize(node, attrs))

big = {s.get('viewBox') + s.get('width', ''): s for s in D.find(lambda n: n.tag == 'svg' and n.get('width'))}
hands = [s for s in D.find(lambda n: n.tag == 'svg' and n.get('viewBox') == '0 0 1000 1000')]
BEAMS = svg_copy(big['0 0 2880 17062880'], 'beams')
HAND_L = svg_copy(hands[0])
HAND_R = svg_copy(hands[1])
BARS = svg_copy(big['0 0 677 270677'], 'bars only-d')
DOTS = svg_copy(big['0 0 837 920837'], 'dots only-d')

LOGO_D = 'M26.59,48.46c17.17-2.06,28.61-9.2,36.85-21.54,3.8-5.68,7.85-16.59,5.49-26.78-9.7-.79-20.51,1.86-29.36,5.5C11.75,17.09-.59,42.42.02,72.4l.91-.02c1.68-11.22,10.46-22.1,25.66-23.92Z'
def logo(label=None):
    a = 'role="img" aria-label="%s"' % label if label else 'aria-hidden="true"'
    return '<svg %s viewBox="0 0 69.63 72.4"><path d="%s" fill="#F5F5F7"/></svg>' % (a, LOGO_D)

def icon(paths, stroke='currentColor'):
    p = ''.join('<path d="%s"/>' % d for d in paths)
    return ('<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="%s" stroke-width="1.75" '
            'stroke-linecap="round" stroke-linejoin="round">%s</svg>' % (stroke, p))
APPLE = icon(['M8.286 7.008c-3.216 0 -4.286 3.23 -4.286 5.92c0 3.229 2.143 8.072 4.286 8.072c1.165 -.05 1.799 -.538 3.214 -.538c1.406 0 1.607 .538 3.214 .538s4.286 -3.229 4.286 -5.381c-.03 -.011 -2.649 -.434 -2.679 -3.23c-.02 -2.335 2.589 -3.179 2.679 -3.228c-1.096 -1.606 -3.162 -2.113 -3.75 -2.153c-1.535 -.12 -3.032 1.077 -3.75 1.077c-.729 0 -2.036 -1.077 -3.214 -1.077z',
              'M12 4a2 2 0 0 0 2 -2a2 2 0 0 0 -2 2'])
ARROW = icon(['M5 12l14 0', 'M13 18l6 -6', 'M13 6l6 6'])
MENU = icon(['M4 8h16', 'M4 16h16'])

# Download for Mac starts the download: every release carries its DMG under this fixed name (docs/RELEASING.md).
DMG = 'https://github.com/vissor-de/penda/releases/latest/download/Penda.dmg'
SOURCE = 'https://github.com/vissor-de/penda'

# ---------- Shared head, nav and footer ----------
NAV = [('materials/', 'Materials'), ('hands/', 'Hands'), ('colour/', 'Colour'), ('export/', 'Export')]

def head(root, path, title, desc):
    global PAGE_PATH; PAGE_PATH = path
    url = 'https://penda.pro/' + path
    return f'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{escape(title)}</title>
<meta name="description" content="{escape(desc)}">
<link rel="canonical" href="{url}">
<meta name="theme-color" content="#050506">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Penda">
<meta property="og:url" content="{url}">
<meta property="og:title" content="{escape(title)}">
<meta property="og:description" content="{escape(desc)}">
<meta property="og:image" content="https://penda.pro/assets/img/og.jpg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="Oil on water, painted in Penda">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="{escape(title)}">
<meta name="twitter:description" content="{escape(desc)}">
<meta name="twitter:image" content="https://penda.pro/assets/img/og.jpg">
<link rel="icon" href="{root}favicon.svg" type="image/svg+xml">
<link rel="icon" href="{root}favicon-32.png" type="image/png" sizes="32x32">
<link rel="apple-touch-icon" href="{root}apple-touch-icon.png">
<link rel="preload" href="{root}assets/fonts/Geist-Regular.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="{root}assets/fonts/Geist-Medium.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="{root}assets/fonts/Geist-SemiBold.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="{root}assets/css/site.css">
<script src="{root}assets/js/menu.js" defer></script>
</head>
<body>
<a class="skip" href="#main">Skip to content</a>
<div class="page">
'''

def nav(root, current=None):
    links = ''.join('<a href="%s%s"%s>%s</a>' % (root, href, ' aria-current="page"' if href == current else '', name) for href, name in NAV)
    mlinks = ''.join('<a href="%s%s"%s>%s</a>' % (root, href, ' aria-current="page"' if href == current else '', name)
                     for href, name in NAV + [('download/', 'Download')])
    return f'''<header>
<nav class="nav glass" aria-label="Main">
<a class="nav-logo" href="{root or './'}" aria-label="Penda home"><img src="{root}assets/img/symbol-colour.svg" alt="Penda" width="28" height="28"></a>
<div class="nav-links">{links}</div>
<div class="nav-end">
<a class="nav-cta" href="{root}download/">{APPLE}Download</a>
<a class="nav-menu" href="#site-links" aria-label="Menu" aria-controls="menu" aria-expanded="false">{MENU}</a>
</div>
</nav>
<div class="menu glass" id="menu">{mlinks}</div>
</header>
'''

CHIPS = [('water', 'Water'), ('oil-on-water', 'Oil on water'), ('honey', 'Honey'), ('milk-in-tea', 'Milk in tea'), ('ebru', 'Ebru'),
         ('nonpareil', 'Nonpareil'), ('suminagashi', 'Suminagashi'), ('watercolour-glaze', 'Glaze'), ('paper-wash', 'Paper wash'),
         ('combed-marbling', 'Combed')]

def footer(root, closing='watercolour-glaze', with_chips=True):
    chips = ''.join('<a class="chip" href="%smaterials/">%s<span>%s</span></a>' % (root, picture(n, '', '', '100px', root), name)
                    for n, name in CHIPS)
    close = ''
    if closing:
        close = f'''<div class="closing">{picture(closing, '', '', '(max-width: 767.98px) 100vw, (max-width: 1440px) 89vw, 1280px', root)}
<div class="closing-in">{logo()}
<h2>Paint something real tonight.</h2>
<p>Free and open source. Runs on any Mac with Apple silicon.</p>
<div class="btn-row"><a class="btn btn-primary" href="{DMG}">{APPLE}Download for Mac</a><a class="btn btn-secondary" href="{root}materials/">See the materials</a></div>
</div>
</div>
'''
    plain = '' if closing else ' foot-plain'
    chips_html = f'''<div class="chips-block only-d">
<div class="chips-head"><h2 class="chips-title">Every material, its own physics.</h2><a class="more" href="{root}materials/">All materials{ARROW}</a></div>
<div class="chips">{chips}</div>
</div>
''' if with_chips else ''
    def cur(html):
        return re.sub(r'<a href="%s%s">' % (re.escape(root), re.escape(PAGE_PATH)), '<a href="%s%s" aria-current="page">' % (root, PAGE_PATH), html) if PAGE_PATH else html
    return cur(f'''</main>
<footer class="foot{plain}">
{close}{chips_html}<div class="foot-grid">
<div class="foot-brand">{logo()}<p>A painting studio for the Mac, where ink, oil and paint move like the real thing.</p><p>macOS 26 or later. Apple silicon.</p></div>
<nav class="foot-cols" id="site-links" aria-label="Site">
<div class="foot-col"><h3>Studio</h3><a href="{root}materials/">Materials</a><a href="{root}hands/">Hands</a><a href="{root}colour/">Colour</a><a href="{root}export/">Export</a></div>
<div class="foot-col"><h3>Get Penda</h3><a href="{root}download/">Download</a><a href="{root}requirements/">What you need</a><a href="{root}releases/">Release notes</a></div>
<div class="foot-col"><h3>Help</h3><a href="{root}help/">Getting started</a><a href="{root}hands/">Hand guide</a><a href="mailto:hi@vissor.de">Contact</a></div>
<div class="foot-col"><h3>Legal</h3><a href="{root}privacy/">Privacy</a><a href="{root}terms/">Terms</a><a href="{SOURCE}">Source code</a><a href="https://vissor.de/legal-notice">Legal notice</a></div>
</nav>
</div>
<div class="foot-bottom"><p>© 2026 <a href="https://vissor.de">Vissor</a>, Penda. All rights reserved.</p><p class="version">Penda 1.0 for macOS 26</p></div>
</footer>
</div>
</body>
</html>
''')

def write(path, html):
    full = os.path.join(SITE, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    open(full, 'w').write(html)

# ---------- Home ----------
sheet = illus.Sheet('u', '--p')
mac_node = D.find(lambda n: 'width:3840px;height:2342px' in (n.get('style') or '').replace(' ', ''))[0]
col_node = D.find(lambda n: 'width:3840px;height:2160px' in (n.get('style') or '').replace(' ', ''))[0]
for n in mac_node.walk():
    if n.tag == 'img': n._sizes = '(max-width: 767.98px) 77vw, (max-width: 1440px) 60vw, 858px'
for n in col_node.walk():
    if n.tag == 'img': n._sizes = '(max-width: 1440px) 49vw, 704px'
MAC = illus.convert(mac_node, sheet, 'mac-draw', prefix='')
MAC = MAC.replace('loading="lazy" decoding="async"', 'fetchpriority="high"', 1)
APP = illus.convert(col_node, sheet, 'app-draw', prefix='')

def stat_thumbs():
    order = ['water', 'oil-on-water', 'honey', 'milk-in-tea', 'ebru', 'nonpareil', 'suminagashi', 'watercolour-glaze', 'paper-wash', 'combed-marbling', 'ink-in-water']
    d = ''.join(picture(n, '', 'tall' if i % 2 else '', '64px', '') for i, n in enumerate(order))
    morder = ['water', 'hero-oil', 'honey', 'milk-in-tea', 'ebru', 'nonpareil', 'suminagashi', 'watercolour-glaze']
    m = ''.join(picture(n, '', 'short' if i % 2 else '', '25vw', '') for i, n in enumerate(morder))
    return '<div class="thumbs only-d">%s</div><div class="thumbs-m only-m">%s</div>' % (d, m)

def note(d, b, text, dot, line, box, width):
    return ('<span class="note-dot" style="left:calc(var(--d) * %s);top:calc(var(--d) * %s)"></span>' % dot
            + '<span class="note-line" style="left:calc(var(--d) * %s);top:calc(var(--d) * %s)"></span>' % line
            + '<p class="note" style="left:calc(var(--d) * %s);top:calc(var(--d) * %s);width:calc(var(--d) * %s)"><b>%s</b><span>%s</span></p>' % (box + (width, b, text)))

home = head('', '', 'Penda: real ink, your hands. A painting studio for the Mac',
            'A painting studio for the Mac where water, oil, honey and marbling paint move like the real thing. Paint with a mouse, a trackpad, or your hands in the air. Free and open source.')
home += nav('')
home += f'''<main id="main">
<section class="intro" aria-labelledby="title">
<h1 id="title">Real ink.<br class="only-m"> Your hands.</h1>
<p class="lead"><span class="only-d">A painting studio for the Mac where water, oil, honey and marbling paint move like the real thing. Paint with a mouse, a trackpad, or just your hands in the air.</span><span class="only-m">A painting studio for the Mac where water, oil, honey and marbling paint move like the real thing.</span></p>
<div class="btn-row"><a class="btn btn-primary" href="{DMG}">{APPLE}Download for Mac</a><a class="btn btn-secondary" href="materials/">See the materials</a></div>
</section>
<div class="hero" role="img" aria-label="Penda on a MacBook, oil on water on the screen, painted by two hands in the air in front of the camera">
<div class="hero-in" aria-hidden="true">
<div class="hero-glow">{picture('hero-glow', '', '', '(max-width: 1440px) 84vw, 1201px', '')}</div>
<div class="mac">{MAC}</div>
<span class="cursor-glow cursor-blue"></span><span class="cursor-ring cursor-blue"></span>
<span class="cursor-glow cursor-peach"></span><span class="cursor-ring cursor-peach"></span>
{BEAMS}
<div class="glass-hand hand-l">{HAND_L}</div>
<div class="glass-hand hand-r">{HAND_R}</div>
</div>
</div>

<section class="stats" aria-label="Penda in numbers">
<div class="stats-grid">
<div class="stat stat-wide"><div class="stat-text"><p class="stat-num">11</p><p class="stat-label">materials</p><p class="stat-desc"><span class="only-d">From water and oil to ebru, suminagashi and paper. Each runs its own simulation.</span><span class="only-m">Water and oil to ebru, suminagashi and paper.</span></p></div>{stat_thumbs()}</div>
<div class="stat"><div class="stat-text"><p class="stat-num">120</p><p class="stat-label">frames a second</p><p class="stat-desc"><span class="only-d">Live simulation on the Mac's GPU, smooth on ProMotion.</span><span class="only-m">Live on the GPU.</span></p></div>{BARS}</div>
<div class="stat">{DOTS}<div class="stat-text"><p class="stat-num">255</p><p class="stat-label"><span class="only-d">colours in one bath</span><span class="only-m">colours</span></p><p class="stat-desc"><span class="only-d">For marbling, every colour kept apart.</span><span class="only-m">In one marbling bath.</span></p></div></div>
<div class="stat stat-wide"><div class="stat-text"><p class="stat-num">A3</p><p class="stat-label">at 300 dpi</p><p class="stat-desc"><span class="only-d">Print export, rendered again from the physics at full size. Never upscaled.</span><span class="only-m">Print export rendered again from the physics, never upscaled.</span></p></div>
<div class="sheet only-d" aria-hidden="true">{picture('watercolour-glaze', '', '', '165px', '')}<span class="sheet-w">297 mm</span><span class="sheet-h"><span>420 mm</span></span><span class="sheet-px">3508 × 4961 px</span></div></div>
</div>
</section>

<section aria-labelledby="hands">
<div class="head"><div class="head-in"><h2 id="hands">Paint in the air.</h2>
<p class="lead narrow"><span class="only-d">Penda reads your hands through the Mac's camera. No gloves, no extra hardware, and nothing leaves your Mac.</span><span class="only-m">Raise your hand, pinch to drop ink, move to stir. The Mac's camera is the brush.</span></p></div></div>
<div class="demo-wrap"><div class="demo"><div class="demo-in">
{picture('ink-in-water', 'Ink plumes in clear water, painted in Penda', 'demo-img', '(max-width: 767.98px) 90vw, (max-width: 1440px) 89vw, 1280px', '')}
<div class="only-d" aria-hidden="true"><span class="pinch"><span></span><span></span></span><span class="tip"></span></div>
<div class="only-d">{note('', 'Pinch', 'Thumb meets finger: ink drops where you point.', (279, 422), (297, 430.5), (372, 403), 380)}
{note('', 'Your fingertip', 'Tracked about 60 times a second, smoothed with a One Euro filter.', (784.5, 329), (802.5, 337.5), (877.5, 310), 350)}
{note('', 'Stir', 'Pinch and move, and the water follows your hand.', (823, 610), (748, 618.5), (428, 591), 320)}</div>
<div class="only-m" aria-hidden="true"><span class="m-cursor-glow cursor-blue"></span><span class="m-cursor cursor-blue"></span><span class="m-cursor-glow cursor-peach"></span><span class="m-cursor cursor-peach"></span></div>
</div></div></div>
</section>

<section aria-labelledby="physics">
<div class="head"><div class="head-in"><h2 id="physics">Not a filter. Physics.</h2>
<p class="lead"><span class="only-d">Every drop in a marbling bath pushes all the paint before it outward, and the total area never changes. Penda computes it exactly, the way a mathematician would draw it.</span><span class="only-m">Every drop pushes the paint around it, the way it does on a marbling bath.</span></p></div></div>
<div class="wide"><div class="wide-in">
{picture('marbling-ebru', 'Ebru stone marbling painted in Penda', 'wide-img', '(max-width: 767.98px) 90vw, (max-width: 1440px) 89vw, 1280px', '')}
<div class="only-d">{note('', 'Area-preserving drop', 'P′ = C + (P − C) · √(1 + r² / |P − C|²)', (375, 387), (393, 395.5), (468, 368), 450)}
{note('', 'Every drop pushes the last', 'Older paint is squeezed into rings, never covered.', (1091.5, 279), (1016.5, 287.5), (636.5, 260), 380)}
{note('', 'Nothing is lost', 'Each colour keeps its area within 0.1%.', (247, 502), (265, 510.5), (340, 483), 350)}
{note('', 'Clean edges', 'Boundaries resolved with 8 samples, sharp at any zoom.', (592.5, 120.5), (610.5, 129), (685.5, 101.5), 380)}</div>
</div></div>
<div class="formula only-m"><p>The drop equation</p><p>P′ = C + (P − C)·√(1 + r²/|P − C|²)</p></div>
</section>

<section aria-labelledby="materials">
<div class="head"><div class="head-in"><h2 id="materials">Eleven materials.</h2>
<p class="lead only-d">Liquids that bloom and fold, marbling baths, and papers that dry like paper. Each one is its own simulation.</p></div></div>
<div class="mats-wrap">
<div class="mats only-d">
''' + ''.join('<a class="mat" href="materials/">%s<span>%s</span></a>\n' % (picture(n, alt, '', '(max-width: 1100px) 30vw, 243px', ''), name) for n, alt, name in [
    ('water', 'Water painted in Penda', 'Water'), ('oil-on-water', 'Oil on water painted in Penda', 'Oil on water'),
    ('honey', 'Honey painted in Penda', 'Honey'), ('milk-in-tea', 'Milk in tea painted in Penda', 'Milk in tea'),
    ('suminagashi', 'Suminagashi painted in Penda', 'Suminagashi')]) + f'''</div>
<div class="mats-more only-d"><a class="btn btn-secondary" href="materials/">See all materials</a></div>
<div class="mats-m only-m">
''' + ''.join('<a class="matc" href="materials/">%s<span>%s</span></a>\n' % (picture(n, '', '', '45vw', ''), name) for n, name in [
    ('water', 'Water'), ('hero-oil', 'Oil'), ('honey', 'Honey'), ('milk-in-tea', 'Milk in tea'), ('ebru', 'Ebru'), ('watercolour-glaze', 'Paper')]) + f'''</div>
</div>
</section>

<section class="only-d" aria-labelledby="colour">
<div class="head"><h2 id="colour">Any colour. Real pigment.</h2>
<p class="lead">Pick any colour and it behaves like the nearest real pigment: it granulates, stains or lifts on paper, and sinks or floats in water.</p></div>
<div class="app-wrap"><div class="app-card glass"><div class="app-frame" role="img" aria-label="Penda's colour sheet open over watercolour washes on paper"><div aria-hidden="true">{APP}</div></div></div></div>
</section>
'''
home += footer('')
write('index.html', home)

# ---------- Download ----------
dl = head('../', 'download/', 'Download Penda for Mac',
          'Download Penda 1.0.0 for the Mac: free and open source, GPL-3.0. macOS 26 or later, Apple silicon. 8.4 MB.')
dl += nav('../', 'download/')
dl += f'''<main id="main">
<section class="dl-intro" aria-labelledby="title">
{logo()}
<h1 id="title">Download Penda.</h1>
<p class="lead">The full studio for the Mac: every material, your hands, any colour, and print-ready export.</p>
<div class="btn-row"><a class="btn btn-primary" href="{DMG}">{APPLE}Download for Mac</a></div>
<p class="dl-meta">Free and <a href="{SOURCE}">open source on GitHub</a>, GPL-3.0. Version 1.0.0. macOS 26 or later. Apple silicon. 8.4 MB.</p>
</section>
<div class="dl-picture">{picture('marbling-ebru', 'Marbling painted in Penda', '', '(max-width: 767.98px) 100vw, (max-width: 1440px) 89vw, 1280px', '../')}</div>
<section class="dl-section" aria-labelledby="minute">
<h2 id="minute">Painting in a minute.</h2>
<ol class="steps">
<li class="step"><p class="step-num">01</p><h3>Download</h3><p>One file, 8.4 MB.</p></li>
<li class="step"><p class="step-num">02</p><h3>Drag to Applications</h3><p><span class="only-d">Open the download and drag Penda into Applications.</span><span class="only-m">Drag Penda into Applications.</span></p></li>
<li class="step"><p class="step-num">03</p><h3>Open and paint</h3><p><span class="only-d">The first time, go to System Settings, Privacy and Security, and click Open Anyway. No account needed.</span><span class="only-m">First time: System Settings, Privacy and Security, Open Anyway.</span></p></li>
</ol>
<div class="links only-d">
<a class="link-card" href="../requirements/"><div><h3>What you need</h3><p>Every Apple silicon Mac with macOS 26.</p></div>{ARROW}</a>
<a class="link-card" href="../releases/"><div><h3>Release notes</h3><p>What's new in 1.0.</p></div>{ARROW}</a>
<a class="link-card" href="{SOURCE}"><div><h3>Source code</h3><p>GPL-3.0, on GitHub.</p></div>{ARROW}</a>
</div>
</section>
<section class="dl-section" aria-labelledby="first-launch">
<h2 id="first-launch">First launch.</h2>
<ol class="steps steps-4">
<li class="step"><p class="step-num">01</p><h3>Install</h3><p>Open the DMG and drag Penda to Applications.</p></li>
<li class="step"><p class="step-num">02</p><h3>Open Penda</h3><p>macOS says it cannot verify the developer, because Penda is not notarized.</p></li>
<li class="step"><p class="step-num">03</p><h3>Open Anyway</h3><p>Open System Settings › Privacy &amp; Security, scroll down, and click <b>Open Anyway</b> next to Penda.</p></li>
<li class="step"><p class="step-num">04</p><h3>Confirm once</h3><p>Confirm with your password once. After that Penda opens normally.</p></li>
</ol>
<p class="dl-note">Hand control is experimental.</p>
</section>
'''
dl += footer('../', closing=None)
write('download/index.html', dl)

exec(open(lib.SRC + 'generator/pages.py').read())

# ---------- Stylesheet ----------
ONLY = '/* ---------- Desktop-only and mobile-only content'
base = open(lib.SRC + 'styles/base.css').read()
assert ONLY in base
css = base.replace(ONLY, open(lib.SRC + 'styles/pages.css').read() + '\n' + ONLY) + sheet.css() + '\n' + nsheet.css() + '\n'
write('assets/css/site.css', css)
print('ok', len(home), len(dl), len(css), len(sheet.order))
