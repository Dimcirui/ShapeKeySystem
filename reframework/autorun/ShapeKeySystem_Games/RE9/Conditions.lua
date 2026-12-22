-- RE9 条件集按当前主控采样，场景条件在没有玩家时也可用。
local Signals = require("ShapeKeySystem_Games.RE9.ActionSignals")
local C = {defs={}}
local last_context
-- 只在取值时访问游戏对象。未读取到的条件保持 nil，避免误触发“否”。
local function call(o, method)
    if not o then return nil end
    local ok, v = pcall(o.call, o, method)
    if ok then return v end
    return nil
end

local function singleton(name)
    local ok, o = pcall(sdk.get_managed_singleton, "app." .. name)
    if ok then return o end
end

local function facial_id(pm)
    local player = pm:get_field("_PlayerPhotoObjectController")
    local facial = player and player:get_field("_FacialController")
    if facial then return facial:get_field("_CurrentBaseID") end
end

local function read_photo_expression()
    local pm = singleton("PhotoModeManager")
    if call(pm, "get_IsBoot") ~= true then return nil end
    local ok, id = pcall(facial_id, pm)
    if ok and type(id) == "number" then return id end
end

local function player_id(context)
    local name = call(call(context, "get_GameObject"), "get_Name")
    if name == "cp_A000" then return 0 end
    if name == "cp_A100" or name == "cp_A110" then return 1 end
end

local function battle(context)
    return call(call(context, "get_Updater"), "get_BattleStateBlackboardUnit")
end

local function weapon(common)
    local id = call(call(common, "get_EquipWeaponID"), "asValue()")
    if type(id) == "number" and id >= 0 and id <= 0x7FFFFFFF then return id end
end

