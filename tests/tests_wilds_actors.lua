-- NPC 使用独立绑定。切换编辑角色前后，后台实例仍应用各自的表情和捏脸预设。
ROOT.get_address=function() return 0x6100 end
ROOT:call("get_Child").get_address=function() return 0x6110 end
ARMOR.get_address=function() return 0x6120 end
local names = {"JawOpen", "FaceSize"}
local function mesh_part(name, resource_name, addr, count)
    local weights = {}
    local resource_address = addr + 2
    local mesh = setmetatable({
        get_address = function() return addr + 1 end,
        get_BlendShapeChannelNum = function() return count or #names end,
        get_BlendShapeChannelWeightCount = function() return count or #names end,
        getBlendShapeChannelName = function(_, i) return names[i + 1] end,
        setBlendShapeChannelWeightParam = function(_, i, v) weights[i] = v end,
        getMesh = function()
            resource_address = resource_address + 1
            local holder_addr = resource_address
            return {
                call = function() return "Art/Model/Character/" .. resource_name .. ".mesh" end,
                get_address = function() return holder_addr end,
            }
        end,
    }, {__index = ARMOR._mesh})
    local node = setmetatable({_name = name, _mesh = mesh}, {__index = ARMOR})
    node.get_address = function() return addr end
    node.get_Child = function() return nil end
    node.get_Next = function() return nil end
    return node, weights
end

local function attach(parent, child)
    local previous = parent:call("get_Child")
    if previous then
        while previous:call("get_Next") do previous = previous:call("get_Next") end
        previous.get_Next = function() return child end
    else
        parent.get_Child = function() return child end
    end
    child.get_Parent = function() return parent end
end

local function npc(root_name, face_name, mesh_name, addr, count, signal, z)
    local root = setmetatable({_name = root_name}, {__index = ROOT})
    root.get_Child = function() return nil end
    root.get_address = function() return addr end
    local face, weights = mesh_part(face_name, mesh_name, addr + 0x10, count)
    face._joints = setmetatable({
        [string.format("fcParam_%03d", signal)] = {get_LocalPosition = function() return {x = 0, y = 0, z = z} end},
    }, {__index = ROOT:call("get_Child")._joints})
    attach(root, face)
    return root, face, weights
end

local nata, nf = npc("NPC101_00_004", "ch00_507_0001", "ch00_507_0001", 0x7100, 0, 1, .002)
local alma, af, aw = npc("NPC102_00_001", "ch00_500_0001", "ch00_500_0000", 0x8100, nil, 2, .006)
local gemma, gf, gw = npc("NPC102_00_010", "ch00_505_0000", "ch00_505_0000", 0xA100, nil, 1, .003)
local erik = npc("NPC101_00_002", "ch00_510_0000", "ch00_510_0000", 0xB100, 0, 2, .008)
local erik_coat, ew = mesh_part("ch04_010_0000", "ch04_010_0000", 0xB200)
local coat, nw = mesh_part("ch04_006_0001", "ch04_006_0001", 0x7200)
local hair, hw = mesh_part("Hair", "ch01_507_0000", 0x7300)
local shared, sw = mesh_part("ch03_012_0012", "ch03_012_0012", 0x7400)
attach(nata, coat)
attach(nf, hair)
attach(nata, shared)
attach(erik, erik_coat)
local loaded = {[0] = erik, [2] = nata, [8] = alma, [10] = gemma}
local singleton = sdk.get_managed_singleton
sdk.get_managed_singleton = function(name)
    if name ~= "app.NpcManager" then return singleton(name) end
    return {call = function(_, method, id)
        local root = loaded[id]
        assert(method == "findNpcInfo_NpcId(System.Int32)")
        return root and {call = function(_, key)
            if key == "get_CharacterValid" then return true end
            if key == "get_Object" then return root:call("get_GameObject") end
        end}
    end}
end

