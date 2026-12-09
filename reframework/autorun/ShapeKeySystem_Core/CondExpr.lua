-- ShapeKeySystem: conditional expressions. Game-state rules pick an expression clip that
-- replaces the fcParam expression on the keys it names, with fades.
--
-- File: <src>/conditions/<id>.json (src = user | mods), schema "sks.conditions/1":
--   { name, auto = true,
--     clips  = { <clip id> = { values = { <key> = weight }, fade_in = s, fade_out = s,
--                              groups = [ { group = <key group name>, option = <option name> } ] } },
--     states = [ { clip = <clip id>, exclusive = false, rules = [ { logic = "AND"|"OR", hold = s,
--                                                conditions = [ {type, op, value, band} ] } ] } ] }
-- states are in priority order: every state with a matching rule (or still inside its hold time)
-- plays its clip, and on a key two playing clips both name the upper one wins, so a lower state
-- fills only the keys the states above it leave free. A matching `exclusive` state stops there:
-- the states below it are outranked and fade out. A state with clip = "" is switched off: it is
-- skipped and never outranks the states below it. auto = false pauses the rules. A binding names
-- the set ("conditions").
--
-- Blending: every clip has a weight a (0..1). The playing clips fade in over their fade_in, all
-- others fade out over their own fade_out. A key named by a clip becomes
--   e' = e * (1 - a) + target * a        (e = the fcParam expression weight)
-- applied fading clips first, then the playing ones from the lowest state to the highest. e' then goes through the usual sculpt mix
-- (Sculpt.mix: s + (1 - s) * e') and can still be overridden by other plugins (External). Keys
-- that are not driven by the expression profile count as e = 0 (E.for_key) and go through the
-- same mix, so a clip always remaps on top of the sculpt value (user decision 2026-10-10).
-- Only the master hunter in gameplay; everything fades out while the game gate is closed.
--
-- Linked key group options (clip.groups): a clip also sets the keys of these options to their
-- fixed values, read from the key groups of the edited character's sculpt preset (E.key_groups,
-- set by API) whenever they change. On a key two links share the first link wins, and the clip's
-- own values win over every link. A link the preset lacks adds nothing. The keys play like any
-- clip value (remapped on top of the sculpt value), so a link adds an option, it does not switch
-- the group.

local U = require("ShapeKeySystem_Core.Util")
local Cnd = require("ShapeKeySystem_Core.Conditions")
local TargetIndex = require("ShapeKeySystem_Core.TargetIndex")

local E = {}

E.SCHEMA = "sks.conditions/1"
E.list = {}             -- { id, name, source, path, data }
E.current = nil         -- the set in effect: { id, name, source, data (working copy), dirty }
E.preview = nil         -- clip id forced by the panel ("预览"), or nil

local alpha = {}        -- clip id -> weight
local hold_until = setmetatable({}, { __mode = "k" })   -- rule table -> os.clock deadline
E.playing = nil         -- clip id of the highest playing state (or the preview)
E.playing_set = {}      -- clip ids playing now, highest state first
E.status = {}           -- per state index: "active" | "outranked" | "idle" | "off"
E.status_by = {}        -- per outranked state index: index of the exclusive state above it
E.animating = false     -- some weight is moving (sculpt keys need rewriting)
local last_clock = nil
local slot_cache, slot_cache_for = nil, nil

local active_list, active_data, active_dirty = {}, nil, true
local active_values = {}    -- clip id -> the keys it sets (E.clip_values), for the active clips
local target_indexes = {}   -- clip id -> { src = values table, index }
local last_groups, last_stamp = nil, nil

