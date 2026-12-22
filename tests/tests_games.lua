-- game adapters: Registry.pick, the entry on an unsupported game or a failed adapter init,
-- adapters calling no sdk while loading, no game names in Core / UI, every builtin profile
-- against every game's dictionary
local SKS = require("ShapeKeySystem_Core.API")
local Games = require("ShapeKeySystem_Games.Registry")
local Wilds = require("ShapeKeySystem_Games.Wilds.Adapter")
local Profile = require("ShapeKeySystem_Core.Profile")
local gf = 0
local function check(cond, what)
    print((cond and "ok   " or "FAIL ") .. "[games] " .. what)
    if not cond then gf = gf + 1 end
end
local function short(path) return path:match("autorun/(.+)$") or path end

check(Games.game_name() == "mhwilds" and Games.pick("mhwilds") == Wilds and SKS.adapter == Wilds, "mhwilds picks the Wilds adapter")

-- ShapeKeySystem_Native.dll: one call for the fcParam joints gives the per-joint read's values
do
    local face = ROOT:call("get_Child")
    local joints, next_address = {}, 0x9000
    for n = 10, 14 do
        local j = face:getJointByName(string.format("fcParam_%03d", n))
        next_address = next_address + 0x10
        local address = next_address
        j.get_address = function() return address end
        joints[address] = j
    end
    local h = Wilds.bind(face, {10, 11, 12, 13, 14})
    FC[10], FC[11], FC[12], FC[13], FC[14] = 0.1, 0.5, 0, 1, 0.25
    local plain = {}
    sks_native = nil
    Wilds.read(h, plain, 2)
    local calls = 0
    sks_native = { joint_positions = function(addresses)
        calls = calls + 1
        local out = {}
        for i, address in ipairs(addresses) do
            local p = joints[address]:get_LocalPosition()
            out[(i - 1) * 3 + 1], out[(i - 1) * 3 + 2], out[(i - 1) * 3 + 3] = p.x, p.y, p.z
        end
        return out
    end }
    local batched = {}
    Wilds.read(h, batched, 2)
    local same = h.addresses and #h.addresses == 5
    for n = 10, 14 do same = same and math.abs((batched[n] or -1) - (plain[n] or -2)) < 1e-9 end
    check(same and calls == 1 and math.abs(plain[11] - 1) < 1e-9, "Wilds: one plugin call reads the fcParam joints with the same values")
    sks_native = { joint_positions = function() error("plugin failed") end }
    local fallback = {}
    Wilds.read(h, fallback, 2)
    check(math.abs((fallback[13] or 0) - 2) < 1e-9, "Wilds: a failed plugin call falls back to the per-joint read")
    -- shape-key mapping off: no fcParam joint is read, the channels read 0
    calls = 0
    sks_native = { joint_positions = function() calls = calls + 1; return {} end }
    local reads = 0
    local saved = {}
    for a, j in pairs(joints) do
        saved[a] = j.get_LocalPosition
        j.get_LocalPosition = function(...) reads = reads + 1; return saved[a](...) end
    end
    local Profile = require("ShapeKeySystem_Core.Profile")
    Profile.game_raws_off = true
    local off = {}
    Wilds.read(h, off, 2)
    Profile.game_raws_off = false
    check(calls == 0 and reads == 0 and off[11] == 0 and off[13] == 0,
        "Wilds: shape-key mapping off reads no fcParam joint and writes 0")
    for a, j in pairs(joints) do j.get_LocalPosition = saved[a] end
    -- weights queue for the plugin without strict bounds; a failed call writes them one by one
    local W = require("ShapeKeySystem_Core.Writer")
    local m = ARMOR._mesh
    local sent
    sks_native = { write_weights = function(address, idx, val, n) sent = {address = address, idx = idx[1], val = val[1], n = n}; return n end }
    local queued = W.begin_batch(m)
    local before = WEIGHTS[1]
    check(queued and W.set_weight(m, 1, 0.75, "JawOpen", queued) and WEIGHTS[1] == before, "Wilds: a write queues for the plugin")
    W.flush(queued)
    check(sent and sent.n == 1 and sent.idx == 1 and sent.val == 0.75 and sent.address == m:get_address(), "Wilds: flush sends the queued write in one call")
    sks_native = { write_weights = function() error("plugin failed") end }
    queued = W.begin_batch(m)
    W.set_weight(m, 1, 0.5, "JawOpen", queued); W.flush(queued)
    check(math.abs((WEIGHTS[1] or 0) - 0.5) < 1e-9, "Wilds: a failed plugin call writes the queued value")
    WEIGHTS[1] = before
    sks_native = nil
    for n = 10, 14 do FC[n] = nil end
    for _, j in pairs(joints) do j.get_address = nil end
end

-- the plugin lists the face transforms in one call; without it (or on error) Scene asks per component
do
    sks_native = nil
    check(Wilds.scene_face_candidates() == nil, "Wilds: no plugin, no face candidate list")
    local saved, saved_string, asked = sdk.to_managed_object, sdk.create_managed_string, nil
    sdk.to_managed_object = function(v) return v == 0x40 and "face" or nil end
    sdk.create_managed_string = function(s) return { get_address = function() return s end } end
    sks_native = { motion_joints = function(name) asked = name; return {0x40, 0x50} end }
    local list = Wilds.scene_face_candidates()
    check(asked == "fcParam_001" and list and #list == 1 and list[1] == "face",
        "Wilds: the plugin's fcParam_001 transforms become the face candidates")
    sks_native = { motion_joints = function() error("plugin failed") end }
    check(Wilds.scene_face_candidates() == nil, "Wilds: a failed plugin call leaves the per-component search")
    sdk.to_managed_object, sdk.create_managed_string, sks_native = saved, saved_string, nil
