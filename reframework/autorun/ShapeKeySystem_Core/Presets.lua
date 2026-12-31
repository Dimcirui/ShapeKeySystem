-- ShapeKeySystem: parent presets (bindings) and sculpt presets on disk.
-- Layout (reframework/data/ShapeKeySystem), mods/ read-only, user/ the only place we write:
--   <src>/default.json                     global default binding
--   <src>/sculpt/*.json                    general sculpt presets (not tied to one model)
--   <src>/<model>/<representative>.json    the model's binding, e.g. mods/ch03_012_001/ch03_012_0012.json
--   <src>/<model>/sculpt/*.json            sculpt presets that belong to that model
-- Profiles stay global (builtin/, mods/profiles, user/profiles; see Profile.lua).
--
-- A character has one binding: the one of its primary model (P.primary_part; the body's model when
-- parts of several models are worn). Lookup for model M with representative R (Wilds: the slot-2
-- part, ch03_012_0012): 1. R's file, 2. default.json; each step tries user/ then mods/.
-- Several mods may use the same model, so user/ keeps one binding per mod: R.json, then R@<id>.json.
-- "made_for" = {mod = sculpt preset the mod's own binding names, parts = {part = {channel names}}}
-- tells whose it is; only the file made for the worn model applies (P.match_own). A user file without
-- it (earlier versions, written by hand) gives way to a valid mods binding unless it plainly belongs
-- to the same mod.
-- A mods binding may carry "fingerprints": {part: hash}; when a worn mesh's channel fingerprint
-- differs, the file is stale (left by a mod whose mesh was later overwritten by another mod) and
-- is skipped. "global" is ignored.
-- A binding's sculpt name is looked up in its own model folder first, then among the general ones.
-- REFramework Lua cannot delete files reliably, so "deleting" a user file writes a tombstone
-- { "deleted": true }; tombstoned files are treated as missing.

local U = require("ShapeKeySystem_Core.Util")

local P = {}

P.BINDING_SCHEMA = "sks.binding/1"
P.SCULPT_SCHEMA = "sks.sculpt/1"

-- 扫描时按路径记住读过的绑定文件（含不存在的）：扫描要按部件把同几个位置查好几遍，过场切段时
-- 猎人和其他角色又接连扫描，逐个读盘会多花几十毫秒。记下的内容只在 begin_batch / end_batch 之间
-- 使用，保留 CACHE_SEC 秒；SKS 自己写文件和手动重扫时作废，玩家在游戏外改的文件至多
-- CACHE_SEC 秒后的扫描就能看到。调用方拿到的是副本。
P.CACHE_SEC = 10
local json_cache, cache_until, in_batch = nil, 0, false
local own_memo = {}   -- P.match_own results of the scan in progress; any write clears it

function P.begin_batch()
    local now = os.clock()
    if not json_cache or now >= cache_until then json_cache, cache_until = {}, now + P.CACHE_SEC end
    in_batch, own_memo = true, {}
end
function P.end_batch() in_batch = false end
function P.forget_files() json_cache, own_memo = nil, {} end

local function live_json(path)
    local cache = in_batch and json_cache or nil
    local data = cache and cache[path]
    if data == nil then
        data = U.load_json(path)
        if not data or data.deleted == true then data = false end
        if cache then cache[path] = data end
    end
    return data and U.copy(data) or nil
end

-- model a part belongs to, slot, and the part that represents the model: the adapter's naming
-- (`P.adapter`); nil when the game has none or the part does not follow it
P.adapter = {}   -- set by SKS.init
function P.model_of(part)
    local f = P.adapter.model_of
    if not f then return nil end
    return f(part)
end

function P.representative_of(part)
    local f = P.adapter.representative_of
    return f and f(part) or nil
end

-- folder of a part's bindings: its model, or the part ID itself when the adapter names no model
function P.folder_of(part)
    return P.model_of(part) or U.safe_id(part)
end

-- relative file path and the short form shown in the UI
-- stem: another file of the same model (R@<id>)
local function binding_file(source, part_or_default, stem)
    if part_or_default == "default" then
        return U.path(source, "default.json"), source .. "/default.json"
    end
    local folder = P.folder_of(part_or_default)
    local base = stem or U.safe_id(part_or_default)
    return U.path(source, folder, base .. ".json"), source .. "/" .. folder .. "/" .. base .. ".json"
end

local function sculpt_file(source, folder, id)
    if folder then return U.path(source, folder, "sculpt", id .. ".json") end
    return U.path(source, "sculpt", id .. ".json")
end

-- ---------------------------------------------------------------- validation
local function check_values(t, what)
    if t == nil then return true end
    if type(t) ~= "table" then return false, what .. " must be an object" end
    for k, v in pairs(t) do
        if type(k) ~= "string" or type(v) ~= "number" then return false, what .. " must map names to numbers" end
    end
    return true
end

function P.validate_binding(d)
    if type(d) ~= "table" then return false, "not an object" end
    if d.schema ~= nil and d.schema ~= P.BINDING_SCHEMA then return false, "unsupported schema " .. tostring(d.schema) end
    for _, k in ipairs({ "part", "profile", "sculpt", "conditions", "drivers" }) do
        if d[k] ~= nil and type(d[k]) ~= "string" then return false, k .. " must be a string" end
    end
    if d.global ~= nil and type(d.global) ~= "boolean" then return false, "global must be true / false" end
    if d.fingerprints ~= nil then
        if type(d.fingerprints) ~= "table" then return false, "fingerprints must be an object" end
        for k, v in pairs(d.fingerprints) do
            if type(k) ~= "string" or type(v) ~= "string" then return false, "fingerprints must map part IDs to strings" end
        end
    end
    local g = d.gains
    if g ~= nil then
        if type(g) ~= "table" then return false, "gains must be an object" end
        for _, k in ipairs({ "master_gain", "gaze_gain", "smoothing" }) do
            if g[k] ~= nil and type(g[k]) ~= "number" then return false, "gains." .. k .. " must be a number" end
        end
        if g.for_profile ~= nil and type(g.for_profile) ~= "string" then return false, "gains.for_profile must be a string" end
        local ok, msg = check_values(g.region_gains, "gains.region_gains"); if not ok then return false, msg end
        ok, msg = check_values(g.bone_gains, "gains.bone_gains"); if not ok then return false, msg end
        ok, msg = check_values(g.channel_gains, "gains.channel_gains"); if not ok then return false, msg end
    end
    local mf = d.made_for
    if mf ~= nil then
        if type(mf) ~= "table" or (mf.mod ~= nil and type(mf.mod) ~= "string")
            or (mf.parts ~= nil and type(mf.parts) ~= "table") then return false, "made_for must be an object" end
        for k, names in pairs(mf.parts or {}) do
            if type(k) ~= "string" or type(names) ~= "table" then return false, "made_for.parts must map part IDs to names" end
        end
    end
    local e = d.eyes
    if e ~= nil then
        if type(e) ~= "table" then return false, "eyes must be an object" end
        local ok, msg = check_values(e.full_deg, "eyes.full_deg"); if not ok then return false, msg end
        for _, k in ipairs({ "invert", "sets" }) do
            if e[k] ~= nil then
                if type(e[k]) ~= "table" then return false, "eyes." .. k .. " must be an object" end
                for kk, v in pairs(e[k]) do
                    if type(kk) ~= "string" or type(v) ~= "boolean" then return false, "eyes." .. k .. " must map names to booleans" end
                end
            end
        end
        if e.neutral ~= nil then
            if type(e.neutral) ~= "table" then return false, "eyes.neutral must be an object" end
            for side, pose in pairs(e.neutral) do
                if (side ~= "L" and side ~= "R") or type(pose) ~= "table" then return false, "invalid eye neutral side" end
                for axis, value in pairs(pose) do
                    if (axis ~= "yaw" and axis ~= "pitch") or type(value) ~= "number"
                        or value ~= value or math.abs(value) == math.huge then return false, "invalid eye neutral angle" end
                end
            end
        end
    end
    return true
end

-- key groups of a sculpt preset (Sculpt.lua "key groups"); empty tables come back from REFramework's
-- json as null. Options of one group may share a key, and so may groups (the higher one wins).
P.MAX_KEY_OPTIONS = 8
local function check_key_groups(groups)
    if groups == nil then return true end
    if type(groups) ~= "table" then return false, "key_groups must be a list" end
    local names = {}
    for gi, g in ipairs(groups) do
        if type(g) ~= "table" or type(g.name) ~= "string" or g.name == "" then return false, "key_groups[" .. gi .. "] needs a name" end
        if names[g.name] then return false, "key group named twice: " .. g.name end
        names[g.name] = true
        local options = g.options or {}
        if type(options) ~= "table" or #options > P.MAX_KEY_OPTIONS then
            return false, string.format("key group %s: options must be a list of at most %d", g.name, P.MAX_KEY_OPTIONS)
        end
        local v = math.tointeger(g.value or 0)
        if not v or v < 0 or v > #options then return false, "key group " .. g.name .. ": value out of range" end
        for oi, o in ipairs(options) do
            if type(o) ~= "table" or type(o.name) ~= "string" then return false, "key group " .. g.name .. ": option " .. oi .. " needs a name" end
            local ok, msg = check_values(o.values, "key group " .. g.name .. "." .. o.name); if not ok then return false, msg end
        end
    end
    return true
end

-- the groups as Sculpt keeps them: every list and value present, value an integer
local function normal_key_groups(groups)
    local out = {}
    for _, g in ipairs(groups or {}) do
        local options = {}
        for i, o in ipairs(g.options or {}) do
            local values = {}
            for key, v in pairs(o.values or {}) do values[key] = v + 0.0 end
            options[i] = { name = o.name, values = values }
        end
        out[#out + 1] = { name = g.name, value = math.tointeger(g.value or 0), options = options }
    end
    return out
end

function P.validate_sculpt(d)
    if type(d) ~= "table" then return false, "not an object" end
    if d.schema ~= nil and d.schema ~= P.SCULPT_SCHEMA then return false, "unsupported schema " .. tostring(d.schema) end
    if d.name ~= nil and type(d.name) ~= "string" then return false, "name must be a string" end
    local ok, msg = check_values(d.values, "values"); if not ok then return false, msg end
    if d.overrides ~= nil then
        if type(d.overrides) ~= "table" then return false, "overrides must be an object" end
        for part, vals in pairs(d.overrides) do
            ok, msg = check_values(vals, "overrides." .. tostring(part)); if not ok then return false, msg end
        end
    end
    if d.target ~= nil and type(d.target) ~= "table" then return false, "target must be an object" end
    ok, msg = check_key_groups(d.key_groups); if not ok then return false, msg end
    return true
end

-- ---------------------------------------------------------------- bindings
-- One binding covers a whole model: its file is the representative part's
-- (<src>/<model>/<representative>.json), or the part's own when the adapter names no model.
-- Files of other parts (<model>/<part>.json, written by earlier versions) take no part in the lookup.

-- the file base that binds a part: its model's representative, else the part itself
function P.binding_base(part)
    return P.representative_of(part) or part
end

-- ---- whose a user binding is
P.SAME_MOD = 0.5      -- overlap of the channel names that still counts as the same mod's model
P.SAME_MODEL = 0.8    -- the same when no mod binding names a sculpt preset
P.IDENTICAL = 0.98    -- the same when only one of the two is known to come with a mod

-- extra user bindings, by base: { [base] = { {path, shown, data, sets}, ... } }; read with the
-- sculpt presets and kept up to date by the writers below
P.own_files = {}

local function name_sets(made_for)
    local out = {}
    for part, names in pairs(made_for and made_for.parts or {}) do
        local set, n = {}, 0
        for _, name in ipairs(names) do
            if not set[name] then set[name] = true; n = n + 1 end
        end
        out[part] = { set = set, n = n }
    end
    return out
end

local function own_entry(path, shown, data)
    return { path = path, shown = shown, data = data, sets = name_sets(data.made_for) }
end

-- common / all channel names over the parts both sides have; nil without such a part
local function overlap(sets, worn)
    local inter, union = 0, 0
    for _, p in ipairs(worn) do
        local s = sets[p.id]
        if s and p.names then
            local seen = {}
            for _, name in ipairs(p.names) do
                if name ~= "" and not seen[name] then
                    seen[name], union = true, union + 1
                    if s.set[name] then inter = inter + 1 end
                end
            end
            local common = 0
            for name in pairs(s.set) do if seen[name] then common = common + 1 end end
            union = union + s.n - common
        end
    end
    return union > 0 and inter / union or nil
end

-- the sculpt preset the model's own mod binding names, and that binding
local function mod_of(part, fingerprint, siblings)
    local m = P.resolve_binding(part, "mods", fingerprint, siblings)
    if not (m.hit and m.level == "model") then return nil, nil end
    return m.data.sculpt, m
end

-- how well a stamped entry fits the worn parts: overlap, or nil when it was made for another mod
local function own_score(entry, worn, mod)
    local made = entry.data.made_for
    local o = overlap(entry.sets, worn)
    if made.mod and mod then
        if made.mod ~= mod then return nil end
        o = o or 1
        return o >= P.SAME_MOD and o or nil
    end
    local need = (made.mod or mod) and P.IDENTICAL or P.SAME_MODEL
    return o and o >= need and o or nil
end

-- What a player reads as the owner of a user binding; nil when the file does not say.
function P.owner_label(data)
    local made = data and data.made_for
    return made and (made.mod or data.sculpt or data.profile) or nil
end

-- the user file made for the worn model: entry, or nil. list: every user file of the base.
function P.match_own(base, worn, mod)
    local key
    if in_batch then
        local ids = {}
        for i, p in ipairs(worn) do ids[i] = p.id .. ":" .. tostring(p.fingerprint) end
        key = base .. "|" .. tostring(mod) .. "|" .. table.concat(ids, "|")
        if own_memo[key] ~= nil then return own_memo[key] or nil end
    end
    local list, best, best_o = {}, nil, nil
    local path, shown = binding_file("user", base)
    local main = live_json(path)
    if main and P.validate_binding(main) and main.made_for then list[1] = own_entry(path, shown, main) end
    for _, e in ipairs(P.own_files[base] or {}) do list[#list + 1] = e end
    for _, e in ipairs(list) do
        local o = own_score(e, worn, mod)
        if o and (not best_o or o > best_o) then best, best_o = e, o end
    end
    if key then own_memo[key] = best or false end
    return best
end

-- a preset made for another model: hardly any of its keys are on the worn parts
local function foreign_preset(sp, worn)
    local has, total, hits = {}, 0, 0
    for _, p in ipairs(worn) do
        for _, name in ipairs(p.names or {}) do has[name:match("([^%.]+)$") or name] = true end
    end
    for name in pairs(sp.values) do
        total = total + 1
        if has[name:match("([^%.]+)$") or name] then hits = hits + 1 end
    end
    return next(has) ~= nil and total >= 10 and hits < total * 0.05
end

-- a user file without made_for: does it apply to the worn model? mods: the valid mods binding.
-- false comes with the reason shown in the lookup list.
local function legacy_applies(data, folder, worn, mods)
    local sp = data.sculpt and P.find_sculpt(data.sculpt, folder)
    if mods then
        if data.sculpt and data.sculpt == mods.data.sculpt then return true end
        if not data.sculpt and not mods.data.sculpt and data.profile == mods.data.profile then return true end
        for _, p in ipairs(worn) do
            if sp and sp.channel_hash and sp.channel_hash == p.fingerprint then return true end
        end
        return false, "没有记录属于哪个 mod，已改用 mod 自带的绑定"
    end
    if sp and P.adapter.scoped_bindings and foreign_preset(sp, worn) then
        return false, "没有记录属于哪个 mod，捏脸配置和当前模型对不上"
    end
    return true
end

-- Returns { part, chain = {{path, exists, hit, level, error?, note?, owner?, outdated?}}, hit = shown path?, source?, data?,
--           base? (representative part ID, or "default"), level?, folder?, own? }
-- own: a user binding stamped for this model. note: why a file that is fine does not apply; owner:
-- whose binding a user file is; outdated: a user file without made_for that gave way.
-- level: "model" / "default".
-- only_source = "mods": the chain a mod alone defines (the defaults for reset / A-B preview).
-- fingerprint: the worn mesh's channel fingerprint for this part; siblings: the other worn parts
-- ({id, fingerprint}). A mods file whose fingerprints disagree with any worn part of the model is stale.
local function resolve(part, only_source, fingerprint, siblings)
    local base = P.binding_base(part)
    local steps = { { base = base, level = "model" }, { base = "default", level = "default" } }
    local worn = { [part] = fingerprint }
    local folder = P.folder_of(part)
    for _, s in ipairs(siblings or {}) do
        if s.id ~= part and P.folder_of(s.id) == folder then worn[s.id] = s.fingerprint end
    end
    local res = { part = part, chain = {} }
    local own, mods, worn_list
    if only_source ~= "mods" then
        worn_list = {}
        for _, s in ipairs(siblings or {}) do
            if P.folder_of(s.id) == folder then worn_list[#worn_list + 1] = s end
        end
        local mod
        mod, mods = mod_of(part, fingerprint, siblings)
        own = P.match_own(base, worn_list, mod)
    end
    local sources = only_source and { only_source } or { "user", "mods" }
    local checks = {}
    -- scoped adapters (several actors) let any user file win over a mod's
    if P.adapter.scoped_bindings then
        for _, source in ipairs(sources) do
            for _, step in ipairs(steps) do checks[#checks+1] = {step, source} end
        end
    else
        for _, step in ipairs(steps) do
            for _, source in ipairs(sources) do checks[#checks+1] = {step, source} end
        end
    end
    -- the other user files of the model, right after its main one; the one that applies leads
    local main_shown = select(2, binding_file("user", base))
    if own and own.shown ~= main_shown then table.insert(checks, 1, { steps[1], "user", own }) end
    if not only_source then
        for i, check in ipairs(checks) do
            if check[1].level == "model" and check[2] == "user" and not check[3] then
                local n = i
                for _, e in ipairs(P.own_files[base] or {}) do
                    if not own or e.path ~= own.path then n = n + 1; table.insert(checks, n, { steps[1], "user", e }) end
                end
                break
            end
        end
    end
    for _, check in ipairs(checks) do
        local step, source, extra = check[1], check[2], check[3]
        local path, shown = binding_file(source, step.base)
        if extra then path, shown = extra.path, extra.shown end
        local data = live_json(path)
        local entry = { path = shown, exists = data ~= nil, hit = false, level = step.level }
        local personal = source == "user" and step.level == "model"
        local skip = false
        if data and personal and not only_source then
            entry.owner = P.owner_label(data)
            if data.made_for then
                skip = not own or own.shown ~= shown
                if skip and not res.hit then entry.note = "是另一个 mod 的保存" end
            elseif P.validate_binding(data) then
                local applies, why = legacy_applies(data, folder, worn_list, mods)
                if not applies then skip, entry.outdated, entry.note = true, true, why end
            end
        end
        if data and not res.hit and not skip then
            local ok, msg = P.validate_binding(data)
            local fps = type(data.fingerprints) == "table" and data.fingerprints or nil
            if ok and source == "mods" and fps then
                for id, fp in pairs(worn) do
                    if fp and fps[id] and fps[id] ~= fp then
                        ok, msg = false, "通道指纹不符（可能是被覆盖的旧 mod 留下的），已跳过"
                    end
                end
            end
            if ok then
                entry.hit = true
                res.hit, res.source, res.data, res.base, res.level = shown, source, data, step.base, step.level
                res.folder = step.base ~= "default" and P.folder_of(step.base) or nil
                res.own = personal and data.made_for ~= nil or nil
                data.made_for = nil   -- long; only the matching above needs it
            else
                entry.error = msg
            end
        end
        res.chain[#res.chain + 1] = entry
    end
    return res
end

-- The part whose model binds the whole character: a worn representative part (the one with the
-- most channels when several are worn), else a part of the model with the most channels in total.
-- parts: {id, n}; nil when empty.
function P.primary_part(parts)
    local rep_best
    local total, best_of = {}, {}
    for _, p in ipairs(parts or {}) do
        local n = p.n or 0
        if P.representative_of(p.id) == p.id and (not rep_best or n > (rep_best.n or 0)) then rep_best = p end
        local f = P.folder_of(p.id)
        total[f] = (total[f] or 0) + n
        if not best_of[f] or n > (best_of[f].n or 0) then best_of[f] = p end
    end
    if rep_best then return rep_best end
    local pick, most
    for _, p in ipairs(parts or {}) do
        local f = P.folder_of(p.id)
        if not most or total[f] > most then pick, most = best_of[f], total[f] end
    end
    return pick
end

-- Part files left by earlier versions for the worn parts: {part, source, path (shown)}, user first.
function P.legacy_bindings(parts)
    local out, seen = {}, {}
    for _, source in ipairs({ "user", "mods" }) do
        for _, p in ipairs(parts or {}) do
            local id = p.id
            if not seen[source .. id] and P.binding_base(id) ~= id then
                seen[source .. id] = true
                local path, shown = binding_file(source, id)
                if live_json(path) then out[#out + 1] = { part = id, source = source, path = shown } end
            end
        end
    end
    return out
end

-- Outside a scan each call reads from disk, every file once.
function P.resolve_binding(part, only_source, fingerprint, siblings)
    if in_batch then return resolve(part, only_source, fingerprint, siblings) end
    local cache, memo = json_cache, own_memo
    json_cache, own_memo, in_batch = {}, {}, true
    local ok, res = pcall(resolve, part, only_source, fingerprint, siblings)
    json_cache, own_memo, in_batch = cache, memo, false
    if not ok then error(res, 0) end
    return res
end

function P.read_binding(source, base)
    return live_json((binding_file(source, base)))
end

-- the user file a binding for the worn model goes to: the one already made for it, else the
-- model's main file when that is free or is the one in effect, else a new R@<id>.json
local function own_path(base, worn, made_for)
    local mod, mods = mod_of(worn[1].id, worn[1].fingerprint, worn)
    local own = P.match_own(base, worn, mod)
    if own then return own.path, own.shown end
    local path, shown = binding_file("user", base)
    local main = live_json(path)
    if not main or (not main.made_for and legacy_applies(main, P.folder_of(base), worn, mods)) then return path, shown end
    local names = {}
    for part, list in pairs(made_for.parts) do names[#names + 1] = part .. ":" .. table.concat(list, ",") end
    table.sort(names)
    local stem = base .. "@" .. U.file_id(made_for.mod or U.fnv(table.concat(names, "|")))
    local taken = {}
    for _, e in ipairs(P.own_files[base] or {}) do taken[e.path:lower()] = true end
    local id, n = stem, 1
    while true do
        path, shown = binding_file("user", base, id)
        if not taken[path:lower()] then return path, shown end
        n = n + 1
        id = stem .. "-" .. n
    end
end

-- keep P.own_files in step with a file just written; data nil = deleted
local function remember_own(base, path, shown, data)
    own_memo = {}
    if path == (binding_file("user", base)) then return end
    local list = P.own_files[base] or {}
    P.own_files[base] = list
    for i = #list, 1, -1 do if list[i].path == path then table.remove(list, i) end end
    if data then list[#list + 1] = own_entry(path, shown, U.copy(data)) end
end

-- base: a part ID (written to user/<model>/<part>.json) or "default" (user/default.json).
-- worn: the parts it is made for ({id, fingerprint, names}); the file is then stamped with them and
-- goes to that model's own file, leaving the bindings of other mods alone.
function P.write_binding(base, data, worn)
    data.schema = P.BINDING_SCHEMA
    data.made_for = nil
    local folder, mine = P.folder_of(base), {}
    for _, p in ipairs(base ~= "default" and worn or {}) do
        if P.folder_of(p.id) == folder then mine[#mine + 1] = p end
    end
    if #mine > 0 then
        local parts = {}
        for _, p in ipairs(mine) do
            local names = {}
            for _, name in ipairs(p.names or {}) do if name ~= "" then names[#names + 1] = name end end
            if #names > 0 then parts[p.id] = names end
        end
        data.made_for = { mod = (mod_of(mine[1].id, mine[1].fingerprint, mine)), parts = parts }
    end
    if base ~= "default" then data.part = base end
    local ok, msg = P.validate_binding(data)
    if not ok then return false, "E_SCHEMA", msg end
    local path, shown = binding_file("user", base)
    if data.made_for then path, shown = own_path(base, mine, data.made_for) end
    if json_cache then json_cache[path] = nil end
    if not U.save_json(path, data) then return false, "E_IO", "write failed" end
    remember_own(base, path, shown, data)
    return true, nil, nil, { path = shown }
end

function P.user_binding_exists(base)
    return live_json((binding_file("user", base))) ~= nil
end

function P.tombstone_binding(base)
    own_memo = {}
    local path = binding_file("user", base)
    if json_cache then json_cache[path] = nil end
    return U.save_json(path, { deleted = true })
end

-- drop the user files that apply to the worn parts, until none does; false = there was none
function P.tombstone_own(part, worn)
    local fingerprint
    for _, p in ipairs(worn) do if p.id == part then fingerprint = p.fingerprint end end
    local base, dropped = P.binding_base(part), false
    for _ = 1, 32 do
        local r = P.resolve_binding(part, nil, fingerprint, worn)
        if not (r.hit and r.source == "user" and r.level == "model") then break end
        local path = P.user_path(base, r.hit)
        if json_cache then json_cache[path] = nil end
        if not path or not U.save_json(path, { deleted = true }) then return nil end
        remember_own(base, path, r.hit, nil)
        dropped = true
    end
    return dropped
end

-- the file of a user binding of the base shown as `shown`; nil when it is not one
function P.user_path(base, shown)
    local path, main = binding_file("user", base)
    if shown == main then return path end
    for _, e in ipairs(P.own_files[base] or {}) do if e.shown == shown then return e.path end end
    return nil
end

function P.read_user_binding(base, shown)
    local path = P.user_path(base, shown)
    return path and live_json(path) or nil
end

local function load_own(paths)
    P.own_files = {}
    local found = {}
    for p in pairs(paths) do
        local folder, base, id = p:match("^ShapeKeySystem\\user\\([^\\]+)\\([^\\@]+)@([^\\]+)%.json$")
        if folder then found[#found + 1] = { path = p, folder = folder, base = base, id = id } end
    end
    table.sort(found, function(a, b) return a.path < b.path end)
    for _, f in ipairs(found) do
        local data = live_json(f.path)
        if data and P.folder_of(f.base) == f.folder and P.validate_binding(data) and data.made_for then
            local path, shown = binding_file("user", f.base, f.base .. "@" .. f.id)
            remember_own(f.base, path, shown, data)
        end
    end
end

-- ---------------------------------------------------------------- sculpt presets
-- list entries: { id, name, source, folder (model or nil = general), path, target_part,
--                 channel_hash, values, overrides }; user before mods, general before folders
P.sculpt_list = {}
P.names_rev = P.sculpt_list   -- another table whenever the presets may name other keys

-- P.sculpt_errors: { path, id, msg } of the files left out of the list because they are invalid
function P.load_sculpt()
    json_cache, own_memo = nil, {}   -- 重新读盘时绑定文件也一起重读
    local list, errors = {}, {}
    local paths = U.json_paths()
    load_own(paths)
    for _, source in ipairs({ "user", "mods" }) do
        local found = {}
        local root = "^ShapeKeySystem\\" .. source .. "\\"
        for p in pairs(paths) do
            local folder = p:match(root .. "([^\\]+)\\sculpt\\[^\\]+%.json$")
            if (folder and folder ~= "sculpt") or p:match(root .. "sculpt\\[^\\]+%.json$") then
                found[#found + 1] = { path = p, folder = folder }
            end
        end
        table.sort(found, function(a, b)
            if (a.folder or "") ~= (b.folder or "") then return (a.folder or "") < (b.folder or "") end
            return a.path < b.path
        end)
        for _, f in ipairs(found) do
            local data = live_json(f.path)
            local valid, why = false, nil
            if data then valid, why = P.validate_sculpt(data) end
            if data and not valid then
                errors[#errors + 1] = { path = f.path, id = f.path:match("([^\\/]+)%.json$"), msg = why }
            end
            if valid then
                local base = f.path:match("([^\\/]+)%.json$")
                local target = data.target or {}
                list[#list + 1] = {
                    id = base, name = data.name or base, source = source, folder = f.folder, path = f.path,
                    target_part = target.part, channel_hash = target.channel_hash,
                    values = data.values or {}, overrides = data.overrides or {},
                    key_groups = normal_key_groups(data.key_groups),
                }
            end
        end
    end
    P.sculpt_list, P.sculpt_errors, P.names_rev = list, errors, list
    return list
end

-- by name (or file id). folder given: that model's presets first, then the general ones.
-- folder nil: the general ones only, unless any_folder is set (UI lookups by explicit choice).
function P.find_sculpt(name, folder, source, any_folder)
    if type(name) ~= "string" then return nil end
    local function match(e, want_folder)
        return (e.name == name or e.id == name) and e.folder == want_folder and (not source or e.source == source)
    end
    if folder then
        for _, e in ipairs(P.sculpt_list) do if match(e, folder) then return e end end
    end
    for _, e in ipairs(P.sculpt_list) do if match(e, nil) then return e end end
    if any_folder then
        for _, e in ipairs(P.sculpt_list) do
            if (e.name == name or e.id == name) and (not source or e.source == source) then return e end
        end
    end
    return nil
end

-- folder nil = general preset
-- A preset of this name already in the folder keeps its file (user) or its file id (mods, so the
-- user copy hides it); a new one gets an ASCII file id.
function P.save_sculpt(name, folder, payload)
    if U.safe_id(name) == "" then return false, "E_BAD_ARGS", "empty name" end
    local id, path = U.file_id(name), nil
    for _, e in ipairs(P.sculpt_list) do
        if e.name == name and e.folder == folder then
            id = e.id
            if e.source == "user" then path = e.path end
            break
        end
    end
    payload.schema = P.SCULPT_SCHEMA
    payload.name = name
    local ok, msg = P.validate_sculpt(payload)
    if not ok then return false, "E_SCHEMA", msg end
    if not U.save_json(path or sculpt_file("user", folder, id), payload) then return false, "E_IO", "write failed" end
    P.load_sculpt()
    return true, nil, nil, { id = id, folder = folder }
end

-- Write new values into preset `e` (a list entry) without reading the other files again. A mod's
-- preset gets a user copy of the same file id, which hides it. Returns the new entry, or nil.
function P.update_sculpt(e, values, overrides, key_groups)
    local path = e.source == "user" and e.path or sculpt_file("user", e.folder, e.id)
    local data = { schema = P.SCULPT_SCHEMA, name = e.name, values = values, overrides = overrides, key_groups = key_groups,
                   target = (e.target_part or e.channel_hash) and { part = e.target_part, channel_hash = e.channel_hash } or nil }
    if not P.validate_sculpt(data) or not U.save_json(path, data) then return nil end
    local new = { id = e.id, name = e.name, source = "user", folder = e.folder, path = path, target_part = e.target_part,
                  channel_hash = e.channel_hash, values = values, overrides = overrides, key_groups = normal_key_groups(key_groups) }
    local list = { new }   -- user entries come first
    for _, x in ipairs(P.sculpt_list) do
        if not (x.source == "user" and x.id == e.id and x.folder == e.folder) then list[#list + 1] = x end
    end
    P.sculpt_list = list
    return new
end

function P.tombstone_sculpt(folder, id)
    local ok = U.save_json(sculpt_file("user", folder, id), { deleted = true })
    P.load_sculpt()
    return ok
end

-- copy an external file into user/ after validation (kind: "bindings" / "sculpt" / "profiles")
-- worn: the parts a binding is meant for (P.write_binding)
function P.import(kind, path, base, worn)
    local data = U.load_json(path)
    if not data then return false, "E_IO", "cannot read " .. tostring(path) end
    if kind == "bindings" then
        local ok, msg = P.validate_binding(data)
        if not ok then return false, "E_SCHEMA", msg end
        base = base or data.part or "default"
        return P.write_binding(base, data, worn)
    elseif kind == "sculpt" then
        local ok, msg = P.validate_sculpt(data)
        if not ok then return false, "E_SCHEMA", msg end
        local folder = data.target and data.target.part and P.folder_of(data.target.part) or nil
        return P.save_sculpt(base or data.name or "imported", folder, data)
    elseif kind == "profiles" then
        if type(data.channels) ~= "table" then return false, "E_SCHEMA", "channels missing" end
        base = U.file_id(base or data.id or data.name or "")
        if base == "" then return false, "E_BAD_ARGS", "no name for the imported file" end
        if not U.save_json(U.path("user", "profiles", base .. ".json"), data) then return false, "E_IO", "write failed" end
        return true, nil, nil, { id = base }
    end
    return false, "E_BAD_ARGS", "unknown kind " .. tostring(kind)
end

return P
