-- Same mesh, two actors and a deliberately permuted renderer channel list.
local B = require("ShapeKeySystem_Core.Blink")
local S = require("ShapeKeySystem_Core.Sculpt")
local E = require("ShapeKeySystem_Core.External")
local function near(x, y) assert(math.abs(x-y) < 1e-6, tostring(x).." vs "..tostring(y)) end
local function target()
    return {
        mesh = {call = function(self, key)
            if key=="getMesh" then return self end
            return "@Natives\\STM\\_Chainsaw\\Character\\Face.mesh.221108797"
        end},
        name = "face", channels = 5, names = {"rest","left","mouth","right","squint"},
        slots = {1,2,3,4}, idxs = {1,3,4,2}, base = {0,0,0,0}
    }
end
local prog = {channels = {
    {node={s="blink.L"}},
    {node={min={{const=1},{s="blink.R"}}}},
    {node={s="squint.L"}},
    {node={s="mouth.open"}}
}}
local rest = {name="rest", value=0.5, default=0, overrides={}, preset_overrides={}}
S.K.by_name = {rest=rest}
local t = target()
sks_native = nil
assert(not B.bind(t,prog))
sks_native = {blink_fit=function() error("unavailable") end}
assert(not B.bind(t,prog))
local reads, polls, parses = 0, 0, 0
local model = {names={"left","squint","right","rest","mouth"},
    {gap=1,coeff={[2]=-0.25,[4]=-0.6}}, {gap=1,coeff={[4]=-0.4}}}
sks_native.blink_fit = function(path, count, left, right, stamp)
    reads = reads + 1
    assert(path=="_chainsaw/character/face.mesh" and count==5 and left=="left" and right=="right")
    if stamp=="original" then return false,stamp end
    parses = parses + 1
    return function()
        polls = polls + 1
        if polls>=3 then return model end
    end, "original"
end
t.blink = assert(B.bind(t,prog))
local raw = {0.82,0.82,0.4,0.75}
local gains = {0.82,0.82}
assert(t.blink.pending and B.adjust(t,raw,nil,gains)==raw)
local out = B.adjust(t,raw,nil,gains)
near(out[1],0.6); near(out[2],0.8); near(out[3],0.4); near(out[4],0.75)
near(raw[1],0.82); near(raw[2],0.82)
near(B.adjust(t,raw,{true},gains)[1],0.82)
near(B.adjust(t,raw,nil,gains,true)[1],0.82)
near(B.adjust(t,{0,0.1})[2],0.1)
near(B.adjust(t,{0.35,0.35},nil,{0.35,0.35})[1],0.35)
t.base[1], t.base[3] = 0.2, 0.5
near(S.mix(t.base[1],B.adjust(t,raw,nil,gains)[1]),0.525)
near(S.mix(t.base[1],B.adjust(t,raw,{[3]=true},gains)[1]),0.6)
t.base[1], t.base[3] = 0, 0
E.set("test","rest",1,0)
near(B.adjust(t,raw,nil,gains)[1],0.3)
E.release("test","rest")
near(B.adjust(t,raw,nil,gains)[1],0.6)
rest.overrides.face = 0.25
S.version = S.version+1
near(B.adjust(t,raw,nil,gains)[1],0.75)
local second = target()
local hit = {mesh=second.mesh, idx=0}
second.blink = assert(B.bind(second,prog,{rest=1},{rest=hit}))
near(B.adjust(second,raw,nil,gains)[1],0.3)
near(B.adjust(second,raw,nil,gains,false,{[hit]=0.8})[1],0.42)
near(B.adjust(t,raw,nil,gains)[1],0.75)
local last = 0
for i=0,100 do
    local w=i/100
    local adjusted=B.adjust(second,{w,0})[1]
    assert(adjusted>=last and adjusted<=w+1e-6 and adjusted<=0.400001)
    last=adjusted
end
assert(reads==2 and parses==1 and polls==3)
local bad=target()
bad.names[1]="other"
assert(not B.bind(bad,prog))
bad.names[1]="right"
assert(not B.bind(bad,prog))
bad.names[1]=""
assert(not B.bind(bad,prog))
sks_native.blink_fit=function() return {}, "invalid" end
assert(not B.bind(t,prog))
prog.channels[1].node={sub={{s="blink.L"},{s="squint.L"}}}
prog.channels[2].node={}
local calls=0
sks_native.blink_fit=function() calls=calls+1 end
assert(not B.bind(t,prog) and calls==0)
-- The names are permuted. Both spellings of mouthClose map to one slot.
local face=target()
face.names={"rest","mouth_close","jawOpen","browDownLeft","mouthClose"}
face.idxs,face.slots,face.base={2,1,4,3},{1,2,2,3},{0,0,.2,0}
local program={channels={
    {name="jawOpen",node={s="jawOpen"}},
    {name="mouthClose",node={sum={{s="lipsTogether.L"},{s="lipsTogether.R"}}}},
    {name="browDownLeft",node={s="browDown.L"}}
}}
local solved,rest_seen=0,0
local data={names={"jawOpen","browDownLeft","mouthClose","mouth_close","rest"},
    contact={lips=13,teeth=10,brows=10,channels={true,true,true,true,true}}}
data.contact.solve=function(w,g,d)
    solved=solved+1
    assert(g[1]==nil and g[2]==3 and g[3]==1 and g[4]==1 and g[5]==nil)
    near(w[1],.8)
    near(w[3],.6)
    near(w[4],.5)
    near(d[3],.4)
    near(d[4],.5)
    rest_seen=w[5]
    return .5,1,.75,1
end
sks_native.blink_fit=function(_,_,a,b,stamp,seeds)
    assert(a=="" and b=="" and seeds[1]=="jawOpen" and seeds[2]=="browDownLeft")
    return data,"contact"
end
assert(not B.bind(face,program,nil,nil,false,false))
face.blink=assert(B.bind(face,program,nil,nil,true,false))
local original={.8,.5,.4}
local corrected=B.adjust(face,original)
near(corrected[1],.8)
near(corrected[2],.25)
near(S.mix(face.base[3],corrected[2]),.4)
near(corrected[3],.3)
assert(original[2]==.5 and original[3]==.4)
near(rest_seen,.25)
assert(B.adjust(face,{.8,0,0})[2]==0)
near(B.adjust(face,original)[2],.25)
assert(solved==1)
near(B.adjust(face,original,{[3]=true})[3],.4)
assert(B.adjust(face,original,{[2]=true,[3]=true})==original)
E.set("test","rest",.7,0)
near(B.adjust(face,original)[2],.25)
near(rest_seen,.7)
E.release("test","rest")
near(B.adjust(face,original)[2],.25)
near(rest_seen,.25)
local remote={mesh=face.mesh,idx=0}
face.blink=assert(B.bind(face,program,{rest=.9},{rest=remote},true,false))
B.adjust(face,original,nil,nil,false,{[remote]=.4})
near(rest_seen,.4)
B.adjust(face,original)
near(rest_seen,.9)
data.names[3]="stale"
assert(not B.bind(face,program,nil,nil,true,false))
print("CONTACT FAILS: 0")
print("BLINK FAILS: 0")