end
check(Games.pick("unsupported_test_game") == nil and Games.pick(nil) == nil, "an unknown game picks nothing")
check(not Wilds.complete_names and not Wilds.attach_display_names, "Wilds keeps engine channel names")
local Onimusha = Games.pick("onimusha_wots")
check(Onimusha and Onimusha.raw and Onimusha.bind and Onimusha.read,
    "onimusha_wots picks the bsControl adapter")
-- face mirror: Wilds, RE4R and Onimusha each build their own, with their own joints
local RE4 = Games.pick("re4")
do
    local H = require("ShapeKeySystem_Core.NameHash")
    local mesh = {call=function() return {call=function() return "@/Character/ch/head.mesh.250925211" end} end}
    local id = H.label(H.hash("CustomKey"))
    local saved = sks_native
    for _, adapter in ipairs({RE4, Games.pick("re9")}) do
        local names = {"Known", id}
        sks_native = {}
        check(not adapter.complete_names(mesh, 2, names) and names[2] == id, "old DLL keeps unknown hashes")
        sks_native = {mesh_names=function() return {"CustomKey", "Other"}, "a" end}
        check(not adapter.complete_names(mesh, 2, names) and names[2] == id, "one mismatched hash rejects the entire mesh")
    end
    sks_native = saved
end
check(Wilds.face_mirror and RE4 and RE4.face_mirror and Wilds.face_mirror ~= RE4.face_mirror
    and Wilds.face_mirror.view.binds[4].id == "COG" and RE4.face_mirror.view.binds[4].id == "Hip"
    and Wilds.face_mirror.view.binds[2].id == "Neck_0" and RE4.face_mirror.cfg.rigs.Neck_0
    and RE4.face_mirror.cfg.rigs.Hip and not RE4.face_mirror.cfg.rigs.COG and Onimusha.face_mirror
    and Onimusha.face_mirror ~= Wilds.face_mirror and Onimusha.face_mirror.view.binds[4].id == "COG",
    "face mirror per game: Wilds and Onimusha COG, RE4R Hip")
local rp, wp = RE4.face_mirror.part, Wilds.face_mirror.part
check(rp("head", "_chainsaw/character/ch/cha0/cha000/10/cha000_10.mesh") == "head"
    and rp("hair", "_chainsaw/character/ch/cha0/cha000/20/cha000_20.mesh") == "head"
    and rp("body", "_chainsaw/character/ch/cha0/cha000/00/cha000_00.mesh") == "body"
    and rp("wp4001", "_chainsaw/character/wp/wp40/wp4000/21/wp4000_21.mesh") == "weapon"
    and rp("wp5401", "_chainsaw/ui/ui2000/mesh/throwtarget_mesh.mesh") == "other",
    "RE4R face mirror parts: head / hair, body, weapon, other")
check(wp("Player_Face", "") == "head" and wp("ch03_012_0013", "") == "helm" and wp("ch03_012_0012", "") == "body"
    and wp("ch03_012_0011", "") == "arm" and wp("ch03_012_0014", "") == "legs" and wp("ch03_012_0015", "") == "waist"
    and wp("ch03_057_0016", "") == "body" and wp("Acc000_010", "") == "acc" and wp("Wp_Parent", "") == "weapon"
    and wp("WpSub_ReserveParent", "") == "weapon" and wp("HunterKnifeBase_R", "") == "weapon"
    and wp("SlingerRope", "") == "weapon" and wp("HeadToHip", "") == "other",
    "Wilds face mirror parts: face, armour by slot, accessories, weapons, other")
local op = Onimusha.face_mirror.part
check(op("Head", "art/model/character/ch0/ch001_00/20/ch001_00_20.mesh") == "head" and op("OniHead", "") == "head"
    and op("Body", "") == "body" and op("Gauntlet", "") == "body" and op("Amulet", "") == "body" and op("OniBody", "") == "body"
    and op("Cloak", "") == "cloak" and op("Gm800_000_00", "art/model/item/it0/it000_0210/it000_0210_00.mesh") == "weapon"
    and op("Body_Obstacle", "") == "other",
    "Onimusha face mirror parts: head / hair, body, cloak, swords and items, other")
check(Wilds.face_mirror.cfg.hide.weapon == true and Wilds.face_mirror.cfg.hide.legs == false
    and RE4.face_mirror.cfg.hide.weapon == true and RE4.face_mirror.cfg.hide.body == false and RE4.face_mirror.cfg.hide.legs == nil,
    "face mirror hide defaults per game: weapons hidden")
check(RE4.face_mirror.cfg.clip_front == 1 and Wilds.face_mirror.cfg.clip_front == 0.2
    and Onimusha.face_mirror.cfg.clip_front == 0.2 and Onimusha.face_mirror.cfg.hide.weapon == true
    and Wilds.face_mirror.cfg.follow_meter == true and Wilds.face_mirror.cfg.ev == -2
    and Onimusha.face_mirror.cfg.follow_meter == false and Onimusha.face_mirror.cfg.ev == 0,
    "face mirror per-game defaults: clip range (wide in RE4R, isolated), weapons hidden, Onimusha meters on its own")

