"""Build original 212×520 watch faces. Requires macOS fonts, Pillow and lupa (Lua 5.3)."""
from pathlib import Path
import io, math, struct, json
from functools import lru_cache
from PIL import Image,ImageDraw,ImageFont
from lupa.lua53 import LuaRuntime
from pack import write_face

HERE=Path(__file__).resolve().parent
OUT=HERE/'Designs'
OUT.mkdir(exist_ok=True)
S=4
WHITE='#F6F8FA'
FONTS={'sans':'HelveticaNeue.ttc','round':'Avenir Next.ttc',
       'din':'Supplemental/DIN Alternate Bold.ttf','tall':'Supplemental/DIN Condensed Bold.ttf',
       'serif':'Supplemental/Baskerville.ttc'}
def canvas(w,h,bg=(0,0,0,0)):
    return Image.new('RGBA',(w*S,h*S),bg)
def finish(im):
    return im.resize((im.width//S,im.height//S),Image.Resampling.LANCZOS)
@lru_cache(None)
def font(f,size,idx=0):
    return ImageFont.truetype('/System/Library/Fonts/'+FONTS[f],round(size*S),index=idx)
def xy(*args):return tuple(round(a*S) for a in args)
def text(im,x,y,txt,f,color):
    d=ImageDraw.Draw(im)
    a,b,c,e=d.textbbox((0,0),txt,font=f)
    d.text((round(x*S-(a+c)/2),round(y*S-(b+e)/2)),txt,font=f,fill=color)
def line(im,x,y,xx,yy,color,width=1,rounded=False):
    d=ImageDraw.Draw(im)
    d.line(xy(x,y,xx,yy),color,round(width*S))
    if rounded:
        for u,v in [(x,y),(xx,yy)]: dot(im,u,v,width/2,color)
def dot(im,x,y,r,color):
    ImageDraw.Draw(im).ellipse(xy(x-r,y-r,x+r,y+r),fill=color)
def point(x,y,deg,r):
    a=deg*math.pi/180
    return x+math.sin(a)*r,y-math.cos(a)*r
def radial(im,x,y,angle,r1,r2,*args):
    line(im,*point(x,y,angle,r1),*point(x,y,angle,r2),*args)
def clockicon(im,cx,cy,c):
    ImageDraw.Draw(im).ellipse(xy(cx-8,cy-8,cx+8,cy+8),outline=c,width=round(1.6*S))
    line(im,cx,cy-4,cx,cy,c,1.6,True)
    line(im,cx,cy,cx+3,cy+2,c,1.6,True)
def glyph(char,f,w,h,baseline,color):
    im=canvas(w,h)
    d=ImageDraw.Draw(im)
    x,y,r,b=d.textbbox((0,0),char,font=f,anchor='ls')
    d.text((round((w*S-x-r)/2),baseline*S),char,font=f,fill=color,anchor='ls')
    return finish(im)
def arrow(n,w,h,color):
    im=canvas(w,h)
    cx,cy=w/2,h/2
    if n==9:
        line(im,cx-7,cy,cx+7,cy,color,3,True)
    else:
        count=max(1,abs(n-4)-1)
        angle=min(180,max(0,(n-2)*45))
        length=min(h/2-6,18)
        head=min(length*.72, (w/count-3)/2)
        for j in range(count):
            x=cx+(j-(count-1)/2)*min(19,w/3)
            tip=point(x,cy,angle,length)
            radial(im,x,cy,angle,-length,length,color,3.8,True)
            for sign in [-1,1]:
                line(im,*tip,*point(*tip,angle+sign*135,head*1.414),color,3.8,True)
    return finish(im)
def encode(v):
    if isinstance(v,dict):return '{'+','.join('['+json.dumps(k)+']='+encode(x) for k,x in v.items())+'}'
    if isinstance(v,list):return '{'+','.join(encode(x) for x in v)+'}'
    return json.dumps(v)

def assets(idx):
    cfg={'widths':{},'time':[]}
    im=canvas(212,520,'black')
    tiles={'blank':Image.new('RGBA',(1,1))}
    def digits(key,y,cx,face,size,weight,dw,punc,h,baseline,color,extra=''):
        cfg[key]={'cx':cx,'y':y}
        widths=cfg['widths'][key]={}
        for ch in '0123456789'+extra:
            w=punc if ch in ',:' else dw
            widths[ch]=w
            tiles[key+str(ord(ch))]=glyph(ch,font(face,size,weight),w,h,baseline,color)
    def horizontal_clock(y,face,size,weight,w,colon,color):
        f=font(face,size,weight)
        h=size+4
        start=106-2*w-colon//2
        xs=[start,start+w,start+2*w+colon,start+3*w+colon]
        cfg['time']=[[x,y] for x in xs]
        for i in range(10):
            tiles['t'+str(i)]=tiles['s'+str(i)]=glyph(str(i),f,w,h,round(size*.83),color)
        for delta in (-.126,.126):dot(im,106,y+size*(.47+delta),size*.043,color)
    def stamp(y,color,size=24):
        cfg['status']=y
        digits('c',y,119,'sans',size,10,15,7,34,26,color,':')
        for name,label in [('ok',''),('wait','Ждём замер'),('old','Нет данных'),('error','Проверь время')]:
            pad=0
            cfg['status']=y-pad
            st=canvas(212,34+pad)
            if name=='ok':clockicon(st,61,17+pad,color)
            else:text(st,106,17,label,font('sans',20,10),color)
            tiles[name]=finish(st)
    def amount(cx,y,f,n,n2,weight,dw,sep,dw2,sep2,h,baseline,baseline2,col):
        digits('g',y,cx,f,n,weight,dw,sep,h,baseline,col,',-')
        digits('w',y,cx,f,n2,weight,dw2,sep2,h,baseline2,col,',-')
    def trend(cx,cy,w,h,color):
        cfg['ax']=cx-w//2
        cfg['ay']=cy-h//2
        for i in range(10):tiles['a'+str(i)]=arrow(i,w,h,color)
    if idx==9:
        # Editorial clock. Fit the top pair to the rounded glass.
        accent='#FF6839'
        cfg['time']=[[29,36],[109,36],[19,152],[109,152]]
        for k,height,width,c in [('t',107,74,'#F0F0EC'),('s',117,84,'#777B82')]:
            for i in range(10):
                a=canvas(146,176)
                text(a,73,88,str(i),font('sans',172,9),c)
                gl=a.crop(a.getbbox())
                w=round(width*(.68 if i==1 else 1))
                t=canvas(width,height)
                t.alpha_composite(gl.resize(xy(w,height),Image.Resampling.LANCZOS),xy((width-w)/2,0))
                tiles[k+str(i)]=finish(t)
        amount(75,283,'sans',89,68,1,51,21,39,16,98,77,70,'#F6F6F4')
        trend(175,329,54,50,accent)
        text(im,57,399,'ммоль/л',font('sans',18,10),'#B9BBC0')
        line(im,104,388,104,411,'#49494A',1.4)
        digits('v',381,151,'sans',26,10,15,6,39,27,'#EAEAE8',',+-')
        stamp(429,'#B1B3B7',22)
    elif idx==10:
        paper='#EDEBE1'
        ink='#161614'
        ImageDraw.Draw(im).rectangle(xy(0,0,212,520),paper)
        # Twelve o'clock index and fine engraved minute marks.
        for j in range(-13,14):
            major=j%5==0
            radial(im,106,112,j*6,70 if major else 79,88,ink if major else '#66645C',3 if major else 1.4)
        horizontal_clock(82,'sans',45,0,26,12,ink)
        amount(106,145,'sans',123,94,10,69,30,53,25,132,106,96,ink)
        text(im,106,288,'ммоль/л',font('sans',20,0),'#474741')
        line(im,29,321,183,321,'#96958E',1)
        trend(53,361,60,50,ink)
        digits('v',339,133,'sans',36,0,21,9,51,35,ink,',+-')
        line(im,29,399,183,399,'#96958E',1)
        stamp(416,'#45453F',23)
        radial(im,106,112,0,70,88,'#B73317',3)
    elif idx==11:
        from artwork import ridges,BITMAP
        im=ridges().resize(xy(212,520),Image.Resampling.NEAREST)
        cfg['time']=[[25,60],[61,60],[115,60],[151,60]]
        for ch,rows in BITMAP.items():
            if ch not in '0123456789:':continue
            colon=ch==':'
            mat=canvas(18 if colon else 36,49)
            for j,row in enumerate(rows):
                for i in range(5):
                    if row&(1<<i):dot(mat,(12 if colon else 30)-i*6,j*7+4,2.68,'#F3F5F4')
            if colon:im.alpha_composite(mat,xy(97,60))
            else:tiles['t'+ch]=tiles['s'+ch]=finish(mat)
        amount(106,258,'round',103,84,2,62,26,49,21,111,88,82,'#F4F6F8')
        text(im,106,372,'ммоль/л',font('sans',18,10),'#A8B1BC')
        trend(48,411,54,44,'#CFD9E4')
        digits('v',391,132,'sans',32,10,19,9,47,32,'#CFD9E4',',+-')
        stamp(440,'#9AA6B2',21)
    tiles['base']=finish(im)
    common=(HERE/'main.lua').read_text()
    tail=common[common.index('local function decimal'):]
    tail=tail.replace('diff,h..":"..m)','diff,h..":"..m,age)')
    assert 'diff,h..":"..m,age)' in tail
    lua='local cfg='+encode(cfg)+'\n'+(HERE/'design.lua').read_text()+tail
    return lua,tiles,cfg

# Execute the packaged face with a deterministic stand-in for the device display.
class Display:
    def __init__(self,lua):
        self.vm=LuaRuntime()
        self.g=self.vm.globals()
        self.vm.execute("""
            SCRIPT_PATH=""
            local object={}
            function object:add_flag() end
            function object:clear_flag() end
            function object:set(opts) for k,v in pairs(opts) do self[k]=v end end
            cells={}
            function object:Image(opts)
                local img=setmetatable(opts,{__index=object})
                cells[#cells+1]=img
                return img
            end
            local digits={timeHourHigh=2,timeHourLow=1,timeMinuteHigh=4,timeMinuteLow=0}
            package.preload.lvgl=function()
                return {FLAG={},OPA=function() return 1 end,Object=function() return object end,
                        Timer=function(t) step=t.cb;t.pause=function()end;t.resume=function()end;return t end}
            end
            package.preload.dataman=function()return {subscribe=function(name,img,f)f(img,256*digits[name])end}end
            io.open=function(p)
                assert(p=="/data/quickapp/files/org.trioband.live/live.txt")
                if record then return {read=function()return record end,close=function()end} end
            end
            os.time=function()return now end
        """)
        self.vm.execute(lua)
    def state(self,n,trend=3,diff='2',age=120,bad=False):
        self.g.now=1800000000+age
        minute='21%02d'%(40-max(0,age)//60)
        self.g.record=None if n is None else 'TB4|1800000000|%s|%s|%s|%s|123456|END'%(n,trend,diff,minute)
        if bad:self.g.record='TB4|bad'
        self.g.pageOnResume()
        return [(o.src[:-4],o.x,o.y) for o in self.g.cells.values() if o.x>=0]
def render(tiles,cells):
    target=Image.new('RGBA',(212,520),'black')
    for key,x,y in cells:
        t=tiles[key]
        assert x>=0 and y>=0 and x+t.width<=212 and y+t.height<=520,(key,x,y,t.size)
        target.alpha_composite(t,(x,y))
    return target.convert('RGB')

def extract(path):
    b=path.read_bytes()
    def num(i):return struct.unpack_from('<I',b,i)[0]
    assert num(0)==0x1234a55a and num(32)==num(172) and num(32)+num(num(32)+8)+12==len(b)
    assert sum(b[num(32)+20::4])==212*520
    assets={}
    for i in range(num(216)):
        ident,_,off,sz=struct.unpack_from('<4I',b,num(220)+i*16)
        n=num(off)>>24
        assert off%4==0 and sz==20+n+(num(off)&0xffffff) and off+sz<=num(32)
        name=b[off+20:off+20+n].decode()
        if num(num(264))==ident:assert name=='lua/main.lua'
        assets[name]=b[off+20+n:off+sz]
    code=assets.pop('lua/main.lua').decode()
    return Display(code),{k[4:-4]:Image.open(io.BytesIO(v)).convert('RGBA') for k,v in assets.items()}

def check(path):
    display,tiles=extract(path)
    def validate(n,trend,delta,age=120,bad=False):
        cells=display.state(n,trend,delta,age,bad)
        screen=render(tiles,cells)
        if path.stem in quiet:
            from PIL import ImageChops
            used=Image.new('L',screen.size)
            mask=Image.new('L',screen.size)
            ImageDraw.Draw(mask).rounded_rectangle((1,1,210,518),radius=105,fill=255)
            for key,x,y in cells:
                if key=='base':continue
                a=tiles[key].getchannel('A').point(lambda n:255 if n>64 else 0)
                rect=(x,y,x+a.width,y+a.height)
                assert not ImageChops.subtract(a,mask.crop(rect)).getbbox(),(path,key,'edge')
                assert not ImageChops.multiply(a,used.crop(rect)).getbbox(),(path,key,'overlap')
                used.paste(255,(x,y),a)
        def field(keys):
            return ''.join(chr(int(k[1:])) for k,x,y in cells if k[0] in keys and k[1:].isdigit())
        live=not bad and n is not None and 22<=n<=333 and -30<=age<360
        value=('%d,%d'%(n//10,n%10)) if live else '--'
        assert field('gw')==value,(n,field('gw'),value)
        expected='' if not live else ('--' if delta=='X' else ('+' if delta>=0 else '-')+str(abs(delta)//10)+','+str(abs(delta)%10))
        assert field('v')==expected,(field('v'),expected)
        assert field('c')==('21:%02d'%(40-max(0,age)//60) if live else '')
        if live:assert any(k=='a'+str(trend) for k,x,y in cells)
        else:assert not any(k.startswith('a') and k[1:].isdigit() for k,x,y in cells)
        return screen
    for i in range(10):
        validate(22+i,i,0)
        validate(100+i,i,-311)
        validate(333,i,311)
    for age in (-32,0,60,120,180,240,300,359,360):
        validate(98,4,'X',age)
    for val in [None,0,21,334]: validate(val,3,2)
    validate(73,3,2,bad=True)
    for label,args in [('normal',(73,3,2)),('double',(126,5,-4)),('old',(73,3,2,360)),('steady',(68,4,0,20))]:
        im=validate(*args)
        im.save(path.with_name(path.stem+'-'+label+'.png'))
    print(path.name,'✓ 48 display states incl. stale, malformed, absent, 9 directions and unknown')

def make(idx,title):
    lua,tiles,cfg=assets(idx)
    preview=render(tiles,Display(lua).state(None))
    res={'lua/main.lua':lua.encode()}
    for name,im in tiles.items():
        f=io.BytesIO()
        im.save(f,format='PNG',optimize=True)
        res['lua/'+name+'.png']=f.getvalue()
    path=OUT/(title+'.face')
    write_face(path,res,preview,167284732+idx,title)
    check(path)

quiet=['Graphite','Paper','Ridge']
if __name__=='__main__':
    # These offsets preserve IDs 167284741…743 already recognized by the phone.
    for idx, name in enumerate(quiet, start=9):
        make(idx, name)
