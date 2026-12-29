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
--   remembered by name, a layout holds addresses.
-- - What runs every frame stays small: reading every part of a fighter takes over 200 engine calls.
local B = require("ShapeKeySystem_Core.BoneSignals")
local L = require("ShapeKeySystem_Core.I18n")
local Profile = require("ShapeKeySystem_Core.Profile")
local Pr = require("ShapeKeySystem_Core.Procedural")
local X = require("ShapeKeySystem_Core.Expression")
local NameHash = require("ShapeKeySystem_Core.NameHash")
local MotionScan = require("ShapeKeySystem_Core.MotionScan")
local Trail = require("ShapeKeySystem_Core.Trail")
local A = {
    id = "sf6",
    name = "Street Fighter 6",
    terms = { primary = "主角色", part = "部件" },
    hash_names = true, hash_item_only = true,
    strict_bounds = true, batch_weights = true,
    scene_search = false, inspect_before_scan = true, signature_has_channels = true,
    scoped_bindings = true, instance_auto_profile = true, skip_empty_actors = true,
}

local ROOT = "^(esf%d%d%d)v%d%d$"
local HEADS = { "^esf%d%d%dv%d%d_01$", "^esf_Head%d%d$" }
local BODY = "^esf%d%d%dv%d%d_00$"
local PART = "^esf%d%d%dv%d%d_"
local SEARCH_EVERY = 1   -- seconds between scene searches while no fighter is known

local RECHECK = 1        -- seconds between full looks at what a cheaper check covers in between

local T_MOTION, T_MESH
local M = {}   -- method objects of the calls that run every frame, set by A.init

local function q(obj, method, ...)
    if obj == nil then return nil end
    local ok, v = pcall(obj.call, obj, method, ...)
    if ok then return v end
    return nil
end

local function m(obj, method, ...)
    if obj == nil then return nil end
    local ok, v = pcall(method.call, method, obj, ...)
    if ok then return v end
    return nil
end

local function address(o)
    local ok, v = pcall(function() return o:get_address() end)
    return ok and v or nil
end

-- One engine callback asks for the same objects many times: between cache_begin and cache_end the first
-- answer is reused, by object address.
local cache = { on = false, hit = false, root = nil }
local KINDS = { "names", "meshes", "files", "channels", "parts", "faces" }
local function clear(on)
    cache.on, cache.hit, cache.root = on, false, nil
    for _, kind in ipairs(KINDS) do
        if not cache[kind] or next(cache[kind]) ~= nil then cache[kind] = {} end
    end
end
clear(false)
function A.cache_begin() clear(true) end
function A.cache_end() clear(false) end
local function remembered(kind, read)
    return function(o)
        local key = cache.on and o ~= nil and address(o)
        if not key then return read(o) end
        local known = cache[kind]
        if known[key] == nil then known[key] = read(o) or false end
        return known[key] or nil
    end
end

local go_name = remembered("names", function(tr)
    local name = m(m(tr, M.object), M.name)
    return type(name) == "string" and name or ""
end)

local mesh_of = remembered("meshes", function(tr) return m(m(tr, M.object), M.component, T_MESH) end)

-- Object names are the same for every costume; the mesh file name is not: esf005_001_01.
local mesh_name = remembered("files", function(mesh)
    local path = q(q(mesh, "getMesh"), "get_ResourcePath")
    return type(path) == "string" and path:lower():gsub("\\", "/"):match("([^/]+)%.mesh") or nil
end)

