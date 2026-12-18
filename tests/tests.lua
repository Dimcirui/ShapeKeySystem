local SKS = require("ShapeKeySystem_Core.API")
local st, live = SKS.state, SKS.live
local fails = 0
local function check(cond, what)
    print((cond and "ok   " or "FAIL ") .. what)
    if not cond then fails = fails + 1 end
end
local function ticks(n) for _ = 1, n do CB.tick(); CB.frame() end end
local function slot(name) for _, c in ipairs(st.expression.channels) do if c.canonical == name then return c.slot, c end end end
local function idx(chname) for i, n in ipairs(CHANNELS) do if n == chname then return i - 1 end end end

FC[1] = 0.01; FC[52] = 0.005; FC[33] = 0.004; FC[31] = 0.004; FC[175] = 0.01; FC[176] = 0.0
ticks(30)
check(#writes == 0, "no writes during the 60-frame warm-up")
ticks(45)
print("status:", st.debug.status)
check(#st.scene.rigs == 1 and st.scene.rigs[1].primary, "one primary rig")
check(#st.scene.parts == 1 and st.scene.parts[1].id == "ch03_012_0012", "only ch03 part listed (NPC ch00 filtered)")
local t = st.scene.rigs[1].targets[1]
print("target:", t.name, t.channels, t.writes)
check(t.channels == 8, "8 distinct matched channels (blink, jaw, lookIn, smile alias, innerUp, pucker, eyeLookIn, tongue)")
check(t.writes == 9, "9 mesh indices incl. JawOpen_LOD1")
print("reads per frame:", st.scene.rigs[1].reads)
-- signals with a bone fallback also read the other fcParams of their region, which gate the bones
check(st.scene.rigs[1].reads == 27, "reads pruned to the mesh's channels: 8 fcParams + 17 of their fallback regions + 2 eyes (was 51)")
check(math.abs(WEIGHTS[idx("blendShape1.EyeBlinkLeft")] - 1.0) < 1e-6, "eyeBlinkLeft = 1.0 (case-insensitive)")
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.5) < 1e-6, "JawOpen = 0.5")
check(math.abs(WEIGHTS[idx("blendShape1_LOD1.JawOpen_LOD1")] - 0.5) < 1e-6, "JawOpen_LOD1 driven too")
check(math.abs(WEIGHTS[idx("blendShape1.Mouth_Smile_Left")] - 0.6) < 1e-6, "SRanipal alias Mouth_Smile_Left = 0.4 + 0.4*0.5")
check(math.abs(WEIGHTS[idx("blendShape1.mouthPucker")] - 0.5) < 1e-6, "mouthPucker = 0.5*fc175")
check(WEIGHTS[idx("blendShape1.Other")] == nil, "unmatched channel never written")
local s_look = slot("LookInLeft")
print("eye L yaw", live.eye_angle.L.yaw, "LookInLeft w", live.weight[s_look])
check(math.abs(live.eye_angle.L.yaw - 10) < 0.1 and math.abs(live.weight[s_look] - 0.4) < 0.01, "eye yaw 10 deg -> LookInLeft 0.4 (25 deg full)")

local cov = st.expression.coverage
print("coverage", cov.arkit_hit, cov.arkit_total, cov.extra, cov.recommended)
check(cov.arkit_hit == 7, "ARKit coverage 7 (blink, jaw, smile, innerUp, pucker, eyeLookIn, tongue)")

-- gains
local s_jaw = slot("jawOpen")
check(SKS.call("set_master_gain", { value = 2 }), "set_master_gain")
ticks(1)
check(math.abs(live.weight[s_jaw] - 1.0) < 1e-6, "master gain 2 -> jaw 1.0")
SKS.call("set_region_gain", { region = "mouth", value = 0.5 })
ticks(1)
check(math.abs(live.weight[s_jaw] - 0.5) < 1e-6, "mouth region 0.5 (jaw group in mouth region)")
SKS.call("set_master_gain", { value = 1 }); SKS.call("set_region_gain", { region = "mouth", value = 1 })
SKS.call("set_channel_gain", { name = "jawOpen", value = 1.5 })
ticks(1)
check(math.abs(live.weight[s_jaw] - 0.75) < 1e-6, "channel gain 1.5 -> 0.75")
SKS.call("set_channel_gain", { name = "jawOpen", value = 1 })
-- Wilds reads face bones: each region has a bone expression strength next to its shape-key one,
-- and the two sources switch apart (this face has no calibrated bones, so only fcParam shows)
local ex_mouth = function()
    for _, r in ipairs(st.expression.regions) do if r.key == "mouth" then return r end end
end
check(st.expression.has_bones and st.expression.show_shape and st.expression.show_bone and ex_mouth().bone_gain == 1,
    "Wilds: regions show a shape-key and a bone strength, bone strength defaults to 1")
check(SKS.call("set_bone_gain", { region = "mouth", value = 0.4 }) and ex_mouth().bone_gain == 0.4
    and st.expression.regions[1].bone_gain == 1, "set_bone_gain sets one region")
check(not SKS.call("set_bone_gain", { region = "nope", value = 1 }), "set_bone_gain: unknown region refused")
SKS.call("set_region_gain", { region = "mouth", value = 0.5 })
ticks(1)
check(math.abs(live.weight[s_jaw] - 0.25) < 1e-6, "shape-key strength still scales fcParam with a lower bone strength")
SKS.call("set_region_gain", { region = "mouth", value = 1 })
SKS.call("set_setting", { key = "expression_shape_enabled", value = false })
ticks(1)
check(live.weight[s_jaw] == 0 and not st.expression.show_shape and st.expression.show_bone
    and require("ShapeKeySystem_Core.Profile").game_raws_off,
    "shape-key mapping off: fcParam not read, no longer drives the jaw, only the bone strength shows")
SKS.call("set_setting", { key = "expression_shape_enabled", value = true })
check(not require("ShapeKeySystem_Core.Profile").game_raws_off, "shape-key mapping on: fcParam read again")
SKS.call("set_setting", { key = "expression_bone_enabled", value = false })
ticks(1)
check(math.abs(live.weight[s_jaw] - 0.5) < 1e-6 and st.expression.show_shape and not st.expression.show_bone
    and require("ShapeKeySystem_Core.BoneReads").off,
    "bone mapping off: only the shape-key strength shows, fcParam unchanged, face bones not read")
SKS.call("set_setting", { key = "expression_bone_enabled", value = true })
check(not require("ShapeKeySystem_Core.BoneReads").off, "bone mapping on: face bones read again")
SKS.call("set_bone_gain", { region = "mouth", value = 1 })
SKS.call("set_gaze_gain", { value = 0 })
ticks(1)
check(live.weight[s_look] == 0, "gaze gain 0 -> LookInLeft 0")
SKS.call("set_gaze_gain", { value = 1 })
SKS.call("set_eye_cfg", { patch = { sets = { look = false } } })
ticks(1)
check(live.weight[s_look] == 0 and live.weight[slot("eyeLookInLeft")] > 0.3, "look set off, eye_look still on")
SKS.call("set_eye_cfg", { patch = { sets = { look = true } } })
SKS.call("calibrate_eye_neutral")
ticks(1)
check(math.abs(live.eye_angle.L.yaw) < 1e-6, "calibrate neutral -> yaw 0")

-- force / errors
local s_t = slot("tongueOut")
SKS.call("force_channel", { name = "tongueOut", on = true }); ticks(1)
check(WEIGHTS[idx("blendShape1.tongueOut")] == 1.0, "force tongueOut -> 1")
SKS.call("force_channel", { name = "tongueOut", on = false }); ticks(1)
check(WEIGHTS[idx("blendShape1.tongueOut")] == 0, "unforce -> 0")
local ok, code = SKS.call("set_channel_gain", { name = "nope", value = 1 })
check(not ok and code == "E_NOT_FOUND", "unknown channel -> E_NOT_FOUND")
ok, code = SKS.call("sculpt_scan")
check(ok, "sculpt_scan implemented (M2)")

-- mapping editor
ok, code = SKS.call("edit_node", { name = "tongueOut", node = { mul = { { ref = "jawOpen" }, { s = "smile.L" } } } })
check(ok, "edit_node tongueOut = jawOpen × smile.L")
ticks(1)
print("tongue", live.weight[s_t], select(2, slot("tongueOut")).source_text)
check(math.abs(live.weight[s_t] - 0.2) < 1e-6, "ref × signal = 0.5 × 0.4")
ok, code = SKS.call("edit_node", { name = "jawOpen", node = { ref = "tongueOut" } })
check(not ok and code == "E_NODE_INVALID", "ref cycle rejected")
ok, code = SKS.call("edit_node", { name = "jawOpen", node = { s = "nope" } })
check(not ok and code == "E_NODE_INVALID", "unknown signal rejected")
ok, code = SKS.call("edit_node", { name = "browInnerUp", node = { p = 120, curve = { deadzone = 0.5 } } })
check(ok, "raw param node accepted")
FC[120] = 0.0075; ticks(3)
check(math.abs(live.weight[slot("browInnerUp")] - 0.5) < 1e-6, "new raw param read after auto rescan, deadzone 0.5 on 0.75 -> 0.5")
ok, code = SKS.call("save_profile", {})
check(not ok and code == "E_READONLY", "overwrite builtin -> E_READONLY")
local ok2, c2, m2, res = SKS.call("save_profile", { as_name = "My Test" })
check(ok2 and res.id == "My Test", "save as user profile")
check(st.expression.profile.source == "user", "now on user profile")
SKS.call("set_profile", { id = "arkit" }); ticks(3)
check(st.expression.profile.id == "arkit" and live.weight[s_t] == 0, "back to builtin arkit, tongue 0 again")
SKS.call("set_profile", { id = "My Test" }); ticks(3)
check(math.abs(live.weight[slot("tongueOut")] - 0.2) < 1e-6, "saved profile reloads its edit")

-- live signals / ui
SKS.set_ui_open(true, true); ticks(1)
check(math.abs(live.signal[1] - 1.0) < 1e-6, "live.signal[blink.L] = 1")
check(live.region_activity[2] >= 1.0, "eye region activity")
CB.ui()

-- disable
local n0 = #writes
SKS.call("set_enabled", { on = false }); ticks(2)
check(WEIGHTS[idx("blendShape1.EyeBlinkLeft")] == 0 and WEIGHTS[idx("blendShape1.JawOpen")] == 0, "disable zeroes channels")
local n1 = #writes; ticks(5)
check(#writes == n1, "no writes while disabled")

-- write skipping
SKS.call("set_enabled", { on = true }); ticks(3)
local n2 = #writes; ticks(10)
check(#writes == n2, "steady state: no writes when values are unchanged")
-- periodic rescan keeps warm-up and last values (no pause, no rewrite)
local n3 = #writes
SKS.call("rescan"); ticks(3)
check(#st.scene.rigs == 1 and #writes == n3, "rescan of the same mesh: no warm-up pause, no rewrite")
FC[52] = 0.008; ticks(1)
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.8) < 1e-6, "still writing right after rescan")

-- periodic scan in gameplay: skipped while the hunter's parts are unchanged; an armour mesh whose
-- channels load after the part appeared still rescans
do
    local Scene = require("ShapeKeySystem_Core.Scene")
    local scans, real_scan = 0, Scene.scan
    Scene.scan = function(...) scans = scans + 1; return real_scan(...) end
    local period = st.settings.periodic_scan_sec
    ROOT.get_address = function() return 0x2000 end   -- the skip compares the root's address
    SKS.call("set_setting", { key = "periodic_scan_sec", value = 1 }); ticks(3)
    scans = 0
    -- 帧数固定（后面的测试按帧对齐），每帧等 13 毫秒，合计超过 1.3 秒
    for _ = 1, 100 do
        local t = os.clock() + 0.013
        while os.clock() < t do end
        ticks(1)
    end
    check(scans == 0, "periodic scan with unchanged hunter parts: skipped")
    local m = ARMOR._mesh
    local num = m.get_BlendShapeChannelNum
    m.get_BlendShapeChannelNum = function() return 0 end
    ticks(40)
    m.get_BlendShapeChannelNum = num
    ticks(40)
    check(scans > 0 and #st.scene.rigs == 1, "an armour mesh without channels yet changes the signature and rescans")
    SKS.call("set_setting", { key = "periodic_scan_sec", value = period }); ticks(3)
    Scene.scan, ROOT.get_address = real_scan, nil
end

-- a rescan of the same face keeps its parameter handles; a drop binds again
do
    local binds, real_bind = 0, SKS.adapter.bind
    local face = ROOT.get_Child()
    face.get_address = function() return 0x2100 end   -- reuse is keyed by the face's address
    SKS.call("rescan"); ticks(3)
    SKS.adapter.bind = function(...) binds = binds + 1; return real_bind(...) end
    SKS.call("rescan"); ticks(3)
    check(binds == 0 and #st.scene.rigs == 1, "a rescan of the same face reuses its bound parameters")
    FC[52] = 0.004; ticks(40)
    check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.4) < 1e-6, "reused parameters still read the face")
    SKS.on_rebuilt(); ticks(40)
    check(binds > 0, "after the rigs are dropped the face is bound again")
    SKS.adapter.bind, face.get_address = real_bind, nil
    ticks(40)
end

-- a full collection only when references were taken since the last one
do
    local real, full = collectgarbage, 0
    collectgarbage = function(what, ...) if what == "collect" then full = full + 1 end; return real(what, ...) end
    ticks(40)
    check(#st.scene.rigs == 1, "rigs before the release test")
    SKS.on_segment(1); SKS.on_segment(2)
    local first = full
    ticks(40); SKS.on_segment(3)
    collectgarbage = real
    check(first == 1 and full == 2, "two releases with no scan between collect once; after a scan it collects again")
    SKS.on_rebuilt(); ticks(40)
end

-- another hunter rebuilt its equipment (hub, other players): the master hunter keeps driving, no
-- full collection, and a burst of rebuilds rescans once
do
    local Scene = require("ShapeKeySystem_Core.Scene")
    local real, full = collectgarbage, 0
    local real_scan, scans = Scene.scan, 0
    ticks(40)
    collectgarbage = function(what, ...) if what == "collect" then full = full + 1 end; return real(what, ...) end
    Scene.scan = function(opts) if not opts.faces then scans = scans + 1 end; return real_scan(opts) end
    local n = #writes
    for i = 1, 5 do SKS.on_rebuilt(0x7777 + i); FC[52] = 0.001 * i; ticks(3) end
    local kept = #st.scene.rigs == 1 and #writes > n
    ticks(40)
    collectgarbage, Scene.scan = real, real_scan
    check(kept and full == 0, "another hunter's equipment rebuild keeps the master hunter driven, with no full collection")
    check(scans == 1, "a burst of other hunters' rebuilds rescans once")
end

-- the other characters' scan and the hunter's never run in the same frame
do
    local Scene = require("ShapeKeySystem_Core.Scene")
    local AI = require("ShapeKeySystem_Core.ActorInstances")
    local real, tick_no, kinds, both = Scene.scan, 0, {}, 0
    Scene.scan = function(opts)
        local k = opts.faces and "actors" or "hunter"
        kinds[tick_no] = kinds[tick_no] or {}
        kinds[tick_no][k] = true
        return real(opts)
    end
    SKS.on_rebuilt(); AI.refresh_soon()
    local actors_seen, hunter_seen = false, false
    for i = 1, 80 do
        tick_no = i; ticks(1)
        local k = kinds[i]
        if k then
            if k.actors and k.hunter then both = both + 1 end
            actors_seen, hunter_seen = actors_seen or k.actors, hunter_seen or k.hunter
        end
    end
    Scene.scan = real
    check(actors_seen and hunter_seen and both == 0, "the hunter scan waits a frame when other characters were scanned in that frame")
end

-- binding files read during one scan are reused by the next scans for a while; a rescan reads again
do
    local Presets = require("ShapeKeySystem_Core.Presets")
    local U = require("ShapeKeySystem_Core.Util")
    local real, reads = U.load_json, 0
    U.load_json = function(...) reads = reads + 1; return real(...) end
    Presets.forget_files()
    local function lookup() Presets.begin_batch(); Presets.resolve_binding("ch03_012_0012"); Presets.end_batch() end
    lookup(); local first = reads
    lookup(); local again = reads - first
    Presets.resolve_binding("ch03_012_0012"); local outside = reads - first
    SKS.call("rescan"); lookup(); local after = reads - first - outside
    U.load_json = real
    check(first > 0 and again == 0 and outside > 0 and after > 0,
        "a second scan reuses the binding files read; reads outside a scan and after a rescan go to disk")
end

-- after a release, other characters that scanned just before the hunter's rescan are not scanned again
do
    local Scene = require("ShapeKeySystem_Core.Scene")
    local AI = require("ShapeKeySystem_Core.ActorInstances")
    local real, events = Scene.scan, {}
    ticks(40)
    Scene.scan = function(opts) events[#events + 1] = opts.faces and "actors" or "hunter"; return real(opts) end
    SKS.on_rebuilt()
    for i = 1, 60 do
        if i == 13 then AI.refresh_soon() end   -- the other characters' scan lands just before the hunter's
        ticks(1)
    end
    Scene.scan = real
    local after_hunter = 0
    for k, e in ipairs(events) do
        if e == "hunter" then for j = k + 1, #events do if events[j] == "actors" then after_hunter = after_hunter + 1 end end; break end
    end
    check(#events >= 2 and after_hunter == 0, "after a release the other characters are not scanned again after the hunter's rescan")
end

-- with channel names from the engine, scanning other characters builds no name hash table
do
    local NH = require("ShapeKeySystem_Core.NameHash")
    local AI = require("ShapeKeySystem_Core.ActorInstances")
    local Labels = require("ShapeKeySystem_Core.Labels")
    local real, built, names = NH.table, 0, Labels.names
    NH.table = function(...) built = built + 1; return real(...) end
    Labels.names = { table.unpack(names) }   -- a new list: the cached table is out of date
    AI.refresh_soon(); ticks(70)
    NH.table, Labels.names = real, names
    check(built == 0, "other characters' scan hashes no names when the engine names channels")
end

-- performance mode: the cheaper of the user's value and the mode's, the user's settings unchanged
do
    local se = st.settings
    local user = { se.periodic_scan_sec, se.write_epsilon, se.actor_expression_interval, se.scene_search_always }
    SKS.call("set_setting", { key = "performance_mode", value = true }); ticks(1)
    local e = se.effective
    check(se.performance_mode == true and e.periodic_scan_sec == 30 and e.write_epsilon == 0.003
        and e.actor_expression_interval == 2 and e.scene_search_always == false,
        "performance mode: 30 s rescans, epsilon 0.003, other characters every 2 frames, no scene search")
    check(se.periodic_scan_sec == user[1] and se.write_epsilon == user[2], "performance mode keeps the user's own settings")
    SKS.call("set_setting", { key = "periodic_scan_sec", value = 0 })
    SKS.call("set_setting", { key = "write_epsilon", value = 0.01 }); ticks(1)
    check(se.effective.periodic_scan_sec == nil and se.effective.write_epsilon == nil,
        "a cheaper value of the user's stays in effect")
    SKS.call("set_setting", { key = "performance_mode", value = false }); ticks(1)
    check(next(se.effective) == nil, "performance mode off: the user's settings again")
    SKS.call("set_setting", { key = "periodic_scan_sec", value = user[1] })
    SKS.call("set_setting", { key = "write_epsilon", value = user[2] }); ticks(3)
    check(se.npc_distance == 20 and se.npc_offscreen_pause == true, "other characters pause beyond 20 m and off screen by default")
end

-- in gameplay a copy of the hunter whose parts change is retired alone: the master keeps writing
do
    local Trail = require("ShapeKeySystem_Core.Trail")
    local trail, event = {}, Trail.event
    Trail.event = function(fmt, ...) trail[#trail + 1] = select("#", ...) > 0 and string.format(fmt, ...) or fmt end
    COPY_ON = true; SKS.call("rescan"); ticks(40)
    check(#st.scene.rigs == 2, "gameplay scene search finds the hunter copy")
    local scene_list = SCENE:call("findComponents", "via.motion.Motion")
    local cface = scene_list:call("GetValue", 0):call("get_GameObject"):call("get_Transform")
    local copy_armor = cface:get_Next()
    local name = copy_armor._name
    copy_armor._name = "ch03_012_0013"
    trail = {}; ticks(31)
    local retired, dropped = false, false
    for _, l in ipairs(trail) do
        if l:find("retired rig", 1, true) == 1 then retired = true end
        if l:find("released rigs", 1, true) == 1 then dropped = true end
    end
    check(retired and not dropped, "the changed copy is retired alone, the rigs are not dropped")
    local n = #writes; FC[52] = 0.006; ticks(1)
    check(#writes > n and math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.6) < 1e-6, "the master hunter keeps writing right away")
    ticks(30)
    check(#st.scene.rigs == 2, "the retired copy comes back with the next scan")
    copy_armor._name, COPY_ON = name, false
    SKS.call("rescan"); ticks(40)
    Trail.event = event
end

-- cutscene with cutscene_drive off: the gate pauses nothing, the master hunter stays driven
check(st.settings.cutscene_drive == true, "cutscene_drive defaults to on")
SKS.call("set_setting", { key = "cutscene_drive", value = false })
DEMO.busy = true; ticks(1)
check(#st.scene.rigs == 1 and not st.debug.status:find("paused"), "cutscene: no pause")
FC[52] = 0.01; ticks(20)
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 1.0) < 1e-6, "cutscene: the master hunter keeps being driven")
DEMO.busy = false; ticks(110)
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 1.0) < 1e-6, "after cutscene: writing again")

-- stop hook in gameplay (MH Wilds calls requestStop on hits): no cutscene, the face keeps being driven
check(SKS.on_release("requestStop") == false, "stop hook with no cutscene: reports nothing released")
local n4 = #writes; FC[52] = 0.004; ticks(2)
check(#writes > n4, "stop hook with no cutscene: ignored, writing goes on")

-- skip request / equipment rebuild / mesh not ready
DEMO.busy = true; ticks(1)
SKS.on_release("requestSkip")
check(#st.scene.rigs == 1, "state.scene keeps last scan info")
local n5 = #writes; FC[52] = 0.002; ticks(5)
check(#writes == n5, "skip request: all rigs released immediately")
DEMO.busy = false
ticks(200)
check(#writes > n5, "skip request: rescans on its own after settle + warm-up")
SKS.on_rebuilt(); local n6 = #writes; ticks(10)
check(#writes == n6, "equip rebuild: released until the rescan")
ticks(10)
check(#writes > n6, "equip rebuild: a mesh found again resumes without a new warm-up")
ticks(90)
MESH_STATE.ready = false; local n7 = #writes; FC[52] = 0.009; ticks(3)
check(#writes == n7, "mesh not ready: no writes, rig dropped")
MESH_STATE.ready = true; ticks(130)
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.9) < 1e-6, "mesh ready again: writing resumes")

-- player not set up: menu mode (title / save select), hunters in the scene are driven
SETUP = false; local m0 = #writes; FC[52] = 0.003; ticks(12)
check(#writes == m0, "menu mode: let go on entering, nothing written yet")
ticks(60)
check(st.debug.status:find("[menu]", 1, true) ~= nil, "menu mode: scanned with scene search")
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.3) < 1e-6, "menu mode: hunter driven")
for _ = 1, 5000 do SKS.on_menu("GUI010100", false) end; ticks(1)   -- per-frame spam
for _ = 1, 5000 do SKS.on_menu("GUI010100", false) end; ticks(1)

SKS.on_menu("GUI010102", true); local m1 = #writes; FC[52] = 0.006; ticks(5)
check(#writes == m1, "menu GUI open: released")
ticks(60)
check(math.abs(WEIGHTS[idx("blendShape1.JawOpen")] - 0.6) < 1e-6, "menu GUI open: driving again")
SETUP = true; local m2 = #writes; ticks(12)
check(#writes == m2, "player set up: let go first")
ticks(130)
local ok_u, _, _, r_u = SKS.call("sculpt_undo")
check(ok_u == true and r_u and r_u.done == false, "undo with nothing to undo: no-op, not an error")

do
-- M2: parent presets (bindings), per-part tuning and the sculpt layer. Default mock channels,
-- part ch03_012_0012 (model folder ch03_012_001).
SKS.call("set_profile", { id = "arkit" }); ticks(3)
local function key(name) for _, k in ipairs(st.sculpt.keys) do if k.name == name then return k end end end
local function dump(path, t) json.dump_file("ShapeKeySystem\\" .. path, t) end
local function load(path) return json.load_file("ShapeKeySystem\\" .. path) end
local i_waist, i_other = idx("blendShape1.Waist_thin"), idx("blendShape1.Other")
local M = "ch03_012_001"

-- every channel is listed; the ones the profile drives are locked
check(st.sculpt.scan and st.sculpt.scan.keys == 10, "sculpt lists all 10 keys (JawOpen_LOD1 merged into JawOpen)")
check(st.sculpt.scan.expression_keys == 8, "8 of them driven by the expression profile")
check(key("EyeBlinkLeft") and key("EyeBlinkLeft").mixed and not key("EyeBlinkLeft").locked and key("EyeBlinkLeft").owner == "expression", "EyeBlinkLeft shown, editable (mixed with the expression)")
check(key("Waist_thin") and key("Waist_thin").owner == "self" and not key("Waist_thin").locked, "Waist_thin editable")
-- (expression keys are editable since 2026-10-10; mixing is tested in tests_api.lua)
local ok, code
check(WEIGHTS[i_waist] == nil, "unchanged channel: no write")

ok, code = SKS.call("set_sculpt_key", { name = "nope", value = 1 })
check(not ok and code == "E_NOT_FOUND", "unknown sculpt key -> E_NOT_FOUND")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.7 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.7) < 1e-6, "set_sculpt_key writes on the next tick")
local w1 = #writes; ticks(10)
check(#writes == w1, "lazy: no rewrite while the value stays")
-- rigs dropped and found again (parts change mid-combat): sculpt-only keys resume without a warm-up
SKS.on_rebuilt(); ticks(20)
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.4 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.4) < 1e-6, "sculpt key after a rig drop: written on the next tick")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.7 }); ticks(1)
check(st.settings.sculpt_max == 1, "sculpt slider cap defaults to 1")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 3 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 1.0) < 1e-6, "default cap: clamped to 0..1")
SKS.call("set_setting", { key = "sculpt_max", value = 2 }); ticks(1)
local kw; for _, k in ipairs(st.sculpt.keys) do if k.name == "Waist_thin" then kw = k end end
check(kw and kw.range[2] == 2, "cap 2: slider range follows")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 3 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 2.0) < 1e-6, "clamped to the 0..2 range")
SKS.call("set_setting", { key = "sculpt_max", value = 1.5 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 2.0) < 1e-6, "lowering the cap keeps existing values")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 3 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 1.5) < 1e-6, "a value set by hand stops at the lowered cap")
SKS.call("set_setting", { key = "sculpt_max", value = 2 }); ticks(1)
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 3 }); ticks(1)
check(st.sculpt.dirty and st.sculpt.can_undo, "dirty + undo available")

