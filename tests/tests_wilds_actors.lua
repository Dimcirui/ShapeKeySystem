-- 两张 NPC 脸使用不同绑定。切换编辑角色前后，后台实例仍应用各自的表情和捏脸预设。
local names = {"JawOpen", "FaceSize"}
local function npc(root_name, face_name, mesh_name, addr)
    local weights = {}
    local mesh = setmetatable({
        get_address = function() return addr + 2 end,
        get_BlendShapeChannelNum = function() return #names end,
        get_BlendShapeChannelWeightCount = function() return #names end,
        getBlendShapeChannelName = function(_, i) return names[i + 1] end,
        setBlendShapeChannelWeightParam = function(_, i, v) weights[i] = v end,
        getMesh = function()
            return {call = function() return "Art/Model/Character/" .. mesh_name .. ".mesh" end}
        end,
    }, {__index = ARMOR._mesh})
    local root, face = setmetatable({_name = root_name}, {__index = ROOT}),
        setmetatable({_name = face_name, _mesh = mesh, _joints = ROOT:call("get_Child")._joints}, {__index = ARMOR})
    root.get_Child = function() return face end
    root.get_address = function() return addr end
    face.get_address = function() return addr + 1 end
    face.get_Parent = function() return root end
    face.get_Next = function() return nil end
    return root, face, weights
end

local nata, nf, nw = npc("NPC101_00_004", "ch00_507_0001", "ch00_507_0001", 0x7100)
local alma, af, aw = npc("NPC102_00_001", "ch00_500_0001", "ch00_500_0000", 0x8100)
local loaded = {[2] = nata, [8] = alma}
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

local function configure(actor, expression, sculpt)
    local dir = "ShapeKeySystem/mods/"
    json.dump_file(dir .. "profiles/" .. actor .. ".json", {
        schema = "sks.profile/1", id = actor, name = actor,
        channels = {{name = "JawOpen", const = expression}},
    })
    json.dump_file(dir .. actor .. "/sculpt/preset.json", {
        schema = "sks.sculpt/1", name = "preset", values = {FaceSize = sculpt},
    })
    json.dump_file(dir .. actor .. "/" .. actor .. ".json", {
        schema = "sks.binding/1", profile = actor, sculpt = "preset",
    })
end
configure("nata", 0.2, 0.35)
configure("alma", 0.6, 0.75)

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
assert(#api.actors() == 3 and SKS.state.actors.selected == "hunter")
assert(api.actor_of(nata) == "nata" and api.actor_of(af) == "alma" and api.actor_of(nf) == "nata")
assert(applied(nw, .2, .35) and applied(aw, .6, .75), "both background NPCs load their own profile and sculpt")
assert(SKS.call("select_actor", {id = "alma"}))
ticks(120)
assert(SKS.state.scene.parts[1].id == "ch00_500_0000", "the part ID comes from the loaded mesh")
assert(SKS.state.expression.profile.id == "alma" and SKS.state.sculpt.preset.folder == "alma")
assert(applied(nw, .2, .35) and applied(aw, .6, .75), "NPCs keep separate weights after switching")
assert(SKS.call("set_profile", {id = "nata"}))
ticks(40)
assert(SKS.state.expression.profile.id == "nata", "a manual NPC profile remains active through a rescan")
assert(SKS.call("select_actor", {id = "hunter"}))
ticks(60)
assert(SKS.state.expression.profile.id == "arkit", "trying an NPC profile does not change the hunter default")
assert(applied(aw, .6, .75), "the background NPC resumes its bound setup")
assert(SKS.call("select_actor", {id = "nata"}))
ticks(120)
assert(SKS.state.expression.profile.id == "nata" and SKS.state.sculpt.preset.folder == "nata")
loaded[2] = nil
ticks(150)
assert(SKS.state.actors.selected == "hunter")
loaded[2] = nata
ticks(150)
assert(SKS.state.actors.selected == "nata" and applied(nw, .2, .35), "the selected NPC is restored when it reappears")
local _, cutscene_face, cw = npc("DetachedTimelineActor", "FaceCopy", "ch00_507_0000", 0x9100)
local scene_call = SCENE.call
SCENE.call = function(self, method, ty)
    if ty ~= "via.motion.Motion" or not DEMO.busy then return scene_call(self, method, ty) end
    local component = {call = function() return cutscene_face:call("get_GameObject") end}
    return {call = function(_, m) if m == "get_Length" then return 1 end; return component end}
end
loaded[2] = nil
DEMO.busy = true
ticks(120)
assert(SKS.state.actors.selected == "nata" and applied(cw, .2, .35), "the renamed timeline face uses Nata's binding")
print("WILDS ACTORS PASS")
