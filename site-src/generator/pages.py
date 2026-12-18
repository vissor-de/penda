# WB2: the nine inner pages. Run by build.py (exec), so head, nav, footer, write, picture, logo,
# icon, APPLE, ARROW, SOURCE, RELEASES, sheet, illus, board, lib and escape are in scope.
import re as _re

LICENCE = 'https://github.com/vissor-de/penda/blob/main/LICENSE'
RELEASE_TAG = 'https://github.com/vissor-de/penda/releases/tag/v1.0.0'
R = '../'
BOARDS = {}
def bpage(name):
    if name not in BOARDS: BOARDS[name] = board.page(lib.D + name + '.html')
    return BOARDS[name]
def _st(n): return (n.get('style') or '').replace(' ', '')
def bfind(name, *subs):
    return bpage(name).find(lambda n: all(s in _st(n) for s in subs))

def dm(d, m):
    """Desktop and mobile wording, when the boards differ."""
    if d == m: return d
    return '<span class="only-d">%s</span><span class="only-m">%s</span>' % (d, m)

def intro(label, title, lead, extra='', cls=''):
    return ('<section class="pg%s" aria-labelledby="title">\n<p class="pg-label">%s</p>\n<h1 id="title">%s</h1>\n'
            '<p class="lead">%s</p>%s\n</section>\n' % (cls, label, title, lead, extra))

def sh(title, p=None, num=None, hid=None):
    n = '<p class="sh-num">%s</p>' % num if num else ''
    i = ' id="%s"' % hid if hid else ''
    pp = '<p>%s</p>' % p if p else ''
    return '<div class="sh">%s<h2%s>%s</h2>%s</div>\n' % (n, i, title, pp)

def tags(items, large=False):
    # A tag written '-NAME' is desktop only, as on the boards.
    return '<div class="tags%s">%s</div>' % (' tags-l' if large else '', ''.join('<span class="tag only-d">%s</span>' % t[1:] if t.startswith('-') else '<span class="tag">%s</span>' % t for t in items))

def pcard(img, alt, title, text, tg=(), sizes='(max-width: 767.98px) 90vw, (max-width: 1440px) 30vw, 419px', even=False, large=False):
    return ('<article class="pcard%s">%s<div class="pcard-text"><h3>%s</h3><p>%s</p>%s</div></article>\n'
            % (' pcard-even' if even else '', picture(img, alt, '', sizes, R), title, text, tags(tg, large) if tg else ''))

def stage(node, w, h, label, cls=''):
    """A board drawing, rebuilt with classes and scaled to the stage's width."""
    for n in node.walk():
        if n.tag == 'img': n._sizes = '(max-width: 767.98px) 100vw, (max-width: 1440px) 100vw, 1440px'
    inner = illus.convert(node, sheet, 'draw', prefix=R)
    return ('<div class="stage %s" role="img" aria-label="%s" style="aspect-ratio:%s / %s;--w:%s"><div aria-hidden="true">%s</div></div>\n'
            % (cls, escape(label), w, h, w, inner))

def shift(node, dx, dy):
    """Moves a board element by (dx, dy) in 1x px, so it can sit in a smaller frame."""
    s = node.get('style') or ''
    def mv(prop, d, s):
        # A unitless 0 (left:0) is a position too: it has to move like any px value.
        m = _re.search(r'(^|;)\s*%s\s*:\s*(-?[\d.]+)(px|(?=\s*(;|$)))' % prop, s)
        if not m: return s
        v = float(m.group(2)) + 2 * d
        return s[:m.start(2)] + ('%gpx' % v) + s[m.end(3):]
    s = mv('left', dx, s); s = mv('top', dy, s)
    node.set('style', s)
    return node

# The 'n' sheet: drawings in plain px (number cards), from the same converter.
nsheet = illus.Sheet('n', None)

# ======================================================================================== Materials
JUMP = [('water', 'Water', 'liquids'), ('hero-oil', 'Oil', 'liquids'), ('honey', 'Honey', 'liquids'), ('milk-in-tea', 'Milk', 'liquids'),
        ('marbling-ebru', 'Ebru', 'marbling'), ('nonpareil', 'Combing', 'marbling'), ('suminagashi', 'Sumi', 'marbling'),
        ('combed-marbling', 'Comb pull', 'marbling'), ('watercolour-glaze', 'Glaze', 'paper'), ('paper-wash', 'Washes', 'paper'),
        ('ink-in-water', 'Ink', 'paper')]
jump = ''.join('<a href="#%s">%s<span>%s</span></a>' % (a, picture(n, '', '', '84px', R), t) for n, t, a in JUMP)
jump += '<a class="only-m" href="#marbling">%s<span>Stone</span></a>' % picture('ebru', '', '', '70px', R)

