-- ShapeKeySystem: MH Wilds adapter. Interface: docs/plans/multi-game-adapter.md.
--
-- Constraints:
-- - Nothing here calls sdk at load: type and method lookups happen in `A.init`, which only runs
--   for the adapter that was picked.
-- - Cutscene hooks are pre-hooks, so `events.release` drops every reference before the game acts.
-- - Title GUIs hook onOpen only: GUI010100 onClose runs many times per frame and froze the title
--   screen when each call dropped references.

local Cond  = require("ShapeKeySystem_Games.Wilds.Conditions")
local Input = require("ShapeKeySystem_Games.Wilds.Input")
local Probe = require("ShapeKeySystem_Games.Wilds.Probe")

local Playback = require("ShapeKeySystem_Games.Wilds.Playback")
local FaceMirror = require("ShapeKeySystem_Games.FaceMirror")
local Recorder = require("ShapeKeySystem_Games.Wilds.Recorder")
local B = require("ShapeKeySystem_Core.BoneSignals")
local BoneReads = require("ShapeKeySystem_Core.BoneReads")
local FaceHold = require("ShapeKeySystem_Core.FaceHold")
local L = require("ShapeKeySystem_Core.I18n")
local Perf = require("ShapeKeySystem_Core.Perf")
local MotionScan = require("ShapeKeySystem_Core.MotionScan")

local A = {
    id = "mhwilds",
    name = "Monster Hunter Wilds",
    -- ShapeKeySystem_Native.dll writes each mesh's queued weights in one call
    native_write = true,
    instance_auto_profile = true, skip_empty_actors = true,
    -- 游戏中定期扫描先比对猎人的部件签名，未变时跳过；菜单、预览和过场照常完整扫描
    inspect_before_scan = true, inspect_gameplay_only = true,
    conditions = Cond,
    input = Input,
    playback = Playback,
    -- the GUI is a one-texture library GUI nothing else in the scene uses; Hip sits on COG
    face_mirror = FaceMirror.new({
        rtex = "GUI/ui_texture/tex_render/rtt_facemirror_00.rtex",
        gui_asset = "GUI/ui000000/ui000200/lib000204.gui", gui_elem = "tex_saleMark", gui_folder = "GUIHud",
        main_camera = "Main Camera",
        binds = { { id = "Head", name = "头部（Head）" }, { id = "Neck_0", name = "脖子（Neck_0）" }, { id = "Spine_2", name = "胸部（Spine_2）" },
                  { id = "COG", name = "重心（COG）" } },
        rigs = {
            Head = { dist = 0.6, aim = { x = 0, y = 0.07, z = 0.08 }, rot = { x = -6, y = 0, z = 0 } },
            Neck_0 = { dist = 0.6, aim = { x = 0, y = 0.12, z = 0.08 }, rot = { x = -6, y = 0, z = 0 } },
            Spine_2 = { dist = 0.6, aim = { x = 0, y = 0.2, z = 0.1 }, rot = { x = -6, y = 0, z = 0 } },
            COG = { dist = 0.6, aim = { x = 0, y = 0.45, z = 0.1 }, rot = { x = -6, y = 0, z = 0 } },
        },
        parts = { { id = "helm", name = "头盔" }, { id = "body", name = "躯干" }, { id = "arm", name = "腕部" },
                  { id = "waist", name = "腰部" }, { id = "legs", name = "腿部" }, { id = "acc", name = "挂件" },
                  { id = "weapon", name = "武器", hide = true } },
        -- the face with its hair is the head; armour parts by the last digit of their id (slot 6 goes
        -- with the body); accessories, weapons, the carving knife and the slinger
        part = function(top)
            if top:find("Player_Face", 1, true) == 1 then return "head" end
            local slot = top:match("^ch0[23]_%d+_%d%d%d(%d)$")
            if slot then
                return ({ ["1"] = "arm", ["2"] = "body", ["3"] = "helm", ["4"] = "legs", ["5"] = "waist" })[slot] or "body"
            end
            if top:find("Acc", 1, true) == 1 then return "acc" end
            if top:find("Wp", 1, true) == 1 or top:find("HunterKnife", 1, true) == 1 or top == "SlingerRope" then
                return "weapon"
            end
            return "other"
        end,
        isolate = false, clip = { 0.2, 0.3 },
    }),
    -- in-game recordings are saved straight into the face animation test format
    native_snapshot = Recorder.snapshot,
    native_sample = Recorder.sample,
    native_export = Recorder.export,
}

