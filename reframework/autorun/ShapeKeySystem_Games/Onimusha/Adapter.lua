-- ShapeKeySystem: Onimusha character discovery and bsControl / face_joint expression signals.
-- Engine objects are resolved per call; none are kept across character rebuilds.
-- A head mod that reuses the body skeleton has no bsControl joints, only the translated
-- face_joint* bones; such a head is recognised by face_joint340 and read through the bone signals
-- of builtin/onimusha_wots/face.json (BoneReads), so only profiles naming those signals move it.
-- Cutscenes show a copy of the player (Pl000_00, face ch001_00_10_event); Core finds it by searching
-- the scene. The DemoMediator hooks are the Wilds ones (same names here) and are pre-hooks, so
-- `events.release` drops every reference before the game skips, stops or unloads. The equipment
-- menu's copy (Player_UI) has the same parts and is found the same way while the menu is open.
-- Part names stay Head / Body across outfit changes, so child_tag adds each part's mesh address
-- to Core's children signature. The demon form (OniHead / OniBody) is hidden until the player
-- turns; the drawn head is the face, and child_tag adds the draw state so the switch rescans.
-- Every part of the player belongs to one model, "musashi": one binding for the whole character.
local BoneReads = require("ShapeKeySystem_Core.BoneReads")
local FaceMirror = require("ShapeKeySystem_Games.FaceMirror")
local L = require("ShapeKeySystem_Core.I18n")
local Profile = require("ShapeKeySystem_Core.Profile")

local A = {
    id = "onimusha_wots",
    attach_display_names = require("ShapeKeySystem_Games.MeshNames").attach,
    name = "Onimusha: Way of the Sword",
    terms = { primary = "主角色", part = "部件" },
    input = require("ShapeKeySystem_Games.Onimusha.Input"),
    conditions = require("ShapeKeySystem_Games.Onimusha.Conditions"),
    -- the GUI is a one-texture library GUI (the system image plane never built a view here); every
    -- mesh in the scene carries every output bit, as in MH Wilds, so the background is cut by the
    -- clip range alone; the mirror meters on its own
    face_mirror = FaceMirror.new({
        rtex = "GUI/ui_texture/tex_render/rtt_facemirror_oni_00.rtex",
        gui_asset = "GUI/ui000000/ui000500/lib000500.gui", gui_elem = "tex_Logo", gui_folder = "HUD",
        main_camera = "Main Camera",
        binds = { { id = "Head", name = "头部（Head）" }, { id = "Neck_0", name = "脖子（Neck_0）" }, { id = "Spine_2", name = "胸部（Spine_2）" },
                  { id = "COG", name = "重心（COG）" } },
        rigs = {
            Head = { dist = 0.6, aim = { x = 0, y = 0.07, z = 0.08 }, rot = { x = -6, y = 0, z = 0 } },
            Neck_0 = { dist = 0.6, aim = { x = 0, y = 0.12, z = 0.08 }, rot = { x = -6, y = 0, z = 0 } },
            Spine_2 = { dist = 0.6, aim = { x = 0, y = 0.2, z = 0.1 }, rot = { x = -6, y = 0, z = 0 } },
            COG = { dist = 0.6, aim = { x = 0, y = 0.45, z = 0.1 }, rot = { x = -6, y = 0, z = 0 } },
        },
        parts = { { id = "body", name = "躯干" }, { id = "cloak", name = "披风" }, { id = "weapon", name = "武器", hide = true } },
        -- the head with its hair (OniHead in the demon form); swords and items are the root's
        -- Gm800_* children with meshes under item/
        part = function(top, path)
            if top == "Head" or top == "OniHead" then return "head" end
            if top == "Cloak" then return "cloak" end
            if top == "Body" or top == "OniBody" or top == "Gauntlet" or top == "Amulet" then return "body" end
            if path:find("/model/item/", 1, true) then return "weapon" end
            return "other"
        end,
        isolate = false, clip = { 0.2, 0.3 },
        -- the main EV is the meter, not a compensation; the fixed exposure was far too bright here
        exposure = { follow_meter = false, ev = 0, main_ev = "skip" },
    }),
    -- the periodic rescan only compares the player and its parts; a full scan of a mod with
    -- hundreds of channels was a hitch every periodic_scan_sec
    inspect_before_scan = true,
}

local M_JBN, M_BUSY, M_LOAD, M_LPOS
-- children of the player root, and Hair / OniHair, which hang under Head / OniHead once the
-- player is set up
local PARTS = { Head = true, Body = true, Cloak = true, Gauntlet = true, Amulet = true,
                OniHead = true, OniBody = true, Hair = true, OniHair = true }
