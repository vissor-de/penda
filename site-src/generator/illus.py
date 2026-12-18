"""Turns a board subtree of drawn app UI into class-based markup. Every length becomes
calc(var(UNIT) * n), n in 1x design px, so the drawing scales with its container."""
import re, board, lib
from html import escape

class Sheet:
    def __init__(s, prefix, unit):
        s.prefix=prefix; s.unit=unit; s.rules={}; s.order=[]
    def cls(s, decls):
        key=';'.join('%s:%s'%kv for kv in decls)
        if not key: return None
        if key not in s.rules:
            s.rules[key]='%s%d'%(s.prefix, len(s.rules)+1); s.order.append(key)
        return s.rules[key]
    def css(s):
        return '\n'.join('.%s{%s}'%(s.rules[k], k) for k in s.order)

DROP_PROPS={'cursor','font-family','box-shadow','-webkit-font-smoothing'}
# Whether an ancestor on the board sets its own line-height (else text there has line-height: normal).
_LH=[False]
def convert(node, sheet, root_extra_cls=None, root=True, prefix='../'):
    """Serialize `node` (an element of the 2x board) as markup with classes."""
    if isinstance(node, str): return escape(node, quote=False)
    tag=node.tag
    decls=[]
    for k,v in board.styles(node):
        if k in DROP_PROPS: continue
        if root and k in ('width','height','position','left','top','overflow','margin','margin-top'): continue
        decls.append((k, board.half_px(v, sheet.unit)))
    raw=dict(board.styles(node)) if not isinstance(node,str) else {}
    own_lh='line-height' in raw
    if not own_lh and not _LH[-1] and tag not in ('svg','g','path','circle','rect','defs','filter','linearGradient','radialGradient','stop','ellipse','line','polygon','polyline','text'):
        m=re.fullmatch(r'\s*(-?[\d.]+)px\s*', raw.get('font-size',''))
        if m:
            # Geist's normal line height, 1.3 em, as Chromium rounds it at the board's 2x size.
            decls.append(('line-height', board.half_px('%dpx' % round(float(m.group(1))*1.3), sheet.unit)))
    # An <svg> drawn in board (2x) units with width/height but no viewBox: the CSS size is halved below,
    # so the drawing needs a viewBox in board units to scale with it (else it is clipped away).
    if tag=='svg' and node.get('width') and node.get('height') and not (node.get('viewBox') or node.get('viewbox')):
        node.attrs.append(('viewBox', '0 0 %s %s' % (node.get('width'), node.get('height'))))
    if tag=='svg' and node.get('width') and not any(k=='width' for k,_ in decls):
        decls.append(('width', board.half_px(node.get('width')+'px', sheet.unit)))
        decls.append(('height', board.half_px(node.get('height')+'px', sheet.unit)))
    out_tag={'button':'span','a':'span','h1':'span','h2':'span','h3':'span','p':'span'}.get(tag, tag)
    if tag=='button':
        # A <button> centres its content and has the browser's 1px 6px padding unless its style says otherwise.
        if not any(k.startswith('padding') for k,_ in decls): decls.append(('padding', board.half_px('1px 6px', sheet.unit)))
        if not any(k=='display' for k,_ in decls): decls += [('display','inline-flex'), ('align-items','center'), ('justify-content','center')]
    if out_tag=='span' and tag=='a' and not any(k=='display' for k,_ in decls):
        decls.append(('display','inline-flex'))
    c=sheet.cls(decls)
    classes=[x for x in [root_extra_cls if root else None, c] if x]
    attrs=[]
    if tag=='img':
        name=lib.img_name(node.get('src'))
        return lib.picture(name, '', ' '.join(classes), node._sizes if hasattr(node,'_sizes') else '50vw', prefix)
    for k,v in node.attrs:
        if k in ('style','role','aria-label','aria-expanded','aria-hidden','href','alt','class','type'): continue
        if tag=='svg' and k in ('width','height'): continue
        if k=='id': v='u-'+v
        if isinstance(v,str) and 'url(#' in v: v=v.replace('url(#','url(#u-')
        attrs.append((k,v))
    if classes: attrs.insert(0,('class',' '.join(classes)))
    a=''.join(' %s="%s"'%(k,escape(v)) if v is not None else ' '+k for k,v in attrs)
    if tag in board.VOID: return '<%s%s>'%(out_tag,a)
    _LH.append(_LH[-1] or own_lh or any(k=='line-height' for k,_ in decls))
    try:
        inner=''.join(convert(ch, sheet, root=False, prefix=prefix) for ch in node.children if not (isinstance(ch,str) and not ch.strip() and tag in ('svg','g','defs','filter')))
    finally:
        _LH.pop()
    if getattr(node,'selfclose',False) and not inner: return '<%s%s/>'%(out_tag,a)
    return '<%s%s>%s</%s>'%(out_tag,a,inner,out_tag)