FLOW = [('water', 'Water', 'Thin', 'Inks bloom and curl in seconds.'), ('milk-in-tea', 'Milk in tea', 'Light', 'Colour clouds and drifts slowly.'),
        ('hero-oil', 'Oil on water', 'Floating', 'Drops ride on top and merge.'), ('honey', 'Honey', 'Heavy', 'Colour folds over itself, slowly.')]
flow = ''.join('<div class="flow-item"><div class="flow-pic">%s</div><div><span class="tag">%s</span><h3>%s</h3><p>%s</p></div></div>' % (picture(n, name, '', '(max-width: 767.98px) 90px, 210px', R), t, name, d)
               for n, name, t, d in FLOW)

def wpic(img, alt, title, text, tg):
    return ('<div class="wpic">%s<div class="cap"><h3>%s</h3><p>%s</p>%s</div></div>\n'
            % (picture(img, alt, 'wimg', '(max-width: 767.98px) 100vw, (max-width: 1440px) 89vw, 1280px', R), title, text, tags(tg)))

mat = head(R, 'materials/', 'Materials. Penda', 'Eleven materials, each its own simulation on the Mac\'s GPU: water, oil on water, honey, milk in tea, marbling, suminagashi, watercolour paper, rice paper, canvas, linen and silk.')
mat += nav(R, 'materials/')
mat += '<main id="main">\n' + intro('Materials', 'Eleven materials.<br class="only-d"> Real physics.',
    dm("Every material runs its own simulation on the Mac's GPU. Each picture here is an untouched render from the app.", "Every material runs its own simulation on the Mac's GPU."),
    '\n<nav class="jump" aria-label="Materials on this page">%s</nav>' % jump, ' pg-75')
mat += '<section class="sec sec-plain" aria-labelledby="liquids" id="liquids-s">\n' + sh('Liquids', dm('Colour that floats, sinks, folds and curls, the way it does in a glass.', 'Colour that floats, sinks, folds and curls.'), '01', 'liquids')
mat += '<div class="flow"><div class="flow-in">%s</div></div>\n' % flow
mat += '<div class="after">' + wpic('water', 'Inks in water painted in Penda', 'Water', 'Inks bloom, sink and curl through clear water.', ['Blooms', 'Sinks', 'Curls']) + '</div>'
mat += '<div class="under cards cards-3">\n'
mat += pcard('hero-oil', 'Oil on water painted in Penda', 'Oil on water', 'Drops float, merge and keep their own colour.', ['Floats', 'Merges'])
mat += pcard('honey', 'Colour in honey painted in Penda', 'Honey', 'Slow, heavy colour that folds over itself.', ['Slow', 'Folds'])
mat += pcard('milk-in-tea', 'Milk in tea painted in Penda', 'Milk in tea', dm('Light colours cloud and swirl, dark ones sink.', 'Light colours cloud and swirl.'), ['Clouds', 'Swirls'])
mat += '</div>\n</section>\n'
mat += '<section class="sec sec-plain" aria-labelledby="marbling">\n' + sh('Marbling', dm('Paint floats on size. Each drop and comb moves all that came before.', 'Every drop and comb moves all that came before.'), '02', 'marbling')
mat += '<div class="after">' + wpic('marbling-ebru', 'Ebru marbling painted in Penda', 'Ebru', 'Every drop pushes the last into rings.', ['Drops', 'Rings', '255 colours']) + '</div>'
mat += '<div class="under cards cards-3">\n'
mat += pcard('nonpareil', 'Combed marbling painted in Penda', 'Combing', 'Combs and rakes draw paint into fine lines.', ['Comb', 'Rake'])
mat += pcard('suminagashi', 'Suminagashi painted in Penda', 'Suminagashi', 'Rings of ink and clear water, drifting.', ['Ink', 'Drift'])
mat += pcard('combed-marbling', 'Comb pull painted in Penda', 'Comb pull', dm('One pull drags every band into pointed arches.', 'One pull drags every band into arches.'), ['-One pull', 'Arches'])
mat += '</div>\n</section>\n'
ALSO = [('Rice paper', 'Surface'), ('Canvas and linen', 'Surface'), ('Brushes', 'Tool'), ('Palette knife', 'Tool'), ('Ink pen and pencil', 'Tool'), ('Blotting paper', 'Tool')]
mat += '<section class="sec sec-plain" aria-labelledby="paper">\n' + sh('Paper and canvas', dm('Pigment that soaks in, granulates and dries the way paint does on paper.', 'Pigment that soaks in, granulates and dries.'), '03', 'paper')
mat += '<div class="after">' + wpic('watercolour-glaze', 'Watercolour glazes painted in Penda', 'Watercolour paper', 'Glazes stay transparent and granulate as they dry.', ['Glazes', 'Granulates', '-Dries']) + '</div>'
mat += '<div class="under cards cards-3">\n'
mat += pcard('paper-wash', 'Watercolour washes painted in Penda', 'Washes', 'Wet strokes melt into one even sheet.', ['Wet in wet', '-Blooms'])
mat += pcard('ink-in-water', 'Ink dropped by hand in Penda', 'Ink in water', 'Pinch in the air and ink falls where you point.', ['Hands', '-Ink'])
mat += '<div class="also only-d"><h3>Also in Penda</h3><ul>%s</ul></div>\n' % ''.join('<li><span>%s</span><span>%s</span></li>' % a for a in ALSO)
mat += '</div>\n</section>\n'
mat += footer(R, closing='nonpareil', with_chips=False)
write('materials/index.html', mat)

