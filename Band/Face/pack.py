"""Serialize Lua resources and the non-live gallery thumbnail for Band 10."""
import itertools, struct

def write_face(dest, resources, preview, identifier, title):
    assert len(str(identifier))==9 and len(title)<=32 and preview.size==(212,520)
    files=sorted(resources)
    n=len(files)
    end=272+n*16
    buf=bytearray(end+16)
    def u32(pos,*vals): struct.pack_into("<"+"I"*len(vals),buf,pos,*vals)
    u32(0,0x1234a55a,3)
    u32(16,2048,0,0,1)
    buf[40:49]=str(identifier).encode("ascii")
    buf[104:104+len(title)]=title.encode("ascii")
    u32(176,1,256,0,272,0,272,0,272,0,272,n,272,0,end,0,end,0,end,0,end,0,0,end,16)
    u32(end,0x05000000+files.index("lua/main.lua"))
    for i,key in enumerate(files):
        payload=resources[key]
        name=key.encode()
        assert len(payload)<2**24
        entry=struct.pack("<I16x",len(payload)|(len(name)<<24))+name+payload
        u32(272+i*16,0x05000000+i,0,len(buf),len(entry))
        buf+=entry
        buf+=bytes(-len(buf)%4)
    u32(32,len(buf))
    u32(172,len(buf))
    rle=bytearray()
    for rgb,group in itertools.groupby(preview.getdata()):
        count=sum(1 for _ in group)
        r,g,b=rgb
        while count:
            run=min(127,count)
            rle+=struct.pack("<BHB",run,((r>>3)<<11)|((g>>2)<<5)|(b>>3),255)
            count-=run
    buf+=struct.pack("<HHHHIII",0x406,0,212,520,len(rle)+8,0x5aa521e0,(212*520*3<<4)|3)+rle
    dest.write_bytes(buf)
    print(dest,len(buf),n,"resources")
