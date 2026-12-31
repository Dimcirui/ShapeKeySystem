-- "当前绑定" / 绑定到 (bind_config), save-in-place, armor names
local SKS = require("ShapeKeySystem_Core.API")
local Panel = require("ShapeKeySystem_UI.Panel")
local st = SKS.state
local bf = 0
local function check(cond, what)
    print((cond and "ok   " or "FAIL ") .. "[bind] " .. what)
    if not cond then bf = bf + 1 end
end
local function ticks(n) for _ = 1, n or 1 do CB.tick(); CB.frame() end end
local function frame() CB.tick(); CB.frame(); DRAWS, DRAWN_IMAGES, CMDS = {}, {}, {}; CB.d2d_draw() end
local function find(t) for _, d in ipairs(DRAWS) do if d.s:find(t, 1, true) then return d end end end
local function click(d) MOUSE.x, MOUSE.y = d.x + 4, d.y + 6; MOUSE.down = true; frame(); MOUSE.down = false; frame() end

SKS.call("rescan"); ticks(5)
local bi = st.presets.bind
check(bi and bi.model == "ch03_012_001" and bi.display == "刺花蜘蛛 α/β", "当前绑定 shows the armor name (" .. tostring(bi and bi.display) .. ")")

-- bind a sculpt preset: only that field changes, the rest of the binding stays
SKS.call("save_sculpt", { name = "Bind Test" }); ticks(2)
local before = st.presets.binding and st.presets.binding.profile_id
check(SKS.call("bind_config", { kind = "sculpt", name = "Bind Test" }), "bind_config sculpt")
SKS.call("rescan"); ticks(5)
check(st.presets.binding.sculpt == "Bind Test" and st.presets.binding.profile_id == before, "binding names the sculpt preset, profile kept")
check(st.presets.bind.active, "bind target is the binding in effect")
check(SKS.call("bind_config", { kind = "conditions", name = "Test Set" }), "bind_config conditions")
SKS.call("rescan"); ticks(5)
check(st.presets.binding.conditions == "Test Set" and st.presets.binding.sculpt == "Bind Test", "conditions bound, sculpt kept")
local okx, code = SKS.call("bind_config", { kind = "sculpt", name = "nope" })
check(not okx and code == "E_NOT_FOUND", "unknown config -> E_NOT_FOUND")

-- panel: sculpt row shows 已绑定 for the bound preset, 保存 overwrites your own preset without a prompt
KEYS[0x2E] = true; frame(); KEYS[0x2E] = false; frame()
Panel.ui.page = "sculpt"; frame(); frame()
check(find("Bind Test · 默认") ~= nil, "sculpt dropdown marks the default: Bind Test · 默认")
local function exact(t) for _, d in ipairs(DRAWS) do if d.s == t then return d end end end
check(exact("设为默认") == nil, "the default is selected -> no 设为默认 button")
local Sc = require("ShapeKeySystem_Core.Sculpt")
local k1 = st.sculpt.keys[1]
SKS.call("set_sculpt_key", { name = k1.name, value = (k1.value > 0.5) and 0.1 or 0.9 }); frame()
check(st.sculpt.dirty, "edited -> dirty")
local sv
for _, d in ipairs(DRAWS) do if d.s == "保存" then sv = d end end
if sv then click(sv) end
check(not Panel.ui.page_state.sculpt.name_form and not st.sculpt.dirty, "保存 on your own preset: saved in place, no name form")
-- a different preset selected -> 绑定到 button
SKS.call("save_sculpt", { name = "Other" }); frame(); frame()
local bt
for _, d in ipairs(DRAWS) do if d.s == "设为默认" then bt = d end end
check(bt ~= nil, "another preset selected -> 设为默认 next to the dropdown")
if bt then click(bt) end
SKS.call("rescan"); ticks(5); frame(); frame()
check(st.presets.binding.sculpt == "Other" and find("Other") and find("· 默认") ~= nil and exact("设为默认") == nil, "设为默认 binds it")
-- expression page bind bar
SKS.call("set_setting", { key = "advanced", value = true })
Panel.ui.page = "basic"; Panel.ui.page_state.basic = { tab = "mapping" }; frame()
check(not find("页面出错"), "expression page draws")
-- unsaved mapping edits are not thrown away by a binding that names another profile
local cur = st.expression.profile.id
local other = cur == "mmd" and "arkit" or "mmd"
local first = st.expression.channels[1].canonical
check(SKS.call("edit_node", { name = first, node = { const = 0.25 } }) and st.mapping.dirty, "mapping edited: dirty")
check(SKS.call("bind_config", { kind = "expression", name = other }), "bind_config expression")
SKS.call("rescan"); ticks(5)
local warned = false
for _, n in ipairs(st.runtime.notices or {}) do if n.text:find("映射修改未保存", 1, true) then warned = true end end
check(st.expression.profile.id == cur and st.mapping.dirty and warned, "dirty mapping: binding does not switch the profile, warns")
check(SKS.call("revert_mappings", {}) and not st.mapping.dirty, "revert_mappings clears dirty")
SKS.call("rescan"); ticks(5)
check(st.expression.profile.id == other, "after revert the binding switches the profile")
SKS.call("bind_config", { kind = "expression", name = cur }); SKS.call("rescan"); ticks(5)

