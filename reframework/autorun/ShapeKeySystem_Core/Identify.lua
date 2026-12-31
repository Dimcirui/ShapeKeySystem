-- ShapeKeySystem: finds the sculpt preset and profile that belong to the worn model from its
-- shape key names and from the key groups another plugin asks for. Reads the lists in memory only,
-- writes nothing.

local U       = require("ShapeKeySystem_Core.Util")
local Names   = require("ShapeKeySystem_Core.Names")
local Profile = require("ShapeKeySystem_Core.Profile")
local Presets = require("ShapeKeySystem_Core.Presets")
local Sculpt  = require("ShapeKeySystem_Core.Sculpt")

local I = {}

I.GROUP_FIT = 0.5    -- share of a preset's keys on the mesh it needs when the key groups name it
I.SHAPE_FIT = 0.9    -- the same without key groups
I.SHAPE_KEYS = 10    -- a preset with fewer keys is not told apart by its keys alone
I.MARGIN = 0.02      -- presets closer than this fit equally well
I.PROFILE_HITS = 2

-- the key names of the worn parts as a set, and all of them as a list
local function mesh_keys(parts)
    local set, all = {}, {}
    for _, p in ipairs(parts) do
        for _, n in ipairs(p.names or {}) do
            if n ~= "" then set[Sculpt.key_of(n)] = true; all[#all + 1] = n end
        end
    end
    return set, all
end

-- share of the preset's keys (values, per-part values, key group options) the mesh has, and their count
function I.fit(preset, set)
    local seen, total, hits = {}, 0, 0
    local function count(values)
        for name in pairs(values or {}) do
            local k = Sculpt.key_of(name)
            if not seen[k] then
                seen[k], total = true, total + 1
                if set[k] then hits = hits + 1 end
            end
        end
    end
    count(preset.values)
    for _, values in pairs(preset.overrides or {}) do count(values) end
    for _, g in ipairs(preset.key_groups or {}) do
        for _, o in ipairs(g.options) do count(o.values) end
    end
    return total > 0 and hits / total or 0, total
end

-- groups: {[group name] = option}. Whether the preset has every group; how many options it has too.
local function groups_in(preset, groups)
    local options = 0
    for name, option in pairs(groups) do
        if not Sculpt.resolve_option(preset.key_groups, name, 0) then return false end
        if Sculpt.resolve_option(preset.key_groups, name, option) then options = options + 1 end
    end
    return true, options
end

-- the profile driving the most of these channel names; a tie goes to the one the other extends, then to ARKit
function I.best_profile(all)
    local function extends_from(id, ancestor)
        local seen, e = {}, Profile.registry[id]
        while e and type(e.extends) == "string" and not seen[e.extends] do
            if e.extends == ancestor then return true end
            seen[e.extends] = true
            e = Profile.registry[e.extends]
        end
        return false
    end
    local best, best_n = nil, I.PROFILE_HITS - 1
    for _, e in ipairs(Profile.list) do
        local n = Profile.match_count(e.id, all, Names)
        if n > best_n or (best and n == best_n and not extends_from(e.id, best)
            and (extends_from(best, e.id) or e.id == "arkit")) then best, best_n = e.id, n end
    end
    return best
end

-- presets of the folder, plus the general ones when asked; a user preset hides a mod's of the same name
local function candidates(folder, general)
    local out, taken = {}, {}
    for _, e in ipairs(Presets.sculpt_list) do
        local k = (e.folder or "") .. "\0" .. e.name
        if not taken[k] and (e.folder == folder or (general and e.folder == nil)) then
            taken[k] = true
            out[#out + 1] = e
        end
    end
    return out
end

-- the best row. Among equally good ones the only one that came with a mod (the others are the
-- player's copies of it), else nil.
local function only_best(rows)
    table.sort(rows, function(a, b)
        if a.options ~= b.options then return a.options > b.options end
        if a.fit ~= b.fit then return a.fit > b.fit end
        return a.preset.name < b.preset.name
    end)
    local first, tied, mods = rows[1], 0, {}
    for _, r in ipairs(rows) do
        if r.options == first.options and first.fit - r.fit < I.MARGIN then
            tied = tied + 1
            if r.preset.source == "mods" then mods[#mods + 1] = r.preset end
        end
    end
    if tied == 1 then return first.preset end
    return #mods == 1 and mods[1] or nil
end

local memo, memo_n = {}, 0

-- opts: parts (worn, {id, names, fingerprint}), folder, groups ({[group] = option} another plugin
-- wants), current (the sculpt preset in effect), bound (a binding is in effect), mod (the model's
-- mods binding data). -> preset, "groups" | "shape"; nil = leave things as they are.
function I.pick(opts)
    local groups = opts.groups or {}
    local by_groups = next(groups) ~= nil
    if by_groups and opts.current and groups_in(opts.current, groups) then return nil end
    -- models that several mods share need telling apart; elsewhere the model ID already does it
    local by_shape = not opts.bound and Presets.adapter.scoped_bindings == true
    if not by_groups and not by_shape then return nil end
    local sig = {}
    for _, p in ipairs(opts.parts) do sig[#sig + 1] = p.id .. ":" .. tostring(p.fingerprint) end
    for name, option in pairs(groups) do sig[#sig + 1] = name .. "=" .. tostring(option) end
    table.sort(sig)
    local key = table.concat({ table.concat(sig, "|"), opts.folder, tostring(Presets.sculpt_list), tostring(opts.current),
        tostring(opts.bound), tostring(opts.mod and opts.mod.sculpt) }, "#")
    local hit = memo[key]
    if hit then return hit[1] or nil, hit[2] end
    local set = mesh_keys(opts.parts)
    local rows, found, why = {}, nil, nil
    if by_groups then
        local floor = opts.current and I.fit(opts.current, set) - I.MARGIN or 0
        for _, e in ipairs(candidates(opts.folder, true)) do
            local all, options = groups_in(e, groups)
            local fit = all and I.fit(e, set) or 0
            if all and fit >= I.GROUP_FIT and fit >= floor then rows[#rows + 1] = { preset = e, fit = fit, options = options } end
        end
        found, why = only_best(rows), "groups"
        if not found and opts.mod then
            for _, r in ipairs(rows) do if r.preset.name == opts.mod.sculpt then found = r.preset end end
        end
    end
    if not found and by_shape then
        rows = {}
        for _, e in ipairs(candidates(opts.folder, false)) do
            local fit, total = I.fit(e, set)
            if total >= I.SHAPE_KEYS and fit >= I.SHAPE_FIT then rows[#rows + 1] = { preset = e, fit = fit, options = 0 } end
        end
        found, why = only_best(rows), "shape"
    end
    if memo_n >= 64 then memo, memo_n = {}, 0 end
    memo[key], memo_n = { found or false, why }, memo_n + 1
    return found, why
end

local profile_memo, profile_n = {}, 0

-- The binding to use in place of `binding` (a Presets.resolve_binding result, hit or not) for the
-- worn parts, or nil. The player's own binding for this model stays. In memory only.
function I.binding(binding, parts, groups)
    local part = Presets.primary_part(parts)
    if not part or (binding and binding.hit and binding.own) then return nil end
    local data = binding and binding.hit and binding.data or nil
    local folder = Presets.folder_of(part.id)
    local mods = Presets.resolve_binding(part.id, "mods", part.fingerprint, parts)
    local mod = mods.hit and mods.level == "model" and mods or nil
    local current = data and data.sculpt and Presets.find_sculpt(data.sculpt, binding.folder) or nil
    local preset, why = I.pick({ parts = parts, folder = folder, groups = groups, current = current,
                                 bound = data ~= nil, mod = mod and mod.data })
    if not preset then return nil end
    local res = { part = part.id, base = Presets.binding_base(part.id), level = "model", folder = folder,
                  source = "auto", reason = why, preset = preset, hit = "auto/" .. preset.name, chain = {} }
    if mod and mod.data.sculpt == preset.name then
        res.data = mod.data
    else
        local sig = { tostring(Profile.registry) }
        for _, p in ipairs(parts) do sig[#sig + 1] = tostring(p.fingerprint) end
        local key = table.concat(sig, "|")
        if profile_memo[key] == nil then
            if profile_n >= 64 then profile_memo, profile_n = {}, 0 end
            local _, all = mesh_keys(parts)
            profile_memo[key], profile_n = I.best_profile(all) or false, profile_n + 1
        end
        res.data = { sculpt = preset.name, profile = profile_memo[key] or nil }
    end
    res.chain[1] = { path = res.hit, exists = true, hit = true, auto = why, preset = preset.name, level = "model" }
    for _, e in ipairs(binding and binding.chain or {}) do
        local c = U.copy(e)
        c.hit = false
        res.chain[#res.chain + 1] = c
    end
    return res
end

return I