# ======================================================================================== Hands
H = 'desktop/SiteHands'; HM = 'mobile/MobHands'
hero_d = bfind(H, 'width:2880px;height:1560px')[0]
hero_m = bfind(HM, 'height:820px', 'border-radius:40px')[0]
EXPERIMENTAL = 'Hand control is experimental: it works, and it is still being tuned.'

def move_card(card, num, title, text_d, text_m):
    kids = card.els()
    hand_svg = [k for k in kids if k.find(lambda n: n.tag == 'svg' and n.get('viewBox') == '0 0 1000 1000')][0]
    svg = hand_svg.find(lambda n: n.tag == 'svg')[0]
    marks = [k for k in kids if k is not hand_svg and not (k.tag == 'div' and 'bottom:64px' in _st(k))]
    cw = (1280 - 24) / 3
    marks_html = ''.join(illus.convert(shift(m, -(cw / 2 - 195), -20), sheet, root=False, prefix=R) for m in marks)
    return ('<article class="fcard fcard-move"><div class="fcard-art"><div class="move-art" aria-hidden="true"><div class="move-in">%s<div class="only-d">%s</div></div></div></div>'
            '<div class="fcard-text"><p class="step-num">%s</p><h3>%s</h3><p>%s</p></div></article>\n'
            % (svg_copy(svg), marks_html, num, title, dm(text_d, text_m)))

def num_card(card, num, label_d, label_m, text_d, text_m):
    art = [k for k in card.els() if not (k.tag == 'div' and 'top:64px' in _st(k) and 'left:64px' in _st(k))]
    art_html = ''.join(illus.convert(k, nsheet, root=False, prefix=R) for k in art)
    return ('<article class="ncard"><div class="ncard-art only-d" aria-hidden="true">%s</div><div class="ncard-text"><p class="ncard-num">%s</p><h3>%s</h3><p>%s</p></div></article>\n'
            % (art_html, num, dm(label_d, label_m), dm(text_d, text_m)))

moves = bfind(H, 'height:1180px', 'border-radius:48px')
nums = bfind(H, 'height:760px', 'border-radius:48px')
hands = head(R, 'hands/', 'Hands. Penda', "Paint with your hands through the Mac's camera: point, pinch to drop ink, move to stir. No gloves, no extra hardware, and nothing leaves your Mac. Hand control is experimental.")
hands += nav(R, 'hands/')
hands += '<main id="main">\n' + intro('Hands', 'Your hands are the brush.',
    dm("Penda watches your hands through the Mac's camera. No gloves, no extra hardware, nothing leaves your Mac.", "Penda watches your hands through the Mac's camera. Nothing leaves your Mac."),
    '\n<p class="dl-meta">%s</p>' % EXPERIMENTAL)
