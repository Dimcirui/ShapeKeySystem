-- ShapeKeySystem
-- Drives outfit mesh shape keys from the character's facial animation (expression system) and
-- holds static sculpt values. Backend: ShapeKeySystem_Core/API.lua; the game adapter is picked
-- from ShapeKeySystem_Games/Registry.lua.
-- Data: reframework/data/ShapeKeySystem/{settings.json, builtin/, mods/, user/}

local SKS = require("ShapeKeySystem_Core.API")
local DebugUI = require("ShapeKeySystem_Core.DebugUI")
local Games = require("ShapeKeySystem_Games.Registry")
local D = require("ShapeKeySystem_UI.Draw")
local U = require("ShapeKeySystem_Core.Util")
-- 面部导航图在加载模块时枚举，须与适配器初始化共用同一份目录。
U.begin_json_scan()
local Faces = require("ShapeKeySystem_UI.Faces")
local Panel = require("ShapeKeySystem_UI.Panel")
local L = require("ShapeKeySystem_Core.I18n")
local Perf = require("ShapeKeySystem_Core.Perf")

-- an unsupported game (or an adapter whose types are gone after a game update) only gets a line
-- in the REFramework menu: no hooks, no callbacks, the data folder is not touched
local game = Games.game_name()
local Game = Games.pick(game)
local ok, why = false, nil
-- also installs the adapter's hooks (write safety: release on cutscene skip / stop, rescan after
-- equipment rebuilds and menus)
if Game then ok, why = SKS.init(Game) end
U.end_json_scan()
if not ok then
    -- translated while drawing: the interface language can change after load
    re.on_draw_ui(function()
        if imgui.tree_node("ShapeKeySystem") then
            local reason = Game and L.tr(tostring(why)) or L.f("暂不支持当前游戏（%s）", tostring(game))
            imgui.text(L.f("ShapeKeySystem 没有启动：%s", reason))
            imgui.tree_pop()
        end
    end)
    return
end
DebugUI.attach(SKS, {
    available = D.available,
    ui_open = function() return Panel.ui_open() == true end,
    set_open = Panel.set_open,
})

-- runs fn inside the adapter's lookup cache (cache_begin / cache_end, optional): the primary
-- character is resolved once per callback, and the window closes even when fn fails.
-- section: the callback's name in the slowest-frame log (Perf.section)
local function cached(fn, section)
    local started = Perf.clock()
    local A = SKS.adapter
    if A and A.cache_begin then A.cache_begin() end
    local ok, err = pcall(fn)
    if A and A.cache_end then A.cache_end() end
    Perf.section(section, Perf.clock() - started)
    return ok, err
end

if Game.prepare_mesh and re.on_pre_application_entry then
    for _, stage in ipairs({ "UpdateMotion", "PrepareRendering" }) do
        re.on_pre_application_entry(stage, function()
            local ok, err = cached(SKS.prepare_targets, "prepare")
            if not ok then SKS.state.debug.status = "prepare error: " .. tostring(err) end
        end)
    end
end

-- 动画前恢复固定通道并静音采集层；仅动画后写回不足以覆盖 Behaviour 对混合率的更新。
re.on_pre_application_entry("UpdateMotion", function()
    local ok, err = cached(SKS.prepare_motion, "motion_pre")
    if not ok then SKS.state.debug.status = "prepare motion error: " .. tostring(err) end
end)

-- 动画求值后推进面部固定及动捕头部姿势；BoneSystem 的原生实例钩子独立执行。
re.on_application_entry("UpdateMotion", function()
    local ok, err = cached(SKS.update_motion, "motion")
    if not ok then SKS.state.mocap.head_status = L.f("头部错误：%s", tostring(err)) end
end)

re.on_application_entry("LateUpdateBehavior", function()
    local ok, err = cached(SKS.tick, "tick")
    if not ok then SKS.state.debug.status = "tick error: " .. tostring(err) end
end)

-- 渲染前后只读抽样，用于区分源骨架覆盖与部件骨架同步问题。
for _, before in ipairs({ true, false }) do
    local stage = before and "pre-render" or "post-render"
    local register = before and re.on_pre_application_entry or re.on_application_entry
    register("PrepareRendering", function()
        cached(function() SKS.audit_face_hold(stage) end, "render")
    end)
end

-- standalone panel (M3), drawn with reframework-d2d when it is installed, else with REFramework's
-- own ImGui draw list (settings.ui_backend: auto / d2d / imgui, see ShapeKeySystem_UI/Draw.lua).
-- With neither only the imgui debug panel exists.
Panel.attach(SKS)
local last_err
local function draw_panel(backend)
    if D.backend ~= backend then return end
    local started = Perf.clock()
    local ok, err = pcall(Panel.draw)
    Perf.section("panel", Perf.clock() - started)
    if not ok and tostring(err) ~= last_err then
        last_err = tostring(err)
        SKS.log("panel draw error: %s", last_err)
    end
end
if D.has_d2d() then
    d2d.register(function() D.init_images(Faces.image_paths()) end, function() draw_panel("d2d") end)
end

re.on_draw_ui(function() DebugUI.draw() end)
re.on_frame(function()
    local started = Perf.clock()
    D.set_backend(D.pick(SKS.state.settings.ui_backend))
    local ok, err = pcall(Panel.frame)
    if not ok then SKS.log("panel frame error: %s", tostring(err)) end
    Perf.section("frame", Perf.clock() - started)
    draw_panel("imgui")
    started = Perf.clock()
    Panel.draw_inputs()
    DebugUI.end_frame(Panel.ui_open())
    Perf.section("frame", Perf.clock() - started)
    -- every 10 s the slowest SKS frame (2 ms or more) goes to the debug log and trail.log
    local slowest, notes = Perf.end_frame(Perf.clock())
    for _, note in ipairs(notes or {}) do SKS.log("%s", note) end
    if slowest then SKS.log("%s", slowest) end
end)
re.on_script_reset(function()
    pcall(Panel.set_open, false)
    pcall(SKS.shutdown)
end)