-- undo / redo; a drag (repeated set of one key) is one step
SKS.call("sculpt_undo"); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.7) < 1e-6, "undo -> 0.7")
SKS.call("sculpt_redo"); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 2.0) < 1e-6, "redo -> 2.0")
SKS.call("set_edit_mode", { on = true })
for _, v in ipairs({ 0.1, 0.2, 0.3 }) do SKS.call("set_sculpt_key", { name = "Waist_thin", value = v }); ticks(1) end
SKS.call("set_edit_mode", { on = false }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.3) < 1e-6, "edit mode drag ends at 0.3")
SKS.call("sculpt_undo"); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 2.0) < 1e-6, "one undo reverts the whole drag")
SKS.call("sculpt_redo"); ticks(1)

-- save a sculpt preset into the model folder and bind it
local ok2, c2, m2, res = SKS.call("save_sculpt", { name = "Body A" })
check(ok2 and res.id == "Body A" and res.folder == M, "save_sculpt -> user/ch03_012_001/sculpt/Body A.json")
check(load("user\\" .. M .. "\\sculpt\\Body A.json") ~= nil, "file is in the model folder")
check(not st.sculpt.dirty and st.sculpt.preset.name == "Body A", "saved, shown as current")
check(load("user\\" .. M .. "\\sculpt\\Body A.json").values.EyeBlinkLeft ~= nil, "expression keys are stored in a sculpt preset too")
ok, code = SKS.call("write_binding", { part = "ch03_012_0012", expression = "ARKit 52", sculpt = "Body A", gains = true })
check(ok, "write_binding with profile name, sculpt and current tuning")
local bfile = load("user\\" .. M .. "\\ch03_012_0012.json")
check(bfile and bfile.gains and bfile.gains.for_profile == "arkit" and bfile.eyes and bfile.eyes.full_deg, "binding stores gains (for_profile arkit) and gaze settings")
ok, code = SKS.call("write_binding", { part = "ch03_012_0012", sculpt = "missing" })
check(not ok and code == "E_NOT_FOUND", "binding to a missing sculpt preset -> E_NOT_FOUND")
ticks(3)
check(st.presets.binding and st.presets.binding.hit == "user/" .. M .. "/ch03_012_0012.json", "binding in effect: user/<model>/<part>.json")
check(st.scene.parts[1].binding == "user/" .. M .. "/ch03_012_0012.json", "part reports its binding")
check(st.presets.binding.sculpt_found, "binding's sculpt preset found in the model folder")

