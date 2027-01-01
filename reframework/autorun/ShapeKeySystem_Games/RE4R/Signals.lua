-- ShapeKeySystem: calibrated face measurements and read-only correction channels.
--
-- Joint projection and rule evaluation live in Core (BoneSignals); this module adds the native
-- crct_* taps, their write protection and the per-actor calibration. Each handle keeps its actor calibration.
-- Handles belong to a rig and are discarded with it; this module retains no engine objects.
local Hash = require("ShapeKeySystem_Core.NameHash")
local B = require("ShapeKeySystem_Core.BoneSignals")
local Deform = require("ShapeKeySystem_Games.RE4R.NativeDeform")
local NativeFace = require("ShapeKeySystem_Games.RE4R.NativeFace")
local FaceHold = require("ShapeKeySystem_Core.FaceHold")
local S = {}
local data = { joints = {}, rules = {} }
local by_key, protected = B.by_key, {}
local PREFIX = "Face__geo__p000_cbs.crct_"

local finite = B.finite
local function call(obj, method, ...)
    if not obj then return nil end
    local ok, value = pcall(obj.call, obj, method, ...)
    return ok and value or nil
end

function S.validate(calibration) return B.validate(calibration, { label = "Leon", taps = true }) end

function S.protect(calibration)
    for _, name in ipairs(calibration.native_names or {}) do protected[Hash.hash(name)] = true end
    for _, r in ipairs(calibration.rules) do
        for _, tap in ipairs(r.taps or {}) do protected[Hash.hash(PREFIX .. tap)] = true end
    end
end

function S.configure(calibration)
    local ok, why = S.validate(calibration)
    if not ok then return false, why end
    data, protected = calibration, {}
    S.protect(calibration)
    return true
end

-- hash -> channel index of a mesh
function S.hashes(mesh)
    local n = call(mesh, "get_BlendShapeChannelNum")
    if not finite(n) or n < 0 then return {} end
    local hashes, out = Hash.hashes(mesh, n, true) or {}, {}
    for i = 1, n do
        if hashes[i] then out[hashes[i]] = i - 1 end
    end
    return out
end

function S.write_context(mesh)
    return {hashes = call(mesh, "get_ChannelNameHash")}
end

function S.writable(name, mesh, idx, context)
    if type(name) ~= "string" or name == "" or name:sub(1, 1) == "#"
        or name:find("^Face__geo__") or name:find("^crct_") or protected[Hash.hash(name)] then return false end
    if mesh and idx ~= nil then
        local arr
        if context then arr = context.hashes else arr = call(mesh, "get_ChannelNameHash") end
        local h = arr and Hash.hash_at(arr, idx, true)
        return h ~= nil and not protected[h]
    end
    return true
end

S.raw = B.raw