local function configure(actor, signal, sculpt)
    local dir = "ShapeKeySystem/mods/"
    json.dump_file(dir .. "profiles/" .. actor .. ".json", {
        schema = "sks.profile/1", id = actor, name = actor,
        channels = {{name = "JawOpen", p = signal}},
    })
    json.dump_file(dir .. actor .. "/sculpt/preset.json", {
        schema = "sks.sculpt/1", name = "preset", values = {FaceSize = sculpt},
    })
    json.dump_file(dir .. actor .. "/" .. actor .. ".json", {
        schema = "sks.binding/1", profile = actor, sculpt = "preset",
    })
end
configure("nata", 1, 0.35)
configure("alma", 2, 0.75)
configure("gemma", 1, 0.45)
configure("erik", 2, 0.65)
json.dump_file("ShapeKeySystem/user/alma/sculpt/trial.json", {
    schema = "sks.sculpt/1", name = "Trial sculpt", values = {FaceSize = .52},
})

dofile(ENTRY)
local SKS = require("ShapeKeySystem_Core.API")
local api = ShapeKeySystemAPI
local function ticks(n)
    for _ = 1, n do T = T + 1/60; CB.tick() end
end
local function applied(weights, expression, sculpt)
    return math.abs((weights[0] or 0) - expression) < 1e-6 and math.abs((weights[1] or 0) - sculpt) < 1e-6
end

