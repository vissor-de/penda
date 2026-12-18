"""Board parser: a small DOM over html.parser that restores SVG camelCase names."""
import re
from html.parser import HTMLParser
from html import escape

CASE = {n.lower(): n for n in ['viewBox','gradientUnits','maskUnits','stdDeviation','feColorMatrix','feComposite','feGaussianBlur',
        'feMerge','feMergeNode','feMorphology','linearGradient','radialGradient','clipPath','preserveAspectRatio','gradientTransform',
        'maskContentUnits','filterUnits']}
VOID = {'img','br','hr','input','meta','link','source'}

class Node:
    def __init__(s, tag, attrs=None, parent=None):
        s.tag=tag; s.attrs=attrs or []; s.children=[]; s.parent=parent
    def get(s, k, d=None):
        for a,v in s.attrs:
            if a==k: return v
        return d
    def set(s, k, v):
        for i,(a,_) in enumerate(s.attrs):
            if a==k: s.attrs[i]=(k,v); return
        s.attrs.append((k,v))
    def drop(s, k): s.attrs=[(a,v) for a,v in s.attrs if a!=k]
    def els(s): return [c for c in s.children if isinstance(c, Node)]
    def walk(s):
        yield s
        for c in s.els(): yield from c.walk()
    def text(s): return ''.join(c if isinstance(c,str) else c.text() for c in s.children)
    def find(s, pred):
        return [n for n in s.walk() if pred(n)]

class _P(HTMLParser):
    def __init__(s):
        super().__init__(convert_charrefs=True); s.root=Node('#root'); s.cur=s.root
    def handle_starttag(s, tag, attrs):
        tag=CASE.get(tag, tag); attrs=[(CASE.get(a,a), v) for a,v in attrs]
        n=Node(tag, attrs, s.cur); s.cur.children.append(n)
        if tag not in VOID: s.cur=n
    def handle_startendtag(s, tag, attrs):
        tag=CASE.get(tag, tag); attrs=[(CASE.get(a,a), v) for a,v in attrs]
        n=Node(tag, attrs, s.cur); n.selfclose=True; s.cur.children.append(n)
    def handle_endtag(s, tag):
        tag=CASE.get(tag, tag)
        n=s.cur
        while n is not s.root and n.tag!=tag: n=n.parent
        if n is not s.root: s.cur=n.parent
    def handle_data(s, d):
        if d: s.cur.children.append(d)

def parse(path):
    p=_P(); p.feed(open(path).read()); return p.root

def page(path):
    r=parse(path)
    return r.find(lambda n: n.get('id')=='page')[0]

def styles(n):
    out=[]
    for part in (n.get('style') or '').split(';'):
        if ':' in part:
            k,v=part.split(':',1); out.append((k.strip(), v.strip()))
    return out

def half_px(v, unit=None):
    """Halve every px value; with unit, write calc(var(unit) * N) instead of px."""
    def f(m):
        x=float(m.group(1))/2
        num=('%.4f'%x).rstrip('0').rstrip('.')
        if num=='-0': num='0'
        if unit is None: return num+'px'
        if x==0: return '0'
        return 'calc(var(%s) * %s)'%(unit, num)
    return re.sub(r'(-?\d+(?:\.\d+)?)px', f, v)

def serialize(n, attr_fn=None, indent=''):
    """Plain serializer (SVG copies). attr_fn(node) -> list of attrs to write."""
    if isinstance(n, str): return escape(n, quote=False)
    attrs = attr_fn(n) if attr_fn else n.attrs
    a=''.join(' %s="%s"'%(k, escape(v)) if v is not None else ' '+k for k,v in attrs)
    if n.tag in VOID: return '<%s%s>'%(n.tag,a)
    inner=''.join(serialize(c, attr_fn) for c in n.children)
    if getattr(n,'selfclose',False) and not inner: return '<%s%s/>'%(n.tag,a)
    return '<%s%s>%s</%s>'%(n.tag,a,inner,n.tag)
