import json, math, random
PHI=(1+5**0.5)/2; GA=math.pi*(3-5**0.5)
def save(s): json.dump(s,open(f"scenes/{s['name']}.json","w"),indent=1)
def mix(a,b,t):
    a=[int(a[i:i+2],16) for i in (1,3,5)]; b=[int(b[i:i+2],16) for i in (1,3,5)]
    return '#%02X%02X%02X'%tuple(round(a[i]+(b[i]-a[i])*t) for i in range(3))
def ramp(cols,t):
    t=min(max(t,0),0.9999); n=len(cols)-1; i=int(t*n); return mix(cols[i],cols[i+1],t*n-i)
ASPECT=16/9  # coordinates: x 0..1 across, y 0..1 down; r is a fraction of canvas height
# ---------- OIL ON WATER, night ----------
PEARL,GOLD,ICE,ROSE='#F3F1EC','#E8C77A','#A9C7E8','#E8A9B8'
def constellation():
    drops=[]; n=320; cx,cy=0.6,0.5
    for i in range(n):
        k=i/n; a=i*GA; rad=0.04+0.43*k**0.62
        x=cx+rad*math.cos(a)/ASPECT; y=cy+rad*math.sin(a)
        r=0.003+0.022*k**1.7
        drops.append(dict(t=round(0.2+2.2*k,3),x=round(x,4),y=round(y,4),r=round(r,4),colour=ramp([PEARL,GOLD,ROSE,ICE],k)))
    stir=[[3.0+0.04*j, round(0.6+ (0.08+0.006*j)*math.cos(1.2+0.09*j)/ASPECT,4), round(0.5+(0.08+0.006*j)*math.sin(1.2+0.09*j),4)] for j in range(60)]
    return dict(name='oil-constellation',material='oil-on-water',base='#0B0D12',seconds=9,moments=[4,5,6,7,8,9],seeds=6,
        drops=drops,strokes=[dict(tool='finger',points=stir)],
        intent='320 drops on a golden-angle spiral, tiny pearl at the centre growing to large ice blue at the rim, one slow outward stir bends the spiral into a galaxy arm.')
def cell():
    rnd=random.Random(11); drops=[dict(t=0.3,x=0.40,y=0.5,r=0.36,colour=PEARL)]
    placed=[]
    for i in range(70):
        for _ in range(200):
            a=rnd.random()*2*math.pi; d=0.30*math.sqrt(rnd.random()); r=0.006+0.05*rnd.random()**3
            x=0.40+d*math.cos(a)/ASPECT; y=0.5+d*math.sin(a)
            if math.hypot((x-0.40)*ASPECT,y-0.5)+r>0.33: continue
            if any(math.hypot((x-px)*ASPECT,y-py)<r+pr+0.006 for px,py,pr in placed): continue
            placed.append((x,y,r)); drops.append(dict(t=round(1.2+0.01*i,3),x=round(x,4),y=round(y,4),r=round(r,4),colour=[ICE,GOLD,ROSE][i%3])); break
    for i in range(46):
        a=i*GA*1.7; d=0.40+0.12*rnd.random()
        drops.append(dict(t=round(1.6+0.02*i,3),x=round(0.40+d*math.cos(a)/ASPECT,4),y=round(0.5+d*math.sin(a),4),r=round(0.003+0.012*rnd.random()**2,4),colour=[PEARL,ICE,GOLD][i%3]))
    return dict(name='oil-cell',material='oil-on-water',base='#0B0D12',seconds=8,moments=[3,4,5,6,7,8],seeds=6,drops=[d for d in drops if 0.02<d['x']<0.98 and 0.03<d['y']<0.97],strokes=[],
        intent='One huge pearl body filling most of the frame, packed with ice, gold and rose lenses of every size like a living cell, a loose ring of tiny satellites outside.')
def tide():
    rnd=random.Random(5); drops=[]
    for i in range(160):
        x=rnd.random(); y=0.80+0.10*rnd.gauss(0,0.5); r=0.012+0.045*rnd.random()**2
        drops.append(dict(t=round(0.2+0.008*i,3),x=round(x,4),y=round(y,4),r=round(r,4),colour=mix(GOLD,'#C9933E',rnd.random())))
    for i in range(60):
        k=i/60; x=0.08+0.84*rnd.random(); y=0.72-0.62*k**0.8+0.05*rnd.random()
        drops.append(dict(t=round(2+0.02*i,3),x=round(x,4),y=round(y,4),r=round(0.024*(1-k)**1.5+0.003,4),colour=PEARL if i%4 else ICE))
    return dict(name='oil-tide',material='oil-on-water',base='#0B0D12',seconds=8,moments=[3,4,5,6,7,8],seeds=6,drops=drops,strokes=[],
        intent='A dense gold shoreline merging along the lower fifth, single pearl drops rising and shrinking into the dark above it.')
# ---------- WATER ----------
def water_ember():
    I,I2,E,E2='#1E2A78','#2F55D4','#E8552B','#F2A541'; ev=[]
    xs=[0.14,0.27,0.38,0.52,0.61,0.74,0.86]; cs=[I,I2,E,I,E2,I2,E]
    for i,(x,c) in enumerate(zip(xs,cs)):
        ev.append(dict(t=round(0.3+0.45*i,2),x=x,y=0.12+0.04*(i%2),r=0.012,colour=c,hold=round(0.8+0.25*(i%3),2)))
    return dict(name='water-indigo-ember',material='water',base='#F4F1EA',seconds=16,moments=[6,8,10,12,14,16],seeds=6,drops=ev,strokes=[],
        intent='Seven held drops in a rhythm across the top, indigo and ember alternating, sinking into tall curling plumes with fine filaments.')
