-- Installed once. The receiver and all four layouts use the same TB4 data file.
local ui=require("lvgl")
local data=require("dataman")
local path=SCRIPT_PATH or "/"
local root=ui.Object(nil,{w=212,h=520,bg_color=0,bg_opa=ui.OPA(100),border_width=0,pad_all=0})
root:clear_flag(ui.FLAG.SCROLLABLE)
root:clear_flag(ui.FLAG.CLICKABLE)
root:add_flag(ui.FLAG.EVENT_BUBBLE)
local function image(name,x,y)
    local obj=root:Image{src=path..name..".png"}
    obj:set{x=x,y=y}
    obj:add_flag(ui.FLAG.EVENT_BUBBLE)
    return obj
end
local function change(obj,name,x)
    obj:set{src=path..name..".png",x=x}
end
image("base",0,0)
local ring
if cfg.ring then ring=image("r0",8,146) end
local hands={}
local digits={0,0,0,0}
if cfg.analog then
    hands[1]=image("h0",17,23)
    hands[2]=image("m0",17,23)
end
for i,name in ipairs({"timeHourHigh","timeHourLow","timeMinuteHigh","timeMinuteLow"}) do
    local index=i
    local pos=cfg.time[i]
    local prefix=i<3 and "t" or "s"
    local obj=cfg.analog and image("blank",-220,0) or image(prefix.."0",pos[1],pos[2])
    data.subscribe(name,obj,function(o,v)
        local n=v//256
        if n<0 or n>9 then return end
        if cfg.analog then
            digits[index]=n
            local minute=digits[3]*10+digits[4]
            local hour=(digits[1]*10+digits[2])%12
            change(hands[1],"h"..((hour*5+(minute+6)//12)%60),17)
            change(hands[2],"m"..(minute%60),17)
        else
            change(o,prefix..n,pos[1])
        end
    end)
end
local function row(key,slots)
    local list={}
    local layout=cfg[key]
    for i=1,slots do list[i]=image("blank",-220,layout.y) end
    return function(text)
        local prefix=key
        if key=="g" and #text==4 then prefix="w" end
        local widths=cfg.widths[prefix]
        local total=0
        for i=1,#text do total=total+widths[text:sub(i,i)] end
        local x=layout.cx-total//2
        for i,o in ipairs(list) do
            if i<=#text then
                change(o,prefix..string.byte(text,i),x)
                x=x+widths[text:sub(i,i)]
            else change(o,"blank",-220) end
        end
    end
end
local valueRow=row("g",4)
local changeRow=row("v",5)
local clockRow=row("c",5)
local arrow=image("a9",-220,cfg.ay)
local stamp=image("wait",0,cfg.status)
local last=""
local function show(msg,value,trend,diff,clock,age)
    local steps=age and math.max(1,math.min(6,6-age//60)) or 0
    local id=msg..(value or "")..(trend or "")..(diff or "")..(clock or "")..steps
    if id==last then return end
    if ring then change(ring,"r"..steps,8) end
    valueRow(value or "--")
    changeRow(diff or "")
    clockRow(clock or "")
    change(arrow,"a"..(trend or "9"),trend and cfg.ax or -220)
    change(stamp,msg,0)
    last=id
end
