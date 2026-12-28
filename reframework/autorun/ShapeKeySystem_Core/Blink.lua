-- A blink spends only the travel still available after the other shapes.
-- The file fit is shared. Values, overrides and scratch weights belong to one target.
local Sculpt = require("ShapeKeySystem_Core.Sculpt")
local Ext = require("ShapeKeySystem_Core.External")
local CondExpr = require("ShapeKeySystem_Core.CondExpr")
local Touch = require("ShapeKeySystem_Core.Touch")
local Hash = require("ShapeKeySystem_Core.NameHash")

local Contact = require("ShapeKeySystem_Core.Contact")
local B = {}
local cache = setmetatable({}, { __mode = "v" })

-- A compound correction (e.g. subtracting a squint) already owns its curve.
-- Accept only a blink signal or a min/max envelope of closure signals and constants.
local function closure(node)
    if not node then return nil end
    if node.s then
        if node.s == "blink.L" or node.s == "blink.R" then return true end
        if node.s == "eyeClose.L" or node.s == "eyeClose.R" then return false end
        return nil
    end
    if node.const ~= nil then return false end
    local args = node.min or node.max
    if not args then return nil end
    local blink = false
    for _, child in ipairs(args) do
        local b = closure(child)
        if b == nil then return nil end
        blink = blink or b
    end
    return blink
end

local function read_fit(t, read, a, b, contact)
    local path = t.mesh:call("getMesh"):call("get_ResourcePath"):gsub("\\", "/"):lower()
    path = path:gsub("^@?/?", ""):gsub("^natives/stm/", ""):gsub("%.mesh%.%d+$", ".mesh")
    local id = table.concat({path, t.channels, a, b, contact and table.concat(contact, "\n") or ""}, "\n")
    local entry = cache[id]
    local data, stamp = read(path, t.channels, a, b, entry and entry.stamp, contact)
    if data == false and entry and entry.stamp == stamp then return entry end
    if type(data) == "function" then entry = { stamp = stamp, poll = data }
    elseif type(data) == "table" then entry = { stamp = stamp, data = data }
    else return end
    cache[id] = entry
    return entry
end

-- File order can differ from renderer order. Reject duplicate, protected or
-- stale channel sets, even if the channel counts still agree.
local function remap(t, names)
    if not names or #names ~= t.channels or #t.names ~= t.channels then return end
    local ids, used, indices = {}, {}, {}
    for i, name in ipairs(names) do
        if name == "" or ids[name] then return end
        ids[name] = i
    end
    local hashes
    for i, name in ipairs(t.names) do
        local id = ids[name]
        if not id and name:match("^#%x%x%x%x%x%x%x%x$") then
            if not hashes then
                hashes = {}
                for k, cn in ipairs(names) do
                    local hash = Hash.label(Hash.hash(cn))
                    if hashes[hash] then return end
                    hashes[hash] = k
                end
            end
            id = hashes[name]
        end
        if not id or used[id] then return end
        used[id], indices[id] = true, i
    end
    return indices
end