-- a mod ships its own preset: it becomes the default (reset / A-B), the user binding still wins
dump("mods\\" .. M .. "\\sculpt\\ModFace.json", { schema = "sks.sculpt/1", name = "ModFace", values = { Waist_thin = 0.25, Other = 1.5 } })
dump("mods\\" .. M .. "\\ch03_012_0012.json", { schema = "sks.binding/1", part = "ch03_012_0012", profile = "arkit", sculpt = "ModFace" })
SKS.call("sculpt_scan"); ticks(3)
check(key("Waist_thin").default == 0.25 and key("Other").default == 1.5, "mod preset values are the defaults")
check(math.abs(key("Waist_thin").value - 0.3) < 1e-6, "user value kept (user binding wins)")
check(key("Other").value == 0, "Other from the user preset (0)")
SKS.call("set_ab_preview", { on = true }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.25) < 1e-6 and math.abs(WEIGHTS[i_other] - 1.5) < 1e-6, "A/B preview shows the mod defaults")
SKS.call("set_ab_preview", { on = false }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.3) < 1e-6 and WEIGHTS[i_other] == 0, "preview off: back to the user values")
SKS.call("reset_sculpt_key", { name = "Waist_thin" }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.25) < 1e-6, "reset -> mod default 0.25")

-- load a general preset by hand: values change, no binding is written
dump("user\\sculpt\\Slim.json", { schema = "sks.sculpt/1", name = "Slim", values = { Waist_thin = 1.2 } })
SKS.call("sculpt_scan"); ticks(3)
ok = SKS.call("load_sculpt", { name = "Slim" }); ticks(1)
check(ok and math.abs(WEIGHTS[i_waist] - 1.2) < 1e-6, "load_sculpt applies the general preset Slim")
check(st.sculpt.preset and st.sculpt.preset.name == "Slim" and st.sculpt.preset.folder == nil, "Slim shown as current (general)")
check(load("user\\" .. M .. "\\ch03_012_0012.json").sculpt == "Body A", "loading did not touch the binding")
check(math.abs(key("Other").value - 1.5) < 1e-6, "keys Slim does not name fall back to the mod default")
SKS.call("sculpt_undo"); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.25) < 1e-6, "loading is one undo step")
ok, code = SKS.call("load_sculpt", { name = "nope" })
check(not ok and code == "E_NOT_FOUND", "unknown preset -> E_NOT_FOUND")
-- the slider cap limits values set by hand only: a preset and mod defaults may go above it
SKS.call("set_setting", { key = "sculpt_max", value = 1 }); ticks(1)
SKS.call("load_sculpt", { name = "Slim" }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 1.2) < 1e-6, "cap 1: a preset value of 1.2 is written as 1.2")
check(math.abs(WEIGHTS[i_other] - 1.5) < 1e-6, "cap 1: the mod default 1.5 is written as 1.5")
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 3 }); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 1.0) < 1e-6, "cap 1: a value set by hand stops at 1")
SKS.call("sculpt_undo"); SKS.call("sculpt_undo"); ticks(1)
check(math.abs(WEIGHTS[i_waist] - 0.25) < 1e-6, "undo back to before the load")
SKS.call("set_setting", { key = "sculpt_max", value = 2 }); ticks(1)

