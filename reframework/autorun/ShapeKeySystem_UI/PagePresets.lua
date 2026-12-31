-- ShapeKeySystem panel, advanced page "总体绑定管理". Tabs: 总体绑定 (the parent preset in effect,
-- its lookup chain and where the gains come from), 捏脸配置 (load / delete) and 表情配置 (use /
-- delete). The delete confirmation is shown on every tab.

local T = require("ShapeKeySystem_UI.Theme")
local D = require("ShapeKeySystem_UI.Draw")
local W = require("ShapeKeySystem_UI.Widgets")
local L = require("ShapeKeySystem_Core.I18n")

local Page = {}
local C = T.c
local max, min = math.max, math.min

local SOURCE = { builtin = "内置", mod = "mod 自带", mods = "mod 自带", user = "用户" }

local function confirm_bar(ctx, x, y, w)
    local pd = ctx.st.presets.pending_delete
    if not pd then return 0 end
    D.rrect(x, y, w, 40, 3, C.ink)
    D.outline(x, y, w, 40, 3, 1, C.warn)
    D.text_mid(L.f("删除「%s」？此操作不能撤销。", pd.name), x + 12, y + 6, 28, C.warn, W.body(), w - 200)
    if W.button("删除", x + w - 170, y + 6, 76, 28, { kind = "danger" }) then ctx.call("confirm_delete") end
    if W.button("取消", x + w - 86, y + 6, 76, 28, { kind = "ghost" }) then ctx.call("cancel_delete") end
    return 48
end

