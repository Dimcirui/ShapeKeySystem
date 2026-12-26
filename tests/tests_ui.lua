-- d2d panel (M3) tests: drive the panel through the mocked mouse / keyboard and read back what it
-- drew (DRAWS) and what it changed in SKS.state.
local SKS = require("ShapeKeySystem_Core.API")
local Panel = require("ShapeKeySystem_UI.Panel")
local st = SKS.state
local ufails = 0
local function check(cond, what)
    print((cond and "ok   " or "FAIL ") .. "[ui] " .. what)
    if not cond then ufails = ufails + 1 end
end

local function frame()
    CB.tick()
    CB.frame()
    DRAWS, DRAWN_IMAGES, CMDS = {}, {}, {}
    CB.d2d_draw()
end
local function frames(n) for _ = 1, n do frame() end end
local function find(s, exact)
    for _, d in ipairs(DRAWS) do
        if (exact and d.s == s) or (not exact and d.s:find(s, 1, true)) then return d end
    end
end
local function click_at(x, y)
    MOUSE.x, MOUSE.y = x, y
    MOUSE.down = true; frame()
    MOUSE.down = false; frame()
end
local function click_text(s, exact, dx)
    local d = find(s, exact)
    if not d then print("  (text not found: " .. s .. ")"); return false end
    click_at(d.x + (dx or 4), d.y + 6)
    return true
end
-- rail entries and their tabs, in the order the panel shows them
local PAGE_TABS = {
    { "表情", { "总览", "映射配置", "自动表情", "面部动画测试" } },
    { "捏脸" },
    { "条件规则", { "条件状态", "形态键配置组合" } },
    { "总体绑定管理", { "总体绑定", "捏脸配置", "表情配置" } },
    { "设置与调试", { "基础设置", "调试" } },
}
local VK_END = 0x2E   -- Delete (default since 2026-10-10)
local function hotkey()
    KEYS[VK_END] = true; frame(); KEYS[VK_END] = false; frame()