local HEADS = { Head = true, OniHead = true }
local PLAYER_MESH = "/ch001_"   -- the player character's meshes (mods replace the same files)
local T_MESH
local bone_sigs   -- BoneReads table from face.json, loaded on first use

local function sigs()
    if bone_sigs == nil then
        -- an unreadable calibration only leaves face_joint heads without signals
        local ok, data = pcall(json.load_file, "ShapeKeySystem/builtin/onimusha_wots/face.json")
        bone_sigs, A.bones_error = BoneReads.load(ok and type(data) == "table" and data.signals or nil, L.tr("鬼武者"))
        bone_sigs = bone_sigs or false
    end
    return bone_sigs or nil
end

function A.primary_root()
    local ok, tr = pcall(function()
        return sdk.get_managed_singleton("app.PlayerManager"):call("getControllingPlayer")
            :call("get_Object"):call("get_Transform")
    end)
    return ok and tr or nil
end

function A.primary_ready()
    local ok, ready = pcall(function()
        local pm = sdk.get_managed_singleton("app.PlayerManager")
        if not pm or pm:call("isPlayerReady(System.Boolean)", false) ~= true then return false end
        local player = pm:call("getControllingPlayer")
        return player ~= nil and player:call("get_Valid") == true and player:call("get_CharacterValid") == true
    end)
    return ok and ready == true
end

local function go_name(tr)
    local ok, name = pcall(function() return tr:call("get_GameObject"):call("get_Name") end)
    return ok and name or nil
end

-- nil (unknown) counts as drawn
local function drawn(tr)
    local ok, v = pcall(function() return tr:call("get_GameObject"):call("get_DrawSelf") end)
    return not ok or v ~= false
end

-- the player's face only: NPC heads carry bsControl too; a body skeleton's face_joint340 counts
-- only on a head, since Body shares that skeleton
function A.is_face(tr)
    if not M_JBN then return false end
    local ok, joint = pcall(M_JBN.call, M_JBN, tr, "bsControl_000")
    if not ok or joint == nil then
        if not HEADS[go_name(tr)] then return false end
        ok, joint = pcall(M_JBN.call, M_JBN, tr, "face_joint340")
        if not ok or joint == nil then return false end
    end
    local ok2, path = pcall(function()
        return tr:call("get_GameObject"):call("getComponent(System.Type)", T_MESH)
            :call("getMesh"):call("get_ResourcePath")
    end)
    return ok2 and type(path) == "string" and path:find(PLAYER_MESH, 1, true) ~= nil
end

-- the drawn head wins: Head normally, OniHead in the demon form
function A.face_rank(tr)
    if not HEADS[go_name(tr)] then return 0 end
    return drawn(tr) and 2 or 1
end

-- gameplay parts by slot name; the cutscene copy's parts are named after their mesh (ch001_00_10_event)
function A.is_part(name) return PARTS[name] == true or name:find("^ch001_%d+_%d+") ~= nil end

local function transform_getter(name)
    local m = sdk.find_type_definition("via.Transform"):get_method(name .. "()")
    if m then return function(tr) return m:call(tr) end end
    return function(tr) return tr:call(name) end
end

local child, sibling, game_object
local function identify(tr)
    local go = game_object(tr)
    return go:call("get_Name"), go
end

local function mesh_address(go)
    local mesh = go:call("getComponent(System.Type)", T_MESH)
    return mesh and mesh:get_address()
end

local function part_tag(go, name)
    local ok, addr = pcall(mesh_address, go)
    local tag = ok and addr and ("@" .. tostring(addr)) or "@-"
    if HEADS[name] then
        local known, visible = pcall(go.call, go, "get_DrawSelf")
        if known and visible == false then tag = tag .. "~hidden" end
    end
    return tag
end

function A.child_tag(tr, name)
    if not A.is_part(name) then return nil end
    local ok, go = pcall(game_object, tr)
    return ok and part_tag(go, name) or "@-"
end