-- key groups: an integer switches between sets of keys with fixed values; 0 = the keys' own values
do
    local res
    ok = SKS.call("key_group_new", { name = "体型" })
    ok, code = SKS.call("key_group_new", { name = "体型" })
    check(not ok and code == "E_EXISTS", "a key group name is used once")
    ok, res = select(1, SKS.call("key_group_option_add", { group = "体型", name = "细腰" })), select(4, SKS.call("key_group_option_add", { group = "体型", name = "标准" }))
    check(ok and res and res.option == 2, "options are numbered from 1")
    SKS.call("reset_sculpt_key", { name = "Other" })
    SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.9 })
    ok = SKS.call("key_group_assign", { group = "体型", option = 1, names = "modified" }); ticks(1)
    check(ok and math.abs(WEIGHTS[i_waist] - 0.9) < 1e-6 and key("Waist_thin").in_group and not key("Waist_thin").held_by,
        "modified keys go into an option with their value; group at 0: the key keeps its own value")
    ok = SKS.call("key_group_assign", { group = "体型", option = 2, names = { "Other" }, values = { Other = 0.3 } })
    local ok2 = SKS.call("key_group_assign", { group = "体型", option = 2, names = { "Waist_thin" }, values = { Waist_thin = 0.5 } })
    check(ok and ok2, "options of one group share a key with their own values")
    -- a key may be in two groups: the higher group whose selected option names it wins
    SKS.call("key_group_new", { name = "眼" }); SKS.call("key_group_option_add", { group = "眼", name = "x" })
    local ok3 = SKS.call("key_group_assign", { group = "眼", option = 1, names = { "Other" }, values = { Other = 0.2 } })
    SKS.call("key_group_set", { group = "眼", value = 1 }); ticks(1)
    check(ok3 and math.abs(WEIGHTS[i_other] - 0.2) < 1e-6 and key("Other").held_by.group == "眼",
        "a key in two groups: only the lower group selects it, so that group holds it")
    SKS.call("key_group_set", { group = "体型", value = 2 }); ticks(1)
    check(math.abs(WEIGHTS[i_other] - 0.3) < 1e-6 and key("Other").held_by.group == "体型",
        "both groups select it: the higher group wins")
    SKS.call("key_group_set", { group = "体型", value = 0 })
    -- 收入已修改的键 takes a modified key of other groups while no group holds it
    SKS.call("key_group_set", { group = "眼", value = 0 }); ticks(1)
    SKS.call("set_sculpt_key", { name = "Other", value = 0.6 })
    SKS.call("key_group_new", { name = "手" }); SKS.call("key_group_option_add", { group = "手", name = "y" })
    local ok4 = SKS.call("key_group_assign", { group = "手", option = 1, names = "modified" }); ticks(1)
    local in_hand = false
    for _, o in ipairs(SKS.state.sculpt.key_groups[3].options) do
        for _, k in ipairs(o.keys) do if k.name == "Other" then in_hand = math.abs(k.value - 0.6) < 1e-6 end end
    end
    check(ok4 and in_hand, "modified: a free key of other groups goes into this group too")
    SKS.call("key_group_delete", { group = "手" })
    SKS.call("reset_sculpt_key", { name = "Other" })
    SKS.call("key_group_delete", { group = "眼" }); ticks(1)
    SKS.call("key_group_set", { group = "体型", value = 1 }); ticks(1)
    check(math.abs(WEIGHTS[i_waist] - 0.9) < 1e-6 and math.abs(WEIGHTS[i_other] - 1.5) < 1e-6, "value 1: option 1 on, the other option's keys at their default")
    SKS.call("key_group_set", { group = 1, value = 2 }); ticks(1)
    check(math.abs(WEIGHTS[i_waist] - 0.5) < 1e-6 and math.abs(WEIGHTS[i_other] - 0.3) < 1e-6, "value 2 (group by index): the shared key takes option 2's value")
    ok, code = SKS.call("key_group_set", { group = "体型", value = 3 })
    check(not ok and code == "E_BAD_ARGS", "a value past the last option is refused")
    ok, code = SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.5 })
    check(not ok and code == "E_IN_GROUP" and key("Waist_thin").held_by and key("Waist_thin").held_by.option == "标准",
        "a key the selected option holds is not set from the key list, and shows who holds it")
    SKS.call("key_group_set", { group = "体型", value = 0 })
    ok = SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.7 }); ticks(1)
    check(ok and math.abs(WEIGHTS[i_waist] - 0.7) < 1e-6, "group at 0: its keys are edited freely")
    SKS.call("key_group_set", { group = "体型", value = 2 }); ticks(1)
    check(math.abs(WEIGHTS[i_waist] - 0.5) < 1e-6, "an option on holds the key again")
    SKS.call("key_group_set", { group = "体型", value = 0 }); ticks(1)
    check(math.abs(WEIGHTS[i_waist] - 0.7) < 1e-6, "back at 0: the key's own value shows again")
    SKS.call("key_group_set", { group = "体型", value = 2 })
    ok = SKS.call("key_group_assign", { group = "体型", option = 1, names = { "EyeBlinkLeft" }, values = { EyeBlinkLeft = 0.5 } })
    local o1 = st.sculpt.key_groups[1].options[1]
    check(ok and #o1.keys == 2 and o1.keys[1].name == "EyeBlinkLeft" and o1.keys[1].mixed, "an expression key may join and is marked as mixed")
    SKS.call("sculpt_undo")
    check(#st.sculpt.key_groups[1].options[1].keys == 1, "group edits are undo steps")
    local _, _, _, saved = SKS.call("save_sculpt", { name = "Groups" })
    local f = load("user\\" .. M .. "\\sculpt\\Groups.json")
    check(saved and f.key_groups and f.key_groups[1].value == 2 and math.abs(f.key_groups[1].options[1].values.Waist_thin - 0.9) < 1e-6,
        "the preset file stores the groups and the selected value")
    SKS.call("load_sculpt", { name = "Slim" }); ticks(1)
    check(#st.sculpt.key_groups == 0 and math.abs(WEIGHTS[i_waist] - 1.2) < 1e-6, "another preset brings its own (no) groups")
    SKS.call("load_sculpt", { name = "Groups" }); ticks(1)
    check(st.sculpt.key_groups[1].value == 2 and math.abs(WEIGHTS[i_other] - 0.3) < 1e-6 and not st.sculpt.dirty,
        "loading the preset brings its groups back")
    SKS.call("key_group_set_key", { group = "体型", option = 2, name = "Other", value = 0.6 }); ticks(1)
    check(math.abs(WEIGHTS[i_other] - 0.6) < 1e-6 and st.sculpt.dirty, "a key's fixed value changes in its active option")
    SKS.call("key_group_option_delete", { group = "体型", option = 1 }); ticks(1)
    check(st.sculpt.key_groups[1].value == 1 and key("Waist_thin").in_group and math.abs(WEIGHTS[i_waist] - 0.5) < 1e-6,
        "deleting an option moves the later ones down; a key another option shares stays")
    SKS.call("key_group_unassign", { group = "体型", option = 1, name = "Waist_thin" }); ticks(1)
    check(not key("Waist_thin").in_group and math.abs(WEIGHTS[i_waist] - 0.5) < 1e-6, "a key out of its last option is free and keeps its value")
    for i = 2, 8 do SKS.call("key_group_option_add", { group = "体型", name = "o" .. i }) end
    ok, code = SKS.call("key_group_option_add", { group = "体型", name = "o9" })
    check(not ok and code == "E_LIMIT" and #st.sculpt.key_groups[1].options == 8, "at most 8 options")
    dump("user\\sculpt\\Twice.json", { schema = "sks.sculpt/1", name = "Twice", key_groups = {
        { name = "a", value = 0, options = { { name = "x", values = { Other = 1 } } } },
        { name = "b", value = 0, options = { { name = "y", values = { Other = 1 } } } } } })
    SKS.call("sculpt_scan"); ticks(3)
    local twice = false
    for _, e in ipairs(st.presets.sculpt) do if e.name == "Twice" then twice = true end end
    check(twice, "a preset with a key in two groups loads")
    -- an invalid preset is left out with a warning, not silently
    dump("user\\sculpt\\Broken.json", { schema = "sks.sculpt/1", name = "Broken", key_groups = {
        { name = "a", value = 5, options = { { name = "x", values = { Other = 1 } } } } } })
    SKS.call("sculpt_scan"); ticks(3)
    local broken, warned = false, 0
    for _, e in ipairs(st.presets.sculpt) do if e.name == "Broken" then broken = true end end
    for _, n in ipairs(st.runtime.notices) do if n.level == "warn" and n.text:find("Broken", 1, true) then warned = warned + 1 end end
    check(not broken and warned == 1, "an invalid preset is not listed and a warning names it")
    SKS.call("sculpt_scan"); ticks(3)
    warned = 0
    for _, n in ipairs(st.runtime.notices) do if n.level == "warn" and n.text:find("Broken", 1, true) then warned = warned + 1 end end
    check(warned == 1, "the same error is reported once")
    dump("user\\sculpt\\Broken.json", { deleted = true })
    dump("user\\sculpt\\Twice.json", { schema = "sks.sculpt/1", name = "Twice", key_groups = {
        { name = "a", value = 2, options = { { name = "x", values = { Other = 1 } }, { name = "y", values = { Other = 0.4 } } } } } })
    SKS.call("sculpt_scan"); ticks(3)
    twice = false
    for _, e in ipairs(st.presets.sculpt) do if e.name == "Twice" then twice = true end end
    check(twice, "a preset with a key in two options of one group loads")
    SKS.call("key_group_delete", { group = "体型" })
    SKS.call("load_sculpt", { name = "Slim" }); SKS.call("sculpt_undo")
    dump("user\\sculpt\\Twice.json", { deleted = true })
    dump("user\\" .. M .. "\\sculpt\\Groups.json", { deleted = true })
    SKS.call("sculpt_scan"); ticks(3)
    SKS.call("reset_sculpt_key", { name = "Waist_thin" }); SKS.call("reset_sculpt_key", { name = "Other" }); ticks(1)
end

-- back to the mod binding: untouched keys follow the mod preset, touched ones stay
ok = SKS.call("restore_mod_binding", { part = "ch03_012_0012" }); ticks(3)
check(ok and st.presets.binding.hit == "mods/" .. M .. "/ch03_012_0012.json", "restore_mod_binding -> mods file in effect")
check(math.abs(key("Waist_thin").value - 0.25) < 1e-6, "touched Waist_thin keeps its value")
ok, code = SKS.call("restore_mod_binding", { part = "ch03_012_0012" })
check(not ok and code == "E_NOT_FOUND", "no user binding left -> E_NOT_FOUND")

-- one binding per model: the slot-2 file, then default.json; part files of earlier versions are ignored
dump("mods\\" .. M .. "\\ch03_012_0012.json", { deleted = true })
ARMOR._name = "ch03_012_0014"; ticks(130)
check(st.scene.parts[1].id == "ch03_012_0014", "now wearing ch03_012_0014 (same model 001, slot 4)")
dump("user\\" .. M .. "\\ch03_012_0012.json", { schema = "sks.binding/1", profile = "My Test" })
SKS.call("rescan"); ticks(3)
check(st.presets.binding and st.presets.binding.hit == "user/" .. M .. "/ch03_012_0012.json", "the model's slot-2 file is used")
check(st.expression.profile.id == "My Test" and st.expression.binding_source == "user/" .. M .. "/ch03_012_0012.json", "model file picked the profile")
dump("user\\" .. M .. "\\ch03_012_0014.json", { schema = "sks.binding/1", profile = "arkit" })
SKS.call("rescan"); ticks(3)
check(st.presets.binding.hit == "user/" .. M .. "/ch03_012_0012.json" and st.expression.profile.id == "My Test", "a part file left by an earlier version does not win")
check(#st.presets.legacy == 1 and st.presets.legacy[1].path == "user/" .. M .. "/ch03_012_0014.json", "the part file is listed as legacy")
local legacy_noted = false
for _, n in ipairs(st.runtime.notices) do if n.text:find("ch03_012_0014.json", 1, true) then legacy_noted = true end end
check(legacy_noted, "legacy part file reported")
ok = SKS.call("adopt_legacy_binding", { part = "ch03_012_0014" }); ticks(3)
check(ok and st.expression.profile.id == "arkit" and load("user\\" .. M .. "\\ch03_012_0012.json").profile == "arkit",
    "adopting the part file rewrites the model's binding")
check(load("user\\" .. M .. "\\ch03_012_0014.json").deleted == true and #st.presets.legacy == 0, "the adopted part file is tombstoned")
ok = SKS.call("write_binding", { part = "ch03_012_0014", expression = "My Test" }); ticks(3)
check(ok and load("user\\" .. M .. "\\ch03_012_0012.json").profile == "My Test" and load("user\\" .. M .. "\\ch03_012_0014.json").deleted == true,
    "write_binding for a slot-4 part writes the model's slot-2 file")
dump("user\\" .. M .. "\\ch03_012_0012.json", { deleted = true })
dump("mods\\" .. M .. "\\ch03_012_0012.json", { schema = "sks.binding/1", profile = "My Test", fingerprints = { ch03_012_0014 = "deadbeef" } })
SKS.call("rescan"); ticks(3)
check(st.presets.binding == nil and st.expression.profile.id == "arkit", "stale mod binding skipped, back to the global profile")
local warned = false
for _, n in ipairs(st.runtime.notices) do if n.text:find("指纹") then warned = true end end
check(warned, "stale mod binding reported once")
dump("mods\\" .. M .. "\\ch03_012_0012.json", { schema = "sks.binding/1", profile = "My Test", fingerprints = { ch03_012_0014 = st.scene.parts[1].fingerprint } })
SKS.call("rescan"); ticks(4)   -- 其他角色同一帧也重扫时，猎人的扫描晚一帧
check(st.presets.binding and st.presets.binding.hit == "mods/" .. M .. "/ch03_012_0012.json", "matching fingerprint: mod binding used")
dump("mods\\" .. M .. "\\ch03_012_0012.json", { deleted = true })
ARMOR._name = "ch03_012_0012"; ticks(130)

-- tuning follows the part: default.json gains + gaze, edits stay out of settings.json
dump("user\\default.json", { schema = "sks.binding/1", gains = { master_gain = 0.5 }, eyes = { full_deg = { yaw = 50 } } })
SKS.call("rescan"); ticks(3)
check(st.presets.binding.hit == "user/default.json", "default.json in effect")
check(st.expression.profile.id == "arkit", "no profile in the binding: the global profile")
check(st.expression.master_gain == 0.5 and st.eyes.full_deg.yaw == 50, "binding gains and gaze loaded")
check(st.expression.tuning.source == "binding" and st.expression.tuning.path == "user/default.json", "tuning source: the binding")
SKS.call("set_master_gain", { value = 0.8 }); ticks(70)
check(st.expression.tuning.dirty, "editing a per-part gain: unsaved")
SKS.call("rescan"); ticks(3)
check(st.expression.master_gain == 0.8 and st.expression.tuning.dirty, "unsaved edit survives a rescan")
check(load("settings.json").expression.master_gain ~= 0.8 and load("settings.json").eyes.full_deg.yaw == 25, "settings.json keeps the global fallback")
ok = SKS.call("save_tuning"); ticks(3)
check(ok and load("user\\default.json").gains.master_gain == 0.8 and not st.expression.tuning.dirty, "save_tuning writes the binding")
-- channel gains tuned for another profile are ignored; for the active one they apply
dump("user\\default.json", { schema = "sks.binding/1", gains = { for_profile = "My Test", channel_gains = { jawOpen = 2 } } })
SKS.call("rescan"); ticks(3)
check(st.expression.tuning.profile_mismatch and select(2, slot("jawOpen")).gain == 1, "for_profile My Test vs arkit: channel gains ignored")
dump("user\\default.json", { schema = "sks.binding/1", gains = { for_profile = "arkit", channel_gains = { jawOpen = 1.5 } } })
SKS.call("rescan"); ticks(3)
check(not st.expression.tuning.profile_mismatch and select(2, slot("jawOpen")).gain == 1.5, "for_profile arkit: channel gain 1.5 applied")
dump("user\\default.json", { deleted = true })
SKS.call("rescan"); ticks(3)
check(st.presets.binding == nil and st.expression.tuning.source == "settings", "no binding: global settings again")
check(st.expression.master_gain == 1 and st.eyes.full_deg.yaw == 25 and select(2, slot("jawOpen")).gain == 1, "fallback values restored")

-- deleting: only user files, with confirmation
ok, code = SKS.call("request_delete", { kind = "sculpt", name = "ModFace" })
check(not ok and code == "E_READONLY", "mod sculpt preset cannot be deleted")
ok = SKS.call("request_delete", { kind = "sculpt", name = "Body A" })
check(ok and st.presets.pending_delete and st.presets.pending_delete.name == "Body A", "delete pending")
SKS.call("confirm_delete")
local still = false
for _, e in ipairs(st.presets.sculpt) do if e.name == "Body A" then still = true end end
check(not still, "Body A deleted")

-- disable zeroes the sculpt layer, enable restores it
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.6 }); ticks(1)
SKS.call("set_enabled", { on = false }); ticks(1)
check(WEIGHTS[i_waist] == 0, "disable: sculpt channels zeroed")
SKS.call("set_enabled", { on = true }); ticks(80)
check(math.abs(WEIGHTS[i_waist] - 0.6) < 1e-6, "enable: sculpt values written again")

-- cutscene: sculpt edits keep being written
DEMO.busy = true; ticks(1)
SKS.call("set_sculpt_key", { name = "Waist_thin", value = 0.9 }); ticks(10)
check(math.abs(WEIGHTS[i_waist] - 0.9) < 1e-6, "cutscene: sculpt edits written without a pause")
DEMO.busy = false; ticks(130)
check(math.abs(WEIGHTS[i_waist] - 0.9) < 1e-6, "after the pause: pending sculpt value written")

-- clean up for the following sections
dump("mods\\" .. M .. "\\sculpt\\ModFace.json", { deleted = true })
dump("user\\sculpt\\Slim.json", { deleted = true })
SKS.call("sculpt_scan"); ticks(3)
SKS.call("reset_sculpt_key", { name = "Waist_thin" }); SKS.call("reset_sculpt_key", { name = "Other" }); ticks(2)
CB.ui()   -- draw the debug panel with the sculpt / preset sections populated
check(true, "debug UI drew sculpt + preset sections")
-- the next section swaps the mesh's channels in place: forget what this section wrote
WEIGHTS[i_waist], WEIGHTS[i_other] = nil, nil
end

-- Shinano-native mesh: the global profile drives nothing, so the scan matches shinano on its own
-- (without changing the global profile); a manual pick for these parts turns that off
SKS.call("set_profile", { id = "arkit" }); ticks(2)
for i = 1, #CHANNELS do CHANNELS[i] = nil end
for i, n in ipairs({ "blendShape1.eye_close_L", "blendShape1.eye_close_R", "blendShape1.mouth_a1",
                     "blendShape1.mouth_smile_L", "blendShape1.option_jaw_narrow", "blendShape1.eye_look_up" }) do CHANNELS[i] = n end
SKS.call("rescan"); ticks(5)
check(st.expression.profile.id == "shinano" and st.expression.auto_source,
    "no binding and arkit drives nothing: the scan picks shinano")
local part_name0 = ARMOR._name
ARMOR._name = "xx_not_a_part"; ticks(130)
check(st.expression.profile.id == "shinano", "a scan without parts keeps the automatic match")
ARMOR._name = part_name0; ticks(130)
local shinano_names = {}
for i, n in ipairs(CHANNELS) do shinano_names[i] = n end
CHANNELS[1], CHANNELS[2] = "blendShape1.eyeBlinkLeft", "blendShape1.eyeBlinkRight"
SKS.call("rescan"); ticks(5)
check(st.expression.profile.id == "arkit" and not st.expression.auto_source,
    "parts the global profile can drive: back to arkit (the global profile was left alone)")
for i, n in ipairs(shinano_names) do CHANNELS[i] = n end
SKS.call("rescan"); ticks(5)
check(st.expression.profile.id == "shinano" and st.expression.auto_source, "shinano parts again: matched again")
SKS.call("set_profile", { id = "arkit" }); ticks(2)
SKS.call("rescan"); ticks(5)
check(st.expression.profile.id == "arkit" and not st.expression.auto_source and st.expression.coverage.recommended == "shinano",
    "a manual pick for these parts stands; the scan only recommends shinano")
local okm, _, _, rm = SKS.call("auto_match_profile", {}); ticks(5)
print("profile now:", st.expression.profile.id, st.runtime.notices[#st.runtime.notices].text)
check(okm and rm.changed and st.expression.profile.id == "shinano", "自动匹配 switches to shinano")
local okm2, _, _, rm2 = SKS.call("auto_match_profile", {})
check(okm2 and not rm2.changed, "自动匹配 on the best profile changes nothing")
ticks(70)
check(math.abs(WEIGHTS[idx("blendShape1.eye_close_L")] - 1.0) < 1e-6, "shinano eye_close_L driven by blink.L")
check(WEIGHTS[idx("blendShape1.option_jaw_narrow")] == nil, "sculpt key untouched")

-- a manual pick outlives a scan that finds no binding (loading, menus): only another binding replaces it
local BIND = "ShapeKeySystem\\user\\ch03_012_001\\ch03_012_0012.json"
json.dump_file(BIND, { schema = "sks.binding/1", profile = "arkit" })
SKS.call("rescan"); ticks(5)
check(st.expression.profile.id == "arkit" and st.expression.binding_source ~= nil, "the binding picks arkit")
SKS.call("set_profile", { id = "shinano" }); ticks(2)
local part_name = ARMOR._name
ARMOR._name = "xx_not_a_part"; ticks(130)
ARMOR._name = part_name; ticks(130)
check(st.expression.profile.id == "shinano", "the manual pick survives a scan without the binding")
json.dump_file(BIND, { deleted = true })
SKS.call("rescan"); ticks(5)

-- a new profile starts empty and drives nothing; scans keep it until the user picks another
local okc, _, _, rc = SKS.call("create_profile", { name = "Blank Test" })
SKS.call("rescan"); ticks(5)
check(okc and st.expression.profile.id == rc.id, "a new empty profile stays in effect through rescans")
SKS.call("set_profile", { id = "shinano" }); ticks(5)

-- experimental cutscene mode (segments from DemoMediator hooks)
local s_close = idx("blendShape1.eye_close_L")
check(HOOKS.onPlayStartTimeline and HOOKS.unload and HOOKS.requestSkip, "DemoMediator hooks registered")
check(SKS.call("set_setting", { key = "cutscene_drive", value = true }), "enable cutscene_drive")
DEMO.load = true; ticks(5)                       -- cutscene loading: no pause
check(st.debug.status:find("paused") == nil, "cutscene load: no pause")
COPY_ON = true
HOOKS.onPlayStartTimeline({ nil, nil, 0 })       -- segment 0 starts
DEMO.load = false; DEMO.busy = true
local c0 = #writes; FC[1] = 0.005; ticks(25)
check(#writes == c0, "segment 0: nothing while settling")
ticks(80)
print("cs:", st.debug.status, "rigs:", #st.scene.rigs)
check(#st.scene.rigs == 2, "segment 0: whole-scene search found master + cutscene copy Pl000_00")
check(math.abs(WEIGHTS[s_close] - 0.5) < 1e-6 and math.abs(WEIGHTS2[s_close] - 0.5) < 1e-6, "segment 0: both hunters driven")
local ok_sk, c_sk, m_sk = SKS.call("set_sculpt_key", { name = "option_jaw_narrow", value = 0.5 }); ticks(2)
local j = idx("blendShape1.option_jaw_narrow")
print("sculpt copy:", ok_sk, c_sk, m_sk, WEIGHTS[j], WEIGHTS2[j])
check(WEIGHTS[j] == 0.5 and WEIGHTS2[j] == 0.5, "sculpt reaches the cutscene copy of the part too")
HOOKS.requestSkip()
local c1 = #writes; FC[1] = 0.01; ticks(60)
check(#writes == c1, "skip: released, nothing written")
HOOKS.onPlayStartTimeline({ nil, nil, 1 })       -- multi-part: next segment, IsBusy stays on
ticks(110)
check(math.abs(WEIGHTS2[s_close] - 1.0) < 1e-6, "segment 1 after a skip: driving again")
HOOKS.requestSkip()                              -- skip again, next segment reports no hook
local c15 = #writes; FC[1] = 0.003; ticks(60)
check(#writes == c15, "skip without a following hook: released")
ticks(90)
check(math.abs(WEIGHTS2[s_close] - 0.3) < 1e-6, "still playing after the skip: re-armed and driving")
HOOKS.unload()                                   -- natural end (unload runs twice)
HOOKS.unload()
local c2 = #writes; FC[1] = 0.004; ticks(10)
check(#writes == c2, "unload: released")
DEMO.busy = false; DEMO.load = true; ticks(5)
check(#writes > c2, "end-of-cutscene load: the master hunter resumes right away")
-- 游戏里过场之后先是"玩家未装配"再回到稳定：按这个顺序走，不靠帧号碰巧对齐
DEMO.load = false; COPY_ON = false; SETUP = false; ticks(12); SETUP = true; ticks(130)
check(math.abs(WEIGHTS[s_close] - 0.4) < 1e-6 and #st.scene.rigs == 1, "gameplay again, master player only")
-- cutscene without a segment hook: playback start counts as the segment start
DEMO.busy = true; COPY_ON = true; FC[1] = 0.007; ticks(120)
check(math.abs(WEIGHTS2[s_close] - 0.7) < 1e-6, "no segment hook: driving after settle from playback start")
DEMO.busy = false; COPY_ON = false; ticks(130)
SKS.call("set_setting", { key = "cutscene_drive", value = false })
DEMO.busy = true; ticks(1)
check(st.debug.status:find("paused") == nil and #st.scene.rigs > 0, "switch off: cutscenes keep the master hunter")
DEMO.busy = false; ticks(130)

-- Objects the game hangs on the hunter for a moment (emote props, effects) are not a change of
-- parts: the face keeps being driven through them.
do
    local Scene = require("ShapeKeySystem_Core.Scene")
    local Trail = require("ShapeKeySystem_Core.Trail")
    local trail, event = {}, Trail.event
    Trail.event = function(fmt, ...) trail[#trail + 1] = select("#", ...) > 0 and string.format(fmt, ...) or fmt end
    local npc = ARMOR.get_Next()
    local prop = { _name = "Ef_Gesture_000" }
    prop.get_GameObject = function(self) return { call = function(_, m)
        if m == "get_Name" then return self._name end
        if m == "get_Transform" then return self end
    end } end
    prop.get_Next = function() return npc end
    prop.call = function(self, m, ...)
        if m == "get_GameObject" then return self:get_GameObject() end
        return self[m](self, ...)
    end
    local followed = 0
    for i = 1, 9 do
        ARMOR.get_Next = (i % 2 == 1) and function() return prop end or function() return npc end
        FC[1] = 0.001 * i
        ticks(10)
        if math.abs((WEIGHTS[s_close] or 0) - 0.1 * i) < 1e-6 then followed = followed + 1 end
    end
    check(followed == 9, "a child that comes and goes (emote prop): the face follows the signal at every step (" .. followed .. "/9)")
    local drops = 0
    for _, l in ipairs(trail) do if l:find("released rigs", 1, true) then drops = drops + 1 end end
    check(drops == 0, "a child that comes and goes (emote prop) does not drop the rigs (" .. drops .. " drops)")
    ARMOR.get_Next = function() return npc end
    ticks(10)
    check(Scene.signature_diff("Player_Face|ch03_024_0012", "Player_Face|ch03_024_0013") == "+ch03_024_0013 -ch03_024_0012",
          "the trail names the parts that came and went")
    local found = false
    ARMOR._name = "ch03_024_0013"; ticks(130)
    for _, l in ipairs(trail) do
        if l:find("hunter parts changed (+ch03_024_0013 -ch03_012_0012)", 1, true) then found = true end
    end
    check(found, "a real part change drops the rigs and the trail names the parts")
    found = false
    for _, l in ipairs(trail) do if l == "primary parts: Player_Face ch03_024_0013" then found = true end end
    check(found, "a scan after a part change trails the primary parts")
    -- 接连两次部件变化：第二次丢弃照常立即进行，快速重扫推迟到 SETTLE_FRAMES 之后
    local function count(text)
        local n = 0
        for _, l in ipairs(trail) do if l:find(text, 1, true) == 1 then n = n + 1 end end
        return n
    end
    ticks(40)
    ARMOR._name = "ch03_024_0014"; ticks(10)
    ARMOR._name = "ch03_024_0015"; trail = {}; ticks(8)
    local early = count("scan:")
    check(count("released rigs") == 1 and early == 0,
        "a second part change soon after the first drops at once and holds the quick rescan (" .. early .. " scans)")
    ticks(20)
    check(count("scan:") == 1, "the held rescan runs once after the settle frames (" .. count("scan:") .. " scans)")
    ARMOR._name = "ch03_012_0012"; ticks(130)
    trail = {}
    SKS.call("set_master_gain", { value = 0.5 }); ticks(70)
    check(trail[1] == "gains saved: master 1.00 -> 0.50", "a saved gain change is trailed: " .. tostring(trail[1]))
    SKS.call("set_master_gain", { value = 1.0 }); ticks(70)
    Trail.event = event
end

-- signal layer: dictionary raw / param / lo / hi / no_signal, p through the adapter, game tags
local Profile = require("ShapeKeySystem_Core.Profile")
local U = require("ShapeKeySystem_Core.Util")
Profile.load_signals({ full = 0.01, signals = {
    { name = "a", raw = 1 }, { name = "b", raw = 2, lo = 0.002, hi = 0.006 },
    { name = "gone" }, { name = "old", param = 3 } } })
local tp = Profile.compile({ id = "t", name = "t", aliases = {}, channels = {
    { name = "A", s = "a" }, { name = "B", s = "b" }, { name = "G", s = "gone" },
    { name = "O", s = "old" }, { name = "R", p = 120 } } })
local tctx = { P = { [1] = 0.5, [2] = 0.4, [3] = 0.7, [120] = 0.9 }, A = {}, V = {} }
check(tp ~= nil, "dictionary test profile compiles")
tp = tp or { channels = {} }
local function tv(i) local c = tp.channels[i]; return c and c.fn and c.fn(tctx) end
check(tv(1) == 0.5 and not tp.channels[1].no_signal, "signal without lo / hi reads raw / full")
check(math.abs((tv(2) or 0) - 0.5) < 1e-9, "lo / hi: raw 0.004 in 0.002..0.006 -> 0.5")
check(tp.channels[3] and tp.channels[3].no_signal and tv(3) == 0, "signal without raw: no_signal, reads 0")
check(tv(4) == 0.7, "sks.signals/1 `param` still read")
check(tp.channels[5] and tp.channels[5].source_text == "fcParam_120" and tv(5) == 0.9, "p node parsed and labelled by the adapter")
local _, tcode = Profile.compile({ id = "t", name = "t", aliases = {}, channels = { { name = "X", s = "typo" } } })
check(tcode == "E_NODE_INVALID", "a name missing from the dictionary is still an error")
local _, tcode2, tmsg2 = Profile.compile({ id = "t", name = "t", aliases = {}, channels = { { name = "X", p = 300 } } })
check(tcode2 == "E_NODE_INVALID" and tostring(tmsg2):find("out of range", 1, true) ~= nil, "p outside the game's range is an error")
local with_p = { id = "t", aliases = {}, channels = { { name = "R", sum = { { s = "a" }, { p = 120 } } } } }
check(Profile.to_json(with_p, {}, "t", "t").game == "mhwilds", "a saved profile using p is tagged with the game")
check(Profile.to_json({ id = "t", aliases = {}, channels = { { name = "A", s = "a" } } }, {}, "t", "t").game == nil,
    "a saved profile using only s stays game-neutral")
-- fallback: the larger of the main raw (through lo / hi) and the fallback raws, read as they are
local fsig = Profile.load_signals({ full = 0.01, signals = {
    { name = "jaw", raw = 1, lo = 0, hi = 0.005, fallback = { 2, 3 } }, { name = "lip", raw = 4, fallback = 4 },
    { name = "only", fallback = 5 } } })
local fp = Profile.compile({ id = "t", name = "t", aliases = {}, channels = {
    { name = "J", s = "jaw" }, { name = "L", s = "lip" }, { name = "O", s = "only" } } })
local function fv(P, i) return fp and fp.channels[i].fn({ P = P, A = {}, V = {} }) end
check(fp and fv({ [1] = 0.25, [2] = 0.3 }, 1) == 0.5 and fv({ [1] = 0.1, [3] = 0.8 }, 1) == 0.8
    and #fp.channels[1].params == 3,
    "fallback: the main raw wins while larger, a fallback raw takes over above it")
check(fsig.by_name.lip.fallback == nil and fsig.by_name.only.key == nil and not fsig.by_name.only.no_signal
    and fv({ [5] = 0.6 }, 3) == 0.6, "fallback: the main raw is not its own fallback; fallback alone is a signal")
check(Profile.signal_value(fsig.by_name.jaw, { [2] = 0.4 }) == 0.4 and #Profile.signal_keys(fsig.by_name.only) == 1,
    "fallback: live signal value and bound keys include the fallback raws")
local gsig = Profile.load_signals({ full = 0.01, signals = {
    { name = "jaw", raw = 1, fallback = 2, fallback_group = "mouth" }, { name = "lip", raw = 3, fallback_group = "mouth" },
    { name = "brow", raw = 4, fallback = 5, fallback_group = "brows" } } })
local gm = Profile.FALLBACK_MIX .. "mouth"
local jk = Profile.signal_keys(gsig.by_name.jaw)
check(Profile.signal_value(gsig.by_name.jaw, { [1] = 0.1, [2] = 0.8, [gm] = 0 }) == 0.1
    and Profile.signal_value(gsig.by_name.jaw, { [1] = 0.1, [2] = 0.8, [gm] = 0.5 }) == 0.4
    and Profile.signal_value(gsig.by_name.brow, { [5] = 0.8, [gm] = 0 }) == 0.8,
    "fallback: the group's weight scales the fallback raws, 0 leaves the main raw alone, other groups unaffected")
check(#jk == 3 and jk[3] == 3 and #Profile.signal_keys(gsig.by_name.lip) == 1 and #gsig.groups.mouth == 2,
    "fallback: a signal that falls back also binds the main raws of its group")
Profile.load_signals()
for _, e in ipairs(Profile.list) do
    if e.source == "builtin" then
        local r = Profile.resolve(e.id)
        local pr, _, m = r and Profile.compile(r, {})
        check(pr ~= nil, "builtin profile compiles against the dictionary: " .. e.id .. " " .. tostring(m or ""))
    end
end
U.save_json(U.path("user", "profiles", "zz_other.json"), { schema = "sks.profile/1", id = "zz_other", game = "other", channels = {} })
U.save_json(U.path("user", "profiles", "zz_here.json"), { schema = "sks.profile/1", id = "zz_here", game = "mhwilds", channels = {} })
Profile.load_all()
check(Profile.registry.zz_other == nil and Profile.registry.zz_here ~= nil, "profiles tagged with another game are skipped")
U.save_json(U.path("user", "profiles", "zz_other.json"), {})
U.save_json(U.path("user", "profiles", "zz_here.json"), {})

-- builtin data per game: only builtin/<id>/ is read, files left in the old place are ignored
U.save_json(U.path("builtin", "signals.json"), { full = 0.01, signals = { { name = "stale", raw = 1 } } })
local sig5 = Profile.load_signals()
local n5 = #U.load_json(U.path("builtin", "mhwilds", "signals.json")).signals
check(#sig5.list == n5 and sig5.by_name.stale == nil and sig5.by_name["blink.L"] ~= nil,
    "the dictionary comes from builtin/mhwilds, a stale builtin/signals.json is ignored")
U.save_json(U.path("builtin", "profiles", "zz_game.json"), { schema = "sks.profile/1", id = "zz_game", name = "shared", channels = {} })
U.save_json(U.path("builtin", "mhwilds", "profiles", "zz_game.json"), { schema = "sks.profile/1", id = "zz_game", name = "game", channels = {} })
Profile.load_all()
local zg = Profile.registry.zz_game
check(zg and zg.name == "game" and zg.source == "builtin", "builtin/mhwilds/profiles overrides builtin/profiles")
U.save_json(U.path("builtin", "signals.json"), {})
U.save_json(U.path("builtin", "profiles", "zz_game.json"), {})
U.save_json(U.path("builtin", "mhwilds", "profiles", "zz_game.json"), {})
Profile.load_signals()
Profile.load_all()

local Probe = require("ShapeKeySystem_Games.Wilds.Probe")
MM3 = Probe.murmur3("eyeBlinkLeft")
ticks(70)
print(string.format("perf total %.4f ms", st.debug.perf.total))
print("FAILS:", fails)
