"""Render the watch face gallery from the display tests, embedded for offline viewing."""
import base64,json
from PIL import ImageFilter
from designs import Image,ImageDraw,canvas,font,text,xy,S,OUT,quiet as series

labels = ['Графит','Бумага','Хребет']
accents = ['#FF885F','#EDEBE1','#A9B8CC']
modes = {'normal':'Рост · 7,3', 'steady':'Ровно · 6,8', 'double':'Снижение · 12,6', 'old':'Нет свежих данных'}
W,H=840,646

def board():
    bg=canvas(W,H,'#16181D')
    dc=ImageDraw.Draw(bg)
    for y in range(H*S):
        v=int(15*(1-y/(H*S)))
        dc.line((0,y,W*S,y),(17+v,18+v,22+v))
    shadow=canvas(W,H)
    centers=[140+280*i for i in range(3)]
    for x in centers:
        ImageDraw.Draw(shadow).rounded_rectangle(xy(x-115,39,x+115,577),115*S,(0,0,0,210))
    bg.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(13*S)))
    for i,(name,x) in enumerate(zip(series,centers)):
        y=296
        def bezel(r,c):
            dc.rounded_rectangle(xy(x-r,y-154-r,x+r,y+154+r),r*S,c)
        for r,c in [(118,'#74777A'),(117,'#E8E7E2'),(115,'#ADABA8'),(114,'#55595B'),(113,'#111315'),(111,'#292A2C'),(110,'black')]:
            bezel(r,c)
        shot=Image.open(OUT/(name+'-normal.png')).resize(xy(212,520),Image.Resampling.LANCZOS)
        mask=Image.new('L',shot.size)
        ImageDraw.Draw(mask).rounded_rectangle((0,0,shot.width-1,shot.height-1),106*S,255)
        bg.paste(shot,xy(x-106,y-260),mask)
        text(bg,x,589,'0'+str(i+1),font('round',15,2),accents[i])
        text(bg,x,616,labels[i],font('sans',26,10),'#FAFAF8')
    bg.resize((W,H),Image.Resampling.LANCZOS).convert('RGB').save(OUT/'variants.png')

def gallery():
    def embed(p):return 'data:image/png;base64,'+base64.b64encode(p.read_bytes()).decode()
    data={k:[embed(OUT/(n+'-'+k+'.png')) for n in series] for k in modes}
    page="""<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Циферблаты · Smart Band 10</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#17181c;color:#faf9f4;font:16px -apple-system,BlinkMacSystemFont,Arial,sans-serif;text-align:center}
main{max-width:870px;margin:auto;padding:26px 14px}h1{font-size:clamp(23px,3vw,36px);margin:0 0 8px;letter-spacing:-.04em}
p{color:#b7b7bf;margin:4px 0 22px;font-size:14px;line-height:1.5}nav{display:flex;flex-wrap:wrap;gap:8px;justify-content:center;margin:0 0 28px}
button{background:#292a30;color:inherit;font:inherit;cursor:pointer;border:1px solid transparent;border-radius:30px;padding:10px 16px}
button:hover{border-color:#ddd}button[aria-pressed=true]{background:#faf8f1;color:#17181c}
section{display:grid;grid-template-columns:repeat(3,1fr);gap:24px 9px}
figure{margin:0}figure div{max-width:234px;margin:auto;padding:3px;border-radius:160px;background:linear-gradient(117deg,#888,#fff 16%,#aaa 24%,#555 60%,#ddd 85%,#888);box-shadow:0 8px 22px #0007}
img{display:block;width:100%;border:min(1.3vw,8px) solid #07080a;border-radius:160px;background:#000;aspect-ratio:228/536}
figcaption{margin-top:16px;font-size:20px;font-weight:600}b{display:block;margin-bottom:4px;font-size:13px}
@media(max-width:760px){section{grid-template-columns:repeat(3,1fr)}button{font-size:14px;padding:10px 11px}figcaption{font-size:15px}nav{margin-bottom:18px}}
</style><main><h1>Циферблаты Smart Band 10</h1><p>Тестовые данные · ммоль/л · Значок часов показывает время замера</p><nav aria-label="Состояние замера">"""
    for k,v in modes.items():
        page+=f'<button data-mode="{k}" aria-pressed="{str(k=="normal").lower()}">{v}</button>'
    page+='</nav><section aria-live="polite">'
    for i,label in enumerate(labels):
        page+=f'<figure><div><img alt="{label}"></div><figcaption><b style="color:{accents[i]}">0{i+1}</b>{label}</figcaption></figure>'
    page+='</section></main><script>const states='+json.dumps(data)+""";
const buttons=document.querySelectorAll('button'),images=document.querySelectorAll('img');
function show(btn){
  buttons.forEach(b=>b.setAttribute('aria-pressed',String(b===btn)));
  images.forEach((img,i)=>{img.src=states[btn.dataset.mode][i]; img.alt=img.closest("figure").querySelector("figcaption").innerText+" · "+btn.textContent});
}
buttons.forEach(b=>b.onclick=()=>show(b));show(buttons[0]);</script></html>"""
    (OUT/'variants.html').write_text(page,encoding='utf-8')
if __name__=='__main__':
    board()
    gallery()
