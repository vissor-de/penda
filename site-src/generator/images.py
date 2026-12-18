"""Exports the site's pictures as JPEG and WebP at 1x and 2x (macOS sips, cwebp), and writes site-src/images.json."""
import subprocess, os, json, shutil, tempfile, lib
SRC = lib.D + 'assets'
OUT = lib.OUT + 'assets/img'
os.makedirs(OUT, exist_ok=True)
TMP = tempfile.mkdtemp(prefix='penda-img-')
# name, source hash, 1x width = the widest CSS px the image is shown at (WB4 audit); @2x is twice that, capped at 2560.
# Larger sources of the same picture, rendered by the app at 2560 x 1440 (copied from app/previews/, which is not
# in git): the glaze preview (P3/p1-glaze_t24.70.png) and nonpareil (WB4/m0-nonpareil_t55.11.png).
OVERRIDE = {'watercolour-glaze': lib.SRC + 'images/watercolour-glaze.png', 'nonpareil': lib.SRC + 'images/nonpareil.png'}
IMAGES=[
 ('marbling-ebru','189873deabb234c0cb284c7aa60f11c4',1440),
 ('combed-marbling','28d341520a2b5baa893091d31ce3d62f',688),
 ('ebru','38e329b4179f0e271cad70db7e2b9489',648),
 ('milk-in-tea','694238f54d9ceba4d0a3e18d60959b4e',688),
 ('hero-glow','79bb4abd53217835e32f0c33f8cd0d67',1210),
 ('honey','79fb45e3414649260425289d896cea16',688),
 ('nonpareil','7a5b769283f78ba377b474de1c6030f6',1282),
 ('hero-oil','7ebe479dbbf704f4d8ce47c4906e408e',864),
 ('oil-on-water','81c1deea39aed1ed0c827524a910217f',576),
 ('suminagashi','978c8308ebc31f7bfd2ef09548677ffc',688),
 ('paper-wash','97c13edf56419db17add00e2dbd33187',1440),
 ('water','99d0d998b4366faf4e8ed54248081b25',1440),
 ('watercolour-glaze','9b19bd2dfe5000ffe90b22596821349d',1440),
 ('ink-in-water','c8b95ba9da40e037f15642b8435798aa',1280)  # the board's own picture, 1280 only,
]
# sips stamps an ICC profile it converts (hero-oil's source is not sRGB) with the current time, which would
# change the file's bytes, its content hash and every page that names it on each build. These outputs keep
# the stamp of their first export, so a rebuild is byte for byte the same.
ICC_DATE = {'hero-oil.jpg': (2026, 12, 18, 14, 43, 28), 'hero-oil@2x.jpg': (2026, 12, 18, 14, 43, 28),
            'og.jpg': (2026, 12, 18, 14, 43, 30)}
def pin_icc_date(path):
    import struct
    name = os.path.basename(path)
    if name not in ICC_DATE: return
    b = bytearray(open(path, 'rb').read())
    i = b.find(b'ICC_PROFILE\0'); assert i >= 0, name
    d = i + 14 + 24   # APP2 'ICC_PROFILE\0', sequence and count bytes, then the ICC header's date at 24..35
    b[d:d + 12] = struct.pack('>6H', *ICC_DATE[name])
    open(path, 'wb').write(bytes(b))
def dims(p):
    o=subprocess.run(['sips','-g','pixelWidth','-g','pixelHeight',p],capture_output=True,text=True).stdout.split()
    return int(o[o.index('pixelWidth:')+1]), int(o[o.index('pixelHeight:')+1])
def export(src, w, base):
    tmp=os.path.join(TMP, base+'.png')
    subprocess.run(['sips','-s','format','png','--resampleWidth',str(w),src,'--out',tmp],check=True,capture_output=True)
    subprocess.run(['sips','-s','format','jpeg','-s','formatOptions','82',tmp,'--out',os.path.join(OUT,base+'.jpg')],check=True,capture_output=True)
    pin_icc_date(os.path.join(OUT,base+'.jpg'))
    subprocess.run(['cwebp','-quiet','-q','82',tmp,'-o',os.path.join(OUT,base+'.webp')],check=True)
manifest={}
for name,h,w1 in IMAGES:
    src=OVERRIDE.get(name, os.path.join(SRC,h+'.jpg')); sw,sh=dims(src)
    w2=min(2*w1,2560,sw); x1=min(w1,sw)
    if w2<=x1: x1=w2  # the source cannot give more than one size
    export(src,x1,name)
    entry={'w1':x1,'h1':round(x1*sh/sw),'ratio':[sw,sh]}
    if w2>x1:
        export(src,w2,name+'@2x'); entry['w2']=w2
    manifest[name]=entry
# Open Graph: 1200x630 cut from the centre of the hero oil image.
src=os.path.join(SRC,'7ebe479dbbf704f4d8ce47c4906e408e.jpg')
tmp=os.path.join(TMP,'og.png')
subprocess.run(['sips','-s','format','png','--resampleWidth','1200',src,'--out',tmp],check=True,capture_output=True)
subprocess.run(['sips','-c','630','1200',tmp,'--out',tmp],check=True,capture_output=True)
subprocess.run(['sips','-s','format','jpeg','-s','formatOptions','82',tmp,'--out',os.path.join(OUT,'og.jpg')],check=True,capture_output=True)
pin_icc_date(os.path.join(OUT,'og.jpg'))
json.dump(manifest, open(lib.SRC + 'images.json', 'w'), indent=1)
shutil.rmtree(TMP)
lib.MAN.clear(); lib.MAN.update(manifest)