-- ---------------------------------------------------------------- files
function E.validate(d)
    if type(d) ~= "table" then return false, "not an object" end
    if d.schema ~= nil and d.schema ~= E.SCHEMA then return false, "unsupported schema " .. tostring(d.schema) end
    if d.clips ~= nil and type(d.clips) ~= "table" then return false, "clips must be an object" end
    for id, c in pairs(d.clips or {}) do
        if type(id) ~= "string" or type(c) ~= "table" then return false, "clip " .. tostring(id) end
        for k, v in pairs(c.values or {}) do
            if type(k) ~= "string" or type(v) ~= "number" then return false, "clip " .. id .. ": values must map keys to numbers" end
        end
        for _, f in ipairs({ "fade_in", "fade_out" }) do
            if c[f] ~= nil and type(c[f]) ~= "number" then return false, "clip " .. id .. ": " .. f .. " must be a number" end
        end
        if c.groups ~= nil and type(c.groups) ~= "table" then return false, "clip " .. id .. ": groups must be a list" end
        for _, g in ipairs(c.groups or {}) do
            if type(g) ~= "table" or type(g.group) ~= "string" or type(g.option) ~= "string" then
                return false, "clip " .. id .. ": groups need a group and an option name"
            end
        end
    end
    if d.states ~= nil and type(d.states) ~= "table" then return false, "states must be a list" end
    for i, s in ipairs(d.states or {}) do
        if type(s) ~= "table" or type(s.clip) ~= "string" then return false, "state " .. i .. ": clip must be a string" end
        if s.exclusive ~= nil and type(s.exclusive) ~= "boolean" then return false, "state " .. i .. ": exclusive must be a boolean" end
        for j, r in ipairs(s.rules or {}) do
            if type(r) ~= "table" then return false, "state " .. i .. " rule " .. j end
            for _, c in ipairs(r.conditions or {}) do
                if type(c) ~= "table" or type(c.type) ~= "string" then return false, "state " .. i .. " rule " .. j .. ": condition type" end
            end
        end
    end
    return true
end

-- REFramework's json writes empty tables as null: rebuild the shape after loading
local function normalize(d)
    d.clips = type(d.clips) == "table" and d.clips or {}
    for _, c in pairs(d.clips) do
        c.values = type(c.values) == "table" and c.values or {}
        c.fade_in = tonumber(c.fade_in) or 0.15
        c.fade_out = tonumber(c.fade_out) or 0.3
        c.groups = type(c.groups) == "table" and c.groups or {}
    end
    d.states = type(d.states) == "table" and d.states or {}
    for _, s in ipairs(d.states) do
        s.exclusive = s.exclusive == true
        s.rules = type(s.rules) == "table" and s.rules or {}
        for _, r in ipairs(s.rules) do
            r.conditions = type(r.conditions) == "table" and r.conditions or {}
            for _, c in ipairs(r.conditions) do Cnd.migrate(c) end
            r.logic = (r.logic == "OR") and "OR" or "AND"
            r.hold = tonumber(r.hold) or 0
        end
    end
    if d.auto == nil then d.auto = true end
    return d
end
E.normalize = normalize

-- ---------------------------------------------------------------- linked key group options
-- () -> the edited character's key groups (Sculpt.K.groups) and a value that changes with every
-- edit of them (Sculpt.edit_mark); set by API
E.key_groups = function() return nil, nil end

local merged = setmetatable({}, { __mode = "k" })   -- clip table -> { values, groups, stamp, missing }

local function find_option(groups, link)
    for _, g in ipairs(groups or {}) do
        if g.name == link.group then
            for _, o in ipairs(g.options or {}) do if o.name == link.option then return o end end
            return nil
        end
    end
end

-- the keys a clip sets: its linked options' values, then its own values over them
function E.clip_values(c)
    if not c.groups or #c.groups == 0 then return c.values end
    local groups, stamp = E.key_groups()
    local m = merged[c]
    if m and m.groups == groups and m.stamp == stamp then return m.values end
    local values, missing = {}, {}
    for i, link in ipairs(c.groups) do
        local o = find_option(groups, link)
        if o then
            for k, v in pairs(o.values or {}) do
                if values[k] == nil then values[k] = (tonumber(v) or 0) + 0.0 end
            end
        else
            missing[i] = true
        end
    end
    for k, v in pairs(c.values) do values[k] = v end
    merged[c] = { values = values, groups = groups, stamp = stamp, missing = missing }
    return values
end

-- links of a clip the edited character's key groups lack: { [link index] = true }
function E.missing_links(c)
    E.clip_values(c)
    local m = merged[c]
    return m and m.missing or {}
end