hands += '<div class="only-d after-70">' + stage(hero_d, 1440, 780, 'Two glass hands painting ink in water, with a small view of what the camera sees and the labels Pinch to drop ink and Move while pinching to stir', 'stage-col') + '</div>'
hands += '<div class="only-m stage-m">' + stage(hero_m, 350, 410, 'Two glass hands painting ink in water') + '</div>'
hands += '<section class="sec" aria-labelledby="moves">\n' + sh('Three moves. That\'s all.', dm('No menus in the air. Point to aim, pinch to paint, move to stir.', 'Point to aim, pinch to paint, move to stir.'), hid='moves')
hands += '<div class="after cards cards-3 fcard-grid">\n'
hands += move_card(moves[0], '01', 'Raise your hand', 'A glass marker follows your index fingertip, mirrored like a reflection.', 'A glass marker follows your fingertip.')
hands += move_card(moves[1], '02', 'Pinch to drop ink', 'Bring thumb and finger together. The harder you pinch, the more ink falls.', 'The harder you pinch, the more ink falls.')
hands += move_card(moves[2], '03', 'Pinch and move to stir', 'Drag through the liquid. Two hands paint two strokes at once.', 'Two hands paint two strokes at once.')
hands += '</div>\n</section>\n'
hands += '<section class="sec" aria-labelledby="steady">\n' + sh('Steady as a stylus.', dm('The camera sees 30 to 60 frames a second. Penda fills the gaps, so strokes stay smooth at 120.', 'The camera sees 30 to 60 frames a second. Penda fills the gaps.'), hid='steady')
hands += '<div class="after cards cards-2 cards-n ncards">\n'
hands += num_card(nums[0], '1 ms', 'between points', 'between points', 'Your hand is followed every millisecond between camera frames, so fast strokes stay smooth.', 'Smooth fast strokes.')
hands += num_card(nums[1], '21', 'points per hand', 'points per hand', "Every joint of every finger, tracked on the Mac's own chip.", 'Every joint, on device.')
hands += num_card(nums[2], '2', 'hands, two strokes', 'hands', 'Paint with both hands at once, each with its own colour.', 'Two strokes at once.')
hands += num_card(nums[3], '0', 'frames leave your Mac', 'frames leave', 'The camera picture never leaves your Mac. No account, nothing uploaded.', 'No upload, no account.')
hands += '</div>\n</section>\n'
hands += footer(R, closing='water')
write('hands/index.html', hands)

# ======================================================================================== Colour
C = 'desktop/SiteColour'; CM = 'mobile/MobColour'
chero_d = bfind(C, 'height:1567px', 'border-radius:56px')[0]
chero_m = bfind(CM, 'height:393px', 'border-radius:24px')[0]
# The watercolour paper library as the app ships it (PendaEngine Palettes.swift), with the first of
# the app's own tags for each (PaintColour.tags(): Granulates, Staining, else Lifts on paper).
PIGMENTS = [('Ultramarine', '2A3F9E', 'Granulates'), ('Alizarin crimson', 'B3263E', 'Staining'), ('Raw sienna', 'C27A2C', 'Granulates'),
            ('Chinese white', 'FAF9F4', 'Lifts'), ('Burnt sienna', '8A3B1F', 'Granulates'), ('Cerulean', '2A7AB8', 'Granulates'),
            ('Phthalo blue', '0F4C81', 'Staining'), ('Sap green', '4E7A2A', 'Staining'), ('Quinacridone rose', 'C2185B', 'Staining'),
            ('Cadmium yellow', 'E8B21C', 'Lifts'), ("Payne's grey", '3E4A57', 'Lifts'), ('Titanium white', 'FFFFFF', 'Lifts')]
BASES = [('Paper white', 'F7F5F0', ''), ('Cream', 'EFE6D2', ''), ('Tea', 'C9A27A', ''), ('Slate', '3A3F47', ' base-dark'), ('Night', '0B0D12', ' base-dark base-night')]
colour = head(R, 'colour/', 'Colour. Penda', 'Pick any colour and it behaves like the nearest real pigment: it granulates, stains or lifts on paper, and sinks or floats in water. A base colour for every canvas.')
colour += nav(R, 'colour/')
colour += '<main id="main">\n' + intro('Colour', 'Any colour, with real pigment behaviour.',
    dm('Pick any colour and it behaves like the nearest real pigment: it granulates, stains or lifts on paper, sinks or floats in water.', 'Pick any colour and it behaves like the nearest real pigment.'))
