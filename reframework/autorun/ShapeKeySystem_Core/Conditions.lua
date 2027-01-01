-- ShapeKeySystem: game-state conditions for the conditional expression layer (CondExpr.lua).
--
-- Design taken from the user's RE4 MOD Variant Manager (Conditions/Registry.lua):
--   def = { id (stored in configs, never rename), kind = "bool" | "number" | "enum", label,
--           get(V) -> value | nil, options = {{value, label}} for enums,
--           any_value / none_value (enums, optional): the option any_value means "not none_value",
--           matches(cur, want) (enums, optional): for options that include others (default: equal) }
--   nil means "cannot read" and counts as NOT satisfied (never as false).
--   cond = { type, op, value, band }   rule = { conditions, logic = "AND" | "OR", hold }
--   An empty rule never matches; an unknown condition id evaluates false (retired ids degrade).
-- Values are sampled once per update (C.sample) into V; get() only reads V, so evaluating a rule
-- many times per frame (rules, UI) costs nothing and stateful conditions stay frame-consistent.
--
-- Game-specific getters live in the adapter (`A.conditions`): `install` registers its defs, and
-- `sample` hands it a cleared V. Core owns the HP-derived values so every game gets them the same:
-- the adapter writes `V.hp` / `V.hp_max`, Core turns them into hp_pct, hp_decreased, hp_increased.

local C = {}

local V = {}            -- sampled values of this update (id -> value)
C.V = V
local game = nil        -- A.conditions of the adapter in use

-- ---------------------------------------------------------------- definitions
local defs, order = {}, {}
C.defs, C.order = defs, order

local function def(d)
    if defs[d.id] then return end
    d.get = d.get or function() return V[d.id] end
    defs[d.id] = d
    order[#order + 1] = d
end

function C.install(conditions)
    game = conditions
    for _, d in ipairs(conditions and conditions.defs or {}) do def(d) end
end

C.NUM_OPS = { "<=", "<", ">=", ">", "==" }
C.ENUM_OPS = { "==", "~=" }

-- ---------------------------------------------------------------- sampling
local last_hp, last_max, last_frame = nil, nil, nil

-- forget the cached game objects (scene change, equipment rebuild): re-fetched on the next sample.
-- The HP baseline stays: rigs are dropped in the middle of combat (parts change on hits, weapon
-- draw), and clearing it there loses the hit of that update. A gap in sampling clears it instead.
function C.reset()
    if game and game.reset then game.reset() end
    for k in pairs(V) do V[k] = nil end
end

-- one read of the conditions. frame: the update counter. wanted (optional): the ids someone reads;
-- an adapter may skip the others, which then stay unread (nil) this update
-- continuous: the caller kept sampling since the last call (it may skip frames in between); nil
-- means only a sample on the previous frame counts as continuous
function C.sample(frame, wanted, continuous)
    for k in pairs(V) do V[k] = nil end
    -- not sampled since the last update (menu, loading): the old HP belongs to another moment
    if continuous == false or (continuous == nil and last_frame ~= frame - 1) then last_hp, last_max = nil, nil end
    last_frame = frame
    if not (game and game.sample and game.sample(V, frame, wanted)) then last_hp, last_max = nil, nil; return false end
    local hp, maxhp = V.hp, V.hp_max
    V.hp, V.hp_max = nil, nil
    if hp and maxhp and maxhp > 0 then
        V.hp_pct = hp / maxhp * 100
        -- hit / heal: absolute change with an unchanged maximum (a max-HP buff is no hit);
        -- an unreadable sample resets the baseline so the next reading is no fake hit
        if last_hp and last_max == maxhp then
            V.hp_decreased = hp < last_hp - 1e-3
            V.hp_increased = hp > last_hp + 1e-3
        else
            V.hp_decreased, V.hp_increased = false, false
        end
        last_hp, last_max = hp, maxhp
    else
        last_hp, last_max = nil, nil
    end
    if game.derive then game.derive(V) end
    return true
end

-- 没有条件要读时清空上次的值；下次采样重新建立血量基线
function C.clear()
    for k in pairs(V) do V[k] = nil end
    last_hp, last_max, last_frame = nil, nil, nil
end

-- 载入的规则里旧条件 id 改写成适配器给出的等价条件（就地修改）
function C.migrate(cond)
    return game and game.migrate and game.migrate(cond) or false
end

-- ---------------------------------------------------------------- evaluation
local cmp = {
    ["<="] = function(a, b) return a <= b end, ["<"] = function(a, b) return a < b end,
    [">="] = function(a, b) return a >= b end, [">"] = function(a, b) return a > b end,
    ["=="] = function(a, b) return math.abs(a - b) < 1e-6 end,
}

-- last result per condition table, for the hysteresis band (weak: dropped with the config)
local was = setmetatable({}, { __mode = "k" })

-- cond = { type, op, value, band }
function C.eval_condition(cond)
    local d = defs[cond.type]
    if not d then return false end
    local cur = d.get()
    if cur == nil then was[cond] = false; return false end
    local r
    if d.kind == "bool" then
        r = cur == (cond.value ~= false)
    elseif d.kind == "enum" then
        local eq
        if d.any_value ~= nil and tonumber(cond.value) == d.any_value then
            -- "any stage": every value but the none one
            local n = tonumber(cur)
            if n == nil then was[cond] = false; return false end
            eq = n ~= (d.none_value or 0)
        elseif d.matches then
            eq = d.matches(tonumber(cur), tonumber(cond.value))
        else
            eq = cur == cond.value or (tonumber(cur) ~= nil and tonumber(cur) == tonumber(cond.value))
        end
        r = (cond.op == "~=") and not eq or ((cond.op ~= "~=") and eq)
    else
        local v = tonumber(cond.value)
        if not v or type(cur) ~= "number" then was[cond] = false; return false end
        local op = cond.op or "<="
        local band = tonumber(cond.band) or 0
        -- hysteresis: once true, the threshold moves by `band` so the value must clearly leave
        if band > 0 and was[cond] then
            if op == "<=" or op == "<" then v = v + band elseif op == ">=" or op == ">" then v = v - band end
        end
        local f = cmp[op] or cmp["<="]
        r = f(cur, v)
    end
    was[cond] = r
    return r
end

-- rule = { conditions = {...}, logic = "AND" | "OR" }: empty never matches
function C.eval_rule(rule)
    local list = rule.conditions
    if type(list) ~= "table" or #list == 0 then return false end
    if rule.logic == "OR" then
        local any = false
        for _, c in ipairs(list) do if C.eval_condition(c) then any = true end end
        return any
    end
    local all = true
    for _, c in ipairs(list) do if not C.eval_condition(c) then all = false end end
    return all
end

-- display text of a value
function C.value_text(id, v)
    local d = defs[id]
    if v == nil then return "—" end
    if d and d.kind == "enum" then
        for _, o in ipairs(d.options) do if o.value == v then return o.label end end
    end
    if type(v) == "number" then return string.format("%.1f", v) end
    if type(v) == "boolean" then return v and "是" or "否" end
    return tostring(v)
end

return C
