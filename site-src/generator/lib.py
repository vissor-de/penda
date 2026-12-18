import json, re, board
from html import escape
import os
# Paths: everything is read from the repository, and written to PENDA_SITE_OUT (site/ by default).
SRC = os.path.dirname(os.path.dirname(os.path.abspath(__file__))) + '/'   # site-src/
REPO = os.path.dirname(os.path.dirname(SRC)) + '/'
D = REPO + 'design/site/'
OUT = os.environ.get('PENDA_SITE_OUT', REPO + 'site').rstrip('/') + '/'
MAN = json.load(open(SRC + 'images.json'))
HASH={'189873deabb234c0cb284c7aa60f11c4':'marbling-ebru','28d341520a2b5baa893091d31ce3d62f':'combed-marbling',
 '38e329b4179f0e271cad70db7e2b9489':'ebru','694238f54d9ceba4d0a3e18d60959b4e':'milk-in-tea','79bb4abd53217835e32f0c33f8cd0d67':'hero-glow',
 '79fb45e3414649260425289d896cea16':'honey','7a5b769283f78ba377b474de1c6030f6':'nonpareil','7ebe479dbbf704f4d8ce47c4906e408e':'hero-oil',
 '81c1deea39aed1ed0c827524a910217f':'oil-on-water','978c8308ebc31f7bfd2ef09548677ffc':'suminagashi','97c13edf56419db17add00e2dbd33187':'paper-wash',
 '99d0d998b4366faf4e8ed54248081b25':'water','9b19bd2dfe5000ffe90b22596821349d':'watercolour-glaze','c8b95ba9da40e037f15642b8435798aa':'ink-in-water'}

def img_name(src): return HASH[re.search(r'([0-9a-f]{32})', src).group(1)]

def picture(name, alt, cls, sizes, root, lazy=True, extra=''):
    """<picture> with WebP and JPEG at 1x and 2x widths. root: path prefix to site root ('' or '../')."""
    e=MAN[name]; base=root+'assets/img/'+name
    def set_(ext):
        s='%s.%s %dw'%(base,ext,e['w1'])
        if 'w2' in e: s+=', %s@2x.%s %dw'%(base,ext,e['w2'])
        return s
    load=' loading="lazy" decoding="async"' if lazy else ' fetchpriority="high"'
    c=' class="%s"'%cls if cls else ''
    return ('<picture><source type="image/webp" srcset="%s" sizes="%s">'
            '<img%s src="%s.jpg" srcset="%s" sizes="%s" width="%d" height="%d" alt="%s"%s%s></picture>'
            %(set_('webp'), sizes, c, base, set_('jpg'), sizes, e['w1'], e['h1'], escape(alt), load, extra))