colour += '<div class="only-d after-70">' + stage(chero_d, 1280, 783.5, "Penda's colour sheet over watercolour on paper: a blue that paints like Ultramarine, granulates, lifts and is transparent", 'stage-gut') + '</div>'
colour += '<div class="only-m stage-m">' + stage(chero_m, 350, 196.5, "Penda's colour sheet over watercolour on paper") + '</div>'
colour += '<section class="sec" aria-labelledby="behaves">\n' + sh('Every colour behaves like paint.', '<span class="only-d">Pick any colour and Penda gives it the behaviour of the closest real pigment, on every material.</span>', hid='behaves')
colour += '<div class="after cards cards-4 pcards-2">\n'
psz = '(max-width: 767.98px) 45vw, (max-width: 1440px) 22vw, 311px'
colour += pcard('watercolour-glaze', '', dm('Granulates', 'Granulates'), "Heavy pigments settle into the paper's grain.", ['Ultramarine', 'Burnt sienna'], psz, True, True)
colour += pcard('paper-wash', '', dm('Stains and blooms', 'Blooms'), 'Staining colours hold their edge and bloom when wet.', ['Phthalo blue', 'Quinacridone'], psz, True, True)
colour += pcard('water', '', dm('Sinks and curls', 'Sinks'), 'Dense pigments fall through water in plumes.', ['India ink', 'Crimson'], psz, True, True)
colour += pcard('hero-oil', '', dm('Floats and merges', 'Floats'), 'On oil, colour stays in its own lens.', ['Gold', 'Teal'], psz, True, True)
colour += '</div>\n</section>\n'
colour += '<section class="sec" aria-labelledby="library">\n' + sh('A real pigment library.', dm('Every material has its own library of real pigments, each with its own weight, staining and granulation. These are the twelve for watercolour paper. Pick any other colour and Penda finds the nearest.', 'Every material has its own pigments, each with its own weight and staining.'), hid='library')
colour += '<ul class="after pigments">%s</ul>\n</section>\n' % ''.join('<li class="pigment"><span class="swatch" style="--c:#%s"></span><b>%s</b><span>%s</span></li>' % (h, n, t) for n, h, t in PIGMENTS)
colour += '<section class="sec" aria-labelledby="base">\n' + sh('Choose what you paint on.', dm('Every canvas has a base colour: white paper, warm cream, tea, slate or night water. Light paint glows on dark.', 'A base colour for every canvas.'), hid='base')
colour += '<ul class="after bases">%s<li class="base base-any"><div class="base-text"><b>Custom</b><span>Any colour</span></div></li></ul>\n</section>\n' % ''.join(
    '<li class="base%s" style="--c:#%s"><div class="base-text"><b>%s</b><span>#%s</span></div></li>' % (cl, h, n, h) for n, h, cl in BASES)
colour += '<section class="sec sec-plain" aria-labelledby="bath">\n<div class="wpic wpic-stat">%s<div class="cap cap-stat"><p class="cap-num">255</p><h3 id="bath">colours in one bath</h3><p>In marbling every drop keeps its own colour, however many you float.</p></div></div>\n</section>\n' % picture('marbling-ebru', 'Marbling with many colours painted in Penda', 'wimg', '(max-width: 767.98px) 100vw, (max-width: 1440px) 89vw, 1280px', R)
colour += footer(R)
write('colour/index.html', colour)

# ======================================================================================== Export
E = 'desktop/SiteExport'; EM = 'mobile/MobExport'
ehero_d = bfind(E, 'width:2880px;height:1500px')[0]
ehero_m = bfind(EM, 'padding:80px0', 'align-items:flex-end')[0]
def fcard(art, title, text, tg, art_cls=''):
    return ('<article class="fcard"><div class="fcard-art%s" aria-hidden="true">%s</div><div class="fcard-text"><h3>%s</h3><p>%s</p>%s</div></article>\n'
            % (art_cls, art, title, text, tags(tg, True)))
art_print = '<div class="sheetp">%s</div>' % picture('watercolour-glaze', '', '', '148px', R)
art_layers = '<div class="layers">%s</div>' % ''.join('<div class="layer" style="--c:#%s"><img src="%sassets/img/combed-marbling.jpg" alt="" loading="lazy" decoding="async"></div>' % (c, R) for c in ('1F3A68', 'B23A2E', 'E3A21A', '2F6B4F'))
art_relief = '<div class="relief"><div class="relief-in">%s</div></div>' % picture('ebru', '', '', '310px', R)
art_strip = '<div class="strip">%s</div>' % ''.join(picture(n, '', '', '90px', R) for n in ('water', 'ink-in-water', 'ebru', 'suminagashi', 'watercolour-glaze'))
ROWS = [('PNG', '8K, or prints up to 1 m at 300 dpi', 'Lossless, 8 or 16 bit, sRGB or Display P3', 'Up to 8K, or 1 m at 300 dpi'),
        ('TIFF', '8K, or prints up to 1 m at 300 dpi', '16-bit, for print shops', '16-bit, for print shops'),
        ('PDF', 'A4 to A2, Letter or custom, to 1 m', 'Full-resolution picture, with bleed and crop marks', 'A4 to A2, Letter, custom'),
        ('SVG', '50 mm to 1 m wide', 'One layer per colour, outlines or hatching', 'One layer per colour'),
        ('STL', '20 mm to 1 m wide', 'Watertight, with height from the paint', '20 mm to 1 m wide')]
export = head(R, 'export/', 'Export. Penda', 'Print-ready PNG, TIFF and PDF up to 1 m at 300 dpi, 8K images, SVG for pen plotters and CNC, and STL reliefs for 3D printing, each rendered again from the simulation.')
export += nav(R, 'export/')
export += '<main id="main">\n' + intro('Export', 'From screen to print, and to machines.',
    dm('Every export is rendered again at full resolution from the simulation itself, not scaled up from the screen.', 'Every export is rendered again at full resolution from the simulation.'))
