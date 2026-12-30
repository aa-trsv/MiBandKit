"""Read the actual bundles. Mock platform APIs for JavaScript and Lua; no BLE."""
from pathlib import Path
import json, struct, subprocess, zipfile
from lupa.lua53 import LuaRuntime
folder=Path(__file__).resolve().parents[1]/'Sources/Packages'
with zipfile.ZipFile(folder/'TrioLive.rpk') as z:
    assert z.testzip() is None and z.read('META-INF/CERT')
    manifest=json.loads(z.read('manifest.json'))
    assert manifest['package']=='org.trioband.live' and manifest['versionCode']==4
    script=z.read('pages/index/index.js').decode().removeprefix('export default ')
result=subprocess.check_output(['node','-e',"""
const check = require('node:assert/strict')
const init = require('node:vm').runInNewContext('('+process.argv[1]+')',{$app_require$:null})
let exported={}, page={}, msg, answer, close, exited=false, failed=false
const channel={send:x=>{answer=x.data.ack;x.success()}}
const modules={'@app-module/system.interconnect':{instance:()=>channel},'@app-module/system.app':{terminate:()=>{exited=true}},'@app-module/system.file':{
  readText:x=>msg?x.success({text:msg}):x.fail(),
  writeText:x=>{check.equal(x.uri,'internal://files/live.txt');if(failed) return x.fail();msg=x.text; x.success()}
}}
init({$app_require$:id=>modules[id],setTimeout:fn=>{close=fn;return 1},clearTimeout:()=>{}},null,null,exported)
exported.entry(page)
const vm=Object.assign(page.default,page.default.data)
vm.onInit()
const now=Math.floor(Date.now()/1000)
const make=(offset,fields)=>'TB4|'+(now+offset)+'|'+fields+'|123456|END'
function push(token) {
  answer=null
  channel.onmessage({data:JSON.stringify({live:token})})
  return answer
}
for(const fields of ['64|4|0|0901','125|3|-12|0902','333|9|X|2359']) {
  const token=make(-4,fields)
  check.equal(push(token),token)
  check.equal(msg,token)
  console.log(msg)
  close()
  check.ok(exited)
}
for(const offset of [-400,-10,45]) check.equal(push(make(offset,'100|3|5|1020')),null)
for(const fields of ['0|0|0|2567','100|3|6|2400','601|1|0|1000','3|1|0|1000']) check.equal(push(make(0,fields)),null)
check.equal(push('TB3|'+now+'|64|123456|END'),null)
failed=true
check.equal(push(make(0,'106|3|5|1020')),null)
failed=false
const clear=make(0,'0|9|X|0000')
check.equal(push(clear),clear)
console.log(msg)
""",script],text=True).splitlines()
blob=(folder/'TrioLive.face').read_bytes()
def u(offset):return struct.unpack_from('<I',blob,offset)[0]
assert u(0)==0x1234a55a and u(4)==3 and blob[40:49]==b'167284732'
assert u(32)==u(172)
resources={}
for i in range(u(216)):
    code,_,pos,size=struct.unpack_from('<4I',blob,u(220)+i*16)
    n=u(pos)>>24
    name=blob[pos+20:pos+20+n].decode()
    assert pos%4==0 and size==20+n+(u(pos)&0xffffff) and pos+size<=u(32)
    resources[name]=blob[pos+20+n:pos+size]
    if code==u(u(264)): assert name=='lua/main.lua'
p=u(32)
assert u(p+8)+12==len(blob)-p and struct.unpack_from('<HH',blob,p+4)==(212,520)
assert sum(blob[p+20::4])==212*520
lua=LuaRuntime()
lua.execute("""
local o={}
function o:add_flag() end
function o:clear_flag() end
function o:set(t)
 if t.src then shown[t.src]=true; self.src=t.src end
 if t.x then self.x=t.x end
 if t.y then self.y=t.y end
end
cells={}
function o:Image(t)
 shown[t.src]=true
 local img=setmetatable(t,{__index=o})
 cells[#cells+1]=img
 return img
end
shown={}
SCRIPT_PATH='lua/'
package.preload.lvgl=function() return {FLAG={},OPA=function() return 1 end,Object=function() return o end,
 Timer=function(t) tick=t.cb; return t end} end
package.preload.dataman=function() return {subscribe=function(name,img,f) f(img,256) end} end
io.open=function(path)
 assert(path=='/data/quickapp/files/org.trioband.live/live.txt')
 if record then return {read=function() return record end,close=function()end} end
end
os.time=function() return stamp end
""")
lua.execute(resources["lua/main.lua"].decode())
def verify(tile):
    shown=dict(lua.globals().shown)
    assert "lua/"+tile+".png" in shown,shown
    assert set(shown)<=set(resources)
    lua.execute('shown={}')
verify("wait")
def row(y):
    glyphs=sorted((item.x,item.src) for item in lua.globals().cells.values() if item.y==y and item.x>=0)
    return ''.join(chr(int(src[5:-4])) for x,src in glyphs)
for rec,value,trend,diff,clock in zip(result,["6,4","12,5","33,3"],["a4","a3","a9"],["+0,0","-1,2","--"],["09:01","09:02","23:59"]):
    lua.globals().record=rec
    lua.globals().stamp=int(rec.split('|')[1])
    lua.globals().tick()
    verify(trend)
    assert (row(160),row(299),row(395))==(value,diff,clock),(row(160),row(299),row(395),value,diff,clock)
lua.execute('stamp=stamp+359;tick()')
assert row(160)=="33,3"
lua.execute('stamp=stamp+1;tick()')
verify('old')
assert row(160)=="--" and not row(299) and not row(395)
for rec in [result[0][:-1],result[0].replace('TB4','TB3'),result[1].replace('-12','X9'),result[0].replace('0901','2560')]:
    lua.globals().record=rec
    lua.globals().stamp=int(rec.split('|')[1])
    lua.globals().tick()
    assert row(160)=="--"
lua.globals().record=result[0]
lua.execute('tick()')
assert row(160)=="6,4"
lua.globals().record=result[-1]
lua.execute('tick()')
assert row(160)=="--"
verify('wait')
print('Vela ACK after save, rejection and auto-exit, Lua glyphs, time, delta, trend, expiry, clear, resources and preview OK')

# Run the exact Lua copied into both iOS apps against a mock LVGL renderer.
# Use a temporary copy so exercising the test never rewrites the bundled resources.
import sys, tempfile, shutil
sys.path.insert(0, str(folder.parents[1]/'Band/Face'))
from designs import check, quiet
with tempfile.TemporaryDirectory() as directory:
    for name in quiet:
        face=folder/(name+'.face')
        copy=Path(directory)/face.name
        shutil.copyfile(face,copy)
        check(copy)
        assert (folder/('TrioBand'+name+'.png')).read_bytes()==(copy.parent/(name+'-normal.png')).read_bytes()
print('Gallery packages and iPhone previews match the live Lua render')