end
local function has_image(p) for _, x in ipairs(DRAWN_IMAGES) do if x == p or x:sub(-#p - 1) == "/" .. p then return true end end end

check(CB.d2d_draw ~= nil, "panel registered with d2d")
frame()
check(#DRAWS == 0, "closed: nothing drawn")
KEYS[0x11] = false; hotkey()
check(Panel.open, "Delete alone opens the panel")
check(st.settings.hotkey == "Delete" and st.settings.hotkey_combo == false and st.settings.hotkey_mod == "Ctrl",
    "default hotkey Delete without a modifier (Home = AVM, End = game pause)")
SKS.call("set_setting", { key = "hotkey_combo", value = true })
hotkey(); check(Panel.open, "combo on: Delete alone no longer closes the panel")
KEYS[0x11] = true; hotkey(); check(not Panel.open, "combo on: Ctrl + Delete closes it")
hotkey(); check(Panel.open, "combo on: Ctrl + Delete opens it again")
check(not SKS.call("set_setting", { key = "hotkey_mod", value = "Win" }), "hotkey_mod accepts only Ctrl / Shift / Alt")
SKS.call("set_setting", { key = "hotkey_combo", value = false })
check(find("SHAPEKEYSYSTEM", true) ~= nil, "title drawn")
check(find("表情", true) and find("捏脸", true), "basic rail entries")
check(not find("条件规则", true) and not find("映射配置", true), "advanced entries and tabs hidden")
-- face styles come from Faces.lua (other session's work): only checked when a style is installed
check(#DRAWN_IMAGES == 0 or has_image("face_lines.png"), "basic page: face line art drawn (when a face style exists)")
check(st.runtime.ui_open == true, "backend told the panel is open")

-- pinned OS cursor (game owns the mouse): the panel follows the virtual cursor instead
local Blocker = require("ShapeKeySystem_UI.InputBlocker")
local I = require("ShapeKeySystem_UI.Input")
check(Blocker.enabled, "input blocker on while open")
MOUSE.x, MOUSE.y = 960, 540; frames(3)
Blocker.cursor = { x = 300, y = 310 }; frame()
check(Blocker.pinned and I.mx == 300 and I.my == 310, "cursor pinned at the centre -> virtual cursor used")
MOUSE.x, MOUSE.y = 500, 520; frame()
check(Blocker.pinned, "pinned is sticky: one off-centre sample between the game's pulls is not free")
frames(35)
check(not Blocker.pinned and I.mx == 500 and Blocker.cursor.x == 500, "free OS cursor (after the sticky window) -> used and synced")

-- 打开菜单时屏蔽游戏操控: off lets the game keep its controls while the panel stays open
SKS.call("set_setting", { key = "block_input", value = false }); frame()
check(Panel.open and not Blocker.enabled, "block_input off: panel open, game controls not blocked")
SKS.call("set_setting", { key = "block_input", value = true }); frame()
check(Blocker.enabled, "block_input on again: blocked")

-- 字体大小 scales text only, on top of the ui scale
local D = require("ShapeKeySystem_UI.Draw")
local fw0 = D.measure(D.font(), "字体测试")
SKS.call("set_setting", { key = "font_scale", value = 1.5 }); frame()
local fw1 = D.measure(D.font(), "字体测试")
check(D.FS == 1.5 and fw1 > fw0 * 1.3, string.format("font_scale 1.5 enlarges text (%.1f -> %.1f)", fw0, fw1))
SKS.call("set_setting", { key = "font_scale", value = 9 })
check(st.settings.font_scale == 1.6, "font_scale is clamped to 0.8..1.6")
SKS.call("set_setting", { key = "font_scale", value = 1.0 }); frame()

-- advanced toggle
click_text("进阶", true, -30)
check(st.runtime.advanced == true, "进阶 toggle -> settings.advanced")
frame()
check(find("条件规则", true) ~= nil and find("总体绑定管理", true) ~= nil, "advanced rail entries shown")
check(not find("表情详情", true) and not find("总体绑定与配置", true), "merged pages are not in the rail")

-- master gain slider: drag from the left end to the right end
local lbl = find("表情强度", true)
check(lbl ~= nil, "basic page: master gain row")
if lbl then
    local sx, sy = lbl.x + 100, lbl.y + 4
    MOUSE.x, MOUSE.y, MOUSE.down = sx + 2, sy, true; frame()
    MOUSE.x = sx + 2000; frame()
    MOUSE.down = false; frame()
    check(math.abs((st.expression.master_gain or 0) - 2.0) < 1e-6, "slider drag sets master gain to 2.0")
    SKS.call("set_master_gain", { value = 1.0 })
end

-- face zone click selects the region shown in the card
check(find("总览", true) and find("映射配置", true) and find("自动表情", true) and find("面部动画测试", true),
    "表情 page: 总览 | 映射配置 | 自动表情 | 面部动画测试 tabs")
click_text("在映射配置中查看", false)
check(Panel.ui.page == "basic" and Panel.ui.page_state.basic.tab == "mapping", "region card button opens the 映射配置 tab")
frame()
check(find("点击形态键名称展开映射配置", false) ~= nil and not find("表情强度", true), "映射配置 tab drawn, 总览 gone")
-- 自动表情 tab: the switch submits set_procedural (a tall window shows the whole tab)
local h_before = Panel.ui.win.h
Panel.ui.win.h = 3000; frame()
check(not find("自动眨眼", true), "自动表情 rows are not on the 映射配置 tab")
click_text("自动表情", true)
check(Panel.ui.page_state.basic.tab == "procedural", "tab click: 自动表情")
check(find("启用", true) and find("合成方式", true) and find("自动眨眼", true) and find("眨眼频率", true)
    and find("眨眼速度", true) and find("视线微动", true) and find("微动幅度", true) and find("微微张嘴", true)
    and find("张嘴幅度", true), "自动表情 tab: switch, mode, blink, gaze and mouth rows")
check(find("秒眨一次", false) ~= nil and find("本游戏自带眨眼", false) ~= nil and find("本游戏有眼球角度", false) ~= nil,
    "interval line and the Wilds hints")
SNAPS[#SNAPS + 1] = { name = "自动表情", cmds = CMDS }
local was_on = st.procedural.blink.enabled
click_text("自动眨眼", true, -20)
check(st.procedural.blink.enabled == not was_on, "the blink switch toggles state.procedural.blink.enabled")
SKS.call("set_procedural", { patch = { blink = { enabled = was_on } } })
local gaze_on = st.procedural.gaze.enabled
click_text("视线微动", true, -20)
check(st.procedural.gaze.enabled == not gaze_on, "the gaze switch toggles state.procedural.gaze.enabled")
SKS.call("set_procedural", { patch = { gaze = { enabled = gaze_on } } })
click_text("面部动画测试", true)
check(Panel.ui.page_state.basic.tab == "playback" and find("播放录制", true) ~= nil, "面部动画测试 tab: open without a fold")
-- 进阶 off: the advanced tabs go away and the page falls back to 总览
SKS.call("set_setting", { key = "advanced", value = false }); frame(); frame()
check(Panel.ui.page_state.basic.tab == "overview" and not find("总览", true) and find("表情强度", true) ~= nil,
    "进阶 off: no tab row, 总览 shown")
SKS.call("set_setting", { key = "advanced", value = true }); frame()
Panel.ui.win.h = h_before; frame()

-- debug page
click_text("设置与调试", true)
check(Panel.ui.page == "debug", "rail: 设置与调试")
check(find("基础设置", true) and find("调试", true) and find("界面设置", true) and find("SKS 设置", true)
    and find("关于", true) and find("运行环境", true) and find("面捕接收插件", true) and not find("性能", true),
    "设置与调试 opens on 基础设置: settings, about and environment")
-- REFramework: the Nexus build (870709ed, commit 2131) and older master builds get a red warning;
-- newer builds and other branches do not
do
    local saved = {}
    for _, k in ipairs({ "get_commit_count", "get_branch", "get_tag", "get_commits_past_tag" }) do saved[k] = reframework[k] end
    reframework.get_tag = function() return "v1.5.9.1" end
    reframework.get_commits_past_tag = function() return 373 end
    reframework.get_branch = function() return "master" end
    reframework.get_commit_count = function() return 2131 end
    frame()
    local old = find("REFramework 版本过旧") ~= nil
    reframework.get_commit_count = function() return 2272 end
    frame()
    local new = find("REFramework 版本过旧") == nil and find("REFramework", true) == nil
    reframework.get_branch = function() return "dev" end
    reframework.get_commit_count = function() return 100 end
    frame()
    local other = find("REFramework 版本过旧") == nil
    for k, f in pairs(saved) do reframework[k] = f end
    frame()
    check(old and new and other, "REFramework warning: Nexus build and older on master only")
end
local native = st.native_signals and st.native_signals.available
check((find("动画录制", true) ~= nil) == (native == true), "动画录制 tab only where native signals exist")
click_text("调试", true)
check(Panel.ui.page_state.debug.tab == "debug" and find("性能", true) and find("场景", true) and find("日志", true)
    and find("其他插件的控制", true) and not find("界面设置", true), "调试 tab: performance, external control, scene, log")
check(Panel.ui.page_state.debug.perf_details ~= true, "performance details are collapsed by default")
Panel.ui.page_state.debug.perf_details = true
local previous_height = Panel.ui.win.h
Panel.ui.win.h = 1040; frame()
check(find("最近 60 次：平均 / 最大 / P95", false) and not find("页面出错", false),
    "performance details render independent timing windows")
SNAPS[#SNAPS + 1] = { name = "性能详情", cmds = CMDS }
Panel.ui.page_state.debug.perf_details = false
Panel.ui.win.h = previous_height; frame()


-- 页面内输入：搜索立即更新，不打开弹窗；控件 ID 和位置跨帧保持稳定。
click_text("捏脸", true)
check(Panel.ui.page == "sculpt", "rail: 捏脸")
click_text("扫描装备", true); frame()
check(st.sculpt.scan ~= nil, "扫描装备 -> sculpt_scan")
local X = require("ShapeKeySystem_UI.TextInput")
local D = require("ShapeKeySystem_UI.Draw")
local W = require("ShapeKeySystem_UI.Widgets")
local search = find("搜索形态键…", true)
frame()
local rect = INPUT_RECTS.sculpt_filter
check(rect and search and math.abs(rect.x - search.x) < 1 and math.abs(rect.y - (search.y - 2)) < 8,
    "inline: ImGui overlays the original search field")
check(INPUT_WINDOWS.sculpt_filter == "##sks_inline_sculpt_filter" and find("完成", true) == nil
    and find("中文", true) == nil, "inline: stable window ID, no input dialog or game-form button")
INPUT_ACTIVE = "sculpt_filter"
INPUT_EDITS.sculpt_filter = "zzz_no_such_key"; frame(); frame()
check(find("没有匹配的形态键", false) ~= nil, "inline: live search filters the list")
KEYS[0x0D] = true; frame(); KEYS[0x0D] = false; frame()
check(Panel.ui.page_state.sculpt.filter == "zzz_no_such_key", "inline: IME Enter does not submit or clear search")
KEYS[0x2E] = true; frame(); KEYS[0x2E] = false; frame()
check(Panel.open, "inline: Delete edits text without closing the focused panel")
INPUT_EDITS.sculpt_filter = ""; frame(); frame()
check(not find("没有匹配的形态键", false), "inline: clearing the search shows keys again")
INPUT_ACTIVE = nil; frame()
check(IMGUI_STACK.var == 0 and IMGUI_STACK.color == 0 and IMGUI_STACK.width == 0
    and IMGUI_STACK.window == 0 and IMGUI_STACK.font == 0, "inline: ImGui stacks balanced")

-- 移除桥接依赖：即使 AVM 桥接存在也不得注册或读写它；换游戏名仍走相同控件。
local saved_game_name = reframework.get_game_name
avm_bridge = { register_runtime = function() error("SKS must not use AVM IME") end }
for _, game in ipairs({ "mhws", "mhrise", "re2", "re4" }) do
    reframework.get_game_name = function() return game end
    INPUT_EDITS.sculpt_filter = "中文测试"; frame(); frame()
    check(Panel.ui.page_state.sculpt.filter == "中文测试" and INPUT_WINDOWS.sculpt_filter == "##sks_inline_sculpt_filter",
        "inline: generic input path for " .. game)
end
avm_bridge, reframework.get_game_name = nil, saved_game_name
INPUT_EDITS.sculpt_filter = ""; frames(2)

-- 命名表单在保存操作栏下展开；通用选项、确定和取消保留原有语义。
click_text("另存为…", true); frames(2)
local form = Panel.ui.page_state.sculpt.name_form
check(form and find("另存为", true) ~= nil and INPUT_RECTS.sculpt_name,
    "inline: save-as expands an embedded naming row")
INPUT_EDITS.sculpt_name = "内联捏脸"; frames(2)
click_text("存为通用配置", false, -25)
check(form and form.extra.value == true, "inline: general preset option remains editable")
click_text("确定", true); frames(2)
check(not Panel.ui.page_state.sculpt.name_form and st.sculpt.preset and st.sculpt.preset.name == "内联捏脸"
    and st.sculpt.preset.folder == nil, "inline: confirm saves the named general preset")
click_text("另存为…", true); frames(2)
INPUT_EDITS.sculpt_name = "取消的配置"; frames(2)
click_text("取消", true); frames(2)
check(not Panel.ui.page_state.sculpt.name_form and st.sculpt.preset.name == "内联捏脸",
    "inline: cancel discards naming without saving")

-- 输入框不遮挡导航；切页后旧控件不能继续收到输入。
click_text("另存为…", true); frames(2)
INPUT_ACTIVE = "sculpt_filter"; frame()
click_text("表情", true); frame()
check(Panel.ui.page == "basic" and #X.fields == 0 and X.active == nil and not Panel.ui.page_state.sculpt.name_form,
    "inline: rail stays interactive, page switch discards the previous page's naming draft")
INPUT_ACTIVE = nil
click_text("捏脸", true); frame()

-- 在两个绘制回调之间登记布局；缩放、裁剪和异常清理不访问 d2d。
local saved_fields, saved_scale = X.fields, D.S
X.begin_layout(); D.S = 2
local changed
X.register("probe", 10, 20, 100, 28, "", function(t) changed = t end)
INPUT_EDITS.probe = "测试"; X.draw()
check(INPUT_RECTS.probe.x == 36 and INPUT_RECTS.probe.y == 40 and INPUT_RECTS.probe.w == 168
    and changed == "测试", "inline: logical geometry converted to physical pixels")
D.push_clip(0, 0, 60, 60); X.begin_layout()
check(not X.register("clipped", 10, 20, 100, 28, "") and #X.fields == 0,
    "inline: partly clipped controls create no input window")
D.pop_clip(); X.begin_layout()
X.register("probe", 10, 20, 100, 28, "")
local saved_input = imgui.input_text
imgui.input_text = function() error("input reset") end
local ok = pcall(X.draw)
imgui.input_text = saved_input
check(not ok and IMGUI_STACK.var == 0 and IMGUI_STACK.color == 0 and IMGUI_STACK.width == 0
    and IMGUI_STACK.window == 0 and IMGUI_STACK.font == 0, "inline: input errors release every ImGui resource")
X.fields, D.S = saved_fields, saved_scale
frame()

-- searchable select: while closed the ImGui buffer stays empty (the d2d layout runs a frame after
-- ImGui, so the click that opens it activates whatever was registered before)
local Wd = require("ShapeKeySystem_UI.Widgets")
X.begin_layout(); DRAWS = {}
Wd.search_select({}, "probe_search", 10, 20, 240, { { value = "a", label = "alpha" } }, "blink.L · fcParam_001", {})
check(X.fields[1] and X.fields[1].text == "" and find("blink.L · fcParam_001", true) ~= nil,
    "search select: closed field registers an empty buffer, the selection is drawn")
X.fields = saved_fields
frame()

-- an open dropdown removes the ImGui fields: their text is still drawn under the popup
INPUT_ACTIVE = "sculpt_filter"; INPUT_EDITS.sculpt_filter = "Bang"; frame(); frame(); INPUT_ACTIVE = nil; frame()
Wd.open_select = "sculpt_preset"; frame()
check(find("Bang", true) ~= nil and #X.fields == 0, "dropdown open: field text kept, ImGui windows removed")
Wd.open_select = nil; INPUT_EDITS.sculpt_filter = ""; frame(); frame()

-- undo with nothing to undo is not shown as an error
local errs = 0
for _, t in ipairs(Panel.ui.toasts) do if t.level == "error" then errs = errs + 1 end end
check(errs == 0, "no error toasts so far")

-- window drag by the title bar
local w0 = st.settings.window.x
local t = find("SHAPEKEYSYSTEM", true)
MOUSE.x, MOUSE.y, MOUSE.down = t.x + 200, t.y + 4, true; frame()
MOUSE.x = MOUSE.x + 50; frame()
MOUSE.down = false; frame(); CB.tick()
check(st.settings.window.x == w0 + 50, "title drag moves the window and saves it")

-- every page and every tab draws without a page error
for _, pt in ipairs(PAGE_TABS) do
    click_text(pt[1], true); MOUSE.x, MOUSE.y = 1500, 900; frame()
    for _, tab in ipairs(pt[2] or { false }) do
        local name = tab and (pt[1] .. " · " .. tab) or pt[1]
        if tab then click_text(tab, true); MOUSE.x, MOUSE.y = 1500, 900; frame() end
        local e = find("页面出错", false)
        if SHOT_LANG then
            -- the screenshot in another language; the page is found and checked in Chinese
            SKS.call("set_setting", { key = "language", value = SHOT_LANG }); frame()
            SNAPS[#SNAPS + 1] = { name = name, cmds = CMDS }
            SKS.call("set_setting", { key = "language", value = "zh" }); frame()
        else
            SNAPS[#SNAPS + 1] = { name = name, cmds = CMDS }
        end
        check(e == nil, "page " .. name .. " draws" .. (e and (": " .. e.s) or ""))
    end
end
local logged = 0
for _, l in ipairs(st.debug.log) do if l.text:find("panel", 1, true) then logged = logged + 1; print("  log:", l.text) end end
check(logged == 0, "no panel errors logged")

-- sculpt: slider on a key writes it; the narrow-window layout also draws
click_text("捏脸", true); frame()
local before = #DRAWS
Panel.ui.win.w = 640; frame()
check(find("页面出错", false) == nil and #DRAWS > 0, "narrow window draws")
Panel.ui.win.w = 920; frame()

-- autosave: the hint while an edit waits, saved by closing the panel, and its toggle
do
    local name=st.sculpt.keys[1].name
    local old=st.sculpt.keys[1].value
    SKS.call("set_sculpt_key",{name=name,value=old>0.5 and 0.2 or 0.8}); frame()
    check(find("关闭面板或换其他配置时自动保存",true)~=nil,"an edit waiting for autosave says when it is saved")
    Panel.set_open(false)
    check(not st.sculpt.dirty and find("有未保存的修改",true)==nil,"closing the panel saves the edit")
    Panel.set_open(true); frame()
    SKS.call("set_sculpt_key",{name=name,value=old}); Panel.set_open(false); Panel.set_open(true); frame()
    click_text("自动保存",true); check(st.settings.sculpt_autosave==false,"the toggle turns autosave off")
    click_text("自动保存",true); check(st.settings.sculpt_autosave==true,"and on again")
end

-- key groups: create one from the page, fill an option, switch it, delete it
check(find("键组", true) ~= nil and find("新建键组", true) ~= nil, "the key group section sits on the sculpt page")
click_text("新建键组", true); frames(2)
check(INPUT_RECTS.kg_name ~= nil, "新建键组 asks for a name")
INPUT_EDITS.kg_name = "发型"; frames(2)
click_text("确定", true); frames(2)
check(st.sculpt.key_groups[1] and st.sculpt.key_groups[1].name == "发型" and find("新增选项", true) ~= nil,
    "the new group opens in edit mode")
click_text("新增选项", true); frames(2)
click_text("确定", true); frames(2)
check(#st.sculpt.key_groups[1].options == 1 and find("1 选项 1", true) ~= nil, "an option added with its default name")
SKS.call("set_sculpt_key", { name = "Other", value = 0.8 }); frames(2)
click_text("收入已修改的键", true); frames(2)
local kopt = st.sculpt.key_groups[1].options[1]
check(#kopt.keys >= 1 and find("移出", true) ~= nil and find("添加形态键…", false) ~= nil,
    "收入已修改的键 lists the keys under the option, with a search box to add more")
SNAPS[#SNAPS + 1] = { name = "键组", cmds = CMDS }
click_text("完成", true); frames(2)
click_text("1 选项 1", true); frames(2)
check(st.sculpt.key_groups[1].value == 1, "clicking an option switches the group")
click_text("编辑", true); frames(2)
click_text("删除键组", true); frames(2)
check(#st.sculpt.key_groups == 0 and find("页面出错", false) == nil, "删除键组 removes it")
SKS.call("reset_sculpt_key", { name = "Other" }); frames(2)

hotkey()
check(not Panel.open, "Delete closes the panel")
frame()
check(#DRAWS == 0, "closed again: nothing drawn")
-- coexistence with ArmorVariantManager (shared blocker table)
local reg = __AVM_UI_INPUT_BLOCKER_STATES
check(type(reg) == "table" and reg.ShapeKeySystem == false, "registered in AVM's blocker table (off while closed)")
KEYS[0x24] = true; frame(); KEYS[0x24] = false; frame()
check(not Panel.open, "Home (AVM's key) does not open our panel")
local function quads() local n = 0; for _, c in ipairs(CMDS) do if c[1] == "quad" then n = n + 1 end end; return n end
reg.REFF = true
hotkey()
check(Panel.open, "REFF input protection allows opening SKS")
frame(); local q_reff = quads()
reg.REFF = nil; frame()
check(q_reff == quads(), "SKS still draws its cursor during REFF input protection")
reg.SWF = true; frame()
check(Panel.open, "SWF input protection does not close SKS")
if Panel.open then hotkey() end
check(not Panel.open and reg.SWF and __AVM_REFD2D_INPUT_BLOCKED, "closing SKS preserves SWF protection")
hotkey()
check(Panel.open and reg.ShapeKeySystem == true and __AVM_REFD2D_INPUT_BLOCKED == true, "open: published as blocking")
reg.ArmorVariantManager = true; frame()
check(not Panel.open, "AVM opening its panel closes ours")
check(reg.ShapeKeySystem == false and __AVM_REFD2D_INPUT_BLOCKED == true, "closed: AVM still blocking")
hotkey()
check(Panel.open, "ours can open while AVM is open")
local warned = false
for _, t in ipairs(Panel.ui.toasts) do if t.text:find("ArmorVariantManager", 1, true) then warned = true end end
check(not warned, "no notice about AVM: its flag does not tell whether its panel is open")
frame(); local q_flag = quads()
avm_bridge = {}; frame(); local q_avm = quads(); avm_bridge = nil
reg.ArmorVariantManager = false; frame(); local q_alone = quads()
reg.SWF = nil
check(q_flag == q_alone, "own cursor stays when AVM has no UI DLL to draw one")
check(q_alone == q_avm + 2, "no second cursor while AVM draws its own (cursor = 2 quads)")
hotkey()
check(not Panel.open and not __AVM_REFD2D_INPUT_BLOCKED, "both closed: nobody blocking")

-- a d2d without rounded shapes / ovals (other builds): drawing falls back, no errors
local saved_rr, saved_oval = d2d.fill_rounded_rect, d2d.oval
d2d = setmetatable({ fill_rounded_rect = false, rounded_rect = false, oval = false }, { __index = d2d })
d2d.fill_rounded_rect, d2d.rounded_rect, d2d.oval = nil, nil, nil
hotkey(); frame()
check(Panel.open and #DRAWS > 0 and not find("页面出错", false), "d2d without rounded rects still draws")
hotkey()

-- ImGui backend (players without d2d): settings.ui_backend = "imgui" draws from re.on_frame
local D = require("ShapeKeySystem_UI.Draw")
local function iframe()
    CB.tick()
    DRAWS, DRAWN_IMAGES, IMGUI_ERR = {}, {}, {}
    CB.frame()
    local n = #DRAWS
    CB.d2d_draw()
    return n
end
local function ihotkey() KEYS[VK_END] = true; iframe(); KEYS[VK_END] = false; iframe() end
local function iclick(s)
    local d = find(s, true)
    if not d then print("  (text not found: " .. s .. ")"); return false end
    MOUSE.x, MOUSE.y = d.x + 4, d.y + 6
    MOUSE.down = true; iframe(); MOUSE.down = false; iframe()
    return true
end
check(D.pick("auto") == "d2d" and D.pick("d2d") == "d2d" and D.pick("imgui") == "imgui", "backend pick: auto prefers d2d, imgui on request")
check(not SKS.call("set_setting", { key = "ui_backend", value = "vulkan" }), "unknown ui_backend rejected")
check(SKS.call("set_setting", { key = "ui_backend", value = "imgui" }) and st.settings.ui_backend == "imgui", "ui_backend setting stored")
ihotkey()
local n_frame = iframe()
check(D.backend == "imgui" and Panel.open, "imgui: panel opens")
local title = find("SHAPEKEYSYSTEM", true)
check(title ~= nil, "imgui: title drawn from re.on_frame")
check(title and title.c == 0xFF4AA2D6, "imgui: colours converted ARGB -> ABGR")
check(n_frame == #DRAWS, "imgui: the d2d callback draws nothing")
check(#DRAWN_IMAGES == 0 and #IMGUI_ERR == 0, "imgui: no images; points are {x, y}, colours integers" .. (IMGUI_ERR[1] and (": " .. IMGUI_ERR[1]) or ""))
for _, pt in ipairs(PAGE_TABS) do
    iclick(pt[1]); MOUSE.x, MOUSE.y = 1500, 900; iframe()
    for _, tab in ipairs(pt[2] or { false }) do
        local name = tab and (pt[1] .. " · " .. tab) or pt[1]
        if tab then iclick(tab); MOUSE.x, MOUSE.y = 1500, 900; iframe() end
        local e = find("页面出错", false)
        check(e == nil and #IMGUI_ERR == 0, "imgui: page " .. name .. " draws" .. (e and (": " .. e.s) or "") .. (IMGUI_ERR[1] and (": " .. IMGUI_ERR[1]) or ""))
        if tab == "总览" then
            check(find("表情配置", true) ~= nil and #DRAWN_IMAGES == 0, "imgui: basic page draws its controls without the face art")
        end
    end
end
iclick("基础设置"); iframe()
check(find("绘制方式", true) ~= nil and find("ImGui（REFramework", false) ~= nil, "imgui: settings show the backend")
-- d2d not installed: auto draws with imgui; neither backend: the panel stays closed
local saved_d2d = d2d
d2d = nil
SKS.call("set_setting", { key = "ui_backend", value = "auto" })
iframe()
check(D.backend == "imgui" and Panel.open and find("SHAPEKEYSYSTEM", true) ~= nil, "no d2d: auto uses imgui")
local saved_dl = imgui.get_background_draw_list
imgui.get_background_draw_list = nil
iframe()
check(D.backend == nil and not Panel.open, "no backend: panel closes")
ihotkey()
check(not Panel.open, "no backend: hotkey does not open it")
imgui.get_background_draw_list, d2d = saved_dl, saved_d2d
iframe()
check(D.backend == "d2d" and not Panel.open, "d2d back: auto uses it again")

-- Surface queries belong to the active draw callback; frame/input/layout read only the cache.
local saved_surface, saved_display = d2d.surface_size, imgui.get_display_size
local surface_calls, in_draw = 0, false
local surface_result, surface_error = { 2560, 1440 }, false
d2d.surface_size = function()
    surface_calls = surface_calls + 1
    assert(in_draw, "d2d surface queried outside its draw callback")
    if surface_error then error("device resetting") end
    return surface_result[1], surface_result[2]
end
-- Bind the mock renderer once; its results change across resets without replacing the API.
D.set_backend(nil); D.set_backend("d2d")
Panel.set_open(true)
CB.frame()
Blocker.surface(); D.surface_size()
check(surface_calls == 0, "surface: frame, input and layout never query d2d")
in_draw = true; CB.d2d_draw(); in_draw = false
local sw, sh = D.surface_pixels()
check(surface_calls == 1 and sw == 2560 and sh == 1440, "surface: d2d draw refreshes physical dimensions")
CB.frame(); Blocker.surface(); D.surface_size()
check(surface_calls == 1, "surface: cached dimensions remain safe between draw callbacks")

local invalid_sizes = { { 0, 1440 }, { -1, 1440 }, { math.huge, 1440 }, { 0/0, 1440 },
                        { "2560", 1440 }, { 2560, 0 }, {} }
for _, size in ipairs(invalid_sizes) do
    surface_result = size
    DRAWS, CMDS = {}, {}
    in_draw = true; CB.d2d_draw(); in_draw = false
    sw, sh = D.surface_pixels()
    check(#DRAWS == 0 and #CMDS == 0 and sw == 2560 and sh == 1440,
        "surface: invalid dimensions skip drawing and retain the cache")
end
surface_error = true
DRAWS, CMDS = {}, {}
in_draw = true; CB.d2d_draw(); in_draw = false
sw, sh = D.surface_pixels()
check(#DRAWS == 0 and #CMDS == 0 and sw == 2560 and sh == 1440,
    "surface: renderer reset skips drawing and retains the cache")
surface_error, surface_result = false, { 1920, 1080 }
DRAWS = {}; in_draw = true; CB.d2d_draw(); in_draw = false
sw, sh = D.surface_pixels()
check(#DRAWS > 0 and sw == 1920 and sh == 1080, "surface: rendering resumes after reset")

-- Installed d2d must not be queried when ImGui is the selected backend.
surface_calls = 0
d2d.surface_size = function() surface_calls = surface_calls + 1; error("inactive d2d") end
imgui.get_display_size = function() return { x = 2560, y = 1440 } end
SKS.call("set_setting", { key = "ui_backend", value = "imgui" })
SKS.call("set_setting", { key = "ui_scale", value = 2 })
iframe()
sw, sh = D.surface_pixels()
local lw, lh = D.surface_size()
check(surface_calls == 0 and sw == 2560 and sh == 1440 and lw == 1280 and lh == 720
    and find("SHAPEKEYSYSTEM", true) ~= nil, "surface: ImGui uses its own dimensions and UI scale")
Panel.set_open(false)
d2d.surface_size, imgui.get_display_size = saved_surface, saved_display
SKS.call("set_setting", { key = "ui_backend", value = "auto" })
SKS.call("set_setting", { key = "ui_scale", value = 1 })
iframe()
print("UI FAILS:", ufails)
