"""After build.py: inline styles become classes (so the CSP needs no 'unsafe-inline'), asset files get
content hashes in their names with every reference updated, and robots.txt, sitemap.xml and _headers
are written."""
import hashlib, os, re, lib
SITE = lib.OUT
HTML = [os.path.join(r, n) for r, _, ns in os.walk(SITE) for n in ns if n.endswith('.html')]
CSS = SITE + 'assets/css/site.css'
assert os.path.isfile(CSS), 'run build.py first'

# 1. style="..." attributes -> classes x1, x2, ...
styles = {}
def tag_fix(m):
    tag = m.group(0)
    s = re.search(r'\sstyle="([^"]*)"', tag)
    if not s: return tag
    decl = s.group(1).strip().rstrip(';')
    cls = styles.setdefault(decl, 'x%d' % (len(styles) + 1))
    tag = tag[:s.start()] + tag[s.end():]
    c = re.search(r'\sclass="([^"]*)"', tag)
    if c: return tag[:c.start(1)] + (c.group(1) + ' ' + cls).strip() + tag[c.end(1):]
    return re.sub(r'^<([a-zA-Z][\w-]*)', r'<\1 class="%s"' % cls, tag)
for f in HTML:
    t = open(f, encoding='utf-8').read()
    t = re.sub(r'<[a-zA-Z][^<>]*\sstyle="[^"]*"[^<>]*>', tag_fix, t)
    open(f, 'w', encoding='utf-8').write(t)
with open(CSS, 'a', encoding='utf-8') as fh:
    fh.write('/* Per-element values (positions, sizes, colours) */\n' + '\n'.join('.%s{%s}' % (c, d) for d, c in styles.items()) + '\n')

# 2. Content hashes in asset names. A fresh plain file (from a build) replaces older hashed copies.
HASHED = re.compile(r'^(.+)\.([0-9a-f]{8})(\.[A-Za-z0-9]+)$')
def hash_dir(d):
    folder = SITE + 'assets/' + d + '/'
    names = os.listdir(folder); plain = {}
    for n in names:
        m = HASHED.match(n)
        plain.setdefault(m.group(1) + m.group(3) if m else n, []).append(n)
    mapping = {}
    for p, files in plain.items():
        if p in files:
            for old in files:
                if old != p: os.remove(folder + old)
            data = open(folder + p, 'rb').read()
            root, ext = os.path.splitext(p)
            new = '%s.%s%s' % (root, hashlib.sha256(data).hexdigest()[:8], ext)
            os.rename(folder + p, folder + new)
        else:
            assert len(files) == 1, files
            new = files[0]
        mapping['assets/%s/%s' % (d, p)] = 'assets/%s/%s' % (d, new)
    return mapping
def rewrite(path, mapping, css_relative=False):
    t = open(path, encoding='utf-8').read()
    for old, new in sorted(mapping.items(), key=lambda kv: -len(kv[0])):
        o, n = (old.replace('assets/', '../', 1), new.replace('assets/', '../', 1)) if css_relative else (old, new)
        t = re.sub(r'(?<![\w@.-])' + re.escape(o) + r'(?![\w@.-])', n, t) if not css_relative else t.replace('(' + o + ')', '(' + n + ')')
    open(path, 'w', encoding='utf-8').write(t)
mapping = {}
mapping.update(hash_dir('fonts')); mapping.update(hash_dir('img'))
rewrite(CSS, mapping, css_relative=True)
mapping.update(hash_dir('css')); mapping.update(hash_dir('js'))
for f in HTML: rewrite(f, mapping)
print('styles -> classes:', len(styles), '| hashed assets:', len(mapping))

# 3. robots.txt, sitemap.xml, _headers
PAGES = ['', 'download/', 'materials/', 'hands/', 'colour/', 'export/', 'requirements/', 'releases/', 'help/', 'privacy/', 'terms/']
open(SITE + 'robots.txt', 'w').write('User-agent: *\nAllow: /\n\nSitemap: https://penda.pro/sitemap.xml\n')
open(SITE + 'sitemap.xml', 'w').write('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
    + ''.join('  <url><loc>https://penda.pro/%s</loc><lastmod>2026-12-18</lastmod></url>\n' % p for p in PAGES) + '</urlset>\n')
CSP = ("default-src 'self'; script-src 'self'; style-src 'self'; font-src 'self'; img-src 'self'; connect-src 'self'; "
       "object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'")
headers = ['# Cloudflare Pages headers. Cache-Control is set per path only once: Pages joins repeated headers with commas.',
           '/*', '  X-Content-Type-Options: nosniff', '  Referrer-Policy: strict-origin-when-cross-origin',
           '  Permissions-Policy: camera=(), microphone=(), geolocation=()', '  Content-Security-Policy: ' + CSP, '',
           '# Asset names carry content hashes, so they never change in place.',
           '/assets/*', '  Cache-Control: public, max-age=31536000, immutable', '', '# HTML: always revalidated.']
for p in PAGES + ['index.html', '404.html'] + [p + 'index.html' for p in PAGES if p]:
    headers += ['/' + p, '  Cache-Control: public, max-age=0, must-revalidate']
open(SITE + '_headers', 'w').write('\n'.join(headers) + '\n')