-- sculpt groups name the armour and its slot; the id stays next to the count
local g1 = st.sculpt.groups[1]
check(g1 and g1.key == "ch03_012_0012" and g1.name == "刺花蜘蛛 α/β · 躯干",
    "sculpt group named by armour and slot (" .. tostring(g1 and g1.name) .. ")")
Panel.ui.page = "sculpt"; frame()
check(find("刺花蜘蛛 α/β · 躯干") ~= nil and find("ch03_012_0012 · ") ~= nil, "sculpt header shows the name, the id beside the count")

-- a user preset hides the mod's preset of the same name and folder
local U = require("ShapeKeySystem_Core.Util")
local folder
for _, e in ipairs(st.presets.sculpt) do if e.name == "Other" then folder = e.folder end end
U.save_json(U.path("mods", folder, "sculpt", "Other.json"), { schema = "sks.sculpt/1", name = "Other", values = {} })
SKS.call("sculpt_scan"); ticks(5)
local n_other, src_other = 0, nil
for _, e in ipairs(st.presets.sculpt) do if e.name == "Other" then n_other = n_other + 1; src_other = e.source end end
check(folder ~= nil and n_other == 1 and src_other == "user", "same-name mod sculpt preset hidden behind the user one")
U.save_json(U.path("mods", folder or "x", "sculpt", "Other.json"), {})

