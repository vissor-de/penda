#!/usr/bin/env python3
"""Checks that every internal href, src and srcset in site/*.html (and url() in site/*.css)
resolves to a file in site/, and that #fragments name an id on the target page.
Lists every external link. Exit 1 on any broken internal link."""
import os, re, sys
from html.parser import HTMLParser
from urllib.parse import urlsplit, unquote

SITE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

class Page(HTMLParser):
    def __init__(self):
        super().__init__(); self.refs = []; self.ids = set()
    def handle_starttag(self, tag, attrs):
        for k, v in attrs:
            if v is None: continue
            if k == 'id': self.ids.add(v)
            if k in ('href', 'src'): self.refs.append((tag, k, v))
            if k == 'srcset':
                for part in v.split(','):
                    if part.strip(): self.refs.append((tag, k, part.split()[0]))
    handle_startendtag = handle_starttag

def target(src_file, url):
    path = unquote(urlsplit(url).path)
    base = SITE if path.startswith('/') else os.path.dirname(src_file)
    full = os.path.normpath(os.path.join(base, path.lstrip('/'))) if path else src_file
    if os.path.isdir(full): full = os.path.join(full, 'index.html')
    return full

def main():
    pages, external, broken, count = {}, {}, [], 0
    files = []
    for root, _, names in os.walk(SITE):
        if '/tools' in root.replace(SITE, ''): continue
        files += [os.path.join(root, n) for n in names if n.endswith(('.html', '.css'))]
    for f in files:
        text = open(f, encoding='utf-8').read()
        if f.endswith('.html'):
            p = Page(); p.feed(text); pages[f] = p; refs = [r[2] for r in p.refs]
        else:
            refs = re.findall(r'url\(\s*["\']?([^"\')]+)', text)
        for url in refs:
            s = urlsplit(url)
            if s.scheme in ('http', 'https', 'mailto'):
                external.setdefault(url, set()).add(os.path.relpath(f, SITE)); continue
            if s.scheme or url.startswith('data:'): continue
            count += 1
            t = target(f, url)
            if not t.startswith(SITE) or not os.path.isfile(t):
                broken.append('%s: %s (no file %s)' % (os.path.relpath(f, SITE), url, os.path.relpath(t, SITE)))
            elif s.fragment:
                ids = pages[t].ids if t in pages else None
                if ids is None:
                    p = Page(); p.feed(open(t, encoding='utf-8').read()); pages[t] = p; ids = p.ids
                if s.fragment not in ids:
                    broken.append('%s: %s (no id "%s")' % (os.path.relpath(f, SITE), url, s.fragment))
    print('Checked %d internal references in %d files.' % (count, len(files)))
    print('External links (%d):' % len(external))
    for url in sorted(external): print('  %s  (%d files)' % (url, len(external[url])))
    if broken:
        print('BROKEN (%d):' % len(broken)); [print('  ' + b) for b in broken]; sys.exit(1)
    print('All internal references resolve.')

main()
