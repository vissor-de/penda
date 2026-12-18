#!/usr/bin/env python3
"""House rules for site/: fails on an em dash anywhere, the word Penda in header or footer
markup (aria-label and alt values excepted, link addresses such as github.com/vissor-de/penda
excepted, and the copyright line the brief sets),
text-transform: uppercase, and box-shadow."""
import os, re, sys

SITE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
COPYRIGHT = '© 2026 Vissor UG (haftungsbeschränkt). Penda is made by <a href="https://vissor.de">Vissor</a>.'
fails = []

def rel(f): return os.path.relpath(f, SITE)

for root, _, names in os.walk(SITE):
    if root.startswith(os.path.join(SITE, 'tools')): continue
    for n in names:
        f = os.path.join(root, n)
        if not n.endswith(('.html', '.css', '.js', '.svg')): continue
        text = open(f, encoding='utf-8').read()
        for i, line in enumerate(text.splitlines(), 1):
            if '\u2014' in line: fails.append('%s:%d em dash' % (rel(f), i))
        if re.search(r'text-transform\s*:\s*uppercase', text, re.I): fails.append('%s: text-transform: uppercase' % rel(f))
        if re.search(r'box-shadow', text, re.I): fails.append('%s: box-shadow' % rel(f))
        if n.endswith('.html'):
            for part in ('header', 'footer'):
                for block in re.findall(r'<%s\b.*?</%s>' % (part, part), text, re.S):
                    block = block.replace(COPYRIGHT, '')
                    block = re.sub(r'\s(aria-label|alt|href|src|srcset)="[^"]*"', '', block)
                    if re.search(r'penda', block, re.I):
                        fails.append('%s: "Penda" in <%s> markup' % (rel(f), part))

if fails:
    print('FAIL (%d):' % len(fails)); [print('  ' + x) for x in fails]; sys.exit(1)
print('All rules pass: no em dash, no "Penda" in header or footer markup, no uppercase transform, no box-shadow.')