ticks(180)
assert(#api.actors() == 5 and SKS.state.actors.selected == "hunter", "Gemma and Erik are listed alongside the existing actors")
assert(api.actor_of(nata) == "nata" and api.actor_of(af) == "alma" and api.actor_of(nf) == "nata")
assert(api.actor_of(gemma) == "gemma" and api.actor_of(gf) == "gemma" and api.actor_of(erik_coat) == "erik")
assert(api.actor_of("ch00_505_0000") == "gemma" and api.actor_of("ch00_510_0004") == "erik")
assert(applied(nw, .2, .35) and applied(aw, .6, .75), "clothes follow the NPC face signal without face shape keys")
assert(applied(hw, .2, .35) and applied(sw, .2, .35), "nested hair and shared armour use the NPC binding")
assert(api.actor_of("nata_ch03_012_0012") == "nata" and api.actor_of("ch03_012_0012") == "hunter")
assert(applied(gw, .3, .45) and applied(ew, .8, .65), "Gemma's face and Erik's coat use their own bindings")
assert(SKS.call("select_actor", {id = "gemma"}))
ticks(60)
assert(SKS.state.expression.profile.id == "gemma" and SKS.state.sculpt.preset.folder == "gemma")
assert(SKS.call("select_actor", {id = "erik"}))
ticks(60)
assert(SKS.state.expression.profile.id == "erik" and SKS.state.sculpt.preset.folder == "erik")
assert(SKS.state.scene.parts[1].id == "erik_ch04_010_0000" and applied(gw, .3, .45))
local player = api.actor_expression("hunter")
local function jaw()
    for _, ch in ipairs(player.channels()) do
        if ch.name:lower() == "jawopen" then return ch.name end
    end
end
local a1, a2 = api.actor_expression("alma"), api.actor_expression("nata")
assert(a1.channels()[1].name == "JawOpen" and a2.channels()[1].name == "JawOpen")
assert(not a1.set("dance", "FaceSize", .2))
assert(player.set("dance", jaw(), .81))
assert(a1.set("dance", "JawOpen", .91) and a2.set("dance", "JawOpen", .12))
ticks(1)
assert(applied(aw, .91, .75) and applied(nw, .12, .35))
assert(SKS.call("select_actor", {id = "alma"}))
assert(math.abs(WEIGHTS[1] - .81) < 1e-6)
for i = 1, 115 do
    if i == 100 then assert(player.set("dance", jaw(), .42)) end
    a1.set("dance", "JawOpen", .91)
    a2.set("dance", "JawOpen", .12)
    ticks(1)
end
assert(a1.channels()[1].name == "JawOpen" and a2.channels()[1].name == "JawOpen")
assert(applied(aw, .91, .75) and applied(nw, .12, .35))
assert(math.abs(WEIGHTS[1] - .42) < 1e-6)
player.release_all("dance")
a1.release_all("dance")
ticks(2)
assert(applied(aw, .6, .75) and applied(nw, .12, .35))
require("ShapeKeySystem_Core.ActorInstances").expression_leases.nata.JawOpen.expires = -1
ticks(2)
assert(applied(nw, .2, .35))
assert(SKS.state.scene.parts[1].id == "ch00_500_0000", "the part ID comes from the loaded mesh")
assert(SKS.state.expression.profile.id == "alma" and SKS.state.sculpt.preset.folder == "alma")
assert(applied(nw, .2, .35) and applied(aw, .6, .75), "NPCs keep separate weights after switching")
FC[1] = .004
assert(SKS.call("set_profile", {id = "nata"}))
assert(SKS.call("load_sculpt", {name = "Trial sculpt", folder = "alma"}))
ticks(40)
assert(SKS.state.expression.profile.id == "nata" and SKS.state.sculpt.preset.name == "Trial sculpt",
    "the manually selected profile and sculpt remain active through a rescan")
assert(SKS.call("select_actor", {id = "hunter"}), "loading an already saved preset allows switching actors")
ticks(60)
assert(SKS.state.expression.profile.id == "arkit", "trying an NPC profile does not change the hunter default")
assert(applied(aw, .4, .52), "the background NPC keeps its own manual choices")
assert(SKS.call("select_actor", {id = "alma"}))
ticks(60)
assert(SKS.state.expression.profile.id == "nata" and SKS.state.sculpt.preset.name == "Trial sculpt",
    "the NPC's manual choices reappear in the panel when selected again")
assert(SKS.call("bind_config", {kind = "expression", name = "alma"}))
ticks(60)
assert(SKS.state.expression.profile.id == "alma" and SKS.state.sculpt.preset.name == "Trial sculpt",
    "explicitly binding one config clears only that manual choice")
assert(SKS.call("select_actor", {id = "nata"}))
ticks(120)
assert(SKS.state.expression.profile.id == "nata" and SKS.state.sculpt.preset.folder == "nata")
local parts = {}
for _, part in ipairs(SKS.state.scene.parts) do parts[part.id] = true end
assert(parts.nata_ch04_006_0001 and parts.nata_ch01_507_0000 and parts.nata_ch03_012_0012)
assert(not parts.ch00_507_0001 and not parts.ch03_012_0012, "empty face and hunter copy stay out of the NPC parts")
local replacement, rw = mesh_part("ch04_006_0001", "ch04_006_0001", 0x7500)
coat._mesh = replacement._mesh
ticks(120)
assert(applied(rw, .2, .35), "a mesh rebuilt under the same transform is rebound")
loaded[2] = nil
ticks(150)
assert(SKS.state.actors.selected == "hunter")
loaded[2] = nata
ticks(150)
assert(SKS.state.actors.selected == "nata" and applied(rw, .2, .35), "the selected NPC is restored when it reappears")
local _, cutscene_face, cw = npc("DetachedTimelineActor", "FaceCopy", "ch00_507_0000", 0x9100, nil, 1, .002)
local _, gemma_copy, gcw = npc("GemmaTimeline", "FaceCopy", "ch00_505_0000", 0xA300, nil, 1, .003)
local _, erik_copy, ecw = npc("ErikTimeline", "FaceCopy", "ch00_510_0004", 0xB300, nil, 2, .008)
local cutscene_faces = {cutscene_face, gemma_copy, erik_copy}
local scene_call = SCENE.call
SCENE.call = function(self, method, ty)
    if ty ~= "via.motion.Motion" or not DEMO.busy then return scene_call(self, method, ty) end
    return {call = function(_, m, i)
        if m == "get_Length" then return #cutscene_faces end
        return {call = function() return cutscene_faces[i + 1]:call("get_GameObject") end}
    end}
end
loaded[2] = nil
SKS.on_segment(42)
DEMO.load = true
ticks(1)
DEMO.load = false
DEMO.busy = true
ticks(120)
assert(SKS.state.actors.selected == "nata" and applied(cw, .2, .35), "the renamed timeline face uses Nata's binding")
assert(applied(gcw, .3, .45) and applied(ecw, .8, .65), "timeline meshes resolve to Gemma and Erik independently of object names")
local _, alma_copy, acw = npc("AlmaTimeline", "FaceCopy", "ch00_500_0000", 0xC300, nil, 2, .006)
cutscene_faces[4] = alma_copy
ticks(120)
assert(applied(acw, .6, .52), "periodic search binds Alma when she appears later in the segment")
local cg, anchor = npc("NPC102_00_001_00", "ch00_500_0001", "ch00_500_0000", 0xD300, 0, 2, .006)
anchor._joints = {}
local body, bw = mesh_part("ch04_000_0000", "ch04_000_0000", 0xD400)
attach(cg, body)
cutscene_faces[5] = anchor
ticks(150)
assert(applied(bw, 0, .52), "Lua search binds Alma's body even when her face lacks signal joints")
local native, convert = sks_native, sdk.to_managed_object
sdk.to_managed_object = function(address) return address == 0xD310 and anchor or body end
sks_native = {motion_meshes = function()
    return {0xD310, "Art/Model/Character/ch00/500/0000/ch00_500_0000.mesh",
        0xD400, "Art/Model/Character/ch04/0/00/00/00/ch04_000_0000.mesh"}
end}
local found = SKS.adapter.additional_faces(true)
sks_native, sdk.to_managed_object = native, convert
assert(#found == 1 and found[1] == anchor, "native search uses the face as anchor and excludes clothing")
HOOKS.requestSkip()
HOOKS.execSkip()
bw[1], acw[1] = nil, nil
ticks(3)
assert(not bw[1] and not acw[1], "skip holds all writes before completion")
HOOKS.notifyCutSkipEnd()
local late, late_face, late_weights = npc("LateGemma", "LateFace", "ch00_505_0000", 0xE300, nil, 1, .003)
cutscene_faces[6] = late_face
ticks(4)
assert(not bw[1] and not acw[1], "no writes while the segment settles")
ticks(6)
assert(applied(bw, 0, .52) and applied(acw, .6, .52), "same meshes resume within ten frames")
assert(not late_weights[1], "new mesh still warms up")
ticks(40)
assert(applied(late_weights, .3, .45), "new mesh binds after warm-up")
HOOKS.requestSkip()
HOOKS.execSkip()
HOOKS.notifySkipFadeEnd()
cutscene_faces[5], cutscene_faces[6] = nil, nil
bw[1] = nil
ticks(9)
assert(not bw[1], "missing Alma copy stays released")
cutscene_faces[5] = anchor
ticks(10)
assert(applied(bw, 0, .52), "retry finds a late copy even with other NPCs present")
HOOKS.requestSkip()
HOOKS.execSkip()
HOOKS.notifySkipFadeEnd()
bw[1] = nil
body._mesh.get_BlendShapeChannelWeightCount = function() return 0 end
ticks(10)
assert(not bw[1], "same address cannot bypass the weight buffer check")
body._mesh.get_BlendShapeChannelWeightCount = function() return 2 end
ticks(15)
assert(not bw[1], "an unready buffer restarts the full warm-up")
ticks(25)
assert(applied(bw, 0, .52), "a restored buffer becomes writable after warm-up")
HOOKS.requestSkip()
HOOKS.unload()
HOOKS.notifySkipFadeEnd()
bw[1] = nil
ticks(12)
assert(not bw[1], "late skip notification cannot override unload")
DEMO.busy = false
loaded[2] = nata
nf._joints = {}
ticks(150)
assert(SKS.state.actors.selected == "nata" and #SKS.state.scene.parts > 0)
assert(applied(rw, 0, .35), "an NPC face without signal joints still loads its clothing sculpt")
assert(SKS.state.scene.rigs[1].reads == 0, "the stripped face has no expression inputs")
print("WILDS ACTORS PASS")