function S.bind(face, keys, calibration, read_only)
    local data = calibration or data
    local mesh = call(call(face, "get_GameObject"), "getComponent(System.Type)", sdk.typeof("via.render.Mesh"))
    local h = { mesh = mesh, keys = keys, joints = {}, taps = {}, status = {}, calibration = data,
        count = call(mesh, "get_BlendShapeChannelNum") }
    local hashes = S.hashes(mesh)
    h.joints = B.bind_joints(face, data)
    if data.generic then
        -- Each fallback handle uses its own initial pose; never copy Leon/Ada rest rotations.
        local specs, baselines, sample = {}, {}, B.sampler(h.joints)
        for name, spec in pairs(data.joints) do
            local bone = spec.bone or name
            if baselines[bone] == nil then
                local _, q = sample(name)
                local ok, neutral = pcall(function()
                    if not finite(q.x) or not finite(q.y) or not finite(q.z) or not finite(q.w) then return end
                    local norm = math.sqrt(q.x^2 + q.y^2 + q.z^2 + q.w^2)
                    if norm >= .9 and norm <= 1.1 then return {0,0,0,q.x/norm,q.y/norm,q.z/norm,q.w/norm} end
                end)
                baselines[bone] = ok and neutral or false
            end
            if baselines[bone] then
                specs[name] = {bone=bone, kind=spec.kind, axis=spec.axis, neutral=baselines[bone]}
            else
                h.joints[name], specs[name] = nil, spec
            end
        end
        data = {generic=true, joints=specs, rules=data.rules, rig=data.rig}
        h.calibration = data
    end
    -- the joints and crct taps as lists, for one ShapeKeySystem_Native.dll call per read
    h.joint_names, h.joint_addresses = {}, {}
    for name, joint in pairs(h.joints) do
        local ok, address = pcall(joint.get_address, joint)
        if ok and address then
            h.joint_names[#h.joint_names + 1] = name
            h.joint_addresses[#h.joint_addresses + 1] = address
        end
    end
    h.face_address = face:get_address()
    local watched = {}
    for name, spec in pairs(data.joints) do watched[#watched + 1] = spec.bone or name end
    FaceHold.watch(watched)
    h.animation = NativeFace.bind(face, data, h.joints, read_only)
    for _, rule in ipairs(data.rules) do
        for _, name in ipairs(rule.taps or {}) do
            h.taps[name] = hashes[Hash.hash(PREFIX .. name)]
        end
    end
    h.tap_names, h.tap_indices = {}, {}
    for name, idx in pairs(h.taps) do
        h.tap_names[#h.tap_names + 1] = name
        h.tap_indices[#h.tap_indices + 1] = idx
    end
    h.read_only = read_only
    return h, #keys
end

S.measure = B.measure

local function clear(t) for k in pairs(t) do t[k] = nil end return t end

function S.read(h, P, inv_full)
    local data = h.calibration or data
    -- 驱动用的句柄跨帧复用中间表;只读快照会留住结果,每次新建
    local keep = not h.read_only and h.scratch or nil
    if not keep then
        keep = {taps = {}, prefetched = {}, provided = {}, needed = {}, poses = {}, evaluate = {{}, {}, {}}}
        if not h.read_only then h.scratch = keep end
    end
    local taps = clear(keep.taps)
    local motion_values = {}
    local mesh = h.mesh
    local native = rawget(_G, "sks_native")
    local prefetched, bound, limit
    if type(native) == "table" and type(native.tap_weights) == "function" and h.tap_indices then
        local ok, got = pcall(function() return native.tap_weights(mesh:get_address(), h.tap_indices) end)
        if ok and type(got) == "table" then
            local cn, max = got[1], got[2]
            bound = finite(cn) and finite(max) and cn == h.count
            limit = bound and max or 0
            prefetched = clear(keep.prefetched)
            for k, name in ipairs(h.tap_names) do prefetched[name] = got[k + 2] end
        end
    end
    if not prefetched then
        local cn, wc = call(mesh, "get_BlendShapeChannelNum"), call(mesh, "get_BlendShapeChannelWeightCount")
        local length = call(call(mesh, "get_ChannelWeightList"), "get_Length")
        bound = finite(cn) and finite(wc) and finite(length) and cn == h.count
        limit = bound and math.min(cn, wc, length) or 0
    end
    local function usable(v)
        return finite(v) and (not data.generic or (v >= -0.005 and v <= 1.005))
    end
    local function source(rule)
        local value
        for _, name in ipairs(rule.taps) do
            if taps[name] == nil then
                local idx, state = h.taps[name], "unbound"
                local v
                if idx ~= nil then
                    if not bound then state = "bounds_unavailable"
                    elseif idx >= limit then state = "out_of_bounds"
                    else
                        if prefetched then v = prefetched[name] or nil
                        else v = call(mesh, "getBlendShapeChannelWeightParam", idx) end
                        state = finite(v) and "ok" or "read_failed"
                    end
                end
                if not usable(v) and usable(motion_values[name]) then
                    v, state = motion_values[name], "motion"
                end
                if finite(v) and not usable(v) then state = "outside_normalized_range" end
                h.status[name], taps[name] = state, usable(v) and v or false
            end
            local v = taps[name]
            if finite(v) and (not value or v > value) then value = v end
        end
        return value
    end
    local function select_bones(curves)
        motion_values = curves
        if h.read_only then return end
        local provided, needed = clear(keep.provided), clear(keep.needed)
        for _, rule in ipairs(data.rules) do
            if not rule.joint and not rule.fallback and rule.taps and finite(source(rule)) then provided[rule.key] = true end
        end
        for _, rule in ipairs(data.rules) do
            if rule.joint and (not rule.fallback or not provided[rule.key]) then
                local spec = data.joints[rule.joint]
                needed[spec.bone or rule.joint] = true
            end
        end
        -- Gaze consumes these poses outside BoneSignals rules.
        needed.L_Eye, needed.R_Eye = true, true
        return needed
    end
    motion_values = NativeFace.read(h.animation, not h.read_only and not data.generic, select_bones)
    h.motion_values = motion_values
    local sample_bone = B.sampler(h.joints)
    -- ShapeKeySystem_Native.dll reads every calibrated joint in one call
    if type(native) == "table" and type(native.joint_poses) == "function" and h.joint_addresses then
        local ok, flat = pcall(native.joint_poses, h.joint_addresses)
        if ok and type(flat) == "table" then
            local poses = keep.poses
            for i, name in ipairs(h.joint_names) do
                local b, pose = (i - 1) * 7, poses[name]
                if not pose then pose = {p = {}, q = {}}; poses[name] = pose end
                pose.ok = finite(flat[b + 1])
                if pose.ok then
                    local p, q = pose.p, pose.q
                    p.x, p.y, p.z = flat[b + 1], flat[b + 2], flat[b + 3]
                    q.x, q.y, q.z, q.w = flat[b + 4], flat[b + 5], flat[b + 6], flat[b + 7]
                end
            end
            sample_bone = function(name)
                local pose = poses[name]
                if pose and pose.ok then return pose.p, pose.q end
            end
        end
    end
    -- B.evaluate 每个关节只取一次
    local function sample(name)
        if not h.joints[name] then return NativeFace.sample(h.animation, name) end
        local p, q = FaceHold.pose(h.face_address, data.joints[name].bone or name)
        if p then return p, q end
        return sample_bone(name)
    end
    local values, measured = B.evaluate(data, sample, source, not h.read_only, keep.evaluate)
    if not data.generic then NativeFace.apply(h.animation, values) end
    for _, key in ipairs(h.keys) do P[key] = (values[by_key[key]] or 0) * inv_full end
    return values, measured, taps
end

local DIAGNOSTIC_JOINTS = {
    "C_Jaw", "C_Mouth", "C_Chin", "C_UpperLip", "C_LowerLip", "L_MouthCorner", "R_MouthCorner",
    "L_UpperLip02", "R_UpperLip02", "L_LowerLip02", "R_LowerLip02",
    "L_U_Eyelid1", "L_U_Eyelid2", "L_U_Eyelid3", "L_U_Eyelid4",
    "R_U_Eyelid1", "R_U_Eyelid2", "R_U_Eyelid3", "R_U_Eyelid4",
    "L_D_Eyelid3", "R_D_Eyelid3", "L_Eye", "R_Eye", "L_I_Eyebrow", "R_I_Eyebrow",
    "L_O_Eyebrow", "R_O_Eyebrow", "L_UI_Eyebrow_01", "R_UI_Eyebrow_01",
    "L_Cheek", "R_Cheek", "L_NoseCorner", "R_NoseCorner", "Tongue01", "Tongue03",
}

-- Snapshots contain numbers and names only; every sample resolves fresh engine references.
-- cache (optional): keeps the read-only handle and the channel hashes between snapshots of the
-- same face; the caller drops it when the parts change
function S.snapshot(face, calibration, cache)
    local data = calibration or data
    local h = cache and cache.h or S.bind(face, {}, data, true)
    if cache then cache.h = h end
    data = h.calibration
    local outputs, measured, sources = S.read(h, {}, 1)
    local result = { joints = {}, measurements = {}, taps = {}, outputs = outputs,
        status = {}, calibration = data }
    result.joints, result.status = B.snapshot_joints(face, data, DIAGNOSTIC_JOINTS)
    if data.generic then
        for name, value in pairs(sources) do
            if finite(value) then result.taps[PREFIX .. name] = value end
        end
    end
    for name, value in pairs(measured) do
        if finite(value) then result.measurements[name] = value end
    end
    local hashes = cache and cache.hashes or S.hashes(h.mesh)
    if cache then cache.hashes = hashes end
    local cn, wc = call(h.mesh, "get_BlendShapeChannelNum"), call(h.mesh, "get_BlendShapeChannelWeightCount")
    local length = call(call(h.mesh, "get_ChannelWeightList"), "get_Length")
    result.buffers = {channels = cn, count = wc, length = length}
    result.animation = NativeFace.snapshot(h.animation)
    result.bone_hold = {status = FaceHold.status, active = FaceHold.active(), capturing = FaceHold.capturing()}
    local limit = finite(cn) and finite(wc) and finite(length) and cn == h.count and math.min(cn, wc, length) or 0
    for _, name in ipairs(data.native_names or {}) do
        local idx = hashes[Hash.hash(name)]
        local value = idx ~= nil and idx < limit and call(h.mesh, "getBlendShapeChannelWeightParam", idx) or nil
        local short = name:sub(1, #PREFIX) == PREFIX and name:sub(#PREFIX + 1) or name
        if not finite(value) then value = h.motion_values and h.motion_values[short] end
        if finite(value) then result.taps[name] = value
        else result.status["tap:" .. name] = idx == nil and "unbound" or "unreadable" end
    end
    return result
end

S.release_deforms = Deform.release
return S