-- one binding per character: the body's model is primary; parts of another model take their own
-- mod's preset only for keys the character's presets do not name
local Presets = require("ShapeKeySystem_Core.Presets")
local Sculpt = require("ShapeKeySystem_Core.Sculpt")
local mixed = { { id = "ch03_029_0014", n = 40 }, { id = "ch03_012_0012", n = 10 }, { id = "ch03_012_0013", n = 5 } }
check(Presets.primary_part(mixed).id == "ch03_012_0012", "mixed outfit: the body's model is primary even with fewer channels")
local bodyless = { { id = "ch03_029_0014", n = 10 }, { id = "ch03_012_0013", n = 6 }, { id = "ch03_012_0011", n = 6 } }
check(Presets.folder_of(Presets.primary_part(bodyless).id) == "ch03_012_001", "no body worn: the model with the most channels")
check(Presets.binding_base("ch03_012_0014") == "ch03_012_0012", "a slot-4 part is bound through its slot-2 file")
local function fake(id, names) return { id = id, names = names, n = #names, mesh = { get_address = function() return id end } } end
local active = { values = { A = 0.5 }, overrides = {} }
local mod = { values = { B = 0.2 }, overrides = {} }
local fill = { values = { A = 0.9, B = 0.9, C = 0.7 }, overrides = {} }
Sculpt.rebuild({ fake("p1", { "x.A", "x.B" }), fake("p2", { "y.A", "y.B", "y.C" }) }, {},
    function(id) if id == "p2" then return active, mod, fill end return active, mod end)
local function key(n) for _, k in ipairs(Sculpt.K.keys) do if k.name == n then return k end end end
check(key("A").value == 0.5 and next(key("A").overrides) == nil and key("B").value == 0.2 and key("B").default == 0.2,
    "keys the character's presets name ignore the other model's preset")
check(key("C").value == 0.7 and key("C").default == 0.7, "a key only the other model's mod names takes its value")
local values = Sculpt.export_values()
check(values.C == 0.7, "saving puts that value into the character's preset")
SKS.call("sculpt_scan"); ticks(5)

-- 总体绑定管理: the binding lookup and the config files
Panel.ui.page = "files"; Panel.ui.page_state.files = { tab = "binding" }; Panel.ui.win.h = 1060; frame()
check(not find("页面出错") and find("绑定（查找过程）") and not find("加载"), "总体绑定管理 opens on 总体绑定")
st.presets.legacy = { { part = "ch03_012_0014", source = "user", path = "user/ch03_012_001/ch03_012_0014.json" } }
frame()
check(not find("页面出错") and find("用它替换整套绑定") and find("ch03_012_0014.json"), "old part bindings are listed with their actions")
st.presets.legacy = {}
check(find("导出为 mod"), "the binding card offers 导出为 mod")
-- user bindings of other mods: whose they are, and the button that takes one over
do
    local b = st.presets.binding
    local chain = b.chain
    b.chain = { { path = "auto/ModB", exists = true, hit = true, auto = "groups", preset = "ModB" },
        { path = "user/m/r.json", exists = true, owner = "ModA", note = "是另一个 mod 的保存" },
        { path = "user/m/r@x.json", exists = true, outdated = true, note = "没有记录属于哪个 mod，已改用 mod 自带的绑定" },
        { path = "mods/m/r.json", exists = false } }
    frame()
    check(not find("页面出错") and find("自动识别（键组）：ModB") and find("ModA 的保存"), "the lookup list names the identified preset and the owners")
    local n = 0
    for _, d in ipairs(DRAWS) do if d.s == "用到当前模型" then n = n + 1 end end
    check(n == 2, "bindings that do not apply can be taken over")
    SNAPS[#SNAPS + 1] = { name = "总体绑定", cmds = CMDS }
    b.chain = chain
end
KEYS[0x2E] = true; frame(); KEYS[0x2E] = false; frame()

-- 大集会所的 NPC 躯干也有形态键，通道更多时仍使用玩家套装的绑定。
local armor_name, armor_mesh = ARMOR._name, ARMOR._mesh
local player_part, npc_part = "ch03_060_0002", "ch03_002_0002"
ARMOR._name, HUB_NPC_ON = player_part, true
Presets.write_binding(player_part, { profile = cur })
Presets.write_binding(npc_part, { profile = other })
SKS.call("rescan"); ticks(5)
check(st.debug.status:find("NPC112_01_004", 1, true) ~= nil, "hub NPC found by the scene scan")
check(st.presets.binding and st.presets.binding.hit == "user/ch03_060_000/ch03_060_0002.json"
    and st.expression.profile.id == cur, "hub NPC cannot replace the player outfit's binding or profile")

Presets.tombstone_binding(player_part)
SKS.call("rescan"); ticks(5)
check(st.presets.binding == nil and st.presets.bind and st.presets.bind.part == player_part,
    "without a player binding the binding editor still targets the player's part")

ARMOR._mesh = nil
SKS.call("rescan"); ticks(5)
check(st.presets.binding == nil and st.presets.bind == nil, "an unmodded player outfit does not inherit the NPC's binding")

HUB_NPC_ON, COPY_ON = false, true
SKS.on_preview(true)
ticks(12)
check(st.presets.bind and st.presets.bind.part == armor_name, "a guild card copy still supplies the outfit when the player has no parts")

SKS.on_preview(false)
ARMOR._name, ARMOR._mesh, COPY_ON = armor_name, armor_mesh, false
Presets.tombstone_binding(npc_part)
SKS.call("rescan"); ticks(5)
print("BIND FAILS:", bf)