export += '<div class="only-d after-70">' + stage(ehero_d, 1440, 750, 'Three prints with crop marks: watercolour glazes on A3 at 300 dpi, marbling on A3 and washes on A4', 'stage-col') + '</div>'
export += '<div class="only-m stage-m0">' + stage(ehero_m, 390, 292, 'Two prints: watercolour glazes and marbling') + '</div>'
export += '<section class="sec" aria-labelledby="formats">\n' + sh('One painting, every format.', '<span class="only-d">Each export runs the painting again at its full size, so nothing is stretched or blurred.</span>', hid='formats')
export += '<div class="after cards cards-2 fcard-grid">\n'
export += fcard(art_print, 'Print', dm('Up to 1 m at 300 dpi, with bleed and crop marks, from A4 to A2 or Letter.', 'Up to A2 at 300 dpi, or any size to 1 m.'), ['PNG', 'TIFF', 'PDF'], ' fcard-art-c')
export += fcard(art_layers, 'Vector', dm('Clean outlines or hatching, ready for pen plotters and CNC.', 'One layer per colour, for plotters.'), ['SVG', '-One layer per colour'])
export += fcard(art_relief, 'Relief', dm("Your painting's surface as a watertight 3D model, ready for 3D printing.", 'Your painting as a 3D surface.'), ['STL', '-Watertight'], ' fcard-art-c')
export += fcard(art_strip, 'Image', dm('The whole picture at canvas size, 4K or 8K, in sRGB or Display P3.', 'Up to 8K, PNG or 16-bit TIFF.'), ['16-bit', '4K', '-8K'], ' fcard-art-c')
export += '</div>\n</section>\n'
export += '<section class="sec" aria-labelledby="details">\n' + sh('The details.', '<span class="only-d">Everything you need to send a painting to a printer, a plotter or a machine.</span>', hid='details')
export += '<div class="after table table-tight" role="table" aria-label="Export formats">%s</div>\n</section>\n' % ''.join(
    '<div class="tr" role="row"><span class="th" role="rowheader">%s</span><span class="td only-d" role="cell">%s</span><span class="td only-d" role="cell">%s</span><span class="td only-m" role="cell">%s</span></div>' % r for r in ROWS)
export += footer(R, closing='marbling-ebru')
write('export/index.html', export)

# ======================================================================================== Requirements
REQ = [('macOS', '26 Tahoe or later', '26 or later'), ('Chip', 'Apple M1', 'M3 or later'), ('Memory', '8 GB', '16 GB or more'),
       ('Storage', '20 MB for the app', '10 GB for large exports'), ('Camera', 'Built-in, USB or Continuity Camera', 'Built-in, good light'),
       ('Input', 'Mouse or trackpad', 'Trackpad, Apple Pencil via Sidecar, hands')]
NEEDS = [('Hands', 'Any Mac camera, built-in, USB or Continuity. Works best in even light. Hand control is experimental.'),
         ('Print export at A3 300 dpi', 'Rendered again at full size, 3508 × 4961 px.'),
         ('8K image export', 'Rendered again at 7680 px, on any Apple silicon Mac.'),
         ('Displays', 'Every display Apple ships, including ProMotion at 120 Hz and Pro Display XDR.')]
req = head(R, 'requirements/', 'What you need. Penda', 'Penda runs on any Mac with Apple silicon and macOS 26 or later. No extra hardware: hands use the Mac\'s camera.')
req += nav(R)
req += '<main id="main">\n' + intro('What you need', 'Runs on any Apple silicon Mac.', 'Penda is built for macOS 26 and the GPU in every Apple silicon chip. No extra hardware.')
req += '<section class="sec sec-near" aria-label="System requirements">\n<div class="table" role="table" aria-label="System requirements"><div class="tr only-d" role="row"><span role="columnheader"></span><span class="th" role="columnheader">Minimum</span><span class="th" role="columnheader">Recommended</span></div>%s</div>\n</section>\n' % ''.join(
    '<div class="tr" role="row"><span class="th" role="rowheader">%s</span><span class="td" role="cell"><span class="only-m">Minimum: </span>%s</span><span class="td" role="cell"><span class="only-m">Recommended: </span>%s</span></div>' % r for r in REQ)
req += '<section class="sec sec-near" aria-labelledby="features">\n' + sh('What each feature needs.', 'Everything runs on the minimum. A bit more memory makes the biggest exports faster.', hid='features')
req += '<div class="after cards cards-2">%s</div>\n</section>\n' % ''.join('<div class="tcard"><h3>%s</h3><p>%s</p></div>' % n for n in NEEDS)
req += footer(R)
write('requirements/index.html', req)