def water_night():
    W_,C,E='#F3F1EC','#3E6BFF','#FF6A3D'; ev=[]
    for i,(x,c,h) in enumerate([(0.22,W_,1.6),(0.36,C,1.2),(0.5,W_,2.0),(0.64,E,0.9),(0.78,W_,1.4)]):
        ev.append(dict(t=round(0.4+0.6*i,2),x=x,y=0.14,r=0.014,colour=c,hold=h))
    sweep=[[9+0.05*j,round(0.1+0.8*j/60,4),round(0.62+0.05*math.sin(j/9),4)] for j in range(61)]
    return dict(name='water-night-silk',material='water',base='#0B0D12',seconds=18,moments=[8,10,12,14,16,18],seeds=6,drops=ev,strokes=[dict(tool='finger',points=sweep)],
        intent='White ink with one cobalt and one ember thread on night water, then one slow horizontal sweep that pulls every plume into silk.')
# ---------- HONEY / MILK ----------
def honey():
    cols=['#7A1F12','#1F3A68','#2F6B4F','#E3A21A']; strokes=[]
    for k,c in enumerate(cols):
        pts=[[round(0.5+0.25*k+0.02*j,3), round(0.5+(0.30-0.05*k)*math.cos(math.pi*(0.15+0.7*j/40))/ASPECT,4), round(0.52-(0.26-0.04*k)*math.sin(math.pi*(0.15+0.7*j/40)),4)] for j in range(41)]
        strokes.append(dict(tool='pour',colour=c,points=pts,width=0.018))
    return dict(name='honey-amber-fold',material='honey',base=None,seconds=14,moments=[5,7,9,11,13,14],seeds=6,drops=[],strokes=strokes,
        intent='Four ribbons poured as nested arcs, oxblood, indigo, green and saffron, slowly folding over themselves.')
def milk():
    pts=[[round(0.4+0.03*j,3),round(0.5+0.004*j*math.cos(j*0.35)/ASPECT,4),round(0.45+0.004*j*math.sin(j*0.35),4)] for j in range(70)]
    return dict(name='milk-spiral-pour',material='milk-in-tea',base=None,seconds=14,moments=[5,7,9,11,13,14],seeds=6,
        drops=[dict(t=6.0,x=0.62,y=0.3,r=0.012,colour='#3B2416',hold=1.0)],strokes=[dict(tool='pour',colour='#FFFFFF',points=pts,width=0.014)],
        intent='One slow spiral pour of milk clouding outward, then a dark tea drop sinking through it.')
# ---------- MARBLING ----------
SAF=['#1F3A68','#B23A2E','#E3A21A','#2F6B4F']
def ebru_stone():
    rnd=random.Random(3); drops=[]; t=0.2
    for layer,c in enumerate(SAF+['#F3EBD8']):
        for _ in range(26 if layer<4 else 40):
            drops.append(dict(t=round(t,3),x=round(rnd.random(),4),y=round(rnd.random(),4),r=round(0.05-0.008*layer,4),colour=c)); t+=0.03
    return dict(name='ebru-saffron-stone',material='marbling',base='#F3EBD8',seconds=6,moments=[4,5,6],seeds=6,drops=drops,strokes=[],
        intent='Classic stone ebru: five rounds of drops, indigo, red, saffron, green, then white veins, each round pushing the last into nested stones.')
def nonpareil():
    s=ebru_stone(); s['name']='marbling-nonpareil'
    s['strokes']=[dict(tool='rake',spacing=0.045,direction='down',points=[[6.2,0.5,0.0],[7.4,0.5,1.0]]),
                  dict(tool='comb',spacing=0.008,direction='across',points=[[8.0,0.0,0.5],[9.6,1.0,0.5]])]
    s['seconds']=10; s['moments']=[10]; s['intent']='The stone ground raked once top to bottom, then a fine comb across: the classic nonpareil feather.'; return s
def comb_pull():
    bands=['#1F3A68','#B23A2E','#E3A21A','#F3EBD8']; drops=[]; t=0.2
    for row in range(20):
        for col in range(14):
            drops.append(dict(t=round(t,3),x=round((col+0.5)/14,4),y=round((row+0.5)/20,4),r=0.035,colour=bands[row%4])); t+=0.004
    return dict(name='marbling-arches',material='marbling',base='#F3EBD8',seconds=8,moments=[8],seeds=3,drops=drops,
        strokes=[dict(tool='rake',spacing=0.06,direction='down',points=[[3.0,0.5,0.0],[3.8,0.5,1.0]]),dict(tool='rake',spacing=0.06,direction='up',points=[[4.6,0.53,1.0],[5.4,0.53,0.0]])],
        intent='Even colour bands, then one rake down and one back up, offset by half a tine: crisp pointed arches.')
def sumi():
    drops=[]; t=0.2
    for i in range(40):
        drops.append(dict(t=round(t,3),x=0.42,y=0.48,r=0.012,colour='#141414' if i%2==0 else 'clear')); t+=0.12
    for i in range(24):
        drops.append(dict(t=round(t,3),x=0.66,y=0.36,r=0.010,colour='#141414' if i%2==0 else 'clear')); t+=0.12
    breath=[[t+0.5+0.06*j,round(0.15+0.7*j/40,4),round(0.75-0.25*math.sin(j/40*math.pi),4)] for j in range(41)]
    return dict(name='suminagashi-breath',material='suminagashi',base='#EDEBE6',seconds=round(t+5,1),moments=[round(t+2+k,1) for k in range(4)],seeds=6,drops=drops,
        strokes=[dict(tool='breath',points=breath)],
        intent='Two ring centres, 40 and 24 alternating ink and clear drops, then one slow breath across that bends them into a drifting contour map.')
