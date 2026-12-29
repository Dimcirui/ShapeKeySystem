-- A separate runtime for the real Street Fighter 6 adapter: fighters come from the battle's player
-- objects (or a scene search outside battle), the head object anchors the rig, every mesh under the
-- fighter is a part named after its mesh file, and both fighters are driven.
local NameHash = require("ShapeKeySystem_Core.NameHash")
HASH = NameHash.hash

local function strip(self, m, ...) return self[m:match("^([%w_]+)")](self, ...) end
-- engine calls, whether made by name or through a method object
local calls = 0
local function counted(o)
    for k, f in pairs(o) do
        if type(f) == "function" and k ~= "call" and k ~= "get_address" then
            o[k] = function(...) calls = calls + 1; return f(...) end
        end
    end
    return o
end
local next_address = 0x100000
local function address() next_address = next_address + 0x10; return next_address end

-- a mesh component with its own channels and weights
local function mesh_of(path, channels)
    local m = { path = path, channels = channels, weights = {}, count = 0, list = #channels, addr = address(), call = strip }
    m.get_address = function(s) return s.addr end
    m.get_MeshReady = function() return true end
    m.get_BlendShapeEnable = function() return true end
    m.get_BlendShapeChannelNum = function(s) return #s.channels end
    m.get_BlendShapeChannelWeightCount = function(s) return s.count end
    m.set_BlendShapeChannelWeightCount = function(s, n) s.count = n end
    m.get_ChannelWeightList = function(s) return { call = function(_, k) if k == "get_Length" then return s.list end end } end
    -- boxed get_elements values are garbage on this engine generation; get_Item returns the numbers
    m.get_ChannelNameHash = function(s)
        return { get_elements = function() return { 1, 1, 1, 1 } end, get_address = function() return s.addr + 1 end,
            call = function(_, k, i) if k == "get_Item" then return HASH(s.channels[i + 1]) end end }
    end
    m.setBlendShapeChannelWeightParam = function(s, i, w)
        assert(i < s.count and i < s.list, "write past the weight buffer")
        s.weights[i + 1] = w
    end
    m.getBlendShapeChannelWeightParam = function(s, i) return s.weights[i + 1] or 0 end
    m.getMesh = function(s) return { call = function(_, k) if k == "get_ResourcePath" then calls = calls + 1; return s.path end end } end
    return counted(m)
end

local function joint(px, py, pz)
    local j = { p = { x = px, y = py, z = pz }, q = { x = 0, y = 0, z = 0, w = 1 }, call = strip }
    j.get_LocalPosition = function(s) return s.p end
    j.get_LocalRotation = function(s) return s.q end
    j.get_BaseLocalPosition = function() return { x = px, y = py, z = pz } end
    j.get_BaseLocalRotation = function() return { x = 0, y = 0, z = 0, w = 1 } end
    return j
end

local function node(name, opts)
    opts = opts or {}
    local tr = { _name = name, _mesh = opts.mesh, _joints = opts.joints or {}, kids = {}, addr = address(), call = strip }
    local go = { call = strip }
    go.get_Name = function() return tr._name end
    go.get_Transform = function() return tr end
    go.getComponent = function(_, t)
        if t == "via.render.Mesh" then return tr._mesh end
        if t == "via.motion.Motion" and tr.motion then
            -- add_controls puts another component on the head; the old one keeps answering with its own controls
            local controls, addr = tr.controls, tr.motion_addr
            local function position(i)
                return controls and i >= 181 and i < 391 and { x = 0, y = 0, z = controls[i - 181] } or nil
            end
            return { get_address = function() return addr end,
                getCalculatedLocalPosition = function(_, i) calls = calls + 1; return position(i) end,
                call = function(_, k, i)
                calls = calls + 1
                -- the mesh's joints first, then the ones the joint map adds: CBFA_000..209
                local extra = controls and 210 or 0
                if k == "get_JointCount" then return 181 + extra end
                if k == "getJointIndexByNameHash(System.UInt32)" then
                    for n = 0, extra - 1 do if HASH(string.format("CBFA_%03d", n)) == i then return 181 + n end end
                    return -1
                end
                if k == "getJointNameHashByIndex(System.Int32)" then return i >= 181 and HASH(string.format("CBFA_%03d", i - 181)) or 7 end
                if k:find("^getLayer%(") or k == "getLayer" then
                    return i == 0 and { call = function(_, f) return f == "get_MotionBankID" and 7 or 12 end } or nil
                end
                if k == "get_GameObject" then return go end
            end }
        end
    end
    tr.motion, tr.motion_addr = opts.motion, address()
    tr.get_address = function() return tr.addr end
    tr.get_GameObject = function() return go end
    tr.getJointByName = function(s, n) return s._joints[n] end
    tr.get_Parent = function() return tr.parent end
    tr.get_Child = function() return tr.kids[1] end
    tr.get_Next = function()
        local p = tr.parent
        if not p then return nil end
        for i, k in ipairs(p.kids) do if k == tr then return p.kids[i + 1] end end
    end
    for _, k in ipairs(opts.kids or {}) do k.parent = tr; tr.kids[#tr.kids + 1] = k end
    tr.go = go
    counted(go)
    return counted(tr)
end

local function face_joints()
    return { L_eye_lid_up = joint(0.03, 0.05, 0.09), R_eye_lid_up = joint(-0.03, 0.05, 0.09),
        L_eye_lid_bottom = joint(0.03, 0.04, 0.09), R_eye_lid_bottom = joint(-0.03, 0.04, 0.09), C_jaw = joint(0, 0, 0.02) }
end

-- the 210 control joints the game adds to the face's Motion (the skeleton does not have them); the first
-- one is always on
local function add_controls(tr)
    tr.motion, tr.motion_addr, tr.controls = true, address(), {}
    for n = 0, 209 do tr.controls[n] = n == 0 and 0.01 or 0 end
end

-- esfNNNv00 with a head (esfNNNv00_01 in battle), a body and hair; the hair skeleton repeats the face joints but never moves
local function fighter(id, costume, body_keys)
    local dir = "product/model/esf/" .. id .. "/" .. costume .. "/"
    local stem = id .. "_" .. costume .. "_"
    local f = {}
    f.head_mesh = mesh_of(dir .. "00/" .. stem .. "00.mesh", {})
    f.body_mesh = mesh_of(dir .. "01/" .. stem .. "01.mesh", body_keys)
    f.hair_mesh = mesh_of("Product/Model/esf/" .. id .. "/" .. costume .. "/02/" .. stem .. "2c.mesh", {})
    f.head = node(id .. "v00_01", { mesh = f.head_mesh, joints = face_joints(), motion = true })
    f.body = node(id .. "v00_00", { mesh = f.body_mesh })
    f.hair = node(id .. "v00_02", { mesh = f.hair_mesh, joints = face_joints() })
    f.effect = node("epv_aura")
    f.root = node(id .. "v00", { kids = { f.effect, f.body, f.hair, f.head }, motion = true })
    return f
end

local KEYS_P1 = { "eyeBlinkLeft", "eyeBlinkRight", "jawOpen", "Waist_thin", "Mystery_key" }
local P1 = fighter("esf005", "001", KEYS_P1)
local P2 = fighter("esf030", "002", { "eyeBlinkLeft", "eyeBlinkRight", "jawOpen" })
add_controls(P1.head)
local U = require("ShapeKeySystem_Core.Util")
U.save_json(U.path("mods", "names", "sf6-test.json"), { schema = "sks.names/1", names = { "Waist_thin" } })
-- the adapter must not depend on the engine's getBlendShapeChannelName
local W = require("ShapeKeySystem_Core.Writer")
W.M_CNAME = { call = function() error("getBlendShapeChannelName called") end }

-- gBattle.PBManager.Players[i]:get_GameObject()
local function behaviour(tr) return { call = strip, get_GameObject = function() return tr.go end } end
local players = { [0] = behaviour(P1.root), [1] = behaviour(P2.root) }
local battle = { on = true }
local original_type = sdk.find_type_definition
sdk.find_type_definition = function(name)
    if name ~= "gBattle" then return original_type(name) end
    return { get_field = function(_, f)
        assert(f == "PBManager", f)
        return { get_data = function()
            if not battle.on then return nil end
            return { get_field = function(_, k) return k == "Players" and players or nil end }
        end }
    end }
end

-- the current scene: Motion components, and objects by name
local scene = { roots = {}, searches = 0, lookups = 0 }
sdk.call_native_func = function()
    return { call = function(_, m, arg)
        if m:find("^findComponents") then
            if arg ~= "via.motion.Motion" then return { call = function() return 0 end } end
            scene.searches = scene.searches + 1
            local list = {}
            for _, r in ipairs(scene.roots) do
                list[#list + 1] = r.go
                for _, k in ipairs(r.kids) do if k._name:match("^esf%d%d%dv%d%d_01$") then list[#list + 1] = k.go end end
            end
            return { call = function(_, k, i)
                if k == "get_Length" then return #list end
                local go = list[i + 1]
                return { call = function(_, f) if f == "get_GameObject" then return go end end }
            end }
        end
        if m:find("^findGameObject") then
            scene.lookups = scene.lookups + 1
            for _, r in ipairs(scene.roots) do if r._name == arg then return r.go end end
        end
    end }
end

GAME_NAME = "sf6"
dofile(ENTRY)
package.searchers[2] = function(name) return "autorun module after load: " .. name end
local SKS = require("ShapeKeySystem_Core.API")
local Scene = require("ShapeKeySystem_Core.Scene")
local A = SKS.adapter
local st = SKS.state
local failures = 0
local function check(ok, text)
    print((ok and "ok   " or "FAIL ") .. "[sf6] " .. text)
    if not ok then failures = failures + 1 end
end
local function ticks(n) for _ = 1, n do CB.tick(); CB.frame() end end
local function same(list, ...)
    local want = { ... }
    if #list ~= #want then return false end
    for i, v in ipairs(want) do if list[i] ~= v then return false end end
    return true
end

if not A or A.id ~= "sf6" then
    check(false, "no Street Fighter 6 adapter is registered")
    print("SF6 FAILS:", failures)
    return
end
check(next(HOOKS) == nil, "selected, no hooks")

-- who the character is
check(A.primary_root() == P1.root and A.primary_ready() and A.primary_source == "battle", "player 1 of the battle is the main character")
players[0] = behaviour(node("PlayerObject", { kids = { P1.root } }))
check(A.primary_root() == P1.root, "a player object above the fighter still finds it")
P1.root.parent = nil
players[0] = behaviour(P1.root)
check(A.actor_of(P1.head) == "esf005" and A.actor_of(P2.head) == "esf030", "a character is its fighter id")
check(same(A.faces(P1.root), P1.head), "the head object is the face")
check(A.face_rank(node("esf_Head00")) > A.face_rank(P1.body), "a head object with the other name is a face too")
check(not A.is_face(P1.hair) and A.face_rank(P1.hair) == 0, "the hair's copy of the face joints never moves and is not a face")
check(A.face_root(P1.head) == P1.root and A.face_root(P2.head) == P2.root, "a head belongs to its fighter")

-- the other fighter
check(same(A.additional_faces(), P2.head), "player 2 is another character")
local twin = fighter("esf005", "001", { "jawOpen" })
players[1] = behaviour(twin.root)
check(same(A.additional_faces(), twin.head) and A.actor_of(twin.head) == "esf005", "mirror match: the second copy of the same fighter")
players[1] = behaviour(P2.root)
scene.roots = { P1.root, P2.root }
scene.searches = 0
check(same(A.additional_faces(), P2.head) and scene.searches == 0, "in a battle the scene is not searched: the players are the fighters")

-- before a match the game names every fighter's objects esf001v00; the mesh files still tell them apart
local shown = { fighter("esf021", "001", { "jawOpen" }), fighter("esf005", "001", { "jawOpen" }) }
for _, f in ipairs(shown) do f.root._name = "esf001v00" end
check(A.actor_of(shown[1].head) == "esf021" and A.actor_of(shown[2].head) == "esf005", "a fighter shown under another name is known by its mesh")
battle.on, scene.roots = false, { shown[1].root, shown[2].root }
local found = #A.additional_faces() + #A.faces(A.primary_root())
check(found == 2 and scene.searches > 0, "outside battle both are found by the search (" .. found .. ")")
battle.on, scene.roots = true, { P1.root, P2.root }

-- player 1 is not there yet: player 2 does not take its place, not through the scene search either
players[0], scene.roots = nil, { P2.root }
check(A.primary_root() == nil and A.primary_source == nil and not A.gate(), "player 2 alone in the battle: no main character yet")
players[0], scene.roots = behaviour(P1.root), { P1.root, P2.root }
check(A.primary_root() == P1.root and A.gate(), "player 1 is the main character once it is there")
players[0] = behaviour(node("SomeAvatar"))
check(A.primary_root() == P2.root, "player 1 is there but is no fighter: player 2 is the main character")
players[0] = behaviour(P1.root)

-- a mod that removes the head object: the body anchors the rig, so sculpt values still work
table.remove(P1.root.kids)
check(same(A.faces(P1.root), P1.body) and A.is_face(P1.body) and A.primary_ready(), "no head object: the body anchors the rig")
P1.root.kids[#P1.root.kids + 1] = P1.head

-- parts
local parts = A.parts(P1.root)
check(same(parts, P1.body, P1.hair, P1.head), "body, hair and head are parts, effects are not")
check(A.part_id(P1.body, P1.root, P1.head, P1.body_mesh) == "esf005_001_01"
    and A.part_id(P1.hair, P1.root, P1.head, P1.hair_mesh) == "esf005_001_2c",
    "a part is named after its mesh file, so costumes do not share a binding")
local model, slot = A.model_of("esf005_001_01")
check(model == "esf005_001" and slot == "01" and A.representative_of("esf005_001_00") == "esf005_001_01"
    and A.model_of("esf005_002_01") ~= model, "one binding per costume, the body represents it")
check(A.actor_of_part("product/model/esf/esf005/001/01/esf005_001_01.mesh") == "esf005" and A.actor_of_part("esf030_002_00") == "esf030"
    and A.actor_of_part("wp00_001") == nil, "a part id or mesh path names its fighter")

-- rebuilds
local sig = Scene.children_signature(P1.root)
P1.effect._name = "epv_other"
check(Scene.children_signature(P1.root) == sig, "effects coming and going do not rescan")
P1.body_mesh.path = P1.body_mesh.path:gsub("001", "002")
check(Scene.children_signature(P1.root) ~= sig, "a costume swapped in place changes the signature")
P1.body_mesh.path = P1.body_mesh.path:gsub("002", "001")
check(Scene.children_signature(P1.root) == sig, "the same costume again: the same signature")

-- the weight buffer: never written before the engine's list is long enough
P1.body_mesh.list = 2
SKS.call("sculpt_scan"); ticks(60)
check(P1.body_mesh.count == 0, "a weight list shorter than the channels: the weight count stays 0")
P1.body_mesh.list = #KEYS_P1
SKS.call("rescan"); ticks(60)
check(P1.body_mesh.count == #KEYS_P1, "the weight buffer is allocated once the list is long enough")

-- names and sculpt
SKS.call("sculpt_scan"); ticks(5)
local by = {}
for _, k in ipairs(st.sculpt.keys) do by[k.name] = k end
check(by.Waist_thin and by[NameHash.label(HASH("Mystery_key"))], "names come from the get_Item hashes")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.6 }); ticks(40)
check(math.abs((P1.body_mesh.weights[4] or 0) - 0.6) < 1e-6, "a sculpt value is written (" .. tostring(P1.body_mesh.weights[4]) .. ")")
check(tostring(st.debug.status):find("tick error", 1, true) == nil, "ticks run (" .. tostring(st.debug.status) .. ")")

-- both fighters are listed, the player first
local list = st.actors.list or {}
check(#list == 2 and list[1].id == "esf005" and list[1].player and list[2].id == "esf030", "the panel lists both fighters")
check(list[1] and list[1].name == "曼侬" or list[1] and list[1].name == "Manon", "a fighter has a readable name (" .. tostring(list[1] and list[1].name) .. ")")

-- player 1's head has the game's controls, player 2's has none: that one keeps the automatic blink
SKS.call("set_procedural", { patch = { frequency = 4, blink = { interval_min = 0.5, interval_max = 0.5, double_chance = 0 } } })
local function watch(seconds)
    local m1, m2, stop = 0, 0, os.clock() + seconds
    while os.clock() < stop do
        local w = os.clock() + 0.01
        while os.clock() < w do end
        ticks(1)
        m1, m2 = math.max(m1, P1.body_mesh.weights[1] or 0), math.max(m2, P2.body_mesh.weights[1] or 0)
    end
    return m1, m2
end
local m1, m2 = watch(1.5)
check(not st.procedural.lacking["blink.L"] and not st.procedural.lacking.jawOpen, "the game has blink and mouth signals")
check(m1 < 0.01, string.format("the automatic blink stays off a face the game drives (max %.2f)", m1))
check(m2 > 0.5, string.format("a face without the controls keeps the automatic blink (max %.2f)", m2))
SKS.call("set_procedural", { patch = { mode = "game" } })
local _, off = watch(1.5)
check(off < 0.01, string.format("and has none when automatic expressions are switched off (max %.2f)", off))
SKS.call("set_procedural", { patch = { mode = "fallback" } })

-- the controls: local z, 0.01 = fully on
local function control(n, value) P1.head.controls[n] = value * 0.01 end
local function weight(i) return P1.body_mesh.weights[i] or 0 end
local function near(a, b) return math.abs(a - b) < 0.02 end
control(65, 1); ticks(60)
check(near(weight(1), 1) and near(weight(2), 0), string.format("CBFA_065 closes the left eye only (%.2f %.2f)", weight(1), weight(2)))
control(65, 0); control(66, 0.5); control(48, 0.75); ticks(60)
check(near(weight(1), 0) and near(weight(2), 0.5) and near(weight(3), 0.75),
    string.format("right eye half shut, jaw 0.75 (%.2f %.2f %.2f)", weight(1), weight(2), weight(3)))
check(near(P2.body_mesh.weights[3] or 0, 0), "player 1's mouth does not move player 2's")
control(66, 0); control(48, 0); ticks(60)
check(near(weight(2), 0) and near(weight(3), 0), "and back to rest")
control(47, 1); ticks(60)
check(near(weight(3), 0.5), string.format("CBFA_047 opens the jaw half as far as CBFA_048 (%.2f)", weight(3)))
control(47, 0); ticks(60)

local key = A.raw.parse("CBFA_048")
check(key and A.raw.label(key) == "CBFA_048" and A.raw.parse(48) == key and A.raw.parse("CBFA_210") == nil
    and A.raw.parse("smile.L") == nil and A.raw.parse(1.5) == nil, "a control is written CBFA_NNN, 000 to 209")
local function wait(seconds) local till = os.clock() + seconds; while os.clock() < till do end end
local function read(handle) local P = {}; A.read(handle, P, 100); return P end
-- a fighter as large as the game's: 21 objects below it, 17 of them parts
for _, f in ipairs({ P1, P2 }) do
    for n = 0, 13 do
        local prop = node(f.root._name .. "_0_" .. n, { mesh = mesh_of("product/model/esf/prop_" .. n .. ".mesh", {}) })
        prop.parent = f.root
        table.insert(f.root.kids, 2, prop)
    end
    for _, name in ipairs({ "SA_Light", "Attack_Receive", "Fighter_CharaLight" }) do
        local extra = node(name)
        extra.parent = f.root
        f.root.kids[#f.root.kids + 1] = extra
    end
end
SKS.call("rescan"); ticks(90)
local total, most, quiet = 0, 0, 0
for _ = 1, 240 do
    calls = 0
    ticks(1)
    total, most = total + calls, math.max(most, calls)
    if calls < 200 then quiet = quiet + 1 end
end
print(string.format("SF6 engine calls per frame: %.0f on average, %d at most, under 200 in %d of 240 frames", total / 240, most, quiet))
check(total / 240 < 110 and most < 300, "a frame of a match costs few engine calls, the one that lists the fighters too")
A.cache_begin()
calls = 0
A.signature(P1.root)
local once = calls
A.capture_layout(P1.root, P1.head, { { mesh = P1.body._mesh, n = 5 } })
A.signature(P1.root)
check(calls - once < 60, string.format("one callback reads the parts once (%d calls, then %d)", once, calls - once))
A.cache_end()

-- the per-frame stand-in for the signature
local function layout_of(f)
    local list = {}
    for _, tr in ipairs({ f.body }) do list[1] = { mesh = tr._mesh, n = #tr._mesh.channels } end
    return A.capture_layout(f.root, f.head, list)
end
local layout = layout_of(P1)
check(layout and A.layout_valid(P1.root, layout), "unchanged parts are valid")
local spark = node("epv_spark")
spark.parent = P1.root
table.insert(P1.root.kids, 1, spark)
check(A.layout_valid(P1.root, layout), "an effect object in front of the parts changes nothing")
table.remove(P1.root.kids, 1)
check(A.layout_valid(P1.root, layout) and not A.layout_valid(P2.root, layout), "another fighter is not the same layout")
local body_mesh = P1.body._mesh
P1.body._mesh = mesh_of(body_mesh.path, KEYS_P1)
check(not A.layout_valid(P1.root, layout), "a replaced mesh with shape keys is noticed at once")
P1.body._mesh = body_mesh
local function noticed(limit)
    for n = 1, limit do if not A.layout_valid(P1.root, layout) then return n end end
end
P1.hair_mesh.path = P1.hair_mesh.path:gsub("001", "002")
check(noticed(17), "a costume swapped in place is noticed within one turn of the parts")
P1.hair_mesh.path = P1.hair_mesh.path:gsub("002", "001")
check(noticed(34) == nil, "and the same costume again is valid")
local weapon = node("esf005v00_0_90", { mesh = mesh_of("product/model/esf/weapon.mesh", { "a" }) })
weapon.parent = P1.root
P1.root.kids[#P1.root.kids + 1] = weapon
check(not A.layout_valid(P1.root, layout), "a part that appears is noticed")
P1.root.kids[#P1.root.kids] = nil
local hair_at
for i, k in ipairs(P1.root.kids) do if k == P1.hair then hair_at = i end end
table.remove(P1.root.kids, hair_at)
check(not A.layout_valid(P1.root, layout), "a part that is gone is noticed")
table.insert(P1.root.kids, hair_at, P1.hair)
weapon.parent = P1.body
P1.body.kids[1] = weapon
check(layout_of(P1) == nil, "a part below another part: the signature is compared instead")
P1.body.kids[1] = nil

-- the game rebuilds the joint list: the index is looked up again
local late = fighter("esf006", "001", { "jawOpen" })
local handle = A.bind(late.head, { key })
check(read(handle)[key] == 0, "no controls yet")
add_controls(late.head)
late.head.controls[48] = 0.007
wait(1.1)
check(near(read(handle)[key], 0.7), "controls that appear later are picked up without a rescan")
add_controls(late.head)
late.head.controls[48] = 0.002
wait(1.1)
check(near(read(handle)[key], 0.2), string.format("a replaced Motion is read instead of the old one (%.2f)", read(handle)[key]))

-- the dictionary
local Profile = require("ShapeKeySystem_Core.Profile")
local dict, bad, used = U.load_json(U.path("builtin", "sf6", "signals.json")), {}, 0
for _, s in ipairs(dict.signals) do
    local raws = { s.raw }
    for _, f in ipairs(type(s.fallback) == "table" and s.fallback or { s.fallback }) do raws[#raws + 1] = f end
    for _, r in ipairs(raws) do
        used = used + 1
        if A.raw.parse(r) == nil then bad[#bad + 1] = s.name end
    end
end
check(#bad == 0 and used > 40, "every control the dictionary names exists (" .. used .. ") " .. table.concat(bad, " "))
local onimusha, missing = U.load_json(U.path("builtin", "onimusha_wots", "signals.json")), {}
for _, s in ipairs(onimusha.signals) do if not Profile.signals.by_name[s.name] then missing[#missing + 1] = s.name end end
check(#missing == 0, "the shared profiles' signal names all exist " .. table.concat(missing, " "))

-- gaze comes from the eye joints
P1.head._joints.L_eye, P1.head._joints.R_eye = joint(0.03, 0.06, 0.06), joint(-0.03, 0.06, 0.06)
local eyes = A.eye_joints(P1.head)
check(eyes.L == P1.head._joints.L_eye and eyes.R == P1.head._joints.R_eye and next(A.eye_joints(P2.head)) == nil,
    "the eyes are the head's eye joints; a head without them has none")
-- FCE_RangeOfMotion: CBFA_192 turns L_eye 40 degrees about +y, toward +x, her own left; CBFA_198 about +x, down
local function turned(x, y, z, deg)
    local s = math.sin(math.rad(deg) / 2)
    local j = joint(0, 0, 0)
    j.q = { x = x * s, y = y * s, z = z * s, w = math.cos(math.rad(deg) / 2) }
    return j
end
local yaw, pitch = A.eye_angles(turned(0, 1, 0, 40))
check(near(yaw, 40) and near(pitch, 0), "looking to her own left is +yaw, as the avatar profiles and the face capture take it")
yaw, pitch = A.eye_angles(turned(1, 0, 0, 30))
check(near(yaw, 0) and near(pitch, -30), "looking down is -pitch")

-- the diagnostic snapshot carries what the calibration needs
P1.head._joints.L_eye_lid_up.p = { x = 0.03, y = 0.044, z = 0.09 }
local snap, why = A.native_snapshot()
check(snap and snap.joints.L_eye_lid_up and math.abs(snap.joints.L_eye_lid_up[2] - 0.044) < 1e-9 and snap.joints.C_jaw
    and snap.status["joint:C_out_lip_up"], "a snapshot records the live face joints and lists the missing ones " .. tostring(why))
check(snap and math.abs(snap.calibration.rest.L_eye_lid_up[2] - 0.05) < 1e-9, "and the fighter's own rest pose, which differs per fighter")
control(65, 0.7)
local face_snap = A.native_snapshot({ face = P1.head })
check(face_snap and near(face_snap.outputs.CBFA_065 or 0, 0.7) and face_snap.outputs.CBFA_066 == nil, "and the controls that are on")
control(65, 0)
check(snap and snap.motion == "7/12" and snap.fighter == "esf005" and type(snap.source) == "string", "and the face motion")

-- player 1 has shape keys but none a profile drives: nothing to rescan while the parts stay the same
local function run(seconds)
    local till = os.clock() + seconds
    while os.clock() < till do
        ticks(1)
        wait(0.01)
    end
end
local plain = fighter("esf002", "001", { "Waist_thin", "Mystery_key" })
players[0] = behaviour(plain.root)
scene.roots = { plain.root, P2.root }
SKS.call("set_setting", { key = "periodic_scan_sec", value = 1 }); ticks(90); run(1.2)
local last_scan = st.scene.last_scan
run(2.5)
check(#st.scene.rigs == 0 and #st.scene.parts == 1, "a fighter without a driven face: parts, no rig")
check(st.scene.last_scan == last_scan, "its unchanged parts are not scanned again")
plain.body._mesh = mesh_of(plain.body_mesh.path, { "eyeBlinkLeft", "eyeBlinkRight", "jawOpen" })
run(2.5)
check(st.scene.last_scan ~= last_scan and #st.scene.rigs == 1, "a mesh with a face in its place is found")
SKS.call("set_setting", { key = "periodic_scan_sec", value = 5 })
players[0] = behaviour(P1.root)

-- outside battle: a scene search, repeated at most once a second while nothing is there
battle.on, scene.roots = false, {}
scene.searches = 0
for _ = 1, 50 do A.cache_begin(); A.primary_root(); A.cache_end() end
check(A.primary_root() == nil and not A.primary_ready() and not A.gate() and scene.searches <= 1,
    "no fighter anywhere: the gate is closed and the scene is not searched every frame (" .. scene.searches .. ")")
scene.roots = { P2.root }
local w = os.clock() + 1.1
while os.clock() < w do end
check(A.primary_root() == P2.root and A.primary_source == "scene", "a fighter in a menu is found")
scene.searches = 0
for _ = 1, 50 do A.cache_begin(); A.primary_root(); A.cache_end() end
check(scene.searches == 0, "a known fighter is looked up by name, not searched for again")
scene.roots = { P1.root }
w = os.clock() + 1.1
while os.clock() < w do end
check(A.primary_root() == P1.root, "the next fighter in the menu replaces it")
print("SF6 FAILS:", failures)