# ======================================================================================== Release notes
def changelog(path):
    text = open(path, encoding='utf-8').read()
    m = _re.search(r'^## 1\.0\.0\n(.*?)(?=^## |\Z)', text, _re.S | _re.M)
    items = _re.findall(r'^- \*\*(.+?)\*\* (.+)$', m.group(1), _re.M)
    return [(t.rstrip('.'), escape(d, quote=False)) for t, d in items]
CHANGES = changelog(lib.REPO + 'CHANGELOG.md')
assert len(CHANGES) >= 8, CHANGES
rel = head(R, 'releases/', 'Release notes. Penda', "What's new in Penda: version 1.0.0, the first release, from 18 December 2026.")
rel += nav(R)
rel += '<main id="main">\n' + intro('Release notes', "What's new in Penda.", 'Every version, what changed, in plain words.')
rel += ('<section class="sec sec-close" aria-label="Versions">\n<div class="doc"><article class="release" aria-labelledby="v100"><div><h2 class="release-v" id="v100">1.0.0</h2>'
        '<p class="release-meta">First release</p><p class="release-meta"><time datetime="2026-12-18">18 December 2026</time></p>'
        '<p class="release-meta"><a class="inline-link" href="%s">On GitHub</a></p></div><div>%s</div></article></div>\n</section>\n'
        % (RELEASE_TAG, ''.join('<div class="release-item"><h3>%s</h3><p>%s</p></div>' % c for c in CHANGES)))
rel += footer(R)
write('releases/index.html', rel)

# ======================================================================================== Help
FIRST = [('Install', 'Open the DMG and drag Penda to Applications.'),
         ('Open Penda', 'macOS says it cannot verify the developer, because Penda is not notarized.'),
         ('Open Anyway', 'Open System Settings › Privacy &amp; Security, scroll down, and click <b>Open Anyway</b> next to Penda.'),
         ('Confirm once', 'Confirm with your password once. After that Penda opens normally.')]
STEPS = [('Download and open', 'Drag Penda to Applications and open it. No account needed.'), ('Pick a material', 'Choose water, oil, marbling, paper or canvas, and a base colour.'),
         ('Paint', 'Use the mouse, the trackpad, or raise your hands and pinch to drop ink.'), ('Export', 'Save the painting as a print, a vector or a 3D relief.')]
FAQ = [("The camera doesn't see my hands.", 'Check that Penda has camera access in System Settings, Privacy and Security, Camera. Paint in even light. Penda asks you to move closer or back if you drift.'),
       ('Is hand control finished?', EXPERIMENTAL + ' The mouse and the trackpad do everything hands can.'),
       ('Can I use my paintings commercially?', 'Yes. Everything you paint in Penda is yours, for any use.'),
       ('Does Penda need the internet?', 'No. Painting, hands and export all work offline. The internet is only used to check for updates.'),
       ('Is Penda free?', 'Yes. Penda is free and open source under the <a class="inline-link" href="%s">GPL-3.0 licence</a>. The source code is on <a class="inline-link" href="%s">GitHub</a>.' % (LICENCE, SOURCE)),
       ("macOS says Penda can't be opened.", 'The first time you open Penda, go to System Settings, Privacy and Security, and click Open Anyway. You only do this once.')]
MAIL = icon(['M3 7a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-10z', 'M3 7l9 6l9 -6'])
hlp = head(R, 'help/', 'Getting started. Penda', 'Help with Penda: from first drop to finished print, the first launch on macOS, hand control, and how to reach us at hi@vissor.de.')
hlp += nav(R)
hlp += '<main id="main">\n' + intro('Help', 'Getting started with Penda.', 'From first drop to finished print in four steps.')
hlp += '<section class="sec sec-near" aria-label="Four steps">\n<ol class="cards cards-4">%s</ol>\n</section>\n' % ''.join(
    '<li class="tcard"><p class="step-num">%02d</p><h3>%s</h3><p>%s</p></li>' % (i + 1, t, d) for i, (t, d) in enumerate(STEPS))
hlp += '<section class="sec" aria-labelledby="first-launch">\n' + sh('First launch.', 'Penda is not notarized, so macOS asks once before it opens. This is all it takes.', hid='first-launch')
hlp += '<ol class="after cards cards-4">%s</ol>\n<p class="dl-note">%s</p>\n</section>\n' % (''.join(
    '<li class="tcard"><p class="step-num">%02d</p><h3>%s</h3><p>%s</p></li>' % (i + 1, t, d) for i, (t, d) in enumerate(FIRST)), EXPERIMENTAL)