# ---------- PAPER ----------
def glaze():
    cols=['#E3A21A','#B23A2E','#1F3A68']; strokes=[]
    for k,c in enumerate(cols):
        y0=0.25+0.18*k; x0=0.12+0.1*k
        pts=[[round(0.5+4*k+0.05*j,3),round(x0+0.55*j/30,4),round(y0+0.015*math.sin(j/5),4)] for j in range(31)]
        strokes.append(dict(tool='flat-brush',colour=c,width=0.16,load='full',points=pts))
    return dict(name='paper-three-glazes',material='watercolour-paper',base='#EFE6D2',seconds=24,moments=[24],seeds=3,drops=[],strokes=strokes,
        intent='Three wide glazes, saffron, red and indigo, each laid after the last has dried, overlapping into clear mixed colour with granulation.')
def sky():
    strokes=[]
    for k in range(7):
        y=0.12+0.08*k; c=mix('#1F3A68','#9CC9C4',k/6)
        strokes.append(dict(tool='flat-brush',colour=c,width=0.10,load=round(1-0.1*k,2),points=[[round(0.4+0.5*k+0.03*j,3),round(0.05+0.9*j/30,4),y] for j in range(31)]))
    strokes.append(dict(tool='round-brush',colour='#B23A2E',width=0.03,load='full',points=[[4.2,0.68,0.44],[4.4,0.70,0.46]]))
    return dict(name='paper-sky-bloom',material='watercolour-paper',base='#F7F5F0',seconds=20,moments=[6,12,20],seeds=3,drops=[],strokes=strokes,
        intent='A graded sky wash, indigo fading to sea green, with one red touch dropped wet-in-wet that blooms into the sky.')
for f in [constellation,cell,tide,water_ember,water_night,honey,milk,ebru_stone,nonpareil,comb_pull,sumi,glaze,sky]: save(f())
import os; print(sorted(os.listdir('scenes')))
# ================= VIBRANT SET =================
V=dict(magenta='#FF2D8A',cobalt='#2F5BFF',cyan='#19C6E6',saffron='#FFB000',ember='#FF5A1F',violet='#7A3CFF',lime='#B6E33A',teal='#00A88F',pearl='#F6F3EC',rose='#FF8FB1',gold='#F2C14E',ink='#121420')
SPEC=[V['magenta'],V['ember'],V['saffron'],V['lime'],V['teal'],V['cyan'],V['cobalt'],V['violet'],V['magenta']]
def nebula():
    drops=[]; n=420; cx,cy=0.58,0.52
    for i in range(n):
        k=i/n; a=i*GA; rad=0.03+0.46*k**0.6
        drops.append(dict(t=round(0.2+2.4*k,3),x=round(cx+rad*math.cos(a)/ASPECT,4),y=round(cy+rad*math.sin(a),4),
                          r=round(0.003+0.02*k**1.7,4),colour=ramp(SPEC,k*0.92)))
    stir=[[3.2+0.035*j,round(cx+(0.06+0.0065*j)*math.cos(0.4+0.1*j)/ASPECT,4),round(cy+(0.06+0.0065*j)*math.sin(0.4+0.1*j),4)] for j in range(64)]
    return dict(name='oil-nebula',material='oil-on-water',base='#0B0D12',seconds=10,moments=[4,5,6,7,8,10],seeds=6,drops=drops,strokes=[dict(tool='finger',points=stir)],
        intent='420 drops on a golden spiral whose colour runs the whole spectrum, magenta to ember to lime to cobalt to violet, stirred once into a spiral galaxy.')
def agate():
    # nested lenses: each body gets 3 to 5 rings of different colours dropped inside each other
    rnd=random.Random(21); drops=[]; t=0.2
    centres=[(0.30,0.42,0.20),(0.62,0.58,0.27),(0.82,0.28,0.12),(0.15,0.78,0.09),(0.48,0.20,0.08),(0.90,0.80,0.07)]
    pal=[[V['cobalt'],V['cyan'],V['pearl'],V['saffron'],V['magenta']],[V['violet'],V['magenta'],V['rose'],V['pearl'],V['gold']],
         [V['teal'],V['lime'],V['pearl']],[V['ember'],V['saffron'],V['pearl']],[V['magenta'],V['pearl'],V['cyan']],[V['cyan'],V['cobalt'],V['pearl']]]
    for (x,y,R),cols in zip(centres,pal):
        for j,c in enumerate(cols):
            r=R*(1-j/len(cols))**0.9
            drops.append(dict(t=round(t,2),x=round(x+0.006*rnd.gauss(0,1),4),y=round(y+0.006*rnd.gauss(0,1),4),r=round(r,4),colour=c)); t+=0.35
    for i in range(90):
        drops.append(dict(t=round(t+0.01*i,3),x=round(rnd.random(),4),y=round(rnd.random(),4),r=round(0.003+0.01*rnd.random()**2,4),colour=rnd.choice(list(V.values())[:9])))
    sc=[[round(t+0.5+0.05*j,3),round(0.12+0.78*j/60,4),round(0.5+0.22*math.sin(j/60*2*math.pi),4)] for j in range(61)]
    return dict(name='oil-agate',material='oil-on-water',base='#0B0D12',seconds=round(t+6,1),moments=[round(t+2+k,1) for k in range(5)],seeds=6,drops=drops,strokes=[dict(tool='finger',points=sc)],
        intent='Six bodies built like cut agate: each one is 3 to 5 lenses of different colours dropped inside each other, with a dust of tiny bright drops between them, then one slow S-stir through all of them that drags the rings into agate bands.')
