-- ShapeKeySystem: maps Street Fighter 6's fighters, parts and face controls to actors, bindings and signals.
--
-- A fighter is a transform named esfNNNvNN (NNN = fighter id). Below it are the body (esfNNNvNN_00), the head
-- (_01; the prefabs call it esf_HeadNN), the hair (_02) and props (_0_N); a mod may keep its face in any of
-- them, so every mesh under the fighter is a part. In battle the fighters come from
-- gBattle.PBManager.Players: player 1 is the main character, player 2 another one (Core/Actors.lua).
-- Elsewhere they are searched in the scene.
--
-- A face is animated by 210 controls, CBFA_000..209, named in builtin/sf6/signals.json. The game's joint map
-- adds them to the head's Motion, not to its Transform; the local z is the strength, 0.01 = fully on.
--
-- Constraints:
-- - The hair repeats the face joints but they stay at rest, so hair is never a face.
-- - Without a head object the body anchors the rig: sculpt values and presets need no face joints.
-- - A head whose Motion has no controls gets the automatic layer's blink and breath instead.
-- - Channel names come from get_ChannelNameHash through get_Item (`hash_item_only`).
-- - Writes are bounded by the managed weight list (`strict_bounds`), and prepare_parts raises a weight
--   count of 0 only when that list is already long enough: writing past the buffer can freeze the game.
-- - Engine objects are kept only in a rig's handle, which Core drops with the rig; a menu fighter is
--   remembered by name.
local B = require("ShapeKeySystem_Core.BoneSignals")
local L = require("ShapeKeySystem_Core.I18n")
local Profile = require("ShapeKeySystem_Core.Profile")
local Pr = require("ShapeKeySystem_Core.Procedural")
local X = require("ShapeKeySystem_Core.Expression")
local NameHash = require("ShapeKeySystem_Core.NameHash")
local Trail = require("ShapeKeySystem_Core.Trail")
local A = {
    id = "sf6",
    name = "Street Fighter 6",
    terms = { primary = "主角色", part = "部件" },
    hash_names = true, hash_item_only = true,
    strict_bounds = true, batch_weights = true,
    scene_search = false, inspect_before_scan = true,
    scoped_bindings = true, instance_auto_profile = true, skip_empty_actors = true,
}

local ROOT = "^(esf%d%d%d)v%d%d$"
local HEADS = { "^esf%d%d%dv%d%d_01$", "^esf_Head%d%d$" }
local BODY = "^esf%d%d%dv%d%d_00$"
local PART = "^esf%d%d%dv%d%d_"
local SEARCH_EVERY = 1   -- seconds between scene searches while no fighter is known

local T_MOTION, T_MESH

local function q(obj, method, ...)
    if obj == nil then return nil end
    local ok, v = pcall(obj.call, obj, method, ...)
    if ok then return v end
    return nil
end

local function go_name(tr)
    local name = q(q(tr, "get_GameObject"), "get_Name")
    return type(name) == "string" and name or ""
end

local function mesh_of(tr) return q(q(tr, "get_GameObject"), "getComponent(System.Type)", T_MESH) end

local function address(o)
    local ok, v = pcall(function() return o:get_address() end)
    return ok and v or nil
end