-- children of tr, at most n
local function children(tr, n)
    local out, c = {}, m(tr, M.child)
    while c and #out < n do
        out[#out + 1] = c
        c = m(c, M.next)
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

local channels_of = remembered("channels", function(mesh) return q(mesh, "get_BlendShapeChannelNum") end)

-- every part mesh below a fighter; parts can hang under one another
A.parts = remembered("parts", function(root)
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
end)

local function rank_of(name) return is_head(name) and 2 or name:match(BODY) and 1 or 0 end
function A.face_rank(tr) return rank_of(go_name(tr)) end
function A.is_face(tr) return tr ~= nil and A.face_rank(tr) > 0 end

local face_of = remembered("faces", function(root)
    if not root then return nil end
    local best, rank = nil, 0
    local function visit(tr, depth)
        for _, c in ipairs(children(tr, 128)) do
            local name = go_name(c)
            local r = rank_of(name)
            if r > rank and mesh_of(c) then best, rank = c, r end
            if rank < 2 and depth < 3 and name:sub(1, 3) == "esf" then visit(c, depth + 1) end
            if rank == 2 then return end
        end
    end
    visit(root, 1)
    return best
end)

function A.faces(root)
    local face = face_of(root)
    return face and { face } or {}
end
function A.face_root(face) return root_above(face) or q(face, "get_Parent") end

-- The battle's fighter of player i (0 or 1), and whether that player's object is there at all.
local manager
local function battle_root(i)
    local ok, player = pcall(function()
        manager = manager or sdk.find_type_definition("gBattle"):get_field("PBManager")
        return manager:get_data():get_field("Players")[i]
    end)
    local tr = ok and player and q(q(player, "get_GameObject"), "get_Transform")
    if not tr then return nil, false end
    return root_in(tr, 2), true
end

-- The main character of a battle, and whether player 1 is still missing while player 2 is there. A player
-- object that holds no fighter is not missing: then player 2 is the main character.
local function battle_main()
    local root, there = battle_root(0)
    if root then return root, false end
    local other = battle_root(1)
    if there then return other, false end
    return nil, other ~= nil
end

local function current_scene()
    local ok, scene = pcall(function()
        return sdk.call_native_func(sdk.get_native_singleton("via.SceneManager"),
            sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
    end)
    return ok and scene or nil
end

-- every fighter that owns an animated object (expensive: lists every Motion component; the ones that turned
-- out not to be a fighter's are skipped by address)
local motions = MotionScan.new()
require("ShapeKeySystem_Core.Perf").reporter(function() return MotionScan.report(motions, "fighter search") end)
local function scene_roots()
    local out, seen = {}, {}
    local list = q(current_scene(), "findComponents(System.Type)", T_MOTION)
    if not list then return out end
    MotionScan.each(motions, list, function(component)
        local tr = q(q(component, "get_GameObject"), "get_Transform")
        local root = tr and go_name(tr):sub(1, 3) == "esf" and root_above(tr) or nil
        local a = root and address(root)
        if a and not seen[a] then
            seen[a] = true
            out[#out + 1] = root
        end
        return a ~= nil
    end)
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

function A.primary_root()
    if cache.on and cache.hit then return cache.root end
    local root, missing = battle_main()
    A.primary_source = root and "battle" or nil
    if not root and not missing then
        root = menu_root()
        A.primary_source = root and "scene" or nil
    end
    if cache.on then cache.root, cache.hit = root, true end
    return root
end

-- Asked every frame: a fighter that had a face is looked at again after RECHECK seconds.
local ready = { root = nil, till = 0 }
function A.primary_ready()
    local root = A.primary_root()
    local at, now = root and address(root), os.clock()
    if not at then return false end
    if ready.root == at and now < ready.till then return true end
    ready.root = face_of(root) and at or nil
    ready.till = now + RECHECK
    return ready.root ~= nil
end

function A.gate()
    if not A.primary_ready() then return false, "no fighter" end
    return true
end

-- ---- characters (Core/Actors.lua): the person is the fighter, whatever the costume
function A.actor_of_part(p)
    return type(p) == "string" and p:lower():gsub("\\", "/"):match("([^/]*)$"):match("^(esf%d%d%d)[_v]") or nil
end
-- By the face's mesh file: before a match the game names the objects of every fighter esf001v00.
function A.actor_of(face)
    local root = root_above(face)
    return root and (A.actor_of_part(mesh_name(mesh_of(face))) or go_name(root):match(ROOT)) or nil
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
    -- in a battle the search would only find the two players again, and it is the slowest call here
    if A.primary_source == "battle" then add({ (battle_root(1)) }) else add(scene_roots()) end
    return out
end
function A.instances_ready() return A.primary_ready(), false end

-- ---- parts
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
            .. "#" .. tostring(channels_of(mesh))
    end
    return table.concat(out, "|")
end

-- What Core compares every frame instead of the signature (Scene.runtime_signature): the parts below the
-- fighter by address, the mesh components that have shape keys, and one part in full, each in its turn.
-- Objects that are no parts (effects, lights) come and go. No layout when a part hangs below another one.
function A.capture_layout(root, _, parts)
    local top, keyed = address(root), {}
    if not top then return nil end
    for _, part in ipairs(parts) do keyed[address(part.mesh) or 0] = true end
    local layout = { root = top, parts = {}, other = {}, turn = 0 }
    for _, tr in ipairs(A.parts(root)) do
        local at, mesh = address(tr), mesh_of(tr)
        local mesh_at = address(mesh)
        if not at or not mesh_at or address(q(tr, "get_Parent")) ~= top then return nil end
        layout.parts[#layout.parts + 1] = { at = at, mesh = mesh_at, keyed = keyed[mesh_at],
            name = mesh_name(mesh), channels = channels_of(mesh) }
        layout.other[at] = false
    end
    for _, tr in ipairs(children(root, 128)) do
        local at = address(tr)
        if at and layout.other[at] == nil then layout.other[at] = true end
    end
    return #layout.parts > 0 and layout or nil
end

function A.layout_valid(root, layout)
    if address(root) ~= layout.root then return false end
    layout.turn = layout.turn % #layout.parts + 1
    local i, c = 1, m(root, M.child)
    for _ = 1, 128 do
        if not c then break end
        local at, want = address(c), layout.parts[i]
        if want and at == want.at then
            if want.keyed or i == layout.turn then
                local mesh = mesh_of(c)
                if address(mesh) ~= want.mesh then return false end
                if i == layout.turn and (mesh_name(mesh) ~= want.name
                    or channels_of(mesh) ~= want.channels) then return false end
            end
            i = i + 1
        elseif not layout.other[at] then
            if layout.other[at] == false or A.is_part(go_name(c)) and mesh_of(c) then return false end
            layout.other[at] = true
        end
        c = m(c, M.next)
    end
    return i > #layout.parts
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
    local p = index and m(motion, M.position, index)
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

-- looked at every RECHECK seconds: the game can replace the head's Motion, and build its joint list late or again
local function find_controls(h)
    local motion = motion_component(h.face)
    local at, count, built = address(motion), q(motion, "get_JointCount"), q(motion, "get_SkeletonConstructCount")
    if h.motion and at == h.at and count == h.count and built == h.built then return end
    h.motion, h.index = nil, {}
    if not control_index(motion, 0) then return end
    h.motion, h.at, h.count, h.built = motion, at, count, built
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
    for key, spec in pairs({
        child = { "via.Transform", "get_Child" }, next = { "via.Transform", "get_Next" },
        object = { "via.Transform", "get_GameObject" }, name = { "via.GameObject", "get_Name" },
        component = { "via.GameObject", "getComponent(System.Type)" },
        position = { "via.motion.Motion", "getCalculatedLocalPosition(System.Int32)" },
    }) do
        local t = sdk.find_type_definition(spec[1])
        if not t then return false, L.f("找不到类型 %s", spec[1]) end
        M[key] = t:get_method(spec[2])
        if not M[key] then return false, L.f("找不到方法 %s.%s", spec[1], spec[2]) end
    end
    T_MOTION = sdk.typeof("via.motion.Motion")
    T_MESH = sdk.typeof("via.render.Mesh")
    return true
end

return A
