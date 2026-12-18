#!/usr/bin/env python3
"""House rules for site/: fails on an em dash anywhere, a typed "Penda" wordmark in header or
footer markup (an element whose whole text is the word Penda; labels from the boards such as
"Get Penda" are text, not a wordmark), text-transform: uppercase, and box-shadow."""
import os, re, sys

SITE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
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
                    if re.search(r'>\s*Penda\s*<', block):
                        fails.append('%s: "Penda" in <%s> markup' % (rel(f), part))

if fails:
    print('FAIL (%d):' % len(fails)); [print('  ' + x) for x in fails]; sys.exit(1)
print('All rules pass: no em dash, no typed "Penda" wordmark in header or footer, no uppercase transform, no box-shadow.')