function E.load_all()
    local list = {}
    for _, src in ipairs({ "user", "mods" }) do
        for _, f in ipairs(U.list_json(src .. "\\conditions")) do
            local d = U.load_json(f.path)
            if d and d.deleted ~= true and E.validate(d) then
                local taken = false
                for _, e in ipairs(list) do if e.id == f.base then taken = true end end   -- user wins
                if not taken then
                    list[#list + 1] = { id = f.base, name = d.name or f.base, source = src, path = f.path, data = normalize(d) }
                end
            end
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    E.list = list
    return list
end

function E.find(name)
    if type(name) ~= "string" then return nil end
    for _, e in ipairs(E.list) do if e.id == name or e.name == name then return e end end
end

-- make a set the one in effect (nil = none). keep_edits: same set, keep the working copy
function E.select(name)
    local e = E.find(name)
    if not e then
        if E.current and not E.current.dirty then E.current = nil end
        return false
    end
    if E.current and E.current.id == e.id and E.current.source == e.source then return true end
    E.current = { id = e.id, name = e.name, source = e.source, path = e.path, data = U.copy(e.data), dirty = false }
    slot_cache = nil
    return true
end

function E.new_set(name)
    if U.safe_id(name) == "" then return false, "E_BAD_ARGS", "empty name" end
    local id = U.file_id(name)
    E.current = { id = id, name = name, source = "user", data = normalize({ name = name, auto = true }), dirty = true }
    slot_cache = nil
    return true
end

-- replace the working copy (panel edits); validated
function E.edit(data)
    if not E.current then return false, "E_NOT_FOUND", "no condition set" end
    local ok, msg = E.validate(data)
    if not ok then return false, "E_SCHEMA", msg end
    E.current.data = normalize(U.copy(data))
    E.current.dirty = true
    slot_cache = nil
    return true
end

-- copy a sculpt preset's non-zero merged values into a clip of the working copy, as they are
-- (keys already in the clip are overwritten, the others kept; per-part overrides are not read).
-- Returns the number of keys copied.
function E.import_values(clip, values)
    local c = E.current and E.current.data.clips[clip]
    if not c then return false, "E_NOT_FOUND", "no clip " .. tostring(clip) end
    local n = 0
    for k, v in pairs(type(values) == "table" and values or {}) do
        v = tonumber(v)
        if type(k) == "string" and v and v ~= 0 then c.values[k] = v + 0.0; n = n + 1 end
    end
    if n > 0 then
        E.current.dirty = true
        slot_cache = nil
        active_data = nil
        merged[c] = nil
    end
    return true, nil, nil, n
end

function E.save(as_name)
    local cur = E.current
    if not cur then return false, "E_NOT_FOUND", "no condition set" end
    local name = as_name or cur.name
    if U.safe_id(name) == "" then return false, "E_BAD_ARGS", "empty name" end
    -- the set itself: its user file, or for a mods set a user file of the same id that hides it
    local id = as_name and U.file_id(name) or cur.id
    local path = not as_name and cur.source == "user" and cur.path or U.path("user", "conditions", id .. ".json")
    local d = U.copy(cur.data)
    d.schema, d.name = E.SCHEMA, name
    if not U.save_json(path, d) then return false, "E_IO", "write failed" end
    E.load_all()
    cur.id, cur.name, cur.source, cur.path, cur.dirty = id, name, "user", path, false
    return true, nil, nil, { id = id }
end

function E.revert()
    if not E.current then return false end
    local id = E.current.id
    E.current = nil
    return E.select(id)
end

-- ---------------------------------------------------------------- runtime
local function rule_hits(rule, now)
    if Cnd.eval_rule(rule) then
        if rule.hold > 0 then hold_until[rule] = now + rule.hold end
        return true
    end
    local t = hold_until[rule]
    if t then
        if now < t then return true end
        hold_until[rule] = nil
    end
    return false
end

-- once per update. live: conditions may be evaluated (gameplay, gate open, master hunter);
-- otherwise everything fades out. Returns true when any weight changed.
function E.update(live)
    active_dirty = true
    local now = os.clock()
    local dt = last_clock and math.min(0.1, math.max(0, now - last_clock)) or 0
    last_clock = now
    local cur = E.current
    local data = cur and cur.data
    local set, want_of = E.playing_set, {}
    for i = #set, 1, -1 do set[i] = nil end
    local status = E.status
    for i in pairs(status) do status[i] = nil end
    local status_by = E.status_by
    for i in pairs(status_by) do status_by[i] = nil end
    if data and live then
        local stopped = false   -- index of the exclusive state above that matched
        for i, s in ipairs(data.states) do
            local hit = false
            if s.clip == "" then
                status[i] = "off"
            else
                if data.auto ~= false then
                    for _, r in ipairs(s.rules) do if rule_hits(r, now) then hit = true end end
                end
                if hit and not stopped then
                    status[i] = "active"
                    if not want_of[s.clip] and data.clips[s.clip] then want_of[s.clip] = true; set[#set + 1] = s.clip end
                    if s.exclusive then stopped = i end
                elseif hit then status[i], status_by[i] = "outranked", stopped
                else status[i] = "idle" end
            end
        end
    end
    if E.preview and data and data.clips[E.preview] then
        for i = #set, 1, -1 do set[i] = nil end
        want_of = { [E.preview] = true }
        set[1] = E.preview
    end
    E.playing = set[1]
    local changed = false
    local clips = data and data.clips or {}
    for id, c in pairs(clips) do
        local a = alpha[id] or 0
        local want = want_of[id] and 1 or 0
        if a ~= want then
            local t = (want > a) and c.fade_in or c.fade_out
            local step = (t and t > 0) and (dt / t) or 1
            if want > a then a = math.min(1, a + step) else a = math.max(0, a - step) end
            alpha[id] = a
            changed = true
        end
    end
    for id in pairs(alpha) do
        if not clips[id] then alpha[id] = nil; changed = true end
    end
    -- the key groups changed: a playing clip that links options sets other keys or values now
    local groups, stamp = E.key_groups()
    if groups ~= last_groups or stamp ~= last_stamp then
        last_groups, last_stamp = groups, stamp
        for id, a in pairs(alpha) do
            local c = clips[id]
            if a > 0 and c and c.groups and #c.groups > 0 then changed = true end
        end
    end
    E.animating = changed
    return changed
end

function E.reset()
    active_dirty = true
    for k in pairs(alpha) do alpha[k] = nil end
    E.playing = nil
    for i = #E.playing_set, 1, -1 do E.playing_set[i] = nil end
    last_clock = nil
end

function E.alpha(id) return alpha[id] or 0 end

-- clips with weight: fading ones first, then the playing ones from the lowest state up
-- 更新回调内复用活跃顺序；配置工作副本替换时同时放掉旧名称索引。
local function active_clips()
    local data = E.current and E.current.data
    if active_data ~= data then
        active_data, target_indexes, active_dirty = data, {}, true
    end
    if not active_dirty then return active_list end
    active_dirty = false
    for i = #active_list, 1, -1 do active_list[i] = nil end
    if not data then return active_list end
    local set, in_set = E.playing_set, {}
    for _, id in ipairs(set) do in_set[id] = true end
    for id, a in pairs(alpha) do
        if a > 0 and not in_set[id] and data.clips[id] then active_list[#active_list + 1] = id end
    end
    for i = #set, 1, -1 do
        local id = set[i]
        if (alpha[id] or 0) > 0 and data.clips[id] then active_list[#active_list + 1] = id end
    end
    for id in pairs(active_values) do active_values[id] = nil end
    for _, id in ipairs(active_list) do
        local values = E.clip_values(data.clips[id])
        active_values[id] = values
        local t = target_indexes[id]
        if t and t.src ~= values then target_indexes[id] = nil end
    end
    return active_list
end

local function index_of(id)
    local t = target_indexes[id]
    if not t then
        local values = active_values[id]
        t = { src = values, index = TargetIndex.build(values) }
        target_indexes[id] = t
    end
    return t.index
end

function E.any()
    for _, a in pairs(alpha) do if a > 0 then return true end end
    return false
end

-- expression output: blend clip targets into W (slot weights). resolve(name) -> slot or nil
function E.apply(prog, resolve, W)
    local data = E.current and E.current.data
    if not data then return end
    if slot_cache_for ~= prog then slot_cache, slot_cache_for = nil, prog end
    slot_cache = slot_cache or {}
    for _, id in ipairs(active_clips()) do
        local a = alpha[id]
        for key, target in pairs(active_values[id]) do
            local s = slot_cache[key]
            if s == nil then s = resolve(key) or false; slot_cache[key] = s end
            if s then
                local e = W[s] or 0
                W[s] = e * (1 - a) + target * a
            end
        end
    end
end

-- 捏脸键复用归一化目标索引；渐出片段先混合，当前片段最后混合。
function E.for_key(key_name, e)
    local ids = active_clips()
    if #ids == 0 then return e end
    local n, v = TargetIndex.norm(key_name), e
    for _, id in ipairs(ids) do
        v = TargetIndex.blend(index_of(id), n, v, alpha[id])
    end
    return v
end

function E.targets(out)
    for _, id in ipairs(active_clips()) do
        for name in pairs(index_of(id)) do out[name] = true end
    end
end

return E
