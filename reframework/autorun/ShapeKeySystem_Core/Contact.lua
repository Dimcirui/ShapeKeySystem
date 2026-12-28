-- Limit only the existing expression that causes contact. The solver reads
-- the final mesh pose, but cannot change sculpt, jaw opening or external writes.
local Sculpt = require("ShapeKeySystem_Core.Sculpt")
local Ext = require("ShapeKeySystem_Core.External")
local CondExpr = require("ShapeKeySystem_Core.CondExpr")
local Touch = require("ShapeKeySystem_Core.Touch")
local C = {}

local by_signal = {
    ["press.L"]=1, ["press.R"]=1, ["lipsTogether.L"]=1, ["lipsTogether.R"]=1,
    upperLipRoll=1, lowerLipRoll=1, chinRaise=1, jawForward=2,
    ["browDown.L"]=3, ["browBring.L"]=3, ["browDown.R"]=4, ["browBring.R"]=4,
}
local by_name = {
    mouthclose=1, mouthpressleft=1, mouthpressright=1, mouthrolllower=1, mouthrollupper=1,
    mouthshruglower=1, jawforward=2, browdownleft=3, browdownright=4,
}

function C.request(t, prog)
    local keys = {"", "", "", groups={}}
    local ranks = {}
    for k, slot in ipairs(t.slots) do
        local c = prog.channels[slot]
        if c then
            local signal = c.node and c.node.s
            local name = Ext.norm(c.name)
            local group = by_name[name] or by_signal[signal]
            local seed
            if name == "jawopen" or signal == "jawOpen" then
                seed = 1
            elseif group then
                keys.groups[slot] = group
                if group >= 3 then seed = group - 1 end
            end
            if seed then
                local actual = t.names[t.idxs[k] + 1]
                local rank = Ext.norm(Sculpt.key_of(actual)) == name and 2 or 0
                if signal == "browDown.L" or signal == "browDown.R" or by_name[name] then rank = rank + 1 end
                if rank > (ranks[seed] or -1) then keys[seed], ranks[seed] = actual, rank end
            end
        end
    end
    if keys[1] ~= "" and next(keys.groups) then return keys end
end

function C.prepare(t, request, fit, index)
    local mt = {}
    local p = { solve=fit.solve, driven=request.driven, expr={}, manual={}, by_norm={},
        values={}, groups={}, delta={}, editable={}, scales={}, mt=mt, view=setmetatable({}, mt),
        active={}, previous={} }
    for id in pairs(fit.channels) do
        local i = index[id]
        local k = request.owned[i]
        if k then
            local slot = t.slots[k]
            local g = request.contact.groups[slot]
            if (g == 2 and fit.teeth == 0) or (g and g >= 3 and fit.brows == 0) then g = nil end
            p.expr[#p.expr+1] = { id=id, k=k, slot=slot, group=g }
            if g then p.groups[id], p.editable[slot] = g, g end
        else
            local name = t.names[i]
            local key = Sculpt.key_of(name)
            if request.base then
                local value = request.base[key] or 0
                p.values[id] = value
                p.manual[#p.manual+1] = { id=id, norm=Ext.norm(name), idx=i-1, value=value }
            elseif Sculpt.K.by_name[key] then
                local item = { id=id, key=Sculpt.K.by_name[key] }
                p.manual[#p.manual+1] = item
                local norm = Ext.norm(key)
                local list = p.by_norm[norm] or {}
                list[#list+1], p.by_norm[norm] = item, list
            end
        end
    end
    if next(p.editable) and type(p.solve) == "function" then return p end
end

-- Cache static terms. Refresh just the active/manual overrides and those
-- released since the last solve, even after an interval with no expression.
local function manual(t, p, preview, raws)
    local changed = false
    if p.driven then
        if raws or p.had_raw then
            for _, m in ipairs(p.manual) do
                local hit = p.driven[m.norm]
                local w = m.value
                if raws and hit and hit.mesh == t.mesh and hit.idx == m.idx then w = raws[hit] or w end
                if p.values[m.id] ~= w then p.values[m.id], changed = w, true end
            end
        end
        p.had_raw = raws ~= nil
        return changed
    end
    local current, prev = p.active, p.previous
    for name in pairs(current) do current[name] = nil end
    for name in pairs(Ext.entries) do current[name] = true end
    if CondExpr.any() then CondExpr.targets(current) end
    if Touch.any() then Touch.targets(current) end
    if p.version ~= Sculpt.version or p.preview ~= preview then
        for _, m in ipairs(p.manual) do
            p.values[m.id] = Sculpt.value_for(m.key, t.name, preview)
        end
        p.version, p.preview, changed = Sculpt.version, preview, true
    else
        for name in pairs(current) do prev[name] = true end
        for name in pairs(prev) do
            local items = p.by_norm[name]
            if items then
                for _, m in ipairs(items) do
                    local w = Sculpt.value_for(m.key, t.name, preview)
                    if p.values[m.id] ~= w then p.values[m.id], changed = w, true end
                end
            end
        end
    end
    p.active, p.previous = prev, current
    return changed
end

function C.adjust(t, p, out, skip, preview, raws)
    local wanted = false
    for slot in pairs(p.editable) do
        if (out[slot] or 0) > 0 and not (skip and skip[slot]) then wanted = true; break end
    end
    if not wanted then return out end
    local dirty = manual(t, p, preview, raws)
    for _, m in ipairs(p.expr) do
        local slot, id = m.slot, m.id
        local w = out[slot] or 0
        local held = skip and skip[slot]
        local rest = t.base and t.base[m.k] or 0
        local value = held and w or Sculpt.mix(rest, w)
        local delta = m.group and not held and w > 0 and value - math.max(0, rest) or 0
        if value ~= p.values[id] or delta ~= p.delta[id] then
            p.values[id], p.delta[id], dirty = value, delta, true
        end
    end
    local s = p.scales
    if dirty then s[1],s[2],s[3],s[4] = p.solve(p.values, p.groups, p.delta) end
    local changed = false
    for slot, group in pairs(p.editable) do
        local w, factor = out[slot] or 0, s[group]
        if factor and factor >= 0 and factor < 1 and w > 0 and not (skip and skip[slot]) then
            p.view[slot], changed = w * factor, true
        else
            p.view[slot] = nil
        end
    end
    if not changed then return out end
    p.mt.__index = out
    return p.view
end
return C
