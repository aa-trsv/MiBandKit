-- Trio Live / Smart Band 10. Validate the measurement clock on every render.
local ui = require("lvgl")
local data = require("dataman")
local path = SCRIPT_PATH or "/"
local root = ui.Object(nil,{w=212,h=520,bg_color=0,bg_opa=ui.OPA(100),border_width=0,pad_all=0})
root:clear_flag(ui.FLAG.SCROLLABLE)
root:clear_flag(ui.FLAG.CLICKABLE)
root:add_flag(ui.FLAG.EVENT_BUBBLE)
local function image(name,x,y)
    local obj = root:Image{src=path .. name .. ".png"}
    obj:set{x=x,y=y}
    obj:add_flag(ui.FLAG.EVENT_BUBBLE)
    return obj
end
image("colon",99,80)
local function digit(name,x)
    local obj = image("dash",x,80)
    data.subscribe(name,obj,function(o,v)
        local n = v // 256
        if n >= 0 and n <= 9 then o:set{src=path.."d"..n..".png"} end
    end)
end
digit("timeHourHigh",18)
digit("timeHourLow",58)
digit("timeMinuteHigh",114)
digit("timeMinuteLow",154)
local function row(prefix,cols,width,y)
    local images = {}
    for i=1,cols do images[i]=image(prefix.."32",0,y) end
    return function(text)
        local x = (212-width*#text)//2
        if prefix == "v" then x = 135-width*#text//2 end
        for i,o in ipairs(images) do
            local code = string.byte(text,i) or 32
            o:set{src=path..prefix..code..".png",x=(i<=#text and x+(i-1)*width or -60)}
        end
    end
end
local amount = row("g",4,44,160)
image("unit",0,250)
local arrow = image("a9",7,294)
local delta = row("v",5,21,299)
local status = image("wait",0,362)
local measured = row("c",5,21,395)
local last = ""
local function show(msg,value,trend,diff,clock)
    local id = msg..(value or "")..(trend or "")..(diff or "")..(clock or "")
    if last == id then return end
    amount(value or "--")
    arrow:set{src=path.."a"..(trend or "9")..".png"}
    delta(diff or "")
    status:set{src=path..msg..".png"}
    measured(clock or "")
    last = id
end
local function decimal(n)
    return (n//10)..","..(n%10)
end
local function refresh()
    local f = io.open("/data/quickapp/files/org.trioband.live/live.txt","r")
    if not f then show("wait"); return end
    local raw = f:read(96)
    f:close()
    local ts,n,t,d,h,m
    if raw then
        ts,n,t,d,h,m = raw:match("^TB4|(%d+)|(%d+)|(%d)|([^|]+)|(%d%d)(%d%d)|%d%d%d%d%d%d|END$")
    end
    if not ts or #ts ~= 10 or #n > 3 or tonumber(h)>23 or tonumber(m)>59 then show("error"); return end
    local age = os.time() - tonumber(ts)
    n = tonumber(n)
    if age < -30 then show("error"); return end
    if n == 0 then show("wait"); return end
    if age >= 360 then show("old"); return end
    if n < 22 or n > 333 then show("error"); return end
    local diff = "--"
    if d ~= "X" then
        if not d:match("^%-?%d+$") or #d>4 or math.abs(tonumber(d))>311 then show("error"); return end
        d=tonumber(d)
        diff=(d<0 and "-" or "+")..decimal(math.abs(d))
    end
    show("ok",decimal(n),t,diff,h..":"..m)
end
local function tick()
    if not pcall(refresh) then show("error") end
end
tick()
local timer = ui.Timer{period=2000,cb=tick}
pageOnPause = function() timer:pause() end
pageOnResume = function() tick(); timer:resume() end
