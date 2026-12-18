-- ShapeKeySystem: bone signals, face joint motion read as named dictionary signals.
--
-- An adapter's calibration table lists one signal per name, read as raw channel `bone.<name>`:
--   pos: the joint's position in the Head joint's frame against its rest pose (the base local pose
--        composed up to Head), along `axis` (+x = the face's left, +y = up, +z = forward), over
--        full_mm;
--   rot: the joint's local turn about its own `rot_axis` against its base rotation, over full_deg.
-- rest_mm / rest_deg is where the idle face holds the joint, so idle reads 0. Value =
-- sign * (offset - rest) / full, past the deadzone, within 0..1.
--
-- Constraints:
-- - Raw keys are BASE + index in the table, above every adapter's own raw keys, so P and the
--   profile's raw key list hold both kinds.
-- - While FaceHold holds the face the joints read neutral; positions are then composed from the
--   held animated local poses (`FaceHold.pose`) instead of the world pose.
-- - Handles hold joint references and belong to a rig; they are dropped with it.

local FaceHold = require("ShapeKeySystem_Core.FaceHold")
local L = require("ShapeKeySystem_Core.I18n")

-- off: the bone expression mapping is switched off (set by Core); reads write 0 and touch no joint
local R = { BASE = 1000, off = false }

local AXES = { x = 1, y = 2, z = 3 }
local atan2, deg = math.atan, math.deg

local M

local function methods()
    if M then return M end
    local t = sdk.find_type_definition("via.Joint")
    M = {}
    for k, name in pairs({ pos = "get_Position", rot = "get_Rotation", lpos = "get_LocalPosition",
                           lrot = "get_LocalRotation", lscl = "get_LocalScale", name = "get_Name",
                           parent = "get_Parent", bpos = "get_BaseLocalPosition",
                           brot = "get_BaseLocalRotation", bscl = "get_BaseLocalScale" }) do
        M[k] = t:get_method(name)
    end
    return M
end

local function finite(v) return type(v) == "number" and v == v and math.abs(v) < math.huge end

-- Returns { list, by_name } from a calibration table (name -> entry), or nil and a reason; an absent
-- table is an empty list. label prefixes the messages.
function R.load(data, label)
    label = label and L.tr(label) or ""
    local out = { list = {}, by_name = {} }
    if data == nil then return out end
    if type(data) ~= "table" then return nil, L.f("%s骨骼信号表无效", label) end
    local names = {}
    for name in pairs(data) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local e = data[name]
        local pos = type(e) == "table" and AXES[e.axis] and finite(e.full_mm) and e.full_mm ~= 0
        local rot = type(e) == "table" and AXES[e.rot_axis] and finite(e.full_deg) and e.full_deg ~= 0
        if type(e.bone) ~= "string" or not (pos or rot) then return nil, L.f("%s骨骼信号无效：%s", label, tostring(name)) end
        local sig = { name = name, bone = e.bone, kind = pos and "pos" or "rot",
                      axis = pos and AXES[e.axis] or AXES[e.rot_axis],
                      full = pos and e.full_mm / 1000 or e.full_deg,
                      rest = pos and (tonumber(e.rest_mm) or 0) / 1000 or (tonumber(e.rest_deg) or 0),
                      sign = (tonumber(e.sign) or 1) < 0 and -1 or 1,
                      deadzone = math.max(0, math.min(0.95, tonumber(e.deadzone) or 0)) }
        out.list[#out.list + 1] = sig
        sig.key = R.BASE + #out.list
        out.by_name[name] = sig
    end
    return out
end

-- `bone.<name>` -> raw key; nil and a reason for an unknown name. Not a `bone.` string: nil, nil.
function R.parse(sigs, v)
    if type(v) ~= "string" or v:find("bone.", 1, true) ~= 1 then return nil, nil end
    local sig = sigs and sigs.by_name[v:sub(6)]
    if not sig then return nil, L.f("未知骨骼信号：%s", v) end
    return sig.key
end

-- Raw key -> "bone.<name>"; nil below BASE.
function R.label(sigs, key)
    if key <= R.BASE then return nil end
    local sig = sigs and sigs.list[key - R.BASE]
    return "bone." .. (sig and sig.name or "?")
end

local function qrot(q, x, y, z, inverse)
    local qx, qy, qz, qw = q.x, q.y, q.z, q.w
    if inverse then qx, qy, qz = -qx, -qy, -qz end
    local tx, ty, tz = 2 * (qy * z - qz * y), 2 * (qz * x - qx * z), 2 * (qx * y - qy * x)
    return x + qw * tx + (qy * tz - qz * ty), y + qw * ty + (qz * tx - qx * tz), z + qw * tz + (qx * ty - qy * tx)
end

-- Joints from `j` up to (not including) Head; nil when Head is not above it.
local function chain_of(j)
    local m, chain, node = methods(), {}, j
    for _ = 1, 32 do
        if not node then return nil end
        local name = m.name:call(node)
        if name == "Head" then return chain end
        chain[#chain + 1] = { joint = node, name = name }
        node = m.parent:call(node)
    end
    return nil
end

-- Position in the Head's frame composed from per-joint local poses; get(node) -> pos, rot, scale.
local function compose(chain, get)
    local x, y, z = 0, 0, 0
    for _, n in ipairs(chain) do
        local p, q, s = get(n)
        if not p or not q then return nil end
        if s then x, y, z = x * s.x, y * s.y, z * s.z end
        x, y, z = qrot(q, x, y, z)
        x, y, z = x + p.x, y + p.y, z + p.z
    end
    return { x, y, z }
end

-- The turn about `axis` of rotation q on top of base rotation r ({x, y, z, w}), in degrees.
local function twist_deg(q, r, axis)
    local rx, ry, rz, rw = -r[1], -r[2], -r[3], r[4]
    local dw = rw * q.w - rx * q.x - ry * q.y - rz * q.z
    local d = { rw * q.x + rx * q.w + ry * q.z - rz * q.y,
                rw * q.y - rx * q.z + ry * q.w + rz * q.x,
                rw * q.z + rx * q.y - ry * q.x + rz * q.w }
    if dw < 0 then dw = -dw; d[axis] = -d[axis] end
    return deg(2 * atan2(d[axis], dw))
end

-- Returns a handle for the signals in `keys` that this face has, or nil when none.
function R.bind(face, keys, sigs, jbn)
    if not sigs or #sigs.list == 0 then return nil end
    local m = methods()
    local head, list, watch = nil, {}, {}
    for _, key in ipairs(keys) do
        local sig = sigs.list[key - R.BASE]
        if sig then
            head = head or jbn(face, "Head")
            local j = head and jbn(face, sig.bone)
            if j then
                local b = { key = key, sig = sig, j = j }
                if sig.kind == "rot" then
                    local ok, q = pcall(m.brot.call, m.brot, j)
                    b.rest = ok and q and { q.x, q.y, q.z, q.w } or nil
                    watch[#watch + 1] = sig.bone
                else
                    local ok, chain = pcall(chain_of, j)
                    b.chain = ok and chain or nil
                    if b.chain then
                        b.rest = compose(b.chain, function(n)
                            return m.bpos:call(n.joint), m.brot:call(n.joint), m.bscl and m.bscl:call(n.joint)
                        end)
                        for _, n in ipairs(b.chain) do watch[#watch + 1] = n.name end
                    end
                end
                if b.rest or sig.kind == "pos" then list[#list + 1] = b end
            end
        end
    end
    if #list == 0 then return nil end
    FaceHold.watch(watch)
    local h = { head = head, list = list, addr = face:get_address() }
    -- 有原生插件时每帧一次读完：头部的世界位姿，rot 信号的局部旋转，pos 信号的世界位置
    local native = rawget(_G, "sks_native")
    if type(native) == "table" and type(native.joint_read) == "function" then
        local ok = pcall(function()
            local addrs, modes, at = {}, {}, {}
            local function slot(j, mode)
                local a = j:get_address()
                local i = at[a]
                if not i then i = #addrs + 1; at[a] = i; addrs[i], modes[i] = a, 0 end
                modes[i] = modes[i] | mode
                return i
            end
            h.head_i = slot(head, 12)
            for _, b in ipairs(list) do b.ni = slot(b.j, b.sig.kind == "rot" and 2 or 4) end
            h.addrs, h.modes = addrs, modes
        end)
        if not ok then h.addrs, h.modes = nil, nil end
    end
    return h
end

local function value(b, v)
    if not v then return nil end
    if b.sig.deadzone > 0 then v = (v - b.sig.deadzone) / (1 - b.sig.deadzone) end
    return v <= 0 and 0 or (v < 1 and v or 1)
end

local Q, HQ = { x = 0, y = 0, z = 0, w = 1 }, { x = 0, y = 0, z = 0, w = 1 }

-- 原生批量读取的结果：每个骨骼 14 格（局部位置 3、局部旋转 4、世界位置 3、世界旋转 4），读不到为 false
local function read_flat(h, P, f)
    local hb = (h.head_i - 1) * 14
    local hx, hy, hz = f[hb + 8], f[hb + 9], f[hb + 10]
    local head_ok = hx and hy and hz and f[hb + 11] and f[hb + 12] and f[hb + 13] and f[hb + 14]
    if head_ok then HQ.x, HQ.y, HQ.z, HQ.w = f[hb + 11], f[hb + 12], f[hb + 13], f[hb + 14] end
    for _, b in ipairs(h.list) do
        local s, v = b.sig, nil
        local base = (b.ni - 1) * 14
        if s.kind == "rot" then
            local qx, qy, qz, qw = f[base + 4], f[base + 5], f[base + 6], f[base + 7]
            if qx and qy and qz and qw then
                Q.x, Q.y, Q.z, Q.w = qx, qy, qz, qw
                v = s.sign * (twist_deg(Q, b.rest, s.axis) - s.rest) / s.full
            end
        elseif head_ok then
            local px, py, pz = f[base + 8], f[base + 9], f[base + 10]
            if px and py and pz then
                local ax, ay, az = qrot(HQ, px - hx, py - hy, pz - hz, true)
                if not b.rest then b.rest, b.off = { ax, ay, az }, 0 end
                local off = b.off or s.rest
                local a = s.axis == 1 and ax or (s.axis == 2 and ay or az)
                v = s.sign * (a - b.rest[s.axis] - off) / s.full
            end
        end
        v = value(b, v)
        if v then P[b.key] = v end
    end
end

-- Writes each bound signal's 0..1 value into P[key]; a joint that cannot be read leaves its key.
function R.read(h, P)
    if R.off then
        for _, b in ipairs(h.list) do P[b.key] = 0 end
        return
    end
    local held = FaceHold.active()
    if h.addrs and not held then
        local native = rawget(_G, "sks_native")
        local ok, flat = pcall(native.joint_read, h.addrs, h.modes, h.buf)
        if ok and type(flat) == "table" then
            h.buf = flat
            return read_flat(h, P, flat)
        end
        h.addrs = nil   -- 插件调用失败：之后照旧逐个读取
    end
    local m = methods()
    local hp, hq
    if not held then hp, hq = m.pos:call(h.head), m.rot:call(h.head) end
    local function local_pose(n)
        -- 缩放也会被固定，沿骨链合成信号时须使用同一时刻的动画姿势。
        local p, q, s = FaceHold.pose(h.addr, n.name)
        if not p then p, q = m.lpos:call(n.joint), m.lrot:call(n.joint) end
        return p, q, s or (m.lscl and m.lscl:call(n.joint))
    end
    for _, b in ipairs(h.list) do
        local s, v = b.sig, nil
        if s.kind == "rot" then
            local q = held and select(2, FaceHold.pose(h.addr, s.bone)) or nil
            q = q or m.lrot:call(b.j)
            if q then v = s.sign * (twist_deg(q, b.rest, s.axis) - s.rest) / s.full end
        else
            local at
            if held then
                at = b.chain and compose(b.chain, local_pose)
            elseif hp and hq then
                local p = m.pos:call(b.j)
                if p then at = { qrot(hq, p.x - hp.x, p.y - hp.y, p.z - hp.z, true) } end
            end
            if at then
                -- without a rest pose the first reading, the idle face, is the rest
                if not b.rest then b.rest, b.off = at, 0 end
                local off = b.off or s.rest
                v = s.sign * (at[s.axis] - b.rest[s.axis] - off) / s.full
            end
        end
        v = value(b, v)
        if v then P[b.key] = v end
    end
end

-- Bone signals stand in for a dictionary signal only while the main raws of its region
-- (signals.json fallback_group) hold still: the bones are calibrated on their own travel and
-- would outgrow the expression the main raws animate. Any main raw past ACTIVE marks the region
-- animated; its fallback weight drops to 0 at once and fades back in over FADE_SEC after IDLE_SEC
-- of stillness. Regions are small (one eye, one mouth corner, the jaw), so a jaw the bones open
-- stays open while the main raws only lift a mouth corner.
local ACTIVE, IDLE_SEC, FADE_SEC = 0.02, 0.5, 0.25

-- a region's fallback weight after this frame's reading; gate = that region's state (per bound
-- face), moving = one of its main raws moved, now = os.clock()
function R.fallback_mix(gate, moving, now)
    local dt = math.min(now - (gate.clock or now), 0.1)
    gate.clock = now
    if moving or not gate.still_since then gate.still_since = now end
    local mix = gate.mix or 0
    if now - gate.still_since < IDLE_SEC then mix = 0
    elseif mix < 1 then mix = math.min(1, mix + dt / FADE_SEC) end
    gate.mix = mix
    return mix
end

-- Writes P[prefix .. group], each region's fallback weight; groups = group -> main raw keys
-- (Profile.signals.groups), prefix = Profile.FALLBACK_MIX. The regions' state rides on h.
function R.gate(h, P, groups, prefix, now)
    if R.off then return end
    now = now or os.clock()
    h.gates = h.gates or {}
    for group, keys in pairs(groups) do
        local moving = false
        for _, k in ipairs(keys) do
            local v = P[k]
            if v and (v > ACTIVE or v < -ACTIVE) then moving = true; break end
        end
        local gate = h.gates[group] or {}
        h.gates[group] = gate
        P[prefix .. group] = R.fallback_mix(gate, moving, now)
    end
end

return R