local M_JBN, M_MESH_TYPE, M_DEMO_BUSY, M_DEMO_LOAD, M_CURRENT_STAGE
local actor_scene_kind
-- 过场中按组件地址记住哪些 Motion 不是 NPC 的脸；片段事件和离开过场时清空
local cutscene_motions = MotionScan.new()
Perf.reporter(function() return MotionScan.report(cutscene_motions, "cutscene NPC search") end)

-- looked up on first use, so Scene lookups also work without A.init (toys/SKS_Mocap)
local function jbn(tr, name)
    M_JBN = M_JBN or sdk.find_type_definition("via.Transform"):get_method("getJointByName(System.String)")
    return M_JBN:call(tr, name)
end

local function call(m, obj)
    if not m then return nil end
    local ok, v = pcall(m.call, m, obj)
    if ok then return v end
    return nil
end

local function go_name(transform)
    local ok, n = pcall(function() return transform:call("get_GameObject"):call("get_Name") end)
    return ok and n or "?"
end

-- ---------------------------------------------------------------- characters and parts
function A.primary_root()
    local ok, tr = pcall(function()
        return sdk.get_managed_singleton("app.PlayerManager"):call("getMasterPlayer"):call("get_Object"):call("get_Transform")
    end)
    return ok and tr or nil
end

function A.primary_ready()
    local ok = false
    pcall(function()
        ok = sdk.get_managed_singleton("app.PlayerManager"):call("getMasterPlayer")
            :get_field("<Character>k__BackingField"):call("get_IsSetUp") == true
    end)
    return ok
end

local NPCS = {
    { id = 1, name = "NPC101_00_003", actor = "nata" },
    { id = 2, name = "NPC101_00_004", actor = "nata" },
    { id = 8, name = "NPC102_00_001", actor = "alma" },
    { id = 13, name = "NPC102_00_906", actor = "alma" },
    { id = 10, name = "NPC102_00_010", actor = "gemma" },
    { id = 0, name = "NPC101_00_002", actor = "erik" },
}
local NPC_BY_ROOT, NPC_ACTOR = {}, {}
local npc_roots = setmetatable({}, { __mode = "k" })
for _, npc in ipairs(NPCS) do
    NPC_BY_ROOT[npc.name] = npc.actor
    NPC_ACTOR[npc.actor] = true
end
local NPC_MESH = {
    ch00_507_0000 = "nata", ch00_507_0001 = "nata",
    ch00_500_0000 = "alma", ch00_500_0004 = "alma",
    ch00_505_0000 = "gemma",
    ch00_510_0000 = "erik", ch00_510_0004 = "erik",
}
local NPC_FACE_GROUP = {}
for part in pairs(NPC_MESH) do NPC_FACE_GROUP[part:match("^ch00_(%d%d%d)_")] = true end
local ACTOR_NAMES = { hunter = "猎人", nata = "纳塔", alma = "阿尔玛", gemma = "杰玛", erik = "艾瑞克" }
A.actor_ids = { "hunter", "nata", "alma", "gemma", "erik" }
A.legacy_actor_id = "hunter"

function A.actor_name(id)
    local name = ACTOR_NAMES[id]
    return name and L.tr(name)
end

local function npc_face_name(name)
    return NPC_FACE_GROUP[name:match("^ch00_(%d%d%d)_%d%d%d%d$")] == true
end

local function mesh_of(node)
    M_MESH_TYPE = M_MESH_TYPE or sdk.typeof("via.render.Mesh")
    return node:call("get_GameObject"):call("getComponent(System.Type)", M_MESH_TYPE)
end

local function mesh_path(mesh)
    local resource = mesh and mesh:call("getMesh")
    return resource and resource:call("get_ResourcePath")