def collision():
    ev=[]; warm=[V['magenta'],V['ember'],V['saffron']]; cool=[V['cobalt'],V['cyan'],V['violet']]
    for i in range(9):
        ev.append(dict(t=round(0.3+0.35*i,2),x=round(0.08+0.02*i,3),y=round(0.2+0.07*i,3),r=0.012,colour=warm[i%3],hold=1.0,push=[0.9,0.1]))
        ev.append(dict(t=round(0.45+0.35*i,2),x=round(0.92-0.02*i,3),y=round(0.24+0.07*i,3),r=0.012,colour=cool[i%3],hold=1.0,push=[-0.9,-0.1]))
    return dict(name='water-collision',material='water',base='#F6F3EC',seconds=16,moments=[6,8,10,12,14,16],seeds=6,drops=ev,strokes=[],
        intent='Warm inks (magenta, ember, saffron) pushed in from the left and cool inks (cobalt, cyan, violet) from the right, meeting in the middle in curling vortex pairs.')
def aurora():
    ev=[]; cols=[V['cyan'],V['lime'],V['violet'],V['teal'],V['magenta'],V['cyan'],V['pearl']]
    for i,c in enumerate(cols):
        ev.append(dict(t=round(0.3+0.5*i,2),x=round(0.12+0.125*i,3),y=0.1,r=0.013,colour=c,hold=1.4))
    sweep=[[8+0.05*j,round(0.05+0.9*j/70,4),round(0.55+0.08*math.sin(j/7),4)] for j in range(71)]
    return dict(name='water-aurora',material='water',base='#0B0D12',seconds=18,moments=[8,10,12,14,16,18],seeds=6,drops=ev,strokes=[dict(tool='finger',points=sweep)],
        intent='Cyan, lime, violet, teal and magenta veils on night water, swept sideways into an aurora.')
def peacock():
    cols=[V['cobalt'],V['teal'],V['saffron'],V['magenta'],V['pearl'],V['ink'],V['ember'],V['lime']]; rnd=random.Random(8); drops=[]; t=0.2
    for layer,c in enumerate(cols):
        for _ in range(30):
            drops.append(dict(t=round(t,3),x=round(rnd.random(),4),y=round(rnd.random(),4),r=round(0.045-0.004*layer,4),colour=c)); t+=0.02
    st=[dict(tool='rake',spacing=0.05,direction='down',points=[[t+0.3,0.5,0.0],[t+1.1,0.5,1.0]]),
        dict(tool='rake',spacing=0.05,direction='up',points=[[t+1.5,0.525,1.0],[t+2.3,0.525,0.0]]),
        dict(tool='comb',spacing=0.012,direction='across',points=[[t+2.8,0.0,0.5],[t+4.2,1.0,0.5]]),
        dict(tool='wave-comb',spacing=0.04,amplitude=0.02,wavelength=0.08,direction='across',points=[[t+4.6,1.0,0.5],[t+6.0,0.0,0.5]])]
    return dict(name='marbling-peacock',material='marbling',base='#F3EBD8',seconds=round(t+7,1),moments=[round(t+7,1)],seeds=4,drops=drops,strokes=st,
        intent='Eight colours as stone, raked down and back, combed across, then a wave comb back: the full peacock eye pattern.')
def tulips():
    cols=[V['magenta'],V['saffron'],V['cobalt'],V['ember'],V['violet']]; drops=[]; strokes=[]; t=0.2
    for k in range(6):
        x=0.12+0.152*k
        for j,c in enumerate([cols[k%5],V['pearl'],cols[(k+2)%5],V['pearl']]):
            drops.append(dict(t=round(t,2),x=round(x,3),y=0.62,r=round(0.07-0.014*j,3),colour=c)); t+=0.15
        strokes.append(dict(tool='stylus',points=[[t+0.1+0.02*m,round(x,3),round(0.75-0.3*m/20,3)] for m in range(21)]))
        strokes.append(dict(tool='stylus',points=[[t+0.6+0.02*m,round(x-0.02+0.02*math.sin(m/6),3),round(0.6-0.1*m/20,3)] for m in range(21)]))
    return dict(name='marbling-tulips',material='marbling',base='#0E2A3A',seconds=round(t+4,1),moments=[round(t+4,1)],seeds=3,drops=drops,strokes=strokes,
        intent='Six nested drops on a deep teal ground, each pulled up with a stylus into an ebru tulip, magenta, saffron, cobalt, ember, violet.')
def sumi_colour():
    drops=[]; t=0.2; seq=[V['ink'],'clear',V['cobalt'],'clear',V['ember'],'clear']
    for i in range(48): drops.append(dict(t=round(t,3),x=0.40,y=0.50,r=0.012,colour=seq[i%6])); t+=0.11
    for i in range(30): drops.append(dict(t=round(t,3),x=0.70,y=0.32,r=0.010,colour=seq[(i+2)%6])); t+=0.11
    breath=[[t+0.5+0.06*j,round(0.1+0.8*j/40,4),round(0.8-0.3*math.sin(j/40*math.pi),4)] for j in range(41)]
    return dict(name='suminagashi-colour',material='suminagashi',base='#EDEBE6',seconds=round(t+5,1),moments=[round(t+2+k,1) for k in range(4)],seeds=6,drops=drops,
        strokes=[dict(tool='breath',points=breath)],intent='Suminagashi in black, cobalt and ember rings, breathed into a contour map.')