local hp_vital = {
    {value=0, label="良好"},
    {value=1, label="注意"},
    {value=2, label="危险"},
    {value=3, label="中毒"},
    {value=4, label="死亡"},
    {value=99, label="无"},
}
local battle_phase = {
    {value=0, label="非战斗"},
    {value=1, label="战斗中"},
    {value=2, label="战斗间歇"},
}
local player_character = {
    {value=0, label="里昂"},
    {value=1, label="格蕾丝"},
}
local view_mode = {
    {value=0, label="第三人称"},
    {value=1, label="第一人称"},
}
local photo_expression = {
    {value=-1, label="无"},
    {value=100, label="自然"},
    {value=110, label="警觉"},
    {value=200, label="微笑 1"},
    {value=210, label="微笑 2"},
    {value=220, label="放松"},
    {value=300, label="悲伤"},
    {value=310, label="厌恶"},
    {value=320, label="格蕾丝 320"},
    {value=400, label="喊叫"},
    {value=410, label="愤怒"},
    {value=420, label="惊讶"},
    {value=430, label="凝视"},
    {value=500, label="痛苦 1"},
    {value=510, label="痛苦 2"},
    {value=520, label="疲惫"},
    {value=530, label="格蕾丝 530"},
}
-- app.WeaponID 的 arm 后缀与 asValue() 一致。
local weapon_id = {}
for _, id in ipairs({
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 100, 101, 102, 103,
    104, 200, 202, 203, 204, 205, 206, 207, 300, 303, 304, 305, 307, 309,
    315, 318, 319, 320, 321, 322, 323, 324, 325, 326, 327, 328, 330, 331,
    332, 333, 334, 335, 336, 337, 338, 339, 340, 341, 342, 350, 351, 352,
    353, 354, 355, 400, 500, 501, 502, 503, 504, 505, 550, 560, 570, 600,
    601, 700, 701, 1000, 1002, 1003, 1004, 2000, 2001, 2002, 2003, 2004, 2005, 2006,
    2007, 2008, 2009, 3001, 3002, 3003
}) do
    weapon_id[#weapon_id + 1] = {value=id, label=string.format("arm%04d", id)}
end

local function add(id, category, label, options)
    C.defs[#C.defs + 1] = {id=id, category=category, label=label,
        kind=options and "enum" or "bool", options=options}
end
C.defs[1] = {id="hp_pct", category="血量", label="血量 %", kind="number", min=0, max=100}
add("hp_decreased", "血量", "掉血事件（配合保持时间）")
add("hp_increased", "血量", "回血事件（配合保持时间）")
add("hp_vital", "血量", "游戏生命状态", hp_vital)
add("dead", "血量", "死亡")
add("is_invincible", "受击", "无敌状态")
add("is_damaging", "受击", "受伤动作中")
add("is_damage_continuing", "受击", "持续受伤")
add("is_battle", "战斗与武器", "战斗状态")
add("battle_phase", "战斗与武器", "战斗阶段", battle_phase)
add("weapon_id", "战斗与武器", "装备武器编号", weapon_id)
add("is_holding", "战斗与武器", "举枪瞄准")
add("is_hold_idle", "战斗与武器", "举枪站定")
add("is_hold_walk", "战斗与武器", "举枪移动")
add("is_shooting", "战斗与武器", "射击中")
add("is_shoot_enabled", "战斗与武器", "允许射击")
add("is_reloading", "战斗与武器", "换弹中")
add("is_combating", "战斗与武器", "近战攻击中")
add("is_melee_holding", "战斗与武器", "近战架势")
add("is_idle", "移动", "待机（含蹲伏）")
add("is_walk", "移动", "行走中")
add("is_run", "移动", "奔跑中")
add("is_crouch", "移动", "蹲伏中")
add("is_quick_turn", "移动", "快速转身")
add("is_terrain_action", "移动", "地形动作中")
add("player_character", "其他", "当前主控", player_character)
add("view_mode", "其他", "当前视角", view_mode)
add("is_photo_mode", "其他", "照相模式")
add("photo_expression", "其他", "拍照表情", photo_expression)
add("is_cutscene", "其他", "剧情过场")
add("is_figure", "其他", "模型鉴赏")

-- RE4 的组合档位保留原数值，旧配置只在载入的工作副本里转换。
add("hp_change", "血量", "血量变化", {
    {value=0,label="无"}, {value=1,label="减少"}, {value=2,label="增加"},
})
add("hold_state", "战斗与武器", "持械", {
    {value=0,label="无"}, {value=1,label="举枪移动"}, {value=2,label="举枪站定"}, {value=3,label="起手或放下"},
})
add("parry", "战斗与武器", "招架", {
    {value=0,label="无"}, {value=1,label="招架"}, {value=2,label="完美招架"},
})
add("melee_action", "战斗与武器", "近战动作", {
    {value=0,label="无"}, {value=1,label="近战攻击"}, {value=2,label="眩晕踢击"}, {value=4,label="处决击杀"},
})
local combat = {
    {"is_fatal_kill", "处决击杀"},
    {"is_gun_finisher", "枪械处决"},
    {"is_shoot_dry_fire", "空枪击发"},
    {"is_pump_action", "退壳上膛"},
    {"is_parry", "招架中"},
    {"is_big_parry", "完美招架"},
    {"is_dodging", "紧急回避"},
    {"is_fatal_kick", "眩晕踢击"},
    {"is_pursuit_melee", "眩晕追击"},
}
for _, row in ipairs(combat) do add(row[1], "战斗与武器", row[2]) end
local aliases = {is_wheel="is_hold_idle", is_aiming="is_hold_walk"}
function C.migrate(cond)
    local id = aliases[cond.type]
    if not id then return false end
    cond.type = id
    return true
end

function C.derive(V)
    if V.hp_decreased ~= nil and V.hp_increased ~= nil then
        V.hp_change = V.hp_decreased and 1 or V.hp_increased and 2 or 0
    end
    if V.is_hold_walk then V.hold_state = 1
    elseif V.is_hold_idle then V.hold_state = 2
    elseif V.is_holding ~= nil and V.is_hold_idle ~= nil and V.is_hold_walk ~= nil then
        V.hold_state = V.is_holding and 3 or 0
    end
end

local actions = {
    is_damaging = "get_IsDamageAction",
    is_damage_continuing = "get_IsDamageContinueState",
    is_holding = "get_IsHolding",
    is_hold_idle = "get_IsHoldIdle",
    is_hold_walk = "get_IsHoldWalk",
    is_shooting = "get_IsShooting",
    is_shoot_enabled = "get_IsShootEnable",
    is_reloading = "get_IsReloading",
    is_combating = "get_IsMeleeAttack",
    is_melee_holding = "get_IsMeleeHolding",
    is_idle = "get_IsIdle",
    is_walk = "get_IsWalk",
    is_run = "get_IsRun",
    is_crouch = "get_IsCrouch",
    is_quick_turn = "get_IsQuickTurn",
    is_terrain_action = "get_IsTerrainAction",
}

function C.reset() last_context = nil end

function C.sample(V, _, wanted)
    local function want(id) return not wanted or wanted[id] end
    if want("is_photo_mode") then V.is_photo_mode = call(singleton("PhotoModeManager"), "get_IsBoot") end
    if want("photo_expression") then V.photo_expression = read_photo_expression() end
    if want("is_cutscene") then V.is_cutscene = call(singleton("TimelineEventMediator"), "get_IsPlayingCutScene") end
    if want("is_figure") then V.is_figure = call(call(singleton("GuiManager"), "get_FigureView"), "get_Active") end
    local ctx = call(singleton("CharacterManager"), "getPlayerContextRefFast")
    if not ctx then last_context = nil; return next(V) ~= nil end
    local ok, addr = pcall(ctx.get_address, ctx)
    local changed = last_context ~= nil and last_context ~= addr
    last_context = ok and addr or nil
    local health = want("hp_change") or want("hp_pct") or want("hp_decreased") or want("hp_increased")
    if health or want("is_invincible") then
        local hp = call(ctx, "get_HitPoint")
        if want("is_invincible") then V.is_invincible = call(hp, "get_Invincible") end
        if health and not changed and last_context then
            local now, maximum = call(hp, "get_CurrentHitPoint"), call(hp, "get_CurrentMaximumHitPoint")
            if type(now) == "number" and type(maximum) == "number" and now >= 0 and maximum > 0 then
                V.hp, V.hp_max = now, maximum
            end
        end
    end
    if want("hp_vital") then V.hp_vital = call(ctx, "get_HitPointVital") end
    if want("dead") then V.dead = call(ctx, "get_IsDead") end
    if want("player_character") then V.player_character = player_id(ctx) end
    if want("view_mode") then V.view_mode = call(ctx, "get_CurrentViewMode") end
    if want("is_battle") or want("battle_phase") then
        local state = battle(ctx)
        if want("is_battle") then V.is_battle = call(state, "get_IsBattleState") end
        if want("battle_phase") then V.battle_phase = call(state, "get_CurrentBattleState") end
    end
    local need_action = want("parry") or want("melee_action")
    if not need_action then
        for _, row in ipairs(combat) do
            if wanted[row[1]] then need_action = true; break end
        end
    end
    if need_action then
        for id, value in pairs(Signals.read(ctx, wanted)) do if want(id) then V[id] = value end end
    end
    local common
    if want("weapon_id") then
        common = call(ctx, "get_Common")
        V.weapon_id = weapon(common)
    end
    for id, method in pairs(actions) do
        if want(id) or (wanted.hold_state and (id == "is_holding" or id == "is_hold_walk" or id == "is_hold_idle")) then
            if common == nil then common = call(ctx, "get_Common") or false end
            V[id] = call(common, method)
        end
    end
    return true
end
return C