local function binding_card(ctx, x, y, w)
    local st, call = ctx.st, ctx.call
    local b = st.presets.binding
    local part = b and b.part or st.presets.bind and st.presets.bind.part
    local display = part
    for _, p in ipairs(st.scene.parts or {}) do
        if p.id == part then display = p.display or part; break end
    end
    local rows = b and #b.chain or 0
    local legacy = st.presets.legacy or {}
    local h = 60 + rows * 30 + (b and 50 or 30) + 44 + (#legacy > 0 and 28 + #legacy * 34 or 0)
    W.panel_box(x, y, w, h, true)
    local cy = y + 10
    local tw = W.h2("绑定（查找过程）", x + 12, cy)
    D.text(part and L.f("主部件 %s", display) or "没有带形态键的部件", x + 24 + tw, cy + 2, C.muted, W.small(), w - tw - 40)
    cy = cy + 30
    if b then
        for i, c in ipairs(b.chain) do
            local bg = c.hit and C.panel3 or C.panel
            D.rrect(x + 12, cy, w - 24, 26, 3, bg)
            D.outline(x + 12, cy, w - 24, 26, 3, 1, c.hit and C.brass or C.line)
            D.text_mid(tostring(i), x + 20, cy, 26, C.faint, W.mono())
            local tag = c.error and L.f("错误：%s", L.tr(c.error)) or (c.hit and "命中" or (c.exists and "存在 · 未采用" or "—"))
            if c.note then tag = L.tr(c.note) end
            if c.owner then tag = L.f("%s 的保存", c.owner) .. " · " .. (c.hit and L.tr("命中") or L.tr("未采用")) end
            local col = c.error and C.error or (c.hit and C.ok or c.outdated and C.warn or C.muted)
            local right = x + w - 24
            -- a user binding of another mod, or one that does not say: use it for the worn model
            if part and c.exists and (c.owner or c.outdated) and not c.hit then
                local bw = D.measure(W.small(), L.tr("用到当前模型")) + 20
                right = right - bw + 6
                if W.button("用到当前模型", right, cy + 2, bw, 22, { kind = "ghost", font = W.small() }) then
                    call("use_binding", { part = part, path = c.path })
                end
                right = right - 10
            end
            local tw2 = min(D.measure(W.small(), tag), w * 0.45)
            D.text_mid(tag, right - tw2, cy, 26, col, W.small(), tw2 + 2)
            local shown = c.auto and L.f(c.auto == "groups" and "自动识别（键组）：%s" or "自动识别（形态键）：%s", c.preset) or c.path
            D.text_mid(shown, x + 40, cy, 26, c.exists and C.text or C.faint, c.auto and W.small() or W.mono(), right - tw2 - x - 50)
            cy = cy + 30
        end
        cy = cy + 4
        D.text(L.f("表情配置：%s    捏脸配置：%s", tostring(b.expression or "-"), tostring(b.sculpt or "-")),
            x + 12, cy, C.text, W.body(), w - 24)
        cy = cy + 22
        if not b.fingerprint_ok then D.text("捏脸配置和当前网格的通道不一致（换过模型？）", x + 12, cy, C.warn, W.small(), w - 24) end
        cy = cy + 24
    else
        D.text("没有绑定，正在使用全局设置。", x + 12, cy, C.muted, W.body())
        cy = cy + 30
    end
    if part then
        local bx = x + 12
        local _, bw = W.button("把当前表情、捏脸配置和增益写入绑定", bx, cy, nil, 30, { kind = "primary" })
        if _ then
            call("write_binding", { part = part, expression = st.expression.profile and st.expression.profile.id,
                                    sculpt = st.sculpt.preset and st.sculpt.preset.name or nil, gains = true })
        end
        local rc, rw = W.button("恢复 mod 自带的绑定", bx + bw + 10, cy, nil, 30, { kind = "ghost" })
        if rc then call("restore_mod_binding", { part = part }) end
        if W.button("导出为 mod", bx + bw + rw + 20, cy, nil, 30, { kind = "ghost" }) then
            W.start_text(ctx.state, "export_form", { title = "作者前缀（英文字母、数字、下划线）", text = ctx.state.export_prefix or "",
                on_submit = function(prefix)
                    ctx.state.export_prefix = prefix
                    call("export_mod", { prefix = prefix })
                end })
        end
        cy = cy + 40
    end
    if #legacy > 0 then
        D.text("旧的部件绑定（已不再生效）", x + 12, cy, C.warn, W.small(), w - 24)
        cy = cy + 28
        for _, e in ipairs(legacy) do
            D.text_mid(e.path, x + 20, cy, 30, C.text, W.mono(), w - 330)
            local del = e.source == "user"
            if W.button("用它替换整套绑定", x + w - (del and 250 or 178), cy, 166, 30, { kind = "ghost" }) then
                call("adopt_legacy_binding", { part = e.part, source = e.source })
            end
            if del and W.button("删除", x + w - 76, cy, 64, 30, { kind = "danger" }) then
                call("request_delete", { kind = "binding", name = e.part })
            end
            cy = cy + 34
        end
    end
    return h
end

-- the prefix form of 导出为 mod
local function export_box(ctx, x, y, w)
    return W.text_form(ctx.state, "export_form", "export_prefix", x, y, w)
end

local function tuning_line(ctx, x, y, w)
    local tu = ctx.st.expression.tuning
    if not tu then return 0 end
    local text = L.f("表情增益与视线设置来自：%s", tu.source == "binding" and tostring(tu.path) or L.tr("全局设置 settings.json"))
        .. (tu.dirty and L.tr("  · 未保存") or "")
        .. (tu.profile_mismatch and L.f("  · 通道增益是为 %s 调的，暂不生效", tostring(tu.for_profile)) or "")
    local bw = 0
    if tu.source == "binding" then
        bw = 150
        if W.button("保存到绑定", x + w - bw, y, bw, 28, { kind = tu.dirty and "primary" or nil }) then ctx.call("save_tuning") end
    end
    D.text_mid(text, x, y, 28, tu.dirty and C.warn or C.muted, W.small(), w - bw - 10)
    return 36
end

local function list_box(ctx, title, x, y, w, items, row)
    local h = 36 + max(1, #items) * 32 + 6
    D.rrect(x, y, w, h, 3, C.panel)
    D.outline(x, y, w, h, 3, 1, C.line)
    D.rect(x + 1, y + 1, w - 2, 34, C.panel2)
    W.label(title, x + 10, y + 10)
    if #items == 0 then D.text("（空）", x + 10, y + 44, C.faint, W.small()) end
    for i, it in ipairs(items) do
        local ry = y + 36 + (i - 1) * 32
        if i > 1 then D.rect(x + 1, ry, w - 2, 1, C.line) end
        row(it, x + 10, ry, w - 20)
    end
    return h
end

local function sculpt_list(ctx, x, y, w)
    local st, call = ctx.st, ctx.call
    local cur_sculpt = st.sculpt.preset
    return list_box(ctx, "捏脸配置", x, y, w, st.presets.sculpt or {}, function(e, rx, ry, rw)
        local cur = cur_sculpt and cur_sculpt.name == e.name and cur_sculpt.folder == e.folder
        D.text_mid(e.name, rx, ry, 32, cur and C.brass or C.text, W.body(), rw * 0.45)
        local meta = L.tr(SOURCE[e.source] or e.source) .. " · " .. (e.folder or L.tr("通用"))
        D.text_mid(meta, rx + rw * 0.45, ry, 32, C.faint, W.small(), rw * 0.3)
        local bx = rx + rw - 46
        if e.source == "user" then
            if W.tbutton("删除", bx, ry + 5, { kind = "danger" }) then
                call("request_delete", { kind = "sculpt", name = e.name, folder = e.folder })
            end
            bx = bx - 50
        end
        if W.tbutton("加载", bx, ry + 5) then call("load_sculpt", { name = e.name, folder = e.folder }) end
    end)
end

local function profile_list(ctx, x, y, w)
    local st, call = ctx.st, ctx.call
    local ex = st.expression
    return list_box(ctx, "表情配置", x, y, w, st.presets.expression or {}, function(e, rx, ry, rw)
        local cur = ex.profile and ex.profile.id == e.id
        D.text_mid(e.name, rx, ry, 32, cur and C.brass or C.text, W.body(), rw * 0.5)
        D.text_mid(L.tr(SOURCE[e.source] or e.source) .. (e.extends and L.f(" · 继承 %s", e.extends) or ""), rx + rw * 0.5, ry, 32,
            C.faint, W.small(), rw * 0.3)
        local bx = rx + rw - 46
        if e.source == "user" then
            if W.tbutton("删除", bx, ry + 5, { kind = "danger" }) then call("request_delete", { kind = "profile", name = e.id }) end
            bx = bx - 50
        end
        if not cur and W.tbutton("使用", bx, ry + 5) then call("set_profile", { id = e.id }) end
    end)
end

local TABS = { { "binding", "总体绑定" }, { "sculpt", "捏脸配置" }, { "profile", "表情配置" } }

function Page.draw(ctx, x, y, w)
    local tab, th = W.tabs(ctx.state, x, y, w, TABS)
    local cy = y + th
    cy = cy + confirm_bar(ctx, x, cy, w)
    if tab == "sculpt" then
        cy = cy + sculpt_list(ctx, x, cy, w)
    elseif tab == "profile" then
        cy = cy + profile_list(ctx, x, cy, w)
    else
        cy = cy + binding_card(ctx, x, cy, w) + 10
        cy = cy + export_box(ctx, x, cy, w)
        cy = cy + tuning_line(ctx, x, cy, w)
    end
    return cy + 10 - y
end

return Page