-- Combat effects come and go under the player. Only equipment and its immediate
-- children (Hair under Head, OniHair under OniHead) can invalidate the rigs.
local function append_parts(root, out, nested, signature)
    local ok, c = pcall(child, root)
    if not ok then return end
    while c do
        local found, name, go = pcall(identify, c)
        if found and name and A.is_part(name) then
            out[#out + 1] = signature and (name .. part_tag(go, name)) or c
            if not nested then append_parts(c, out, true, signature) end
        end
        c = sibling(c)
    end
end

function A.parts(parent)
    local parts = {}
    if parent then append_parts(parent, parts, false, false) end
    return parts
end

function A.signature(root)
    local names = {}
    if root then append_parts(root, names, false, true) end
    return table.concat(names, "|")
end

-- A mod mesh on a part the game never drives (Hair) comes with a weight count of 0, so Core never
-- writes it. The count is raised to the channel count only when the managed weight list is already
-- that long: writing past the buffer can freeze the game.
function A.prepare_parts(parts)
    for _, part in ipairs(parts) do
        local m, n = part.mesh, part.n
        local ok, wc = pcall(m.call, m, "get_BlendShapeChannelWeightCount")
        if ok and type(wc) == "number" and wc < n then
            pcall(function()
                local length = m:call("get_ChannelWeightList"):call("get_Length")
                if type(length) == "number" and length >= n and m:call("get_BlendShapeChannelNum") == n
                    and m:call("get_MeshReady") == true and m:call("get_BlendShapeReleasedBuffers") ~= true then
                    m:call("set_BlendShapeChannelWeightCount", n)
                end
            end)
        end
    end
end

A.slot_names = { Head = "头部", Body = "身体", Cloak = "披风", Gauntlet = "护手", Amulet = "护身符",
                 OniHead = "鬼化头部", OniBody = "鬼化身体", Hair = "头发", OniHair = "鬼化头发" }

function A.model_of(part)
    if type(part) ~= "string" or not A.is_part(part) then return nil end
    return "musashi", part
end

function A.representative_of(part)
    return A.model_of(part) and "musashi" or nil
end
function A.eye_joints(face)
    local eyes = {}
    for side, name in pairs({ L = "eye_Lt", R = "eye_Rt" }) do
        local ok, joint = pcall(M_JBN.call, M_JBN, face, name)
        if ok then eyes[side] = joint end
    end
    return eyes
end

local AXES = { x = 0, y = 1, z = 2 }
local AXIS_NAMES = { [0] = "x", "y", "z" }
A.raw = {
    term = "bsControl",
    is_bone = function(key) return key > BoneReads.BASE end,
    parse = function(value)
        local key, why = BoneReads.parse(sigs(), value)
        if key or why then return key, why end
        if type(value) ~= "string" then return nil, "bsControl 必须是编号和轴，如 bsControl_012.y" end
        local n, axis = value:match("^bsControl_(%d+)%.([xyz])$")
        if not n then n, axis = value:match("^(%d+)%.([xyz])$") end
        n = tonumber(n)
        if not n or n > 135 then return nil, "bsControl 编号必须为 0..135，轴必须为 x/y/z" end
        return n * 3 + AXES[axis]
    end,
    label = function(key)
        return BoneReads.label(sigs(), key) or string.format("bsControl_%03d.%s", key // 3, AXIS_NAMES[key % 3])
    end,
}

function A.bind(face, keys)
    local out, joints = {}, {}
    for _, key in ipairs(keys) do
        local number = key <= BoneReads.BASE and key // 3 or nil
        local joint = number and joints[number]
        if number and joint == nil then
            joint = M_JBN:call(face, string.format("bsControl_%03d", number))
            joints[number] = joint or false
        end
        if joint then
            out[#out + 1] = key
            out[#out + 1] = joint
            out[#out + 1] = AXIS_NAMES[key % 3]
        end
    end
    -- Keep the Lua triples for older plugins and failed native reads.
    local native = rawget(_G, "sks_native")
    if #out > 0 and type(native) == "table" and type(native.joint_positions) == "function" then
        local ok, batch = pcall(function()
            local addrs, offsets, slots = {}, {}, {}
            for i = 1, #out, 3 do
                local id = out[i] // 3
                local base = slots[id]
                if not base then
                    local addr = out[i + 1]:get_address()
                    if not addr or addr == 0 then return end
                    base = #addrs * 3 + 1
                    slots[id], addrs[#addrs + 1] = base, addr
                end
                offsets[i] = base + out[i] % 3
            end
            return { read = native.joint_positions, addrs = addrs, offsets = offsets }
        end)
        if ok then out.batch = batch end
    end
    out.signals = BoneReads.bind(face, keys, sigs(), function(tr, name) return M_JBN:call(tr, name) end)
    return out, #out // 3 + (out.signals and #out.signals.list or 0)
end

-- The face_joint signals stand in for bsControl only while the bsControl channels of their region
-- (signals.json fallback_group: eyes, brows, the whole mouth) hold still, e.g. the protagonist's
-- speech moves the bones alone (BoneReads.gate).
A.fallback_mix = BoneReads.fallback_mix

function A.read(handle, P, inv_full)
    if Profile.game_raws_off then
        for i = 1, #handle, 3 do P[handle[i]] = 0 end
    else
        local batch, positions = handle.batch
        if batch then
            local ok, values = pcall(batch.read, batch.addrs)
            if ok and type(values) == "table" then positions = values
            else handle.batch = nil end
        end
        for i = 1, #handle, 3 do
            local v = positions and positions[batch.offsets[i]]
            if type(v) ~= "number" then
                local position = M_LPOS:call(handle[i + 1])
                v = position and position[handle[i + 2]] or 0
            end
            P[handle[i]] = v * inv_full
        end
    end
    if not handle.signals then return end
    BoneReads.read(handle.signals, P)
    -- a face without bsControl reads its bone signals as they are
    if #handle == 0 or BoneReads.off or Profile.game_raws_off then return end
    BoneReads.gate(handle, P, Profile.signals.groups, Profile.FALLBACK_MIX)
end

function A.gate()
    local ok, reason, kind = pcall(function()
        local dm = sdk.get_managed_singleton("app.DemoMediator")
        if not dm then return "cutscene state unavailable" end
        if M_LOAD:call(dm) then return "cutscene loading", "load" end
        if M_BUSY:call(dm) then return "cutscene playing", "playing" end
        if not A.primary_ready() then return "player not ready" end
    end)
    -- "playing" lets Core drive the cutscene copy (settings.cutscene_drive); not ready has no
    -- kind, so menus are not searched for preview characters
    if not ok then return false, "game state unavailable" end
    if reason then return false, reason, kind end
    return true
end

local function hook_cutscene(T_DEMO, events)
    for _, name in ipairs({ "requestSkip", "requestStop(ace.DemoMediatorBase.cParamBase)",
                            "requestForceStop", "unload(ace.DemoMediatorBase.cParamBase)" }) do
        pcall(function()
            local m = T_DEMO:get_method(name)
            if m then sdk.hook(m, function() pcall(events.release, name:match("^[%w_]+")) end, nil) end
        end)
    end
    pcall(function()
        local m = T_DEMO:get_method("onPlayStartTimeline(System.Int32)")
        if m then
            sdk.hook(m, function(args)
                local idx
                pcall(function() idx = sdk.to_int64(args[3]) & 0xFFFFFFFF end)
                pcall(events.segment, idx)
            end, nil)
        end
    end)
end

-- The equipment menu shows a copy of the player (Player_UI, app.PlayerUICharacter) with the same
-- parts as Player_00; Core finds it by the scene search the preview event turns on. Changing an
-- outfit in the menu rebuilds its parts, and closing the menu destroys it: both pre-hooks drop
-- every reference first.
local function hook_ui_character(events)
    local T = sdk.find_type_definition("app.PlayerUICharacter")
    if not T then return end
    local function hook(name, pre, post)
        pcall(function()
            local m = T:get_method(name)
            if m then
                sdk.hook(m, pre and function() pcall(pre) end or nil,
                    post and function(r) pcall(post); return r end or nil)
            end
        end)
    end
    hook("onCreateModel()", nil, function() events.preview(true) end)
    for _, name in ipairs({ "requestChangeModel(System.Collections.Generic.List`1<app.PlayerPartsDef.cChangeArgument>)",
                            "requestChangeModel(app.PlayerPartsDef.PARTS_TYPE, System.Int32)" }) do
        hook(name, function() events.rebuilt() end)
    end
    hook("onDestroy()", function() events.preview(false); events.rebuilt() end)
end

function A.init(events)
    local methods = {}
    for _, spec in ipairs({
        { "app.PlayerManager", "getControllingPlayer()", "isPlayerReady(System.Boolean)" },
        { "via.Transform", "getJointByName(System.String)" },
        { "via.Joint", "get_LocalPosition()" },
        { "app.DemoMediator", "get_IsBusy()", "get_IsBusyLoad()" },
    }) do
        local t = sdk.find_type_definition(spec[1])
        if not t then return false, L.f("找不到类型 %s", spec[1]) end
        for i = 2, #spec do
            local m = t:get_method(spec[i])
            if not m then return false, L.f("找不到方法 %s.%s", spec[1], spec[i]) end
            methods[spec[i]] = m
        end
    end
    M_JBN = methods["getJointByName(System.String)"]
    M_LPOS = methods["get_LocalPosition()"]
    M_BUSY, M_LOAD = methods["get_IsBusy()"], methods["get_IsBusyLoad()"]
    T_MESH = sdk.typeof("via.render.Mesh")
    child = transform_getter("get_Child")
    sibling = transform_getter("get_Next")
    game_object = transform_getter("get_GameObject")
    if events then
        hook_cutscene(sdk.find_type_definition("app.DemoMediator"), events)
        hook_ui_character(events)
    end
    return true
end

return A
