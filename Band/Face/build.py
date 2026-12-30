"""Make an o66 Lua face from original PNG glyphs and plain Lua. macOS + Pillow."""
import io
from pack import write_face
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont
here = Path(__file__).resolve().parent
dest = here.parents[1]/"Sources/Packages/TrioLive.face"
mint, amber, white, gray = "#50eed2", "#ffb754", "#f3f8ff", "#9cafc5"
tiles = {}
def tile(name,w,h,txt,size,color,pill=False):
    im = Image.new("RGBA",(w,h),"black")
    ctx = ImageDraw.Draw(im)
    font=ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf",size)
    x,y,a,b=ctx.textbbox((0,0),txt,font=font)
    assert a-x<=w and b-y<=h,txt
    if pill:
        ctx.rounded_rectangle((47,8,165,h-9),radius=19,fill=amber)
    # Keep decimal commas on the baseline of adjacent digits.
    if txt == ",":
        _,y,_,b=ctx.textbbox((0,0),"8",font=font)
    ctx.text(((w-a-x)//2,(h-b-y)//2),txt,fill=color,font=font)
    tiles[name]=im
for i in range(10): tile("d"+str(i),40,68,str(i),67,white)
tile("dash",40,68,"-",48,gray)
tile("colon",14,68,":",42,mint)
tile("unit",212,32,"mmol/L",19,white)
for k,txt in [("wait","WAITING"),("old","EXPIRED"),("error","CHECK TIME"),("ok","MEASURED")]:
    tile(k,212,32,txt,16,gray if k in ("ok","wait") else amber)
for prefix,w,h,size,chars,color in [
        ("g",44,92,77,"0123456789,- ",mint),
        ("c",21,44,34,"0123456789: ",white),
        ("v",21,44,32,"0123456789,+- ",white)]:
    for ch in chars: tile(prefix+str(ord(ch)),w,h,ch,size,color)
# Arrow geometry is independent of fonts on both devices.
import math
for i in range(10):
    im=Image.new("RGB",(72*3,54*3),"black")
    ctx=ImageDraw.Draw(im)
    if i==9:
        ctx.line((78,81,138,81),fill=gray,width=10)
    else:
        count=max(1,abs(i-4)-1)
        a=max(-2,min(2,i-4))*math.pi/4
        def pt(x,y):
            return (round(3*(cx+math.cos(a)*x-math.sin(a)*y)),round(3*(27+math.sin(a)*x+math.cos(a)*y)))
        for j in range(count):
            cx=36+20*(j-(count-1)/2)
            r=8 if count>1 else 12
            ctx.line([pt(-17,0),pt(16,0)],fill=mint,width=11)
            ctx.line([pt(17-r,-r),pt(17,0),pt(17-r,r)],fill=mint,width=11,joint="curve")
    tiles["a"+str(i)]=im.resize((72,54),Image.Resampling.LANCZOS)
preview=Image.new("RGB",(212,520))
for name,x,y in [('colon',99,80),('d1',18,80),('d0',58,80),('d0',114,80),('d8',154,80),
                 ('g45',62,160),('g45',106,160),('unit',0,250),('wait',0,362)]:
    preview.paste(tiles[name],(x,y))
preview.save(here/'preview.png')
resources={"lua/main.lua":(here/"main.lua").read_bytes()}
for name,im in tiles.items():
    f=io.BytesIO()
    im.save(f,format="PNG",optimize=True)
    resources["lua/"+name+".png"]=f.getvalue()
write_face(dest,resources,preview,167284732,"Trio Live")