hlp += '<section class="sec" aria-labelledby="questions">\n' + sh('Questions people ask.', hid='questions')
hlp += '<div class="faq">%s</div>\n</section>\n' % ''.join('<div class="faq-item"><h3>%s</h3><p>%s</p></div>' % f for f in FAQ)
hlp += ('<section class="sec" aria-labelledby="write">\n<div class="contact"><span class="contact-icon">%s</span><h2 id="write">Write to us.</h2>'
        '<p>Questions, ideas or a painting you are proud of. A person at Vissor, the studio behind Penda, answers every email.</p>'
        '<div class="btn-row"><a class="btn btn-primary" href="mailto:hi@vissor.de">hi@vissor.de</a></div></div>\n</section>\n' % MAIL)
hlp += footer(R)
write('help/index.html', hlp)

# ======================================================================================== Privacy
def doc_page(slug, title, desc, label, h1, lead, rows):
    h = head(R, slug + '/', title, desc) + nav(R)
    h += '<main id="main">\n' + intro(label, h1, lead)
    h += '<section class="sec sec-near" aria-label="%s">\n<div class="doc">%s</div>\n</section>\n' % (label, ''.join(
        '<section class="doc-row" aria-labelledby="%s"><h2 id="%s">%s</h2><div class="doc-body">%s</div></section>' % (i, i, t, ''.join('<p>%s</p>' % p for p in ps)) for i, t, ps in rows))
    h += footer(R)
    write(slug + '/index.html', h)

doc_page('privacy', 'Privacy. Penda', 'What Penda does and does not do with your data: no account, no analytics, no tracking. The camera picture is processed on your Mac and never stored or sent.',
    'Privacy', 'Your paintings and your camera stay on your Mac.',
    'Penda is made by Vissor. This page explains, in plain words, what Penda does and does not do with your data.', [
    ('camera', 'The camera', [
        'Penda uses the camera only to see your hands while hand painting is on. The camera picture is processed on your Mac, in memory, and is never saved, recorded or sent anywhere.',
        'You can turn the camera off at any time in Penda or in System Settings.']),
    ('paintings', 'Your paintings', [
        'Your paintings are saved on your Mac, in Penda\'s library, and exports go where you choose. Penda does not upload them.']),
    ('account', 'No account', [
        'No account, no analytics, no tracking. We do not ask for your name or email.']),
    ('updates', 'Updates', [
        'Once a day, Penda looks for a new release on GitHub. The request carries only the app\'s version (Penda/1.0.0 Sparkle/2.11.0), no information about you or your paintings.']),
    ('responsible', 'Who is responsible', [
        'Vissor is responsible for Penda. Full company details are in the <a href="https://vissor.de/legal-notice">legal notice</a>.',
        'For anything about your data, write to <a href="mailto:hi@vissor.de">hi@vissor.de</a>.'])])

# ======================================================================================== Terms
doc_page('terms', 'Terms. Penda', 'Penda is free software made by Vissor, released under the GNU General Public Licence, version 3. Everything you paint with it is yours.',
    'Terms', 'Free, open source, and yours.',
    'Penda is free software made by Vissor, released under the GNU General Public Licence, version 3.', [
    ('free', 'Free and open source', [
        'Penda is free to download and use, for any purpose. Its source code is published on <a href="%s">GitHub</a> under the <a href="%s">GPL-3.0 licence</a>.' % (SOURCE, LICENCE),
        'You may study, change and share Penda. If you share a changed version, it must stay under GPL-3.0, with its source code.']),
    ('yours', 'Your paintings', [
        'Everything you create with Penda belongs to you. You may sell, print, publish and license it, for any purpose. The GPL-3.0 licence covers Penda\'s code, never your artwork.']),
    ('warranty', 'No warranty', [
        'Penda is provided as it is, without warranty, as the GPL-3.0 licence describes.']),
    ('company', 'The company', [
        'Penda is made by Vissor. See the <a href="https://vissor.de/legal-notice">legal notice</a> for the company\'s full details.',
        'Questions: <a href="mailto:hi@vissor.de">hi@vissor.de</a>.'])])

PAGES_DONE = ['materials', 'hands', 'colour', 'export', 'requirements', 'releases', 'help', 'privacy', 'terms']

# ======================================================================================== 404
# Served for any missing path at any depth, so every reference is root-absolute.
nf = head('/', '404.html', 'Page not found. Penda', 'This page does not exist.').replace(
    '<meta name="description"', '<meta name="robots" content="noindex">\n<meta name="description"', 1)
nf += nav('/')
nf += ('<main id="main">\n<section class="pg" aria-labelledby="title">\n<p class="pg-label">404</p>\n<h1 id="title">This page does not exist.</h1>\n'
       '<div class="btn-row after"><a class="btn btn-primary" href="/">Back to home</a></div>\n</section>\n')
nf += footer('/', closing=None, with_chips=False)
write('404.html', nf)