local function bind(t, prog, base, driven, read, contacts, eyelids)
    local targets, owned, seen = {}, {}, {}
    for k, slot in ipairs(t.slots) do
        local i = t.idxs[k] + 1
        owned[i] = k
        local channel = prog.channels[slot]
        if eyelids ~= false and channel and not seen[slot] and closure(channel.node) then
            targets[#targets+1] = { slot = slot, k = k, name = t.names[i] }
            seen[slot] = true
        end
    end
    if #targets > 2 then targets = {} end
    local contact = contacts and Contact.request(t, prog)
    if #targets == 0 and not contact then return end
    local entry = read_fit(t, read, targets[1] and targets[1].name or "", targets[2] and targets[2].name or "", contact)
    if entry then return { pending = entry, targets = targets, owned = owned, base = base, driven = driven, contact = contact } end
end

local function finish(t, request)
    local entry = request.pending
    if entry.poll then
        local data = entry.poll()
        if data == nil then return request end
        entry.data, entry.poll = data, nil
    end
    local fit, base, driven = entry.data, request.base, request.driven
    local index = remap(t, fit.names)
    if not index then return end
    local mt = {}
    local plan = { fit = entry, driven = driven, mt = mt, out = setmetatable({}, mt) }
    for e, eye in ipairs(request.targets) do
        local model = fit[e]
        if model then
            eye.gap, eye.expr, eye.manual = math.max(1, model.gap), {}, {}
            for id, coeff in pairs(model.coeff) do
                local i = index[id]
                local k = request.owned[i]
                if k then
                    eye.expr[#eye.expr+1] = { k = k, slot = t.slots[k], coeff = coeff }
                else
                    local name = t.names[i]
                    local key = Sculpt.key_of(name)
                    if base then
                        local value = base[key] or 0
                        eye.gap = eye.gap + value * coeff
                        eye.manual[#eye.manual+1] = { norm = Ext.norm(name), idx = i-1, value = value, coeff = coeff }
                    elseif Sculpt.K.by_name[key] then
                        eye.manual[#eye.manual+1] = { key = Sculpt.K.by_name[key], coeff = coeff }
                    end
                end
            end
            plan[#plan+1] = eye
        end
    end
    if request.contact and fit.contact then
        plan.contact = Contact.prepare(t, request, fit.contact, index)
    end
    if #plan > 0 or plan.contact then return plan end
end

local function resolve(t, request)
    local ok, plan = pcall(finish, t, request)
    if ok then return plan end
end

function B.bind(t, prog, base, driven, contacts, eyelids)
    local native = rawget(_G, "sks_native")
    local read = type(native) == "table" and native.blink_fit
    if not read or not prog then return end
    -- A missing resource, unsupported mesh or older plugin leaves the normal writer intact.
    local ok, request = pcall(bind, t, prog, base, driven, read, contacts, eyelids)
    if ok and request then return resolve(t, request) end
end

local function available(t, plan, eye, out, skip, preview, raws, dynamic)
    local gap = eye.gap
    if plan.driven then
        if raws then
            for _, term in ipairs(eye.manual) do
                local hit = plan.driven[term.norm]
                if hit and hit.mesh == t.mesh and hit.idx == term.idx and raws[hit] ~= nil then
                    gap = gap + term.coeff * (raws[hit] - term.value)
                end
            end
        end
    elseif not dynamic and eye.version == Sculpt.version and eye.preview == preview then
        gap = eye.cached
    else
        for _, term in ipairs(eye.manual) do
            gap = gap + term.coeff * Sculpt.value_for(term.key, t.name, preview)
        end
        if not dynamic then eye.cached, eye.version, eye.preview = gap, Sculpt.version, preview end
    end
    for _, term in ipairs(eye.expr) do
        local slot = term.slot
        local w = out[slot] or 0
        if t.base and not (skip and skip[slot]) then w = Sculpt.mix(t.base[term.k] or 0, w) end
        gap = gap + term.coeff * w
    end
    return gap
end

-- Preserve small motions and the sculpted rest. The slope is continuous at
-- the knee, and a reduced user gain never gets amplified to force closure.
local function compress(w, rest, gap, gain)
    if gap >= 1 or rest >= 1 then return w end
    local cap = math.max(0, (gap - rest) / (1 - rest))
    local full = math.max(cap, math.min(1, gain))
    if w >= full or cap == 0 then return cap end
    local knee = math.min(0.25, cap * 0.5)
    if w <= knee or cap == full then return w end
    local x, left = w - knee, cap - knee
    return knee + x * left / (left * (1 - x / (full - knee)) + x)
end

-- Never feed the corrected weight back into smoothing or another mesh.
function B.adjust(t, out, skip, gains, preview, raws)
    local plan = t.blink
    if plan and plan.pending then
        plan = resolve(t, plan)
        t.blink = plan
    end
    if not plan or plan.pending then return out end
    local changed, dynamic = false, nil
    for i = 1, #plan do
        local eye = plan[i]
        local slot = eye.slot
        local w = out[slot] or 0
        local value = w
        if w > 0 and not (skip and skip[slot]) then
            if dynamic == nil then dynamic = not plan.driven and (Ext.any() or CondExpr.any() or Touch.any()) end
            local gap = available(t, plan, eye, out, skip, preview, raws, dynamic)
            local rest = t.base and t.base[eye.k] or 0
            value = compress(w, rest, gap, gains and gains[slot] or 1)
        end
        plan.out[slot] = value
        if value ~= w then changed = true end
    end
    if changed then plan.mt.__index = out; out = plan.out end
    if plan.contact then return Contact.adjust(t, plan.contact, out, skip, preview, raws) end
    return out
end

return B