def wet_rainbow():
    strokes=[]; cols=[V['magenta'],V['ember'],V['saffron'],V['lime'],V['teal'],V['cobalt'],V['violet']]
    strokes.append(dict(tool='flat-brush',colour='clear',width=0.5,load='full',points=[[0.2+0.03*j,round(0.08+0.84*j/30,4),0.5] for j in range(31)]))
    for k,c in enumerate(cols):
        x=0.12+0.125*k
        strokes.append(dict(tool='round-brush',colour=c,width=0.06,load='full',points=[[1.6+0.25*k+0.02*m,round(x+0.02*math.sin(m/3),4),round(0.3+0.4*m/12,4)] for m in range(13)]))
    return dict(name='paper-wet-rainbow',material='watercolour-paper',base='#F7F5F0',seconds=24,moments=[4,8,24],seeds=3,drops=[],strokes=strokes,
        intent='A clear wet band, then seven vivid strokes dropped into it side by side, bleeding into each other wet-in-wet into a soft rainbow, dried with blooms.')
def glaze_grid():
    strokes=[]; cols=[V['saffron'],V['magenta'],V['cyan'],V['ember'],V['cobalt'],V['lime']]; t=0.5
    rects=[(0.10,0.15,0.38,0.45),(0.28,0.30,0.38,0.45),(0.46,0.18,0.38,0.45),(0.20,0.50,0.38,0.40),(0.40,0.45,0.38,0.42),(0.58,0.40,0.30,0.45)]
    for (x,y,w,h),c in zip(rects,cols):
        rows=6
        for r in range(rows):
            yy=y+h*(r+0.5)/rows
            strokes.append(dict(tool='flat-brush',colour=c,width=round(h/rows*1.15,4),load=0.8,points=[[round(t+0.02*j,3),round(x+w*j/20,4),round(yy,4)] for j in range(21)]))
            t+=0.45
        t+=4.0
    return dict(name='paper-glaze-grid',material='watercolour-paper',base='#EFE6D2',seconds=round(t+2,1),moments=[round(t+2,1)],seeds=2,drops=[],strokes=strokes,
        intent='Six translucent glaze blocks in vivid colours, each laid after the last has dried, overlapping into clean optical mixes where they cross.')
for f in [nebula,agate,collision,aurora,peacock,tulips,sumi_colour,wet_rainbow,glaze_grid]: save(f())
# ================= FULL-BLEED PASS =================
import glob, copy
def spiral(t0,cx,cy,r0,r1,turns,n=70,cw=1):
    return [[round(t0+0.035*j,3),round(cx+(r0+(r1-r0)*j/n)*math.cos(cw*turns*2*math.pi*j/n)/ASPECT,4),round(cy+(r0+(r1-r0)*j/n)*math.sin(cw*turns*2*math.pi*j/n),4)] for j in range(n+1)]
def scurve(t0,y,amp,n=70):
    return [[round(t0+0.035*j,3),round(-0.02+1.04*j/n,4),round(y+amp*math.sin(2*math.pi*j/n),4)] for j in range(n+1)]
def eight(t0,cx,cy,w,h,n=90):
    return [[round(t0+0.035*j,3),round(cx+w*math.sin(2*math.pi*j/n),4),round(cy+h*math.sin(4*math.pi*j/n),4)] for j in range(n+1)]
def field(seed,cols,rmin,rmax,t0,dt,spacing):
    # hexagonal field of drops covering the whole frame, colour flowing diagonally with noise
    rnd=random.Random(seed); out=[]; row=0; y=-0.02
    while y<1.03:
        x=-0.02+(spacing/2/ASPECT if row%2 else 0)
        while x<1.03:
            k=((x*ASPECT+y)/(ASPECT+1)+0.12*rnd.gauss(0,1))%1
            out.append(dict(t=round(t0,3),x=round(x+0.25*spacing*rnd.gauss(0,1)/ASPECT,4),y=round(y+0.25*spacing*rnd.gauss(0,1),4),r=round(rmin+(rmax-rmin)*rnd.random(),4),colour=ramp(cols,k)))
            t0+=dt; x+=spacing/ASPECT
        y+=spacing*0.866; row+=1
    return out,t0
OILBG={'oil-nebula':[V['violet'],V['cobalt'],V['teal'],V['magenta']],'oil-agate':[V['ink'],V['cobalt'],V['violet'],V['ink']],
       'oil-constellation':[V['cobalt'],V['violet'],V['ink'],V['teal']],'oil-cell':[V['teal'],V['cobalt'],V['violet'],V['teal']],'oil-tide':[V['violet'],V['cobalt'],V['ember'],V['saffron']]}
