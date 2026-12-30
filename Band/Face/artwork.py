"""Artwork and bitmap type at native Smart Band 10 resolution."""
import math, random
from PIL import Image, ImageDraw

# Five-column arcade digits. A separate comma keeps the decimal mark below the line.
BITMAP={
'0':[14,17,19,21,25,17,14],'1':[4,12,4,4,4,4,14],'2':[14,17,1,2,4,8,31],
'3':[30,1,1,14,1,1,30],'4':[2,6,10,18,31,2,2],'5':[31,16,16,30,1,1,30],
'6':[14,16,16,30,17,17,14],'7':[31,1,2,4,8,8,8],'8':[14,17,17,14,17,17,14],
'9':[14,17,17,15,1,1,14],'+':[0,4,4,31,4,4,0],'-':[0,0,0,31,0,0,0],
',':[0,0,0,0,0,3,3,2],':':[0,3,3,0,3,3,0]}
def ridges():
    # Layered ridgelines drawn in a cool monochrome palette at one pixel per sample.
    rng=random.Random(62)
    im=Image.new("RGB",(212,520))
    d=ImageDraw.Draw(im)
    def ink(v):
        v=max(0,min(255,int(v)))
        return (v,int(v*1.03) if v<247 else 255,min(255,int(v*1.08)))
    for y in range(520):
        v=4+180*(min(y,228)/228)**2.65
        for x in range(212):
            im.putpixel((x,y),ink(v+rng.uniform(-2,2)))
    for _ in range(80):
        x,y=rng.randrange(212),rng.randrange(149)
        if 13<x<200 and 54<y<117:continue
        d.point((x,y),ink(rng.randrange(40,159)))
    d.ellipse((125,133,173,181),fill=ink(230))
    def ridge(points,rough):
        ys=[0]*212
        def part(left,right,a,b,amp):
            if right-left<=1:
                ys[left]=round(a)
                return
            mid=(right+left)//2
            m=(a+b)*.5+rng.uniform(-amp,amp)
            part(left,mid,a,m,amp*.62)
            part(mid,right,m,b,amp*.62)
        for (x,y),(u,v) in zip(points,points[1:]):part(x,u,y,v,rough)
        return ys
    layers=[
        ([(0,169),(25,185),(64,156),(87,173),(110,146),(149,181),(173,161),(212,174)],9,117,175),
        ([(0,196),(26,176),(44,183),(78,144),(103,167),(136,197),(164,178),(191,194),(212,169)],8,61,159),
        ([(0,218),(46,200),(61,211),(92,195),(126,212),(170,187),(212,153)],9,36,114),
        ([(0,165),(35,187),(55,218),(87,224),(151,254),(212,223)],6,19,68),
        ([(0,215),(64,258),(116,255),(179,223),(212,202)],4,4,5)]
    for i,(points,rough,a,b) in enumerate(layers):
        ys=ridge(points,rough)
        for x,y in enumerate(ys):
            for v in range(y,520):
                z=min(1,(v-y)/56)
                mist=a+(b-a)*(z**.85)
                if i in (0,1) and v<y+31:
                    shift=int((v-y)*.48)
                    k=max(3,min(208,x+shift))
                    slope=ys[k+3]-ys[k-3]
                    if slope<=-3:
                        mist+=(45 if i==0 else 90)*max(0,1-(v-y)/21)*rng.uniform(.55,1.35)
                im.putpixel((x,v),ink(mist+(rng.gauss(0,3) if v<263 else 0)))
        if i>1:
            for x,y in enumerate(ys):
                if rng.random()>.5:continue
                h=rng.randrange(2,5+(i-2)*4)
                for j in range(h):
                    w=int(j*rng.uniform(.08,.23))
                    d.line((x-w,y-h+j,x+w,y-h+j),ink(a))
    return im.convert("RGBA")
