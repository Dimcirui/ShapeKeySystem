-- ShapeKeySystem: RE9 characters. Signals come from the facial Motion on part "10"; custom keys may sit
-- on any part mesh (some mods build the head on part 20 or 40).
--
-- Only named custom channels are writable. The face identity and the part list enter the
-- signature so Core releases cached targets before reading or writing a rebuilt or swapped part.
local R = require("ShapeKeySystem_Games.RE9.Runtime")
local Signals = require("ShapeKeySystem_Games.RE9.Signals")
local Input = require("ShapeKeySystem_Games.RE9.Input")
local Eyes = require('ShapeKeySystem_Games.RE9.Eyes')
local MeshNames = require("ShapeKeySystem_Games.MeshNames")
local A = {id = "re9", name = "Resident Evil Requiem", strict_bounds = true, hash_names = true,
    complete_names = MeshNames.complete, attach_display_names = MeshNames.attach_completed,
    hash_item_only = true, rewrite_active_weights = true, scene_search = false, scoped_bindings = true,
    instance_auto_profile = true,
    active_sculpt = true, batch_weights = true, native_write = true,
    terms = {primary = "主角色", part = "部件"}, raw = Signals.raw, read = Signals.read,
    channel_writable = Signals.writable, write_context = Signals.write_context,
    conditions = require("ShapeKeySystem_Games.RE9.Conditions"),
    native_snapshot = Signals.snapshot, input = Input}
-- 无自定义形态键的头部也可能直接使用原生面部权重，不依赖捏脸或表情绑定。
A.hold_faces = R.hold_faces
local facial = {}
for stem in ("Chin Jaw Brow Cheek CheekBone EyeBag LipCorner LwrLdEdge UprLdEdge LwrLp UprLp " ..
    "LwrLpOut UprLpOut LwrLpSide UprLpSide MouthCornerOut MouthBag NoseSide"):gmatch("%S+") do
    facial[stem] = true