for f in glob.glob('scenes/*.json'):
    s=json.load(open(f)); n=s['name']; m=s['material']; add=[]; st=s.get('strokes',[])
    T=max([d['t'] for d in s['drops']]+[p[0] for x in st for p in x.get('points',[])]+[0])
    if m=='oil-on-water':
        bg,_=field(len(n)*7,[mix(c,'#0B0D12',0.5) for c in OILBG[n]],0.02,0.045,0.05,0.0004,0.09)   # a full sheet of deep-colour lenses under everything
        s['drops']=bg+s['drops']
        s['strokes']=st+[dict(tool='finger',points=spiral(T+0.6,0.22,0.3,0.02,0.16,1.6)),dict(tool='finger',points=spiral(T+3.2,0.8,0.72,0.02,0.14,1.4,cw=-1)),
                         dict(tool='finger',points=scurve(T+5.8,0.86,0.05))]
    elif m=='water':
        bgc=[V['cobalt'],V['violet'],V['magenta'],V['ember'],V['saffron']] if s['base']!='#0B0D12' else [V['cyan'],V['violet'],V['magenta'],V['teal'],V['pearl']]
        rnd=random.Random(len(n)); extra=[]
        for i in range(26):
            extra.append(dict(t=round(0.2+0.18*i,2),x=round(0.03+0.94*i/25,3),y=round(0.08+0.06*rnd.random(),3),r=0.011,colour=ramp(bgc,i/26),hold=round(0.9+0.8*rnd.random(),2)))
        for i in range(14):
            extra.append(dict(t=round(4+0.2*i,2),x=round(0.05+0.9*rnd.random(),3),y=round(0.55+0.35*rnd.random(),3),r=0.009,colour=ramp(bgc,rnd.random()),hold=0.8))
        s['drops']=s['drops']+extra
        s['strokes']=st+[dict(tool='finger',points=eight(T+3,0.5,0.55,0.3,0.18)),dict(tool='finger',points=spiral(T+7,0.25,0.7,0.02,0.12,1.3)),dict(tool='finger',points=spiral(T+9,0.76,0.4,0.02,0.12,1.3,cw=-1))]
        s['seconds']=round(max(s['seconds'],T+14),1); s['moments']=[round(s['seconds']-2*k,1) for k in range(5,-1,-1)]
    elif m in ('honey','milk-in-tea'):
        s['strokes']=st+[dict(tool='finger',points=spiral(T+0.8,0.5,0.5,0.04,0.36,1.2)),dict(tool='finger',points=scurve(T+4,0.2,0.06)),dict(tool='finger',points=scurve(T+6,0.82,-0.06))]
        s['seconds']=round(max(s['seconds'],T+12),1); s['moments']=[round(s['seconds']-2*k,1) for k in range(5,-1,-1)]
    elif m=='suminagashi':
        s['strokes']=st+[dict(tool='breath',points=spiral(T+5,0.5,0.5,0.05,0.35,0.8))]
        s['seconds']=round(s['seconds']+4,1); s['moments']=[round(s['seconds']-1.5*k,1) for k in range(3,-1,-1)]
    elif m=='marbling' and n=='marbling-tulips':
        ground,_=field(5,[V['cobalt'],V['teal'],V['violet']],0.05,0.07,0.02,0.002,0.12)
        s['drops']=ground+s['drops']; s['base']='#0E2A3A'
    elif m=='watercolour-paper':
        wash=dict(tool='flat-brush',colour='clear',width=1.1,load='full',points=[[0.1+0.02*j,round(-0.05+1.1*j/40,4),0.5] for j in range(41)])
        if n=='paper-sky-bloom' or n=='paper-wet-rainbow': pass
        else:
            under=[dict(tool='flat-brush',colour=ramp([V['saffron'],V['rose'],V['cyan']],k/5),width=0.22,load=0.35,points=[[round(0.1+0.4*k+0.02*j,3),round(-0.05+1.1*j/40,4),round(0.1+0.18*k,4)] for j in range(41)]) for k in range(6)]
            for x in st:
                for p in x['points']: p[0]=round(p[0]+8,3)
            s['strokes']=[wash]+under+st; s['seconds']=round(s['seconds']+8,1); s['moments']=[s['seconds']]
    s['intent']=s['intent']+' Full bleed: colour covers the whole frame, then finger moves on top.'
    json.dump(s,open(f,'w'),indent=1)
print('done')
# ================= BIG-GESTURE PASS =================
def sweep(t0,pts_ctrl,n=90,width=0.11):
    # smooth long stroke through control points (Catmull-Rom), as a wide finger/brush
    P=pts_ctrl; out=[]
    for j in range(n+1):
        u=j/n*(len(P)-1); i=min(int(u),len(P)-2); f=u-i
        p0=P[max(i-1,0)];p1=P[i];p2=P[i+1];p3=P[min(i+2,len(P)-1)]
        c=lambda a,b,c_,d: 0.5*((2*b)+(-a+c_)*f+(2*a-5*b+4*c_-d)*f*f+(-a+3*b-3*c_+d)*f*f*f)
        out.append([round(t0+0.03*j,3),round(c(p0[0],p1[0],p2[0],p3[0]),4),round(c(p0[1],p1[1],p2[1],p3[1]),4)])
    return dict(tool='finger',width=width,points=out)
GEST=[[(-0.05,0.75),(0.25,0.35),(0.55,0.6),(0.85,0.2),(1.05,0.4)],
      [(1.05,0.9),(0.7,0.7),(0.45,0.92),(0.15,0.55),(-0.05,0.7)],
      [(0.1,-0.05),(0.3,0.3),(0.2,0.6),(0.45,0.85),(0.6,1.05)]]
