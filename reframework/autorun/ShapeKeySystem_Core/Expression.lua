-- ShapeKeySystem: per-frame signal reading and expression weight computation for one rig.

local W = require("ShapeKeySystem_Core.Writer")

local X = {}

X.REGIONS = {
    { key = "brow",       name = "眉" },
    { key = "eye",        name = "眼" },
    { key = "nose_cheek", name = "鼻·颊" },
    { key = "mouth",      name = "嘴" },
}
-- group key -> region key (nil = not in a region: gaze uses gaze_gain, extra only master gain)
X.GROUPS = {
    { key = "brow",       name = "眉",    region = "brow" },
    { key = "eye",        name = "眼",    region = "eye" },
    { key = "gaze",       name = "视线" },
    { key = "nose_cheek", name = "鼻·颊", region = "nose_cheek" },
    { key = "mouth",      name = "嘴",    region = "mouth" },
    { key = "jaw",        name = "下颌",  region = "mouth" },
    { key = "tongue",     name = "舌",    region = "mouth" },
    { key = "extra",      name = "扩展" },
}
X.REGION_OF = {}
for _, g in ipairs(X.GROUPS) do X.REGION_OF[g.key] = g.region end

local M_LROT = W.M_LROT
local deg, atan, asin = math.deg, math.atan, math.asin

-- Eye joint local rotation -> SKS gaze convention (+yaw = the face's own right, +pitch = up), the
-- same one gaze_hold and the profiles' `sign` use. RE Engine is right-handed, Y up, face toward +Z
-- (+X = the face's left), so a positive turn about +Y looks left and about +X looks down: both negated.
function X.quat_to_yaw_pitch(q)
    local pitch = deg(atan(2 * (q.w * q.x + q.y * q.z), 1 - 2 * (q.x * q.x + q.y * q.y)))
    local s = 2 * (q.w * q.y - q.z * q.x)
    if s > 1 then s = 1 elseif s < -1 then s = -1 end
    return -deg(asin(s)), -pitch
end

local quat_to_yaw_pitch = X.quat_to_yaw_pitch

-- eye joint -> yaw, pitch in the SKS convention; the adapter's eye_angles replaces it when its
-- game's eye axes differ
local function eye_angles(j)
    local q = M_LROT:call(j)
    if q then return quat_to_yaw_pitch(q) end
    return nil
end

X.adapter = {}   -- set by SKS.init

-- 有原生插件时两只眼的局部旋转一次读完；绑定跟随 rig.eyes，插件调用失败后退回逐个读取。
-- 只批量读取引擎骨骼本身；RE4R 从动画读取的眼睛（animation_eye）仍交给适配器的 eye_angles。
local EQ = { x = 0, y = 0, z = 0, w = 1 }
local function native_eyes(rig)
    local eb = rig.eye_batch
    if eb == nil or (eb and eb.eyes ~= rig.eyes) then
        eb = false
        local native = rawget(_G, "sks_native")
        if type(native) == "table" and type(native.joint_read) == "function" then
            local sides, addrs, modes = {}, {}, {}
            local ok = pcall(function()
                for side, j in pairs(rig.eyes) do
                    if type(j) == "table" and j.animation_eye then error("wrapped eye") end
                    if j then sides[#sides + 1], addrs[#addrs + 1], modes[#modes + 1] = side, j:get_address(), 2 end
                end
            end)
            if ok and #addrs > 0 then eb = { eyes = rig.eyes, sides = sides, addrs = addrs, modes = modes, read = native.joint_read } end
        end
        rig.eye_batch = eb
    end
    if not eb then return nil end
    local ok, f = pcall(eb.read, eb.addrs, eb.modes, eb.buf)
    if not ok or type(f) ~= "table" then rig.eye_batch = false; return nil end
    eb.buf = f
    return eb, f
end

-- Read the raw channels into P (the adapter's read, normalised by full) and eye angles into
-- rig.angles. eyes = state.eyes (neutral / invert); read_eyes = profile has eye nodes.
function X.read(rig, P, inv_full, use_dict, eyes, read_eyes)
    local A = X.adapter
    if A.read then A.read(use_dict and rig.dict_params or rig.params, P, inv_full) end
    if not read_eyes then return end
    local angles_of = A.eye_angles or eye_angles
    local ang = rig.angles
    local iy = eyes.invert.yaw and -1 or 1
    local ip = eyes.invert.pitch and -1 or 1
    local eb, f
    -- eye_local_rotation: 适配器的 eye_angles 对引擎骨骼也只是把局部旋转换成角度，可以批量读取
    if not A.eye_angles or A.eye_local_rotation then eb, f = native_eyes(rig) end
    if eb then
        for i, side in ipairs(eb.sides) do
            local b = (i - 1) * 14
            local x, y, z, w = f[b + 4], f[b + 5], f[b + 6], f[b + 7]
            if x and y and z and w then
                EQ.x, EQ.y, EQ.z, EQ.w = x, y, z, w
                local yaw, pitch = quat_to_yaw_pitch(EQ)
                local n = eyes.neutral[side]
                local a = ang[side]
                a[1] = (yaw - n.yaw) * iy
                a[2] = (pitch - n.pitch) * ip
                a.fresh = true
            end
        end
        return
    end
    for side, j in pairs(rig.eyes) do
        if j then
            local yaw, pitch = angles_of(j)
            if yaw then
                local n = eyes.neutral[side]
                local a = ang[side]
                a[1] = (yaw - n.yaw) * iy
                a[2] = (pitch - n.pitch) * ip
                a.fresh = true   -- Procedural.apply_gaze offsets from this reading
            end
        end
    end
end

-- Evaluate the compiled profile into rig.W.
--   gains[slot] = effective multiplier (channel × region/gaze × master; 0 disables)
--   forced[slot] = true -> 1.0
--   alpha = smoothing blend factor (1 = no smoothing)
local ctx = { P = nil, A = nil, V = nil, fy = 25, fp = 20 }
function X.compute(prog, rig, P, gains, forced, clamp, alpha, fy, fp)
    local V, Wt = rig.V, rig.W
    ctx.P, ctx.A, ctx.V, ctx.fy, ctx.fp = P, rig.angles, V, fy, fp
    local chans = prog.channels
    local order = prog.order
    for i = 1, #order do
        local s = order[i]
        V[s] = chans[s].fn(ctx)
    end
    for s = 1, prog.n do
        local w
        if forced[s] then
            w = 1.0
        else
            w = (V[s] or 0) * gains[s]
            if clamp then w = (w < 0) and 0 or ((w > 1) and 1 or w) end
            if alpha < 1 then
                local prev = Wt[s]
                if prev then w = prev + (w - prev) * alpha end
            end
        end
        Wt[s] = w
    end
end

return X