end

local function mesh_part(mesh)
    local path = mesh_path(mesh)
    return path and path:lower():match("([%w_]+)%.mesh")
end

-- 普通场景按 NPC 根节点认人。过场的对象名会变，以实际脸部资源路径兜底。
local function npc_actor(face)
    local parent = face:call("get_Parent")
    local actor = parent and NPC_BY_ROOT[go_name(parent)]
    if actor then return actor end
    if actor_scene_kind == "playing" or npc_face_name(go_name(face)) then
        return NPC_MESH[mesh_part(mesh_of(face))]
    end
end

-- 已由 NPC 角色发现选中的脸可以只作定位节点。即使 Mod 去掉信号骨，服装仍能做捏脸。
function A.is_face(tr, actor_face)
    if jbn(tr, "fcParam_001") then return true end
    return actor_face and npc_actor(tr) ~= nil
end

function A.actor_of(face) return npc_actor(face) or "hunter" end

-- ShapeKeySystem_Native.dll 一次调用列出带 fcParam_001 的 Motion 变换；没有 DLL 时为 nil
function A.scene_face_candidates()
    local native = rawget(_G, "sks_native")
    if type(native) ~= "table" or type(native.motion_joints) ~= "function" then return nil end
    -- 名字字符串由 Lua 创建并在调用期间持有，插件不增减托管对象的引用
    local name = sdk.create_managed_string("fcParam_001")
    local ok, list = pcall(function() return native.motion_joints(name:get_address()) end)
    if not ok or type(list) ~= "table" then return nil end
    local faces = {}
    for _, address in ipairs(list) do
        local tr = sdk.to_managed_object(address)
        if tr then faces[#faces + 1] = tr end
    end
    return faces
end

-- 身体、服装和头发可能与猎人或另一个 NPC 共用资源。部件 ID 保留所属角色。
local function npc_model(part)
    local actor, slot = part:match("^([a-z]+)_(.+)$")
    if NPC_ACTOR[actor] then return actor, slot end
    actor = NPC_MESH[part] or (NPC_ACTOR[part] and part)
    if actor then return actor, "face" end
end

function A.actor_of_part(part)
    if type(part) ~= "string" then return nil end
    local base = part:lower():match("([%w_]+)%.mesh") or part
    return npc_model(base) or ((base == "hunter" or A.is_part(base)) and "hunter" or nil)
end

function A.faces(root)
    local faces, child = {}, root:call("get_Child")
    while child do
        if A.face_rank(child) > 0 then faces[#faces + 1] = child end
        child = child:call("get_Next")
    end
    return faces
end

function A.face_root(face)
    local root = face:call("get_Parent")
    local actor = root and npc_actor(face)
    if actor then npc_roots[root] = { actor = actor, face = face:get_address() } end
    return root
end

-- 猎人面板保留原有全场景搜索，已识别的 NPC 由独立实例接管。
function A.primary_scene_face(face) return not npc_actor(face) end

-- 只在刷新角色列表时从游戏取引用。场景扫描和生命周期释放由 Core 管理。
function A.additional_faces(cutscene_drive)
    local faces = {}
    if actor_scene_kind == "playing" and cutscene_drive then
        local scene = sdk.call_native_func(sdk.get_native_singleton("via.SceneManager"),
            sdk.find_type_definition("via.SceneManager"), "get_CurrentScene")
        local started = Perf.clock()
        local candidates = A.scene_face_candidates()
        local searched = Perf.clock()
        if candidates then
            MotionScan.each_list(cutscene_motions, candidates, function(face)
                if npc_actor(face) then faces[#faces + 1] = face; return true end
            end)
        else
            local motion = scene:call("findComponents(System.Type)", sdk.typeof("via.motion.Motion"))
            searched = Perf.clock()
            MotionScan.each(cutscene_motions, motion, function(comp)
                local face = comp:call("get_GameObject"):call("get_Transform")
                if face and A.is_face(face) and npc_actor(face) then faces[#faces + 1] = face; return true end
            end)
        end
        Perf.record("actor_find", searched - started)
        Perf.record("actor_check", Perf.clock() - searched)
    else
        if cutscene_motions.count > 0 then MotionScan.reset(cutscene_motions); cutscene_motions.count = 0 end
    end
    if actor_scene_kind == "stable" then
        local mgr = sdk.get_managed_singleton("app.NpcManager")
        for _, npc in ipairs(NPCS) do
            local info = mgr and mgr:call("findNpcInfo_NpcId(System.Int32)", npc.id)
            local obj = info and info:call("get_CharacterValid") and info:call("get_Object")
            local root = obj and obj:call("get_Transform")
            local child = root and root:call("get_Child")
            while child do
                if (npc_face_name(go_name(child)) or A.face_rank(child) > 0) and A.is_face(child, true) then
                    faces[#faces + 1] = child
                    break
                end
                child = child:call("get_Next")
            end
        end
    end
    return faces
end

function A.instances_ready(cutscene_drive)
    return actor_scene_kind == "stable" or (actor_scene_kind == "playing" and cutscene_drive == true)
end

local function visit_parts(node, visit)
    visit(node)
    local child = node:call("get_Child")
    while child do
        visit_parts(child, visit)
        child = child:call("get_Next")
    end
end

-- 脸仍是表情信号源。写入目标包括角色树里的网格，由 Scene 筛掉没有形态键的部件。
function A.parts(root)
    if not npc_roots[root] then return end
    local parts = {}
    visit_parts(root, function(node) parts[#parts + 1] = node end)
    return parts
end

function A.part_id(part, root, face, mesh)
    local name = go_name(part)
    local owner = npc_roots[root]
    if not owner then return name end
    local actor, resource = owner.actor, mesh_part(mesh)
    if part == face then return NPC_MESH[resource] == actor and resource or actor end
    return actor .. "_" .. (resource or name)
end

-- a cutscene actor carries several transforms with fcParam joints; the Player_Face* child wins
function A.face_rank(tr) return go_name(tr):find("Player_Face", 1, true) == 1 and 1 or 0 end

-- NPC faces carry fcParam too: only hunter armour (ch02 / ch03) is driven
function A.is_part(name) return (name:find("ch02", 1, true) or name:find("ch03", 1, true)) ~= nil end

-- Only faces and armour parts count: the game hangs props and effects on the hunter during
-- emotes, and a signature that changed with them dropped and re-armed the rigs every few frames.
-- 子节点地址与上次相同时沿用上次的名字签名，省去逐个读取名字；每 6 次仍完整比对一次，
-- 以防释放后的地址被新对象复用。缓存只存地址和字符串，不持有引擎对象。
local sig_cache = {}
local SIG_FULL_EVERY = 6
function A.signature(root)
    local owner = npc_roots[root]
    local ok, root_addr, key = pcall(function()
        local addrs = {}
        if owner then
            addrs[1] = owner.face
            visit_parts(root, function(node) addrs[#addrs + 1] = node:get_address() end)
        else
            local child = root:call("get_Child")
            while child do
                addrs[#addrs + 1] = child:get_address()
                child = child:call("get_Next")
            end
        end
        return root:get_address(), table.concat(addrs, ",")
    end)
    if not ok then root_addr, key = nil, nil end
    local e = root_addr and sig_cache[root_addr]
    if e and e.key == key and e.reuse < SIG_FULL_EVERY then
        e.reuse = e.reuse + 1
        return e.sig
    end
    local parts = {}
    if owner then
        -- 保留信号骨所在的脸和实际可驱动的网格。无形态键的特效挂点不会重建实例。
        visit_parts(root, function(node)
            local addr = node:get_address()
            if addr == owner.face then parts[#parts + 1] = "face@" .. tostring(addr) end
            local mesh = mesh_of(node)
            local count = mesh and mesh:call("get_BlendShapeChannelNum")
            if count and count > 0 then
                -- getMesh 每次都可能新建资源包装对象。比较资源路径，不比较包装对象的地址。
                parts[#parts + 1] = table.concat({ addr, mesh:get_address(), count, mesh_path(mesh) or "" }, ":")
            end
        end)
    else
        local child = root:call("get_Child")
        while child do
            local name = go_name(child)
            if npc_face_name(name) then
                parts[#parts + 1] = name .. "@" .. tostring(child:get_address())
            elseif name:find("Player_Face", 1, true) == 1 then
                parts[#parts + 1] = name
            elseif A.is_part(name) then
                -- 网格还没有形态键时标记 #0：部件出现后通道才载入时签名也会变，定期扫描才能跳过未变的猎人
                local mesh = mesh_of(child)
                local count = mesh and mesh:call("get_BlendShapeChannelNum")
                parts[#parts + 1] = count == 0 and (name .. "#0") or name
            end
            child = child:call("get_Next")
        end
    end
    local sig = table.concat(parts, "|")
    if not e and next(sig_cache) ~= nil then
        local n = 0
        for _ in pairs(sig_cache) do n = n + 1 end
        if n >= 16 then sig_cache = {} end
    end
    if root_addr then sig_cache[root_addr] = { key = key, sig = sig, reuse = 0 } end
    return sig
end

function A.eye_joints(face)
    return { L = jbn(face, "L_EyeJ_LOD02"), R = jbn(face, "R_EyeJ_LOD02") }
end

-- Bones held by the "hold face bones" option: every joint under HeadAll_SCL except the eyeballs
-- (gaze is read from them), the charamake scale joints and the helmet attach points.
local HOLD_SKIP = { HeadAll_SCL = true, Ear_SCL = true, Head_SCL = true, L_EyeJ_LOD02 = true, R_EyeJ_LOD02 = true }

local function under_head(j)
    local p = j:call("get_Parent")
    for _ = 1, 16 do
        if not p then return false end
        if p:call("get_Name") == "HeadAll_SCL" then return true end
        p = p:call("get_Parent")
    end
    return false
end

function A.expression_joints(face)
    local arr = face:call("get_Joints")
    local out = {}
    for _, j in ipairs(arr and arr:get_elements() or {}) do
        local name = j:call("get_Name")
        if name and not HOLD_SKIP[name] and name:find("HelmJoint_", 1, true) ~= 1 and under_head(j) then
            out[#out + 1] = { joint = j, name = name }
        end
    end
    return out
end

-- 必须取到全部面部动画层；初始化中的空层或缺层不能作为可采集中性脸的依据。
function A.face_layers(face)
    local motion = face:call("get_GameObject"):call("getComponent(System.Type)", sdk.typeof("via.motion.Motion"))
    if not motion then return nil end
    local count = motion:call("getLayerCount")
    if not count or count <= 0 then return nil end
    local out = {}
    for i = 0, count - 1 do
        local layer = motion:call("getLayer(System.UInt32)", i)
        if not layer then return nil end
        out[#out + 1] = layer
    end
    return out
end

-- ---------------------------------------------------------------- signals
-- Raw channels are fcParam numbers 0..200; a channel's value is the z of its fcParam_NNN joint's
-- local position, normalised by the dictionary's `full`. `bone.<name>` names a bone signal
-- (BoneReads), keyed above the fcParam range.
local bone_sigs

A.raw = {
    term = "fcParam",
    slider = { min = 0, max = 200, fmt = "%03d" },
    parse = function(v)
        local key, why = BoneReads.parse(bone_sigs, v)
        if key or why then return key, why end
        local n = tonumber(v)
        if not n or n ~= n or n == math.huge or n == -math.huge then return nil, "p 必须是有限数值" end
        if n < 0 or n > 200 then return nil, "fcParam out of range: " .. tostring(v) end
        return math.floor(n)
    end,
    label = function(n)
        return BoneReads.label(bone_sigs, n) or string.format("fcParam_%03d", n)
    end,
}

local M_LPOS, M_LROT

-- Bone fallback: gestures and shouts can leave every fcParam at 0 while the face joints still move.
-- builtin/mhwilds/face.json projects a few face joints onto ARKit keys, and each rule's `raw` names
-- the fcParam channel it backs up. read keeps the larger of the two in P, so profiles, the
-- procedural layer and the signal display all see one merged channel. Without A.init (toys) or with
-- an invalid file there is no fallback.
local bones

local function load_bones()
    local ok, data = pcall(json.load_file, "ShapeKeySystem/builtin/mhwilds/face.json")
    if not ok or type(data) ~= "table" then return nil, "荒野面部骨骼标定文件无法读取" end
    local sigs, sig_why = BoneReads.load(data.signals, L.tr("荒野"))
    bone_sigs = sigs
    if not sigs then return nil, sig_why end
    local valid, why = B.validate(data, { label = L.tr("荒野") })
    if not valid then return nil, why end
    local names = {}
    for id, spec in pairs(data.joints) do names[#names + 1] = spec.bone or id end
    FaceHold.watch(names)
    local raw_of = {}
    for _, rule in ipairs(data.rules) do
        local n = A.raw.parse(rule.raw)
        if not n or (raw_of[rule.key] and raw_of[rule.key] ~= n) then return nil, "荒野骨骼标定的 raw 通道无效" end
        raw_of[rule.key] = n
    end
    return { calibration = data, raw_of = raw_of }
end

-- Only rules whose fcParam channel is bound and whose joint exists on this face; nil when none.
local function bind_bones(face, keys)
    if not bones then return nil end
    local wanted, joints, rules, raw_of = {}, {}, {}, {}
    for _, n in ipairs(keys) do wanted[n] = true end
    for _, rule in ipairs(bones.calibration.rules) do
        local n = bones.raw_of[rule.key]
        if wanted[n] then
            local spec = bones.calibration.joints[rule.joint]
            if joints[rule.joint] == nil then joints[rule.joint] = jbn(face, spec.bone or rule.joint) or false end
            if joints[rule.joint] then rules[#rules + 1] = rule; raw_of[rule.key] = n end
        end
    end
    if #rules == 0 then return nil end
    local specs = bones.calibration.joints
    local addr = face:get_address()
    -- 有原生插件时 prefetch 一次读完这些骨骼（pos 读局部位置，rot 读局部旋转），sample 取其结果
    local handle
    local order, addrs, modes = {}, {}, {}
    local okn = pcall(function()
        for name, j in pairs(joints) do
            if j then
                order[#order + 1] = name
                addrs[#addrs + 1] = j:get_address()
                modes[#modes + 1] = specs[name].kind == "pos" and 1 or 2
            end
        end
    end)
    local index = {}
    for i, name in ipairs(order) do index[name] = i end
    local V3, V4 = {}, {}
    for name in pairs(index) do V3[name], V4[name] = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0, w = 1 } end
    handle = {
        calibration = { joints = specs, rules = rules },
        raw_of = raw_of,
        prefetch = function()
            handle.flat = nil
            local native = rawget(_G, "sks_native")
            if not okn or #addrs == 0 or type(native) ~= "table" or type(native.joint_read) ~= "function"
                or FaceHold.active() then return end
            local ok, flat = pcall(native.joint_read, addrs, modes, handle.buf)
            if ok and type(flat) == "table" then handle.buf, handle.flat = flat, flat end
        end,
        -- one engine call per joint: position for pos joints, rotation for rot joints. While
        -- FaceHold holds the face the joints read neutral; its copy of the animated pose is used.
        sample = function(name)
            local spec = specs[name]
            local f, i = handle.flat, index[name]
            if f and i then
                local b = (i - 1) * 14
                if spec.kind == "pos" then
                    local x, y, z = f[b + 1], f[b + 2], f[b + 3]
                    if not (x and y and z) then return nil end
                    local v = V3[name]; v.x, v.y, v.z = x, y, z
                    return v
                end
                local x, y, z, w = f[b + 4], f[b + 5], f[b + 6], f[b + 7]
                if not (x and y and z and w) then return nil end
                local q = V4[name]; q.x, q.y, q.z, q.w = x, y, z, w
                return nil, q
            end
            local hp, hr = FaceHold.pose(addr, spec.bone or name)
            if hp then
                if spec.kind == "pos" then return hp end
                return nil, hr
            end
            local j = joints[name]
            if spec.kind == "pos" then return M_LPOS:call(j) end
            return nil, M_LROT:call(j)
        end,
    }
    return handle
end

-- Returns { n1, joint1, n2, joint2, ... } and the number of joints found; missing joints are skipped.
-- `bones` and `signals` ride on the same handle (hash fields, so #handle still counts fcParam pairs).
function A.bind(face, keys)
    M_LPOS = M_LPOS or sdk.find_type_definition("via.Joint"):get_method("get_LocalPosition")
    M_LROT = M_LROT or sdk.find_type_definition("via.Joint"):get_method("get_LocalRotation")
    local out, missing = {}, {}
    for _, n in ipairs(keys) do
        local j = n <= 200 and jbn(face, string.format("fcParam_%03d", n))
        if j then out[#out + 1] = n; out[#out + 1] = j
        else missing[n] = true end
    end
    -- the fcParam joints' addresses, for one ShapeKeySystem_Native.dll call per read
    local addresses = {}
    for k = 2, #out, 2 do
        local ok, address = pcall(function() return out[k]:get_address() end)
        if not (ok and address) then addresses = nil; break end
        addresses[#addresses + 1] = address
    end
    out.addresses = addresses
    out.bones = bind_bones(face, keys)
    out.signals = BoneReads.bind(face, keys, bone_sigs, jbn)
    for _, signal in ipairs(out.signals and out.signals.list or {}) do missing[signal.key] = nil end
    out.missing = next(missing) and missing or nil
    return out, #out // 2 + (out.signals and #out.signals.list or 0)
end

function A.read(handle, P, inv_full)
    -- Core 会复用采样表。缺失的骨骼不能沿用上一个角色的权重。
    if handle.missing then for key in pairs(handle.missing) do P[key] = nil end end
    local native = rawget(_G, "sks_native")
    local flat = handle.addresses and #handle.addresses > 0 and type(native) == "table"
        and type(native.joint_positions) == "function" and select(2, pcall(native.joint_positions, handle.addresses))
    if type(flat) == "table" then
        for k = 1, #handle, 2 do
            local z = flat[(k + 1) // 2 * 3]
            P[handle[k]] = type(z) == "number" and z * inv_full or 0
        end
    else
        for k = 1, #handle, 2 do
            local p = M_LPOS:call(handle[k + 1])
            P[handle[k]] = p and p.z * inv_full or 0
        end
    end
    if handle.signals then BoneReads.read(handle.signals, P) end
    local b = handle.bones
    if not b then return end
    -- bone values are already 0..1, the same scale as P (fcParam z normalised by full)
    if b.prefetch then b.prefetch() end
    -- 结果只在本函数里用，缓冲区随骨骼句柄复用
    b.buffers = b.buffers or { {}, {}, {} }
    local values = B.evaluate(b.calibration, b.sample, nil, nil, b.buffers)
    for key, v in pairs(values) do
        local n = b.raw_of[key]
        if v > (P[n] or 0) then P[n] = v end
    end
end

A.model_names = "armor_names.json"   -- in builtin/mhwilds/
-- the last digit of a part id (Arm, Body, Helmet, Leg, Waist)
A.slot_names = { ["1"] = "腕部", ["2"] = "躯干", ["3"] = "头部", ["4"] = "腿部", ["5"] = "腰部", face = "头部" }

-- ch03_012_0014 -> "ch03_012_001", "4"; the representative is the slot-2 part of the model
function A.model_of(part)
    if type(part) ~= "string" then return nil end
    local actor, slot = npc_model(part)
    if actor then return actor, slot end
    local model, slot = part:match("^(ch%d+_%d+_%d+)(%d)$")
    return model, slot
end

function A.representative_of(part)
    local model = A.model_of(part)
    if NPC_ACTOR[model] then return model end
    return model and (model .. "2") or nil
end

A.probe = Probe.run

-- ---------------------------------------------------------------- lifecycle
-- 跨地图传送可以沿用玩家和装备实例。读取不到有效地图编号时返回 nil。
local function current_stage()
    local manager = sdk.get_managed_singleton("app.MasterFieldManager")
    local stage = manager and call(M_CURRENT_STAGE, manager)
    if stage and type(stage) ~= "number" then
        local ok, value = pcall(stage.get_field, stage, "value__")
        stage = ok and value
    end
    return type(stage) == "number" and stage >= 0 and stage or nil
end

-- 玩家未装配时每十帧检查一次；游戏稳定时每五帧返回一次地图编号供 Core 识别跨图。
local setup = false
function A.gate(frame)
    local dm = sdk.get_managed_singleton("app.DemoMediator")   -- persistent manager, safe to poll
    local busy = dm and call(M_DEMO_BUSY, dm) or false
    local load = dm and call(M_DEMO_LOAD, dm) or false
    dm = nil
    if busy or load then
        setup = false
        actor_scene_kind = load and "load" or "playing"
        if load then return false, "cutscene loading", "load" end
        return false, "cutscene playing", "playing"
    end
    if setup or frame % 10 == 0 then setup = A.primary_ready() end
    actor_scene_kind = setup and "stable" or "setup"
    if not setup then return false, "player not set up", "setup" end
    return true, nil, nil, frame % 5 == 0 and current_stage() or nil
end

local function hook_post(type_name, method, fn)
    pcall(function()
        local t = sdk.find_type_definition(type_name)
        local m = t and t:get_method(method)
        if m then sdk.hook(m, nil, function(r) pcall(fn); return r end) end
    end)
end

local function hook_cutscene(T_DEMO, events)
    if not T_DEMO then return end
    for _, name in ipairs({ "requestSkip", "execSkip", "requestStop(ace.DemoMediatorBase.cParamBase)",
                            "requestForceStop", "unload(ace.DemoMediatorBase.cParamBase)" }) do
        pcall(function()
            local m = T_DEMO:get_method(name)
            if m then
                sdk.hook(m, function()
                    MotionScan.reset(cutscene_motions)
                    pcall(events.release, name:match("^[%w_]+"))
                end, nil)
            end
        end)
    end
    pcall(function()
        local m = T_DEMO:get_method("onPlayStartTimeline(System.Int32)")
        if m then
            sdk.hook(m, function(args)
                local idx
                pcall(function() idx = sdk.to_int64(args[3]) & 0xFFFFFFFF end)
                MotionScan.reset(cutscene_motions)
                pcall(events.segment, idx)
            end, nil)
        end
    end)
end

-- types without which nothing works (the primary character); the rest degrade on their own
local REQUIRED = { "app.PlayerManager" }

function A.init(events)
    for _, t in ipairs(REQUIRED) do
        if not sdk.find_type_definition(t) then return false, L.f("找不到类型 %s（游戏更新后改名了？）", t) end
    end
    local T_DEMO = sdk.find_type_definition("app.DemoMediator")
    M_DEMO_BUSY = T_DEMO and T_DEMO:get_method("get_IsBusy")
    M_DEMO_LOAD = T_DEMO and T_DEMO:get_method("get_IsBusyLoad")
    local field_manager = sdk.find_type_definition("app.MasterFieldManager")
    M_CURRENT_STAGE = field_manager and field_manager:get_method("get_CurrentStage")

    -- a missing or invalid calibration only disables the bone fallback
    bones, A.bones_error = load_bones()

    hook_cutscene(T_DEMO, events)
    -- any hunter rebuilt its equipment: the meshes may be new even when the part names are not
    hook_post("app.HunterCharacter", "onEquipBuildEnd", events.rebuilt)
    for _, e in ipairs({ { "app.GUI010100", "onOpen" }, { "app.GUI010101", "onOpen" },
                         { "app.GUI010102", "onOpen" }, { "app.GUI010102", "onClose" } }) do
        local name, open = e[1]:sub(5), e[2] == "onOpen"
        hook_post(e[1], e[2], function() events.menu(name, open) end)
    end
    -- the guild card preview hunter spawns some time after onOpen
    hook_post("app.GUI040200", "onOpen", function() events.preview(true) end)
    hook_post("app.GUI040200", "onClose", function() events.preview(false) end)
    return true
end

return A