end
function A.expression_joints(face)
    local out = {}
    local joints = R.call(face, "get_Joints")
    if not joints then return out end
    for _, joint in pairs(joints:get_elements()) do
        local name = R.call(joint, "get_Name")
        local stem = name and (name:match("^[CLR]_(%a+)_%d+$") or name:match("^[CLR]_(%a+)$"))
        if facial[stem] then out[#out + 1] = {joint=joint, name=name} end
    end
    return out
end
function A.face_layers(face)
    local motion = R.motion(face)
    local count = R.call(motion, "getLayerCount")
    if not R.integer(count, 64) then return end
    local layers = {}
    for i = 0, count - 1 do
        local layer = R.call(motion, "getLayer(System.UInt32)", i)
        if not layer then return end
        layers[#layers + 1] = layer
    end
    return layers
end
function A.primary_root() return R.root() end
function A.primary_ready() return R.find() ~= nil end
function A.is_face(face) return R.is_face(face) end
function A.face_rank() return 1 end
function A.faces(root) local h = R.find(root); return h and {h.face} or {} end
function A.face_root(face)
    local h = R.for_face(face)
    return h and h.root
end
function A.additional_faces()
    local roots, faces = R.roots(), {}
    for i = 2, #roots do
        local h = R.find(roots[i])
        if h then faces[#faces + 1] = h.face end
    end
    return faces
end
function A.instances_ready(cutscene_drive)
    local playing = R.roots().playing == true
    return (not playing or cutscene_drive ~= false) and A.primary_ready(), playing
end
function A.parts(root, face)
    local h = R.find(root)
    if not h or face and R.address(face) ~= R.address(h.face) then return {} end
    return R.parts(h.root)
end
-- 只初始化已有完整权重列表且能匹配自定义键的部件。定期重扫可能沿用旧的部件表,
-- 所以在调用 setter 前还要核对当前网格的通道数和名字哈希。
function A.prepare_parts(parts)
    for _, part in ipairs(parts) do
        if part.has_writable and part.names then
            local mesh = part.mesh
            local n, count = R.channel_layout(mesh)
            if n == part.n and count == 0 then
                local context = Signals.write_context(mesh)
                for index, name in ipairs(part.names) do
                    if context.count == n and Signals.writable(name, mesh, index - 1, context) then
                        local ok, err = pcall(mesh.call, mesh, "set_BlendShapeChannelWeightCount", n)
                        local after = R.call(mesh, "get_BlendShapeChannelWeightCount")
                        if not ok or after ~= n then
                            log.warn("[SKS RE9] " .. tostring(part.id) .. " WeightCount: "
                                .. tostring(after) .. "/" .. n .. (ok and "" or " " .. tostring(err)))
                        end
                        break
                    end
                end
            end
        end
    end
end

function A.is_part() return false end
function A.part_id(part) return R.part_id(part) end
A.actor_ids = {"leon", "grace"}
local models = {ch0100 = "leon", ch0200 = "grace", ch0250 = "grace"}
function A.model_of(part)
    if part == "leon" or part == "grace" then return part end
    if type(part) ~= "string" then return end
    local model, slot = part:match("^(ch%d%d%d%d)_(%d%d)_[%d_]+$")
    if models[model] then return models[model], slot end
end
function A.actor_of_part(path)
    if type(path) ~= "string" then return end
    local file = path:lower():gsub("\\", "/"):match("([^/]+)$")
    if file then return A.model_of((file:gsub("%.mesh%.?%d*$", ""))) end
end
function A.actor_of(face)
    local h = R.for_face(face)
    if h then
        if h.actor == "photo" then return A.model_of(R.part_id(face)) end
        return h.actor
    end
end
function A.representative_of(part) return A.model_of(part) end
A.model_names = "character_names.json"
A.slot_names = {["10"] = "头部"}
function A.eye_joints(face)return Eyes.bind(face)end
function A.eye_angles(handle)
    local yaw,pitch=Eyes.angles(handle)
    if yaw~=nil then return yaw,pitch end
    -- Core subtracts the user's neutral. Return that neutral on an unavailable source
    -- so a failed eye read cannot retain its previous animated direction.
    local api=package.loaded['ShapeKeySystem_Core.API']
    local state=api and api.state
    local side=type(handle)=='table'and handle.side
    local neutral=state and state.eyes and state.eyes.neutral and state.eyes.neutral[side]
    return neutral and neutral.yaw or 0,neutral and neutral.pitch or 0
end
function A.bind(face, keys) return Signals.bind(face, keys) end
-- Core checks the signature every frame (strict bounds). Between full reads, every
-- FULL_SIGNATURE_CHECK-th check, only the recorded part routes are compared; a callback reuses its
-- first answer. The cache holds strings and numbers only.
A.FULL_SIGNATURE_CHECK = 30
local signature_cache = {}
function A.signature(root)
    local h = R.find(root)
    if not h then return "RE9 face unavailable" end
    local c, token = signature_cache[h.root_address], R.cache_token()
    if c and c.identity == h.identity then
        if token and c.token == token then return c.signature end
        c.checks = c.checks + 1
        if c.layout then
            local same
            if c.checks % A.FULL_SIGNATURE_CHECK == 0 then
                same = c.key and R.part_key(h.root) == c.key
            else
                same = R.routes_valid(h.root, c.layout)
            end
            if same then
                c.token = token
                return c.signature
            end
        end
    end
    local key = R.part_key(h.root)
    local parts, layout = R.parts_signature(h.root)
    local live = R.roots().actors
    for key in pairs(signature_cache) do if not live[key] then signature_cache[key] = nil end end
    signature_cache[h.root_address] = {identity = h.identity, signature = h.identity .. "#" .. parts, layout = layout,
        checks = 0, token = token, key = key}
    return signature_cache[h.root_address].signature
end
-- 部件变化由每帧签名检查发现并触发重扫，定期扫描只比对签名
A.inspect_before_scan = true
function A.cache_begin() R.cache_begin() end
function A.cache_end() R.cache_end() end
function A.gate()
    if R.find() then return true end
    return false, "角色面部尚未就绪", "setup"
end
function A.init()
    local ok, why = R.init()
    if not ok then return false, why end
    local loaded, data = pcall(json.load_file, "ShapeKeySystem/builtin/re9/leon.json")
    if not loaded then return false, "RE9 原生通道表无法读取" end
    require("ShapeKeySystem_Games.RE9.ActionSignals").init()
    return Signals.configure(data)
end
return A