-- the entry script run again; returns what it registered, hooked, wrote and showed
local function run_entry(game)
    local saved_cb, saved_re, saved_dump, saved_hooks = {}, {}, json.dump_file, HOOKS
    for k, v in pairs(CB) do saved_cb[k] = v end
    local regs, dumps = {}, 0
    for k, f in pairs(re) do
        saved_re[k] = f
        re[k] = function(...) regs[#regs + 1] = k; return f(...) end
    end
    json.dump_file = function(...) dumps = dumps + 1; return saved_dump(...) end
    HOOKS, TEXTS, GAME_NAME = {}, {}, game
    dofile(ENTRY)
    local ui = CB.ui
    if ui then ui() end
    local out = { regs = table.concat(regs, ","), hooked = next(HOOKS) ~= nil, dumps = dumps, text = table.concat(TEXTS, "\n") }
    for k, f in pairs(saved_re) do re[k] = f end
    for k in pairs(CB) do CB[k] = nil end
    for k, v in pairs(saved_cb) do CB[k] = v end
    json.dump_file, HOOKS, GAME_NAME = saved_dump, saved_hooks, "mhwilds"
    return out
end

local r = run_entry("unsupported_test_game")
check(r.regs == "on_draw_ui" and not r.hooked and r.dumps == 0, "unsupported game: only a menu line, no hooks, nothing written (" .. r.regs .. ")")
check(r.text:find("暂不支持当前游戏（unsupported_test_game）", 1, true) ~= nil, "unsupported game: the menu names the game")

local find_type = sdk.find_type_definition
sdk.find_type_definition = function(n) if n == "app.PlayerManager" then return nil end return find_type(n) end
r = run_entry("mhwilds")
local oni_failed = run_entry("onimusha_wots")
sdk.find_type_definition = find_type
check(r.regs == "on_draw_ui" and not r.hooked and r.dumps == 0, "adapter init fails: same as unsupported (" .. r.regs .. ")")
check(r.text:find("找不到类型 app.PlayerManager", 1, true) ~= nil, "adapter init fails: the menu gives the reason")
check(oni_failed.regs == "on_draw_ui" and not oni_failed.hooked and oni_failed.dumps == 0
    and oni_failed.text:find("找不到类型 app.PlayerManager", 1, true), "Onimusha init failure leaves only the menu reason")

-- D3: adapter files call no sdk at load (only the picked adapter's init may)
local real_sdk = sdk
sdk = setmetatable({}, { __index = function(_, k) error("sdk." .. tostring(k) .. " while loading", 2) end })
for _, f in ipairs(lua_files("ShapeKeySystem_Games")) do
    local chunk, err = loadfile(f)
    local ok, e = false, err
    if chunk then ok, e = pcall(chunk) end
    check(ok, "loads without sdk: " .. short(f) .. (ok and "" or (" " .. tostring(e))))
end
sdk = real_sdk

-- Onimusha conditions: HP, PlayerManager queries, oni gauges, action state bits, battle, lock-on and
-- speech of the controlling player; a new player context gives no HP for one sample (Core then
-- drops the baseline)
do
    local OC = Onimusha.conditions
    local function obj(addr, methods, fields)
        return { get_address = function() return addr end,
            get_field = function(_, n) return fields and fields[n] end,
            call = function(_, m) local v = methods[m]; if type(v) == "function" then return v() end; return v end }
    end
    local addr = 1
    local ENUM = { IDLE = 1, STAND = 2, ATTACK = 4, GUARD_WAIT = 8, DAMAGE = 16 }
    local health = obj(10, { get_Health = 605, get_MaxHealth = 1210 })
    local player = obj(11, { get_IsOniModeOn = true, get_OniEnergy = 1000, get_OniEnergyMax = 1250,
        get_OniChangeEnergy = 0, get_OniChangeEnergyMax = 1000, isOniUltimateAttackEnergyMax = false })
    local character = obj(12, { get_IsEventStart = false, getActionState = ENUM.STAND | ENUM.ATTACK })
    local context = function()
        return obj(addr, { get_Chara = obj(4, { get_HealthManager = health }), get_Player = player })
    end
    local manager = obj(2, { isPlayerDead = false, isPlayerDying = true, isUseItemAction = false,
        isWallRunAction = false, isReviveAction = false, isDeadHeatAction = false, isOniGateAbsorption = false,
        getInternalLockOnTarget = obj(13, {}),
        getControllingPlayer = function()
            return obj(3, { get_Context = context, get_Character = character, get_CharacterEntity = obj(14, {
                get_SubWeapon = obj(15, { isSubWeaponActionBowTwoHand = true, isSubWeaponActionBowQuickShot = false }),
                get_AutoWeaponOnOffSupporter = obj(16, { isWeaponOn = true }) }) })
        end })
    local work = obj(20, { get_Finished = false, get_Param = function()
        return obj(21, { get_ContextHolder = obj(1, {}) })
    end })
    local singletons = {
        ["app.PlayerManager"] = manager,
        ["app.EnemyManager"] = obj(30, { isCheckBattleMode = true, isCheckBossBattleMode = false }),
        ["app.SpeakManager"] = obj(31, { isWorking = true }, { _SingleWorkManager = obj(32, { get_Work = work }) }),
        ["app.PauseManager"] = obj(33, { get_IsMenuPause = false }),
    }
    local enum = { get_field = function(_, n)
        return { get_data = function() if ENUM[n] then return ENUM[n] end; return 0 end }
    end }
    local keep_sdk = sdk
    sdk = { get_managed_singleton = function(n) return singletons[n] end,
        find_type_definition = function(n) return n == "app.CharacterDef.ACTION_STATE_BIT" and enum or nil end }
    OC.reset()
    local V = {}
    local sampled = OC.sample(V)
    check(sampled and V.hp == 605 and V.hp_max == 1210 and V.dying == true and V.dead == false
        and V.oni_mode == true and V.oni_energy_pct == 80 and V.oni_change_pct == 0
        and V.oni_ultimate_ready == false, "Onimusha conditions read HP, player queries and oni gauges")
    check(V.act_stand == true and V.act_attack == true and V.act_idle == false and V.act_damage == false
        and V.act_parry == nil, "Onimusha conditions: action state bits, unknown bits unread")
    check(V.in_battle == true and V.boss_battle == false and V.lock_on == true and V.menu_pause == false
        and V.event_start == false, "Onimusha conditions: battle, boss, lock-on, pause and event")
    check(V.anyone_speaking == true and V.player_speaking == true, "Onimusha conditions: the player speaks")
    check(V.bow_aim == true and V.bow_quick_shot == false and V.weapon_on == true,
        "Onimusha conditions: bow aim, quick shot and drawn weapon")
    addr = 5
    V = {}
    OC.sample(V)
    check(V.hp == nil and V.dying == true, "Onimusha conditions: a new player context skips one HP sample")
    check(V.anyone_speaking == true and V.player_speaking == false, "Onimusha conditions: someone else speaks")
    V = {}
    OC.sample(V, 0, { oni_mode = true, act_attack = true })
    check(V.oni_mode == true and V.act_attack == true and V.dying == nil and V.hp == nil and V.in_battle == nil
        and V.bow_aim == nil and V.anyone_speaking == nil and V.menu_pause == nil and V.lock_on == nil,
        "Onimusha conditions: only the wanted groups are read")
    sdk = { get_managed_singleton = function() return nil end }
    check(OC.sample({}) == false, "Onimusha conditions: no player manager samples nothing")
    sdk = keep_sdk
    local ids = {}
    for _, d in ipairs(OC.defs) do ids[d.id] = true end
    check(ids.hp_pct and ids.dead and ids.oni_mode and ids.oni_energy_pct and ids.use_item and ids.act_guard_wait
        and ids.player_speaking, "Onimusha conditions define HP %, dead, oni, item use, guard and speech")
end

-- Core and UI name no game: no app.* / snow.* types, fcParam joints or ch02 / ch03 parts outside comments
local TOKENS = { "app.", "snow.", "fcParam_", "ch02", "ch03" }
local hits = {}
for _, sub in ipairs({ "ShapeKeySystem_Core", "ShapeKeySystem_UI" }) do
    for _, f in ipairs(lua_files(sub)) do
        local fh = io.open(f, "rb")
        local src = fh:read("a"); fh:close()
        src = src:gsub("%-%-%[(=*)%[.-%]%1%]", "")
        local n = 0
        for line in (src .. "\n"):gmatch("(.-)\r?\n") do
            n = n + 1
            local code = line:gsub("%-%-.*$", "")
            for _, t in ipairs(TOKENS) do
                if code:find(t, 1, true) then hits[#hits + 1] = short(f) .. ":" .. n .. " " .. t end
            end
        end
    end
end
check(#hits == 0, "Core / UI code names no game " .. table.concat(hits, ", "))

-- D6: every builtin profile compiles against every game's dictionary
local keep = Profile.adapter
for _, A in ipairs(Games.list) do
    Profile.adapter = A
    local sig = Profile.load_signals()
    Profile.load_all()
    local bad = {}
    for _, e in ipairs(Profile.list) do
        if e.source == "builtin" then
            local res = Profile.resolve(e.id)
            local pr, _, m = res and Profile.compile(res, {})
            if not pr then bad[#bad + 1] = e.id .. " " .. tostring(m) end
        end
    end
    check((#sig.list > 0 or (sig.none and A.raw == nil)) and #bad == 0,
        A.id .. ": every builtin profile compiles " .. table.concat(bad, "; "))
    if A.id == "mhwilds" then
        -- fcParam signals fall back to the face bones gestures and shouts move, by small regions
        local n, lost = 0, {}
        for _, s in ipairs(sig.list) do
            if s.fallback then
                n = n + 1
                if s.key == nil or s.key > 200 or #s.fallback ~= 1 or s.fallback[1] < 1000 then lost[#lost + 1] = s.name end
            end
        end
        local g = sig.groups
        -- cheekSquint (ZEC: smile and closed eye) has no bone: a cheek lift alone is not a closed eye
        check(n == 23 and #lost == 0 and not sig.by_name["cheekSquint.L"].fallback and #g.jaw == 4 and #g["eye.L"] == 5 and #g["mouthCorner.R"] == 6
            and not g.mouth and sig.by_name["blink.R"].mix_key == Profile.FALLBACK_MIX .. "eye.R",
            "mhwilds: 23 fcParam signals fall back to one bone signal each, by eye, brow, mouth corner, jaw and lower lip ("
            .. n .. ") " .. table.concat(lost, ", "))
    end
    if A.id == "onimusha_wots" then
        -- bsControl signals fall back to the face bones the auto lip and talk motions move
        local n, lost = 0, {}
        for _, s in ipairs(sig.list) do
            if s.fallback then
                n = n + 1
                if s.key == nil or s.key >= 1000 or #s.fallback ~= 1 or s.fallback[1] < 1000 then lost[#lost + 1] = s.name end
            end
        end
        check(n == 25 and #lost == 0 and sig.by_name.jawOpen.fallback and sig.by_name["blink.L"].fallback,
            "onimusha_wots: 25 bsControl signals fall back to one bone signal each (" .. n .. ") " .. table.concat(lost, ", "))
        local g = sig.groups
        check(g.mouth and g.eyes and g.brows and #g.eyes == 6 and #g.mouth > 20
            and sig.by_name.jawOpen.mix_key == Profile.FALLBACK_MIX .. "mouth",
            "onimusha_wots: fallback groups are the eyes, the brows and the whole mouth")
    end
end
Profile.adapter = keep
Profile.load_signals()
Profile.load_all()

-- Onimusha bone fallback: a region's face_joint signals count only after its bsControl has held still a while
do
    local gate, now = {}, 100
    local function mix(moving, step) now = now + step; return Onimusha.fallback_mix(gate, moving, now) end
    local first, early = mix(false, 0), mix(false, 0.6)
    for _ = 1, 10 do mix(false, 0.05) end
    local idle, moving, after = mix(false, 0), mix(true, 0.05), mix(false, 0.3)
    check(first == 0 and early > 0 and early < 1 and idle == 1 and moving == 0 and after == 0,
        "Onimusha fallback weight: 0 while the region's bsControl moves, fades in after it holds still")
end

-- a stand-in for sks_native.joint_read over mock joints (address -> joint), 14 slots per joint
local function fake_joint_read(by_addr, counter)
    return function(addrs, modes, out)
        if counter then counter.n = counter.n + 1 end
        out = out or {}
        local parts = { { 1, "get_LocalPosition", 0, { "x", "y", "z" } }, { 2, "get_LocalRotation", 3, { "x", "y", "z", "w" } },
                        { 4, "get_Position", 7, { "x", "y", "z" } }, { 8, "get_Rotation", 10, { "x", "y", "z", "w" } } }
        for i, a in ipairs(addrs) do
            local j, b = by_addr[a], (i - 1) * 14
            for _, part in ipairs(parts) do
                local v = (modes[i] & part[1]) ~= 0 and j and j[part[2]] and j[part[2]](j) or nil
                for k, key in ipairs(part[4]) do out[b + part[3] + k] = v and v[key] or false end
            end
        end
        return out
    end
end

-- Wilds bone fallback by region: a region's bone signals count only while its fcParam channels hold
-- still, so a jaw the bones open stays open while fcParam only lifts a mouth corner
do
    local keep_adapter = Profile.adapter
    Profile.adapter = Wilds
    local sig = Profile.load_signals()
    local ID = { w = 1, x = 0, y = 0, z = 0 }
    local fc, chin, corner_up = {}, 0, 0   -- fcParam z by number; chin drop and corner rise in mm
    local head = { get_Name = function() return "Head" end,
                   get_Position = function() return { x = 0, y = 1.5, z = 0 } end,
                   get_Rotation = function() return ID end }
    local function pos_joint(name, base, at)
        return { get_Name = function() return name end, get_Parent = function() return head end,
                 get_BaseLocalPosition = function() return base end, get_BaseLocalRotation = function() return ID end,
                 get_BaseLocalScale = function() return { x = 1, y = 1, z = 1 } end,
                 get_Position = function() local d = at(); return { x = base.x, y = 1.5 + base.y + d / 1000, z = base.z } end }
    end
    local joints = { Head = head,
        C_Chin_LOD00 = pos_joint("C_Chin_LOD00", { x = 0, y = -0.08, z = 0.09 }, function() return -chin end),
        L_cornerLip_LOD02 = pos_joint("L_cornerLip_LOD02", { x = 0.02, y = -0.05, z = 0.08 }, function() return corner_up end) }
    for n = 0, 200 do
        joints[string.format("fcParam_%03d", n)] = { get_LocalPosition = function() return { x = 0, y = 0, z = fc[n] or 0 } end }
    end
    local face = { getJointByName = function(_, name) return joints[name] end, get_address = function() return 0xFACE end }
    local jaw, smile = sig.by_name.jawOpen, sig.by_name["smile.L"]
    local keys, seen = {}, {}
    for _, s in ipairs({ jaw, smile }) do
        for _, k in ipairs(Profile.signal_keys(s)) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    end
    local h = Wilds.bind(face, keys)
    local clock, now = os.clock, 0
    os.clock = function() return now end
    local P = {}
    -- reads for `secs` seconds at 20 Hz, then the jaw and the left smile signal
    local function run(secs)
        for _ = 1, math.floor(secs * 20 + 0.5) do now = now + 0.05; Wilds.read(h, P, 100) end
        return Profile.signal_value(jaw, P), Profile.signal_value(smile, P)
    end
    local near = function(a, b) return math.abs(a - b) < 1e-3 end
    check(jaw.mix_key == Profile.FALLBACK_MIX .. "jaw" and smile.mix_key == Profile.FALLBACK_MIX .. "mouthCorner.L",
        "wilds bone fallback: the jaw and each mouth corner are their own regions")
    -- the bones open the jaw and lift the corner fully; fcParam lifts the corner a little
    chin, corner_up, fc[33] = 30, 30, 0.003
    local j, s = run(1)
    check(near(j, 1) and near(s, 0.3), "wilds bone fallback: bones open the jaw while fcParam alone sets the smile")
    fc[33] = 0
    local j0, s0 = run(0.2)
    j, s = run(1)
    check(near(j0, 1) and near(s0, 0) and near(j, 1) and near(s, 1),
        "wilds bone fallback: a corner fcParam lets go and the bone smile fades in after the region holds still")
    fc[52] = 0.002
    j = run(0.05)
    check(near(j, 0.2), "wilds bone fallback: a moving jaw fcParam mutes the jaw bones at once")
    fc[52] = 0
    j = run(0.3)
    check(near(j, 0), "wilds bone fallback: the jaw bones stay muted while the region was just moving")
    -- each source has its own scale; with game raws scaled to 0 moving fcParam no longer mutes bones
    fc[52], fc[33] = 0, 0
    j = run(1)
    check(near(Profile.signal_value(jaw, P, { 1, 0.5 }), 0.5) and near(Profile.signal_value(jaw, P, { 1, 0 }), 0),
        "wilds bone fallback: the bone scale scales the bone reading")
    fc[52] = 0.004
    run(0.05)
    check(near(Profile.signal_value(jaw, P), 0.4) and near(Profile.signal_value(jaw, P, { 0, 1 }), 1)
        and near(Profile.signal_value(jaw, P, { 0.5, 1 }), 0.2),
        "wilds bone fallback: game raws scaled to 0 let the bones through while fcParam moves")
    fc[52] = 0
    os.clock = clock
    Profile.adapter = keep_adapter
    Profile.load_signals()
end

-- Expression source strengths: a shape-key and a bone strength per region when the game reads bones
do
    local X = require("ShapeKeySystem_Core.Expression")
    local e = { region_gains = { brow = 1, eye = 0.5, nose_cheek = 1, mouth = 1.5 }, bone_gains = { eye = 1.2 } }
    local out, sc = {}, {}
    X.source_gains(e, { bones = false }, out, sc)
    check(out.eye == 0.5 and out.jaw == 1.5 and out.extra == 1 and sc.eye[1] == 1 and sc.eye[2] == 1,
        "source gains without bones: the region strength, nothing scaled")
    X.source_gains(e, { bones = true }, out, sc)
    local near = function(a, b) return math.abs(a - b) < 1e-9 end
    check(out.eye == 1.2 and near(sc.eye[1], 0.5 / 1.2) and sc.eye[2] == 1 and out.mouth == 1.5
        and sc.mouth[1] == 1 and near(sc.mouth[2], 1 / 1.5) and sc.brow[1] == 1 and sc.brow[2] == 1,
        "source gains with bones: the larger strength out, each source its share; unset bone strength uses the default")
    X.source_gains(e, { bones = true, shape = false }, out, sc)
    check(out.eye == 1.2 and sc.eye[1] == 0 and sc.eye[2] == 1 and sc.extra[1] == 0,
        "source gains: shape-key mapping off scales every game raw to 0")
    X.source_gains(e, { bones = true, bone = false }, out, sc)
    check(out.eye == 0.5 and sc.eye[1] == 1 and sc.eye[2] == 0, "source gains: bone mapping off scales every bone raw to 0")
    X.source_gains(e, { bones = true, shape = false, bone = false }, out, sc)
    check(out.eye == 0 and sc.eye[1] == 0 and sc.eye[2] == 0, "source gains: both off leave nothing")
end

-- Wilds bone signals: named dictionary signals read from face joints (BoneReads)
do
    local near = function(a, b) return a and math.abs(a - b) < 1e-6 end
    local ID = { w = 1, x = 0, y = 0, z = 0 }
    local up, turn = 0, 0   -- lip corner rise (mm) on top of its rest; eyelid turn (degrees)
    local head = { get_Name = function() return "Head" end,
                   get_Position = function() return { x = 0, y = 1.5, z = 0 } end,
                   get_Rotation = function() return ID end }
    local base = { x = 0.02, y = -0.05, z = 0.08 }
    local corner = { get_Name = function() return "L_cornerLip_LOD02" end, get_Parent = function() return head end,
                     get_BaseLocalPosition = function() return base end, get_BaseLocalRotation = function() return ID end,
                     get_BaseLocalScale = function() return { x = 1, y = 1, z = 1 } end,
                     get_Position = function() return { x = base.x, y = 1.5 + base.y + up / 1000, z = base.z } end }
    local lid = { get_Name = function() return "L_UpEyeLidJ_LOD02" end, get_Parent = function() return head end,
                  get_BaseLocalRotation = function() return ID end,
                  get_LocalRotation = function()
                      local h = math.rad(turn) / 2
                      return { x = math.sin(h), y = 0, z = 0, w = math.cos(h) }
                  end }
    local joints = { Head = head, L_cornerLip_LOD02 = corner, L_UpEyeLidJ_LOD02 = lid }
    local face = { getJointByName = function(_, n) return joints[n] end, get_address = function() return 0xB0E end }
    local kc, kl = Wilds.raw.parse("bone.mouthCornerUp.L"), Wilds.raw.parse("bone.eyeClose.L")
    check(kc and kc > 200 and kl and kl > 200 and Wilds.raw.label(kc) == "bone.mouthCornerUp.L",
        "wilds bone signals: bone.<name> parses above the fcParam range and labels back")
    check(Wilds.raw.parse("bone.nope") == nil and Wilds.raw.parse(201) == nil,
        "wilds bone signals: unknown names and fcParam numbers past 200 are rejected")
    local h, n = Wilds.bind(face, { kc, kl, Wilds.raw.parse("bone.browRaise.L") })
    check(h.signals and #h.signals.list == 2 and n == 2, "wilds bone signals: only signals whose joint the face has are bound")
    local P = {}
    -- rest -1.4 mm, deadzone 0.2 of 10 mm: -1.4 + 2 + 4 mm reads 0.6, past the deadzone 0.5
    up = -1.4 + 6; turn = -0.8 + 30 * (0.05 + 0.95 * 0.5)
    Wilds.read(h, P, 100)
    check(near(P[kc], 0.5) and near(P[kl], 0.5), "wilds bone signals: pos and rot read past rest and deadzone")
    up, turn = -5, -10
    Wilds.read(h, P, 100)
    check(P[kc] == 0 and P[kl] == 0, "wilds bone signals: motion against the sign reads 0")
    up, turn = 30, 90
    Wilds.read(h, P, 100)
    check(P[kc] == 1 and P[kl] == 1, "wilds bone signals: past full stays at 1")
    -- bone expression mapping off: no joint is read, the signals read 0 and no region weight is written
    local BoneReads = require("ShapeKeySystem_Core.BoneReads")
    local reads = 0
    local lpos, lrot = corner.get_Position, lid.get_LocalRotation
    corner.get_Position = function(...) reads = reads + 1; return lpos(...) end
    lid.get_LocalRotation = function(...) reads = reads + 1; return lrot(...) end
    BoneReads.off = true
    P[Profile.FALLBACK_MIX .. "eye.L"] = nil
    Wilds.read(h, P, 100)
    local off_ok = reads == 0 and P[kc] == 0 and P[kl] == 0 and P[Profile.FALLBACK_MIX .. "eye.L"] == nil
    BoneReads.off = false
    Wilds.read(h, P, 100)
    check(off_ok and reads > 0 and P[kc] == 1, "wilds bone signals: mapping off reads no joint and writes 0; back on reads again")
    corner.get_Position, lid.get_LocalRotation = lpos, lrot
    -- the plugin reads every signal joint in one call and gives the same values
    head.get_address = function() return 0x710 end
    corner.get_address = function() return 0x720 end
    lid.get_address = function() return 0x730 end
    local calls = { n = 0 }
    sks_native = { joint_read = fake_joint_read({ [0x710] = head, [0x720] = corner, [0x730] = lid }, calls) }
    local hn = Wilds.bind(face, { kc, kl })
    local same = true
    for _, pose in ipairs({ { 0.6, 4 }, { -1.4 + 6, -0.8 + 30 * 0.525 }, { 30, 90 }, { -5, -10 } }) do
        up, turn = pose[1], pose[2]
        local plain, batched = {}, {}
        local saved = sks_native
        sks_native = nil; Wilds.read(h, plain, 100); sks_native = saved
        Wilds.read(hn, batched, 100)
        same = same and near(batched[kc], plain[kc]) and near(batched[kl], plain[kl])
    end
    check(same and calls.n == 4 and hn.signals.addrs and #hn.signals.addrs == 3,
        "wilds bone signals: one plugin call per read, the same values as the per-joint read")
    sks_native = { joint_read = function() error("plugin failed") end }
    local fb = {}
    up, turn = 30, 90
    Wilds.read(hn, fb, 100)
    check(fb[kc] == 1 and fb[kl] == 1 and hn.signals.addrs == nil, "wilds bone signals: a failed plugin call falls back for good")
    sks_native = nil
    head.get_address, corner.get_address, lid.get_address = nil, nil, nil
    local sig = Profile.load_signals()
    check(sig.by_name["eyeClose.L"] and sig.by_name["eyeClose.L"].key == kl,
        "wilds bone signals: the dictionary maps the name to the bone key")
    -- Maya's smiling eyes: lower lid lift x mouth corner up, fading as a blink closes the eye
    Profile.load_all()
    local maya = Profile.compile(Profile.resolve("maya"), {})
    local slot
    for i, c in ipairs(maya and maya.channels or {}) do if c.name == "ウィンク" then slot = i end end
    local key = function(name) return sig.by_name[name].key end
    local ctx = { P = { [key("lowerLidRaise.L")] = 1, [key("mouthCornerUp.L")] = 0.75 }, A = {}, V = {} }
    local wink = slot and maya.channels[slot].fn
    check(wink and near(wink(ctx), 0.75), "maya: smiling eyes follow lower lid x mouth corner")
    ctx.P[key("eyeClose.L")] = 0.5
    check(wink and near(wink(ctx), 0.375), "maya: smiling eyes fade as the eye closes")
end

-- Wilds part signature: unchanged child addresses reuse the names, with a full read every 30 checks
do
    local reads = 0
    local function node(addr, name)
        local go = { call = function(_, m) if m == "get_Name" then reads = reads + 1; return name end end }
        local t = { addr = addr, next = nil }
        t.get_address = function() return t.addr end
        t.call = function(self, m)
            if m == "get_GameObject" then return go end
            if m == "get_Next" then return self.next end
        end
        t.rename = function(n) name = n end
        return t
    end
    local face, helm = node(0x100, "Player_Face"), node(0x200, "ch03_001_0013")
    face.next = helm
    local root = { get_address = function() return 0x50 end,
        call = function(_, m) if m == "get_Child" then return face end end }
    local s1 = Wilds.signature(root)
    local before = reads
    local s2 = Wilds.signature(root)
    check(s1 == "Player_Face|ch03_001_0013" and s2 == s1 and reads == before,
        "Wilds signature: same child addresses reuse the names")
    helm.addr = 0x300; helm.rename("ch03_002_0013")
    check(Wilds.signature(root) == "Player_Face|ch03_002_0013", "Wilds signature: a new child address reads the names again")
    helm.rename("ch03_003_0013")
    local seen
    for _ = 1, 31 do seen = Wilds.signature(root) end
    check(seen == "Player_Face|ch03_003_0013", "Wilds signature: a reused address is caught by the periodic full read")
end

-- Wilds fcParam read with ShapeKeySystem_Native.dll: joint_z writes the channels straight into P
do
    local saved = rawget(_G, "sks_native")
    local seen
    _G.sks_native = { joint_z = function(addrs, keys, P, scale)
        seen = { addrs[1], keys[1], scale }
        P[keys[1]] = 0.004 * scale
        return true
    end, joint_positions = function() error("not used") end }
    local P = {}
    Wilds.read({ 7, {}, addresses = { 0x70 }, keys = { 7 } }, P, 100)
    check(seen and seen[1] == 0x70 and seen[2] == 7 and math.abs(P[7] - 0.4) < 1e-9 and math.type(seen[3]) == "float",
        "Wilds read: one joint_z call fills the fcParam channels")
    _G.sks_native = saved
end

-- Wilds scene NPCs (hub hunters, townsfolk) count as minor; story NPCs and hunters do not
do
    local function root(name) return { call = function(_, m)
        if m == "get_GameObject" then return { call = function() return name end } end
    end } end
    check(Wilds.minor_root(root("NPC112_00_014")) and not Wilds.minor_root(root("NPC102_00_001"))
        and not Wilds.minor_root(root("Pl000_00")), "Wilds minor NPCs: hub NPCs only, not story NPCs or hunters")
end
check(Wilds.upper_face(1) and Wilds.upper_face(20) and Wilds.upper_face(101) and Wilds.upper_face(113)
    and not Wilds.upper_face(52) and not Wilds.upper_face(33)
    and Wilds.upper_face(Wilds.raw.parse("bone.browRaise.L")) and not Wilds.upper_face(Wilds.raw.parse("bone.jawDrop")),
    "Wilds upper face: eye and brow channels and bones, not the mouth")

-- Wilds part signature with ShapeKeySystem_Native.dll: one child_key call replaces the child walk
do
    local calls, key, reads = 0, "0x1,0x2,", 0
    local saved = rawget(_G, "sks_native")
    _G.sks_native = { child_key = function(addr, recursive)
        calls = calls + 1
        assert(addr == 0x60 and recursive == false)
        return key
    end }
    local go = { call = function(_, m) if m == "get_Name" then reads = reads + 1; return "Player_Face" end end }
    local face = { get_address = function() return 0x1 end, call = function(_, m) if m == "get_GameObject" then return go end end }
    local walks = 0
    local root = { get_address = function() return 0x60 end,
        call = function(_, m) if m == "get_Child" then walks = walks + 1; return face end end }
    local s1 = Wilds.signature(root)
    local w1, r1 = walks, reads
    local s2 = Wilds.signature(root)
    check(s1 == "Player_Face" and s2 == s1 and walks == w1 and reads == r1 and calls == 2,
        "Wilds signature: the plugin's child list decides that nothing changed")
    key = "0x1,0x3,"
    Wilds.signature(root)
    check(reads > r1, "Wilds signature: a new child list from the plugin reads the names again")
    _G.sks_native = saved
end

-- Wilds character search: NPC changes and loads schedule it, cutscenes keep the 60-frame search
do
    local WS = require("ShapeKeySystem_Games.Wilds.ActorSearch")
    local kind, npcs, hooks = "stable", "a", {}
    local lookup, hook = sdk.find_type_definition, sdk.hook
    sdk.find_type_definition = function() return { get_method = function(_, name) return name end } end
    sdk.hook = function(name, fn) hooks[name] = fn end
    local S = WS.install(function() return kind end, function() return npcs end)
    sdk.find_type_definition, sdk.hook = lookup, hook
    S.due(true)
    local function frames(n) local any = false; for _ = 1, n do any = S.due(false) or any end; return any end
    frames(60)   -- the first NPC read only remembers the cast
    check(not frames(120), "Wilds search: an unchanged scene does not search")
    npcs = "b"
    check(frames(60), "Wilds search: an NPC coming or going searches")
    kind = "playing"
    check(S.periodic() and S.due(true) and not S.due(false), "Wilds search: cutscenes follow Core's 60-frame search")
end

-- eye angles: the plugin reads both eyes in one call and gives the same angles
do
    local X = require("ShapeKeySystem_Core.Expression")
    local function eye(a, ang)
        return { get_address = function() return a end, get_LocalRotation = function()
            local y, x = math.rad(ang[1]) / 2, math.rad(ang[2]) / 2
            return { x = math.sin(x) * math.cos(y), y = math.cos(x) * math.sin(y), z = -math.sin(x) * math.sin(y), w = math.cos(x) * math.cos(y) }
        end }
    end
    local angL, angR = { 10, -5 }, { -8, 3 }
    local L, R = eye(0x61, angL), eye(0x62, angR)
    local settings = { invert = { yaw = false, pitch = true }, neutral = { L = { yaw = 1, pitch = 0 }, R = { yaw = -1, pitch = 0.5 } } }
    local function rig() return { eyes = { L = L, R = R }, angles = { L = {}, R = {} }, params = {} } end
    local plain, batched = rig(), rig()
    local calls = { n = 0 }
    sks_native = nil
    X.read(plain, {}, 1, false, settings, true)
    sks_native = { joint_read = fake_joint_read({ [0x61] = L, [0x62] = R }, calls) }
    X.read(batched, {}, 1, false, settings, true)
    local same = calls.n == 1
    for _, side in ipairs({ "L", "R" }) do
        for k = 1, 2 do same = same and math.abs((batched.angles[side][k] or 99) - (plain.angles[side][k] or -99)) < 1e-9 end
    end
    check(same and batched.angles.L.fresh, "eye angles: one plugin call for both eyes, the same angles as the per-joint read")
    local wrapped = { eyes = { L = { animation_eye = true, get_address = function() return 0x63 end }, R = R },
        angles = { L = {}, R = {} }, params = {} }
    local keep = X.adapter
    X.adapter = { eye_local_rotation = true, eye_angles = function() return 1, 2 end }
    calls.n = 0
    X.read(wrapped, {}, 1, false, settings, true)
    X.adapter = keep
    check(calls.n == 0 and wrapped.eye_batch == false, "eye angles: an eye read from the animation stays with the adapter")
    sks_native = nil
end

print("GAMES FAILS:", gf)