-- children of tr, at most n
local function children(tr, n)
    local out, c = {}, q(tr, "get_Child")
    while c and #out < n do
        out[#out + 1] = c
        c = q(c, "get_Next")
    end
    return out
end

-- the fighter at tr or below it (a player object may sit above the fighter)
local function root_in(tr, depth)
    if not tr then return nil end
    if go_name(tr):match(ROOT) then return tr end
    if depth > 0 then
        for _, c in ipairs(children(tr, 64)) do
            local hit = root_in(c, depth - 1)
            if hit then return hit end
        end
    end
    return nil
end

-- the fighter tr belongs to
local function root_above(tr)
    for _ = 1, 5 do
        if not tr then return nil end
        if go_name(tr):match(ROOT) then return tr end
        tr = q(tr, "get_Parent")
    end
    return nil
end

local function is_head(name) return name:match(HEADS[1]) ~= nil or name:match(HEADS[2]) ~= nil end
function A.is_part(name)
    return type(name) == "string" and (name:match(PART) ~= nil or is_head(name))
end

-- every part mesh below a fighter; parts can hang under one another
function A.parts(root)
    local out = {}
    local function visit(tr, depth)
        for _, c in ipairs(children(tr, 128)) do
            if #out >= 64 then return end
            local name = go_name(c)
            if A.is_part(name) and mesh_of(c) then out[#out + 1] = c end
            if depth < 3 and name:sub(1, 3) == "esf" then visit(c, depth + 1) end
        end
    end
    visit(root, 1)
    return out
end

function A.face_rank(tr)
    local name = go_name(tr)
    return is_head(name) and 2 or name:match(BODY) and 1 or 0
end
function A.is_face(tr) return tr ~= nil and A.face_rank(tr) > 0 end

local function face_of(root)
    local best, rank = nil, 0
    for _, part in ipairs(root and A.parts(root) or {}) do
        local r = A.face_rank(part)
        if r > rank then best, rank = part, r end
    end
    return best
end

function A.faces(root)
    local face = face_of(root)
    return face and { face } or {}
end
function A.face_root(face) return root_above(face) or q(face, "get_Parent") end

-- The battle's player objects, player 1 first.
local function battle_roots()
    local out = {}
    local ok, list = pcall(function()
        return sdk.find_type_definition("gBattle"):get_field("PBManager"):get_data():get_field("Players")
    end)
    if not ok or not list then return out end
    for i = 0, 1 do
        local got, player = pcall(function() return list[i] end)
        local root = got and player and root_in(q(q(player, "get_GameObject"), "get_Transform"), 2)
        if root then out[#out + 1] = root end
    end
    return out
end

local function current_scene()
    local ok, scene = pcall(function()
        return sdk.call_native_func(sdk.get_native_singleton("via.SceneManager"),
            sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
    end)
    return ok and scene or nil
end

-- every fighter that owns an animated object (expensive: lists every Motion component)
local function scene_roots()
    local out, seen = {}, {}
    local list = q(current_scene(), "findComponents(System.Type)", T_MOTION)
    for i = 0, (q(list, "get_Length") or 0) - 1 do
        local tr = q(q(q(list, "GetValue(System.Int32)", i), "get_GameObject"), "get_Transform")
        if tr and go_name(tr):sub(1, 3) == "esf" then
            local root = root_above(tr)
            local a = root and address(root)
            if a and not seen[a] then
                seen[a] = true
                out[#out + 1] = root
            end
        end
    end
    return out
end

local menu = { name = nil, next_search = 0 }
local function menu_root()
    local root = menu.name and q(q(current_scene(), "findGameObject(System.String)", menu.name), "get_Transform")
    if root then return root end
    menu.name = nil
    local now = os.clock()
    if now < menu.next_search then return nil end
    menu.next_search = now + SEARCH_EVERY
    for _, r in ipairs(scene_roots()) do
        if face_of(r) then
            menu.name = go_name(r)
            return r
        end
    end
    return nil
end

-- One engine callback asks for the main character many times: between cache_begin and cache_end the
-- first answer is reused.
local cache = { on = false, hit = false, root = nil }
function A.cache_begin() cache.on, cache.hit, cache.root = true, false, nil end
function A.cache_end() cache.on, cache.hit, cache.root = false, false, nil end

function A.primary_root()
    if cache.on and cache.hit then return cache.root end
    local root = battle_roots()[1]
    A.primary_source = root and "battle" or nil
    if not root then
        root = menu_root()
        A.primary_source = root and "scene" or nil
    end
    if cache.on then cache.root, cache.hit = root, true end
    return root
end

function A.primary_ready()
    local root = A.primary_root()
    return root ~= nil and face_of(root) ~= nil
end

function A.gate()
    if not A.primary_ready() then return false, "no fighter" end
    return true
end

-- ---- characters (Core/Actors.lua): the person is the fighter, whatever the costume
function A.actor_of(face)
    local root = root_above(face)
    return root and go_name(root):match(ROOT) or nil
end
function A.actor_of_part(p)
    return type(p) == "string" and p:lower():gsub("\\", "/"):match("([^/]*)$"):match("^(esf%d%d%d)[_v]") or nil
end
-- the fighter ids with a head mesh; 023 and 024 have none
A.actor_ids = {}
for n = 1, 34 do
    if n ~= 23 and n ~= 24 then A.actor_ids[#A.actor_ids + 1] = string.format("esf%03d", n) end
end

function A.additional_faces()
    local out, seen = {}, {}
    local main = A.primary_root()
    if main then seen[address(main) or main] = true end
    local function add(roots)
        for _, root in ipairs(roots) do
            local key = address(root) or root
            if not seen[key] then
                seen[key] = true
                out[#out + 1] = face_of(root)
            end
        end
    end
    add(battle_roots())
    add(scene_roots())
    return out
end
function A.instances_ready() return A.primary_ready(), false end

-- ---- parts
-- Object names are the same for every costume; the mesh file name is not: esf005_001_01.
local function mesh_name(mesh)
    local path = q(q(mesh, "getMesh"), "get_ResourcePath")
    return type(path) == "string" and path:lower():gsub("\\", "/"):match("([^/]+)%.mesh") or nil
end
function A.part_id(tr, _, _, mesh)
    return ((mesh_name(mesh or mesh_of(tr)) or go_name(tr)):gsub("[^%w_%-]", "_"))
end

A.model_names = "character_names.json"
A.slot_names = { ["00"] = "头部", ["01"] = "身体", ["02"] = "头发" }

-- esf005_001_01 -> "esf005_001" (fighter and costume share a binding), "01"; the body represents it
function A.model_of(part)
    if type(part) ~= "string" then return nil end
    return part:match("^(esf%d%d%d_%d%d%d)_(%w+)$")
end
function A.representative_of(part)
    local model = A.model_of(part)
    return model and model .. "_01" or nil
end

-- The mesh file name is in the signature because a costume can be swapped into the same component.
function A.signature(root)
    local out = {}
    for _, tr in ipairs(A.parts(root)) do
        local mesh = mesh_of(tr)
        out[#out + 1] = go_name(tr) .. "@" .. tostring(address(mesh) or "-") .. ":" .. tostring(mesh_name(mesh))
            .. "#" .. tostring(q(mesh, "get_BlendShapeChannelNum"))
    end
    return table.concat(out, "|")
end

function A.prepare_parts(parts)
    for _, part in ipairs(parts) do
        local m, n = part.mesh, part.n
        local count = q(m, "get_BlendShapeChannelWeightCount")
        if type(count) == "number" and count < n and q(m, "get_MeshReady") == true then
            local length = q(q(m, "get_ChannelWeightList"), "get_Length")
            if type(length) == "number" and length >= n and q(m, "get_BlendShapeChannelNum") == n then
                q(m, "set_BlendShapeChannelWeightCount", n)
            end
        end
    end
end

-- ---- signals
local CONTROLS = 210
local function joint(tr, name) return q(tr, "getJointByName(System.String)", name) end
local function control_name(n) return string.format("CBFA_%03d", n) end

A.raw = {
    term = "CBFA",
    parse = function(value)
        local n = type(value) == "string" and value:match("^CBFA_(%d%d%d)$") or value
        n = math.tointeger(tonumber(n))
        if not n or n < 0 or n >= CONTROLS then return nil, "CBFA 编号必须为 0..209" end
        return n
    end,
    label = control_name,
}

local function motion_component(tr) return q(q(tr, "get_GameObject"), "getComponent(System.Type)", T_MOTION) end

-- The index of a control in the Motion's joint list, nil when the Motion does not have it.
local hashes = {}
local function control_index(motion, n)
    local hash = hashes[n] or NameHash.hash(control_name(n))
    hashes[n] = hash
    local i, count = q(motion, "getJointIndexByNameHash(System.UInt32)", hash), q(motion, "get_JointCount")
    if type(i) == "number" and type(count) == "number" and i >= 0 and i < count
        and q(motion, "getJointNameHashByIndex(System.Int32)", i) == hash then return i end
    return nil
end
local function control_value(motion, index)
    local p = index and q(motion, "getCalculatedLocalPosition(System.Int32)", index)
    return p and B.finite(p.z) and p.z or nil
end

function A.eye_joints(face) return { L = joint(face, "L_eye"), R = joint(face, "R_eye") } end

-- A turn about +y looks toward +x, her own left. That is +yaw for the avatar and MMD profiles and for the
-- face capture (MocapSignals); quat_to_yaw_pitch calls it negative.
function A.eye_angles(eye)
    local r = q(eye, "get_LocalRotation()")
    if not r then return nil end
    local yaw, pitch = X.quat_to_yaw_pitch(r)
    return -yaw, pitch
end

-- fallback_group "half" in signals.json: a control that moves the face half as far as the main one
local HALF = Profile.FALLBACK_MIX .. "half"

local RECHECK = 1   -- seconds between looks at the Motion's joint list, which the game can build late or again

local function find_controls(h)
    local motion = h.motion or motion_component(h.face)
    local count, built = q(motion, "get_JointCount"), q(motion, "get_SkeletonConstructCount")
    if h.motion and count == h.count and built == h.built then return end
    h.motion, h.index = nil, {}
    if not control_index(motion, 0) then return end
    h.motion, h.count, h.built = motion, count, built
    for _, key in ipairs(h.keys) do h.index[key] = control_index(motion, key) end
end

function A.bind(face, keys)
    local h = { face = face, keys = keys, index = {}, due = 0 }
    find_controls(h)
    return h, h.motion and #keys or 0
end

function A.read(h, P, inv_full)
    P[HALF] = 0.5
    local now = os.clock()
    if now >= h.due then
        h.due = now + RECHECK
        find_controls(h)
        local source = h.motion and "game controls" or "automatic only"
        if h.source ~= source then
            h.source = source
            Trail.event("face of %s: %s", go_name(h.face), source)
        end
    end
    for _, key in ipairs(h.keys) do P[key] = (control_value(h.motion, h.index[key]) or 0) * inv_full end
    if h.motion or Pr.mode() ~= "fallback" then return end
    for name in pairs(Pr.SIGNALS) do
        local sig = Profile.signals.by_name[name]
        if sig and sig.key then P[sig.key] = Pr.out[name] or 0 end
    end
end

-- Face joints a diagnostic snapshot records. Sides are written once.
local FACE_JOINTS = { "C_jaw", "C_jaw_Top", "C_UpJaw", "C_UnderJaw", "C_out_lip_up", "C_out_lip_bottom", "C_tongue_00",
    "C_MidNose", "C_nose_Top" }
for _, name in ipairs({
    "eye", "eye_lid_up", "eye_lid_up_00", "eye_lid_up_01", "eye_lid_bottom", "eye_lid_bottom_00", "eye_lid_bottom_01",
    "Eyesack1", "Eyesack2", "eyebrow_Up_00", "eyebrow_Up_01", "eyebrow_Up_02", "eyebrow_end",
    "wing_of_the_nose", "Upper_lip_levator_00", "Cheek_00", "Cheek_01", "Cheek_02",
    "out_lip_corner", "out_lip_up_00", "out_lip_up_01", "out_lip_up_02",
    "out_lip_bottom_00", "out_lip_bottom_01", "out_lip_bottom_02",
}) do
    FACE_JOINTS[#FACE_JOINTS + 1] = "L_" .. name
    FACE_JOINTS[#FACE_JOINTS + 1] = "R_" .. name
end

-- Every fighter has its own head, so a snapshot carries each joint's rest pose.
local function rest_poses(face)
    local out = {}
    for _, name in ipairs(FACE_JOINTS) do
        local joint = q(face, "getJointByName(System.String)", name)
        local p, r = q(joint, "get_BaseLocalPosition()"), q(joint, "get_BaseLocalRotation()")
        if p and r and B.finite(p.x) and B.finite(p.y) and B.finite(p.z)
            and B.finite(r.x) and B.finite(r.y) and B.finite(r.z) and B.finite(r.w) then
            out[name] = { p.x, p.y, p.z, r.x, r.y, r.z, r.w }
        end
    end
    return out
end

-- "bank/id" of every motion layer of the head
local function motion_of(face)
    local motion, out = motion_component(face), {}
    for i = 0, 3 do
        local layer = q(motion, "getLayer(System.UInt32)", i) or q(motion, "getLayer", i)
        if layer then
            out[#out + 1] = tostring(q(layer, "get_MotionBankID")) .. "/" .. tostring(q(layer, "get_MotionID"))
        end
    end
    return #out > 0 and table.concat(out, ",") or nil
end

function A.native_snapshot(context)
    local root = A.primary_root()
    local face = context and context.face or face_of(root)
    if not face then return nil, "找不到面部骨架" end
    local result = { outputs = {}, measurements = {}, taps = {}, motion = motion_of(face),
        fighter = A.actor_of(face), driver = A.primary_source,
        calibration = { joints = {}, rules = {}, rest = rest_poses(face) } }
    result.joints, result.status = B.snapshot_joints(face, result.calibration, FACE_JOINTS)
    local motion = motion_component(face)
    if not control_index(motion, 0) then result.status.controls = "unavailable" end
    for n = 0, CONTROLS - 1 do
        local v = control_value(motion, control_index(motion, n))
        if v and math.abs(v) > 1e-6 then result.outputs[control_name(n)] = v * 100 end
    end
    result.source = go_name(face) .. "@" .. tostring(address(face) or "-")
    return result
end

function A.init()
    for _, spec in ipairs({
        { "via.Transform", "getJointByName(System.String)" },
        { "via.Joint", "get_LocalRotation()" },
        { "via.render.Mesh", "getMesh()", "get_BlendShapeChannelNum()", "set_BlendShapeChannelWeightCount(System.UInt64)",
            "get_ChannelNameHash()", "get_ChannelWeightList()", "get_MeshReady()" },
    }) do
        local t = sdk.find_type_definition(spec[1])
        if not t then return false, L.f("找不到类型 %s", spec[1]) end
        for i = 2, #spec do
            if not t:get_method(spec[i]) then return false, L.f("找不到方法 %s.%s", spec[1], spec[i]) end
        end
    end
    T_MOTION = sdk.typeof("via.motion.Motion")
    T_MESH = sdk.typeof("via.render.Mesh")
    return true
end

return A