for f in glob.glob('scenes/*.json'):
    s=json.load(open(f)); m=s['material']; n=s['name']
    st=[x for x in s.get('strokes',[]) if not (x.get('tool')=='finger' and len(x.get('points',[]))>60 and n.startswith('oil'))]
    T=max([d['t'] for d in s['drops']]+[p[0] for x in st for p in x.get('points',[])]+[0])
    if m=='oil-on-water':
        keep=[d for d in s['drops'] if d['r']>=0.02 and d['t']>=0.2]   # hero bodies only, no dust, no old field
        rnd=random.Random(len(n)); big=[]
        for i in range(34):                                   # a few big lenses instead of a sheet of small ones
            big.append(dict(t=round(0.05+0.02*i,3),x=round(rnd.random(),4),y=round(rnd.random(),4),r=round(0.05+0.08*rnd.random(),4),
                            colour=mix(ramp(OILBG[n],rnd.random()),'#0B0D12',0.35)))
        hero=[dict(d,r=max(d['r']*1.8,0.022)) for d in s['drops'] if d['r']<0.02 and d['t']>=0.2]
        s['drops']=big+keep+hero[::3]
        s['strokes']=[x for x in st if x.get('tool')!='finger' or len(x.get('points',[]))<=60]+[sweep(T+0.8+2.9*k,g,width=0.12-0.02*k) for k,g in enumerate(GEST)]
        s['seconds']=round(T+11,1); s['moments']=[round(s['seconds']-1.5*k,1) for k in range(5,-1,-1)]
    elif m=='water':
        for d in s['drops']: d['r']=max(d['r'],0.022); d['hold']=round(max(d.get('hold',1),1.4),2)
        s['drops']=s['drops'][::2] if len(s['drops'])>24 else s['drops']
        s['strokes']=[x for x in st if x.get('tool')!='finger']+[sweep(T+2+3*k,g,width=0.14) for k,g in enumerate(GEST)]
        s['seconds']=round(T+14,1); s['moments']=[round(s['seconds']-2*k,1) for k in range(5,-1,-1)]
    elif m in ('honey','milk-in-tea'):
        for x in s['strokes']:
            if x.get('tool')=='pour': x['width']=max(x.get('width',0.02),0.045)
        s['strokes']=[x for x in s['strokes'] if x.get('tool')!='finger']+[sweep(T+1+3*k,g,width=0.14) for k,g in enumerate(GEST[:2])]
    elif m=='watercolour-paper':
        for x in s['strokes']:
            if x.get('tool') in ('round-brush',): x['tool']='flat-brush'; x['width']=max(x.get('width',0.03),0.12)
            elif x.get('tool')=='flat-brush': x['width']=max(x['width'],0.14)
    elif m=='marbling':
        for d in s['drops']: d['r']=max(d['r'],0.045)
    elif m=='suminagashi':
        for d in s['drops']: d['r']=max(d['r'],0.02)
    json.dump(s,open(f,'w'),indent=1)
print('big')
# ================= BRUSH IN WATER (water-mixable oil style) =================
def brush_water(name,base,cols,seed):
    rnd=random.Random(seed); strokes=[]; t=0.3
    # 1. loaded fan brush laid in: short dense dabs with a twist, paint released while moving
    for k,c in enumerate(cols):
        cx,cy=0.25+0.5*rnd.random(),0.25+0.5*rnd.random(); a=rnd.random()*2*math.pi
        pts=[[round(t+0.02*j,3),round(cx+0.10*math.cos(a+j/14)*j/30/ASPECT,4),round(cy+0.10*math.sin(a+j/14)*j/30,4)] for j in range(31)]
        strokes.append(dict(tool='brush-in-water',colour=c,width=0.07,load='full',release='while-moving',points=pts)); t+=0.9
    # 2. long slow drags through the paint: stretch it into ribbons and thin sharp threads
    for g in GEST: strokes.append(dict(sweep(t,g,n=110,width=0.05),tool='finger')); t+=3.6
    # 3. one wide slow swirl to curl the threads
    strokes.append(dict(tool='finger',width=0.09,points=spiral(t,0.55,0.55,0.03,0.3,1.1,n=90)))
    return dict(name=name,material='water',base=base,seconds=round(t+6,1),moments=[round(t+6-1.5*k,1) for k in range(5,-1,-1)],seeds=6,drops=[],strokes=strokes,
        tuning=dict(diffusion='very low',inkFade=0,gravityScale=0.2,note='paint stays sharp-edged: ribbons and hair-thin threads, no soft plumes'),
        intent='Water-mixable oil paint: a loaded fan brush laid into water, then dragged slowly so the paint stretches into dense ribbons, veils and hair-thin sharp threads, then curled once.')
for s in [brush_water('brush-teal','#BFE3E6',['#0B6E8A','#1FA6C0','#0A2C5A','#5FD0DC'],4),
          brush_water('brush-spectrum','#F4F1EA',[V['cobalt'],V['magenta'],V['saffron'],V['teal'],V['ember'],V['violet']],9),
          brush_water('brush-night','#0B0D12',[V['cyan'],V['pearl'],V['magenta'],V['gold']],13)]: save(s)
print('brush')
# ================= ABSTRACT OIL ON CANVAS (impasto, knife, gesture) =================
def knife(t,c,x0,y0,x1,y1,w,load=1.0,n=14,wobble=0.004,rnd=None):
    rnd=rnd or random
    return dict(tool='palette-knife',colour=c,width=round(w,4),load=load,
        points=[[round(t+0.012*j,3),round(x0+(x1-x0)*j/n+wobble*rnd.gauss(0,1),4),round(y0+(y1-y0)*j/n+wobble*rnd.gauss(0,1),4)] for j in range(n+1)])
