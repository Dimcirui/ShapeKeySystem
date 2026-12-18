-- ShapeKeySystem: expression profiles (sks.profile/1) and the signal dictionary.
-- Loads profiles from builtin/ (shared and builtin/<adapter id>/), mods/ and user/, resolves "extends", validates node trees
-- and compiles them into per-channel evaluation closures.
--
-- Node forms (any node may also carry "k" = multiplier and "curve" = {deadzone, gamma, gain}):
--   { "s": "smile.L" }        signal from the dictionary, normalised 0..1
--   { "p": 33 }               raw channel of the game (the adapter's raw.parse), normalised by full
--   { "ref": "jawOpen" }      another channel's value (before gains)
--   { "const": 0.5 }
--   { "eye": "L", "axis": "pitch", "sign": 1 }   eye angle / full_deg, clamped 0..1
--   { "sum": [...] } { "mul": [...] } { "max": [...] } { "min": [...] } { "sub": [a, b] }
-- A channel entry is itself a node plus name / group / gaze_set / extension / note, and
-- optionally any (more mesh names, best first) / unless (channels that disable it), see
-- Names.build_index. A channel with no node keys has no game signal (manual / sculpt only).
--
-- Signal dictionary (sks.signals/2): every entry names a raw channel (`raw`, `param` in /1) or
-- none (`raw` null or absent: the game lacks it, the node reads 0 and the channel is flagged
-- no_signal). `lo` / `hi` give the raw range mapped to 0..1, default 0..full. `fallback` (one raw
-- or a list) are raws read without lo / hi; the signal is the largest of them and the main raw,
-- the fallback raws scaled by the weight of its `fallback_group` (P[FALLBACK_MIX .. group],
-- 0..1, absent = 1) so the adapter can mute a whole region while any of its main raws moves; the
-- group's main raws are listed in `groups[group]` and bound with every signal that falls back. A
-- name the
-- dictionary does not list is a compile error, so typos are not mistaken for missing signals.
-- A game with no dictionary at all (no builtin/<id>/signals.json) has no signals: every name
-- compiles as no_signal.
-- Raw keys the adapter's `raw.is_bone` accepts are face bone readings. With any in the dictionary
-- (`has_bone`) signal and `p` nodes scale their game raws and their bone raws apart, by the
-- channel group's pair in ctx.SS (Expression.source_gains), so bone expressions get their own
-- strength and switch; without ctx.SS nothing is scaled.
-- Signals the procedural layer generates (`Procedural.SIGNALS`) compile through `Procedural.merge`,
-- also when the game lacks them; such a node is not flagged no_signal.
-- A profile that uses `p` carries `game` (the adapter id); profiles of other games are skipped.

local U = require("ShapeKeySystem_Core.Util")
local Pr = require("ShapeKeySystem_Core.Procedural")
local L = require("ShapeKeySystem_Core.I18n")

local P = {}

local NODE_KEYS = { "s", "p", "ref", "const", "eye", "sum", "mul", "max", "min", "sub" }
local NODE_MODS = { "k", "curve", "full_deg", "axis", "sign" }
local OPS = { sum = true, mul = true, max = true, min = true, sub = true }

P.signals = { list = {}, by_name = {}, full = 0.01 }
-- the shape-key mapping is switched off in a game with bone signals (set by Core): the adapter
-- reads no game raw, only bones
P.game_raws_off = false
P.adapter = {}   -- set by SKS.init
P.registry = {}   -- id -> { id, name, source, path, data }
P.list = {}       -- sorted list of registry entries (for the UI)

-- P key a signal the game lacks is read from (0 unless face mocap writes it)
function P.no_signal_key(name) return "nosig." .. name end

-- data: a dictionary table (tests); default builtin/<adapter id>/signals.json, empty without an id
function P.load_signals(data)
    local id = P.adapter.id
    data = data or (id and U.load_json(U.path("builtin", id, "signals.json"))) or {}
    local s = { list = {}, by_name = {}, groups = {}, full = tonumber(data.full) or 0.01, none = data.signals == nil }
    local raw = P.adapter.raw
    for i, e in ipairs(data.signals or {}) do
        local v = e.raw
        if v == nil then v = e.param end
        local key
        if v ~= nil and raw then key = raw.parse(v) end
        -- fallback raws are read as they are (no lo / hi); the larger of them and the main raw wins
        local fallback, labels = {}, {}
        if key ~= nil then labels[1] = raw.label(key) end
        local fb = e.fallback
        if fb ~= nil and type(fb) ~= "table" then fb = { fb } end
        for _, f in ipairs(type(fb) == "table" and raw and fb or {}) do
            local k = raw.parse(f)
            if k ~= nil and k ~= key then fallback[#fallback + 1] = k; labels[#labels + 1] = raw.label(k) end
        end
        -- a value the game cannot parse (an input this install has no source for) keeps the name with no
        -- signal, so every shared profile still compiles; a game without raw channels has no signal at all
        if type(e.name) == "string" then
            -- P holds raw / full; (raw - lo) / (hi - lo) = P * a + b
            local lo, hi = tonumber(e.lo) or 0, tonumber(e.hi) or s.full
            local a, b = 1, 0
            if hi > lo and (lo ~= 0 or hi ~= s.full) then a, b = s.full / (hi - lo), -lo / (hi - lo) end
            local sig = { slot = i, name = e.name, key = key, no_signal = key == nil and #fallback == 0,
                          fallback = #fallback > 0 and fallback or nil,
                          bone = key ~= nil and raw.is_bone ~= nil and raw.is_bone(key) or nil,
                          label = #labels > 0 and table.concat(labels, " / ") or "无信号", a = a, b = b,
                          guessed = e.guessed == true, note = e.note or "" }
            if type(e.fallback_group) == "string" then
                sig.mix_key = P.FALLBACK_MIX .. e.fallback_group
                local g = s.groups[e.fallback_group] or {}
                s.groups[e.fallback_group] = g
                local seen = false
                for _, k in ipairs(g) do seen = seen or k == key end
                if key ~= nil and not seen then g[#g + 1] = key end
            end
            if sig.bone then s.has_bone = true end
            for _, k in ipairs(sig.fallback or {}) do
                if raw.is_bone and raw.is_bone(k) then s.has_bone = true end
            end
            s.list[#s.list + 1] = sig
            s.by_name[e.name] = sig
        end
    end
    P.signals = s
    return s
end

-- prefix of the raw keys the adapter writes each group's fallback weight to: 1 reads the fallback
-- raws, 0 ignores them
P.FALLBACK_MIX = "fallback_mix."

-- a dictionary signal's value from normalised raws: the main raw through lo / hi, or the largest
-- fallback raw (times the fallback weight) when that is larger. sc = { game, bone } scales
-- (default 1, 1); with game raws scaled to 0 the bones are not muted by game raws that move.
function P.signal_value(sig, raws, sc)
    local ms, bs = 1, 1
    if sc then ms, bs = sc[1], sc[2] end
    local v = sig.key ~= nil and ((raws[sig.key] or 0) * sig.a + sig.b) * (sig.bone and bs or ms) or 0
    local mix = ms == 0 and 1 or (sig.mix_key and raws[sig.mix_key] or 1)
    for _, k in ipairs(sig.fallback or {}) do
        local f = (raws[k] or 0) * mix * bs
        if f > v then v = f end
    end
    return v
end

-- every raw key a signal reads: its own, and with fallback raws the main raws of its group, whose
-- motion decides the group's weight
function P.signal_keys(sig)
    local keys = {}
    if sig.key ~= nil then keys[1] = sig.key end
    for _, k in ipairs(sig.fallback or {}) do keys[#keys + 1] = k end
    local g = sig.fallback and sig.mix_key and P.signals.groups[sig.mix_key:sub(#P.FALLBACK_MIX + 1)]
    for _, k in ipairs(g or {}) do if k ~= sig.key then keys[#keys + 1] = k end end
    return keys
end

-- Profile folders, later ones override earlier ones: shared builtin, this game's builtin, mods, user.
local function profile_dirs()
    local dirs = { { "builtin\\profiles", "builtin" } }
    if P.adapter.id then dirs[#dirs + 1] = { "builtin\\" .. P.adapter.id .. "\\profiles", "builtin" } end
    dirs[#dirs + 1] = { "mods\\profiles", "mods" }
    dirs[#dirs + 1] = { "user\\profiles", "user" }
    return dirs
end

function P.load_all()
    local reg = {}
    for _, d in ipairs(profile_dirs()) do
        local src = d[2]
        for _, f in ipairs(U.list_json(d[1])) do
            local data = U.load_json(f.path)
            -- REFramework 将空 Lua 表写成 JSON null；读回时恢复空通道列表，兼容已创建的空配置。
            local other_game = data and data.game ~= nil and data.game ~= P.adapter.id
            if data and not other_game and data.schema == "sks.profile/1" and (type(data.channels) == "table" or data.channels == nil) then
                data.channels = data.channels or {}
                local id = type(data.id) == "string" and data.id or f.base
                reg[id] = { id = id, name = data.name or id, source = src, path = f.path,
                            extends = data.extends, data = data }
            end
        end
    end
    P.registry = reg
    local list = {}
    for _, e in pairs(reg) do list[#list + 1] = e end
    table.sort(list, function(a, b) return a.name < b.name end)
    P.list = list
    return reg
end

-- Resolve "extends" into one flat definition: { id, name, source, aliases, channels = {entry...} }.
-- Child entries replace parent entries of the same name in place; new ones are appended.
function P.resolve(id, seen)
    seen = seen or {}
    local e = P.registry[id]
    if not e then return nil, "E_NOT_FOUND", "profile not found: " .. tostring(id) end
    if seen[id] then return nil, "E_SCHEMA", "extends cycle at " .. id end
    seen[id] = true
    local channels, pos, aliases = {}, {}, {}
    if type(e.extends) == "string" then
        local parent, code, msg = P.resolve(e.extends, seen)
        if not parent then return nil, code, msg end
        for _, ch in ipairs(parent.channels) do
            channels[#channels + 1] = ch; pos[ch.name] = #channels
        end
        for _, a in ipairs(parent.aliases) do aliases[#aliases + 1] = a end
    end
    for _, ch in ipairs(e.data.channels) do
        if type(ch) == "table" and type(ch.name) == "string" then
            if pos[ch.name] then channels[pos[ch.name]] = ch
            else channels[#channels + 1] = ch; pos[ch.name] = #channels end
        end
    end
    for _, a in ipairs(e.data.aliases or {}) do aliases[#aliases + 1] = a end
    return { id = e.id, name = e.name, source = e.source, extends = e.extends,
             aliases = aliases, channels = channels }
end

local function has_node(t)
    for _, k in ipairs(NODE_KEYS) do if t[k] ~= nil then return true end end
    return false
end
P.has_node = has_node

-- The node part of a channel entry (strips name/group/... metadata).
function P.node_of(entry)
    local n = {}
    for _, k in ipairs(NODE_KEYS) do n[k] = entry[k] end
    for _, k in ipairs(NODE_MODS) do n[k] = entry[k] end
    return n
end

local function fmt_k(k) return (k == 1) and "" or string.format("×%g", k) end

-- Compile one node into (fn(ctx) -> number, text, flags). Raises error(msg) on invalid input.
-- ctx = { P = normalised params[param], A = {L={yaw,pitch}, R=...}, V = channel values[slot],
--         fy = full yaw deg, fp = full pitch deg }
-- a game raw (bone false) or bone raw reader, scaled by its source's share in ctx.SS
local function source_scaled(fn, env, bone)
    if not env.signals.has_bone then return fn end
    local group, i = env.group, bone and 2 or 1
    return function(ctx)
        local S = ctx.SS
        local sc = S and (S[group] or S.extra)
        if not sc then return fn(ctx) end
        return fn(ctx) * sc[i]
    end
end

local function compile_node(node, env, depth)
    if type(node) ~= "table" then error("node must be an object") end
    if depth > 16 then error("node tree too deep") end
    -- 一个节点只能有一个运算类型；有限数值避免 NaN/无穷传入游戏的形态键权重。
    local count = 0
    for _, key in ipairs(NODE_KEYS) do if node[key] ~= nil then count = count + 1 end end
    if count ~= 1 then error("每个节点必须且只能选择一种输入或混合操作") end
    for _, key in ipairs({ "k", "const", "full_deg", "sign" }) do
        if node[key] ~= nil then
            local n = tonumber(node[key])
            if not n or n ~= n or n == math.huge or n == -math.huge then error(L.f("%s 必须是有限数值", key)) end
        end
    end
    if node.full_deg ~= nil and tonumber(node.full_deg) <= 0 then error("满权重角度必须大于 0") end
    local fn, text
    if node.s ~= nil then
        local sig = env.signals.by_name[node.s]
        if not sig and env.signals.none then sig = { name = tostring(node.s), no_signal = true } end
        if not sig then error("unknown signal: " .. tostring(node.s)) end
        if sig.guessed then env.guessed = true end
        local proc = Pr.SIGNALS[sig.name] ~= nil
        env.sig_names[sig.name] = true
        if sig.no_signal then
            env.no_signal = not proc
            -- nothing in the game writes this key; face mocap does (MocapSignals)
            local p = P.no_signal_key(sig.name)
            fn = function(ctx) return ctx.P[p] or 0 end
            text = L.f(proc and "%s（自动表情）" or "%s（本游戏没有这个信号）", sig.name)
        elseif sig.fallback then
            for _, k in ipairs(P.signal_keys(sig)) do env.params[k] = true end
            local value, group = P.signal_value, env.group
            if env.signals.has_bone then
                fn = function(ctx)
                    local S = ctx.SS
                    return value(sig, ctx.P, S and (S[group] or S.extra))
                end
            else
                fn = function(ctx) return value(sig, ctx.P) end
            end
            text = sig.name
        else
            local p, a, b = sig.key, sig.a, sig.b
            env.params[p] = true
            if a == 1 and b == 0 then fn = function(ctx) return ctx.P[p] or 0 end
            else fn = function(ctx) return (ctx.P[p] or 0) * a + b end end
            fn = source_scaled(fn, env, sig.bone)
            text = sig.name
        end
        if proc then
            local game, name, lacking, out, merge = fn, sig.name, Pr.lacking(sig.name, sig.no_signal), Pr.out, Pr.merge
            fn = function(ctx)
                local g, q = game(ctx), out[name]
                if q == nil then return g end
                return merge(g, q, lacking)
            end
        end
    elseif node.p ~= nil then
        local raw = P.adapter.raw
        if not raw then error("本游戏没有原始通道") end
        local p, err = raw.parse(node.p)
        if p == nil then error(err or ("invalid raw channel: " .. tostring(node.p))) end
        env.params[p] = true
        fn = source_scaled(function(ctx) return ctx.P[p] or 0 end, env, raw.is_bone ~= nil and raw.is_bone(p))
        text = raw.label(p)
    elseif node.ref ~= nil then
        local slot = env.slot_of[node.ref]
        if not slot then error("ref to unknown channel: " .. tostring(node.ref)) end
        env.deps[#env.deps + 1] = slot
        fn = function(ctx) return ctx.V[slot] or 0 end
        text = "@" .. node.ref
    elseif node.const ~= nil then
        local c = tonumber(node.const)
        if not c then error("const must be a number") end
        fn = function() return c end
        text = string.format("%g", c)
    elseif node.eye ~= nil then
        local side = node.eye
        if side ~= "L" and side ~= "R" then error("eye must be L or R") end
        local yaw = node.axis == "yaw"
        if not yaw and node.axis ~= "pitch" then error("axis must be yaw or pitch") end
        local sign = (tonumber(node.sign) or 1) < 0 and -1 or 1
        local own_full = tonumber(node.full_deg)
        env.eye = true
        fn = function(ctx)
            local a = ctx.A[side]
            local w = yaw and (a[1] / (own_full or ctx.fy)) or (a[2] / (own_full or ctx.fp))
            w = w * sign
            return (w < 0) and 0 or ((w > 1) and 1 or w)
        end
        text = string.format("eye.%s %s%s", side, node.axis, sign > 0 and "+" or "-")
    else
        local op
        for k in pairs(OPS) do if node[k] ~= nil then op = k end end
        if not op then error("node has no type") end
        local list = node[op]
        if type(list) ~= "table" or #list == 0 then error(op .. " needs a non-empty list") end
        if op == "sub" and #list ~= 2 then error("sub needs exactly two items") end
        local fns, texts = {}, {}
        for i, sub in ipairs(list) do fns[i], texts[i] = compile_node(sub, env, depth + 1) end
        local n = #fns
        if op == "sum" then
            if n == 1 then fn = fns[1] else
                fn = function(ctx) local s = 0; for i = 1, n do s = s + fns[i](ctx) end; return s end
            end
            text = table.concat(texts, " + ")
        elseif op == "mul" then
            fn = function(ctx) local s = 1; for i = 1, n do s = s * fns[i](ctx) end; return s end
            text = "(" .. table.concat(texts, ") × (") .. ")"
        elseif op == "max" then
            fn = function(ctx) local s = fns[1](ctx); for i = 2, n do local v = fns[i](ctx); if v > s then s = v end end; return s end
            text = L.f("取最大值(%s)", table.concat(texts, ", "))
        elseif op == "min" then
            fn = function(ctx) local s = fns[1](ctx); for i = 2, n do local v = fns[i](ctx); if v < s then s = v end end; return s end
            text = L.f("取最小值(%s)", table.concat(texts, ", "))
        else
            local a, b = fns[1], fns[2]
            fn = function(ctx) return a(ctx) - b(ctx) end
            text = texts[1] .. " − " .. texts[2]
        end
    end

    local k = tonumber(node.k)
    if k and k ~= 1 then
        local inner = fn
        fn = function(ctx) return inner(ctx) * k end
        text = (text:find("[ ,]") and ("(" .. text .. ")") or text) .. fmt_k(k)
    end
    local c = node.curve
    if type(c) == "table" then
        for _, key in ipairs({ "deadzone", "gamma", "gain" }) do
            if c[key] ~= nil then
                local n = tonumber(c[key])
                if not n or n ~= n or n == math.huge or n == -math.huge then error(L.f("曲线 %s 必须是有限数值", key)) end
            end
        end
        local dz = U.clamp(tonumber(c.deadzone) or 0, 0, 0.95)
        local gamma = tonumber(c.gamma) or 1
        local gain = tonumber(c.gain) or 1
        if gamma <= 0 then error("curve gamma must be > 0") end
        local inner = fn
        fn = function(ctx)
            local v = inner(ctx)
            if dz > 0 then v = (v - dz) / (1 - dz) end
            if v <= 0 then return 0 end
            if gamma ~= 1 then v = v ^ gamma end
            return v * gain
        end
        text = L.f("响应曲线(%s)", text)
    end
    return fn, text
end

-- Compile a resolved profile. edits: channel name -> replacement node (mapping editor).
-- Returns prog or nil, err_code, message.
--   prog.channels[slot] = { slot, name, group, gaze_set, extension, note, has_signal, guessed,
--                           no_signal, source_text, fn, node, params (own raw keys), deps (ref slots), is_eye }
--   prog.order = slot evaluation order (refs first), prog.params = sorted raw key list,
--   prog.has_eye, prog.n, prog.slot_of, prog.names, prog.sig_names (signal names read -> true)
function P.compile(resolved, edits)
    edits = edits or {}
    local prog = { id = resolved.id, name = resolved.name, source = resolved.source,
                   extends = resolved.extends, aliases = resolved.aliases,
                   channels = {}, order = {}, params = {}, has_eye = false,
                   n = 0, slot_of = {}, names = {}, sig_names = {} }
    for i, ch in ipairs(resolved.channels) do
        prog.n = i; prog.slot_of[ch.name] = i; prog.names[i] = ch.name
    end
    local need = {}
    local deps_of = {}
    for i, entry in ipairs(resolved.channels) do
        local node = edits[entry.name] or P.node_of(entry)
        local c = { slot = i, name = entry.name, group = entry.group or "extra",
                    gaze_set = entry.gaze_set, extension = entry.extension == true,
                    note = entry.note, has_signal = false, guessed = entry.guessed == true,
                    source_text = "—", fn = nil, node = node, edited = edits[entry.name] ~= nil }
        if has_node(node) then
            local env = { signals = P.signals, slot_of = prog.slot_of, params = {}, deps = {},
                          sig_names = prog.sig_names, group = c.group,
                          guessed = false, eye = false, no_signal = false }
            local ok, fn, text = pcall(compile_node, node, env, 0)
            if not ok then
                return nil, "E_NODE_INVALID", entry.name .. ": " .. tostring(fn):gsub("^.-:%d+: ", "")
            end
            c.fn, c.source_text, c.has_signal = fn, text, true
            c.guessed = c.guessed or env.guessed
            c.no_signal = env.no_signal
            if env.eye then prog.has_eye = true; c.is_eye = true end
            deps_of[i] = env.deps
            c.deps = env.deps
            c.params = {}
            for p in pairs(env.params) do need[p] = true; c.params[#c.params + 1] = p end
        end
        prog.channels[i] = c
    end
    -- topological order so refs are evaluated before their users
    local mark = {}
    local function visit(s, path)
        if mark[s] == 2 then return true end
        if mark[s] == 1 then return false, path .. " → " .. prog.names[s] end
        mark[s] = 1
        for _, d in ipairs(deps_of[s] or {}) do
            local ok, cyc = visit(d, path .. " → " .. prog.names[s])
            if not ok then return false, cyc end
        end
        mark[s] = 2
        if prog.channels[s].fn then prog.order[#prog.order + 1] = s end
        return true
    end
    for s = 1, prog.n do
        local ok, cyc = visit(s, "")
        if not ok then return nil, "E_NODE_INVALID", "ref cycle:" .. cyc end
    end
    for p in pairs(need) do prog.params[#prog.params + 1] = p end
    table.sort(prog.params)
    return prog
end

-- Raw keys (sorted list) and eye use needed to evaluate the given slots, following refs.
function P.needs(prog, slots)
    local params, seen, eyes = {}, {}, false
    local visited = {}
    local function visit(s)
        if visited[s] then return end
        visited[s] = true
        local c = prog.channels[s]
        if not c or not c.fn then return end
        if c.is_eye then eyes = true end
        for _, p in ipairs(c.params) do
            if not seen[p] then seen[p] = true; params[#params + 1] = p end
        end
        for _, d in ipairs(c.deps) do visit(d) end
    end
    for s in pairs(slots) do visit(s) end
    table.sort(params)
    return params, eyes
end

-- a `p` node anywhere in the tree ties the profile to the current game
local function uses_p(t)
    if type(t) ~= "table" then return false end
    if t.p ~= nil then return true end
    for _, v in pairs(t) do if type(v) == "table" and uses_p(v) then return true end end
    return false
end

-- Profile JSON for saving: the resolved channels with edits applied, no "extends".
function P.to_json(resolved, edits, id, name)
    local channels = {}
    for _, entry in ipairs(resolved.channels) do
        local out = {}
        for k, v in pairs(entry) do out[k] = U.copy(v) end
        local e = edits and edits[entry.name]
        if e then
            for _, k in ipairs(NODE_KEYS) do out[k] = nil end
            for _, k in ipairs(NODE_MODS) do out[k] = nil end
            for k, v in pairs(e) do out[k] = U.copy(v) end
        end
        channels[#channels + 1] = out
    end
    return { schema = "sks.profile/1", id = id, name = name, based_on = resolved.id,
             game = uses_p(channels) and P.adapter.id or nil,
             aliases = U.copy(resolved.aliases), channels = channels }
end

-- Lookup index (norm name / alias -> true) per registered profile, for coverage ranking.
function P.match_count(id, mesh_names, Names)
    local r = P.resolve(id)
    if not r then return 0 end
    local names = {}
    for i, ch in ipairs(r.channels) do names[i] = ch.name end
    local idx = Names.build_index(names, r.aliases, r.channels)
    local hit = {}
    local n = 0
    for _, s in ipairs(Names.match_part(idx, mesh_names)) do
        if s and not hit[s] then hit[s] = true; n = n + 1 end
    end
    return n
end

return P