def canvas_sunset():
    rnd=random.Random(1); st=[]; t=0.2
    sky=['#F2A541','#FF7A2F','#FF5A1F','#E8552B','#FFB000','#FBD38D']
    for i in range(60):   # sky: wide horizontal knife pulls, warm
        y=0.05+0.45*rnd.random(); x=rnd.random()*0.8
        st.append(knife(t,rnd.choice(sky),x,y,x+0.15+0.2*rnd.random(),y+0.01*rnd.gauss(0,1),0.04+0.05*rnd.random(),rnd=rnd)); t+=0.18
    for i in range(50):   # water: cooler pulls with warm reflections
        y=0.55+0.42*rnd.random(); x=rnd.random()*0.85
        c=rnd.choice(['#2F5BFF','#9CC9C4','#5FD0DC','#E8EEF2']) if rnd.random()<0.7 else rnd.choice(sky)
        st.append(knife(t,c,x,y,x+0.1+0.15*rnd.random(),y,0.03+0.03*rnd.random(),rnd=rnd)); t+=0.18
    for i in range(7):    # dark vertical masts / reflections
        x=0.2+0.6*rnd.random(); st.append(knife(t,'#1A1410',x,0.38+0.05*rnd.random(),x+0.004,0.72+0.08*rnd.random(),0.006,load=0.9,n=20,wobble=0.002,rnd=rnd)); t+=0.2
    return dict(name='canvas-knife-sunset',material='canvas',base='#F2E9DA',seconds=round(t+2,1),moments=[round(t+2,1)],seeds=3,drops=[],strokes=st,
        intent='Palette-knife sunset over water: thick warm horizontal pulls in the sky, cool pulls with warm reflections below, thin dark masts. Impasto ridges catch the light.')
def canvas_mosaic():
    rnd=random.Random(2); st=[]; t=0.2; cols=[V['cobalt'],V['teal'],V['saffron'],V['ember'],V['magenta'],V['lime'],'#F6F3EC',V['cyan']]
    for row in range(9):
        for col in range(16):
            x=(col+0.5)/16+0.01*rnd.gauss(0,1); y=(row+0.5)/9+0.01*rnd.gauss(0,1)
            k=(col/16*0.6+row/9*0.4+0.15*rnd.random())%1
            c=ramp([V['ember'],V['saffron'],'#F6F3EC',V['teal'],V['cobalt'],V['violet']],k)
            st.append(knife(t,c,x-0.03,y,x+0.03,y+0.012*rnd.gauss(0,1),0.06,load=1.0,n=6,rnd=rnd)); t+=0.05
    return dict(name='canvas-impasto-mosaic',material='canvas',base='#EDE5D6',seconds=round(t+2,1),moments=[round(t+2,1)],seeds=3,drops=[],strokes=st,
        intent='A field of thick palette-knife dabs, colour flowing diagonally from ember and saffron through white to teal, cobalt and violet: textured impasto mosaic.')
def canvas_gesture():
    rnd=random.Random(3); st=[]; t=0.2; cols=[V['magenta'],V['cobalt'],V['teal'],V['saffron'],V['rose'],'#F6F3EC',V['violet'],V['lime'],'#1A1410']
    for i in range(70):
        cx,cy=rnd.random(),rnd.random(); a=rnd.random()*2*math.pi; L=0.15+0.25*rnd.random(); bend=0.8*rnd.gauss(0,1)
        pts=[[round(t+0.01*j,3),round(cx+L*(j/24-0.5)*math.cos(a+bend*j/24)/ASPECT,4),round(cy+L*(j/24-0.5)*math.sin(a+bend*j/24),4)] for j in range(25)]
        st.append(dict(tool='flat-brush',colour=rnd.choice(cols),width=round(0.035+0.05*rnd.random(),4),load='impasto',points=pts)); t+=0.3
    return dict(name='canvas-gesture',material='canvas',base='#F2E9DA',seconds=round(t+2,1),moments=[round(t+2,1)],seeds=3,drops=[],strokes=st,
        intent='Seventy big curved brush gestures in magenta, cobalt, teal, saffron, rose, violet, lime, white and a little black, layered wet-on-wet into an expressive abstract.')
def canvas_minimal():
    rnd=random.Random(4); st=[]; t=0.2
    for i in range(40):  # pale ground, soft knife
        y=rnd.random(); x=rnd.random()*0.8
        st.append(knife(t,rnd.choice(['#DCE6E8','#C9D6DA','#EEF2F2','#B8C7CC']),x,y,x+0.2+0.2*rnd.random(),y+0.02*rnd.gauss(0,1),0.08,load=0.6,rnd=rnd)); t+=0.12
    for i in range(14):  # the event: red and black knife streak, a cross of yellow
        x=0.52+0.03*rnd.gauss(0,1); st.append(knife(t,rnd.choice(['#E8401C','#FF5A1F','#B2221A','#1A1410']),x,0.15+0.1*rnd.random(),x+0.01*rnd.gauss(0,1),0.85-0.1*rnd.random(),0.012+0.02*rnd.random(),n=22,rnd=rnd)); t+=0.2
    st.append(knife(t,'#FFB000',0.44,0.46,0.66,0.47,0.02,n=18,rnd=rnd)); st.append(knife(t+0.4,'#1A1410',0.3,0.5,0.7,0.505,0.008,n=24,rnd=rnd))
    return dict(name='canvas-red-event',material='canvas',base='#E4EBEC',seconds=round(t+3,1),moments=[round(t+3,1)],seeds=3,drops=[],strokes=st,
        intent='A pale grey-blue knifed ground, broken by one vertical streak of red, ember and black, crossed by a thin saffron and black line. Calm, then one event.')
for f in [canvas_sunset,canvas_mosaic,canvas_gesture,canvas_minimal]: save(f())
print('canvas')
