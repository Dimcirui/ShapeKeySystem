-- 管理运行状态、配置和形态键驱动。
--
-- UI 读取 `SKS.state` / `SKS.live`，通过 `SKS.call` 提交修改，不直接写引擎。
-- 网格权重在 `SKS.tick`（LateUpdateBehavior）写入；录制 raw 输入由游戏适配器的更新和面部回调注入。
-- 接口与文件格式见 docs/plans/shape-key-system-api.md。

local U       = require("ShapeKeySystem_Core.Util")
local I18n    = require("ShapeKeySystem_Core.I18n")
local Names   = require("ShapeKeySystem_Core.Names")
local Profile = require("ShapeKeySystem_Core.Profile")
local Scene   = require("ShapeKeySystem_Core.Scene")
local Writer  = require("ShapeKeySystem_Core.Writer")
local X       = require("ShapeKeySystem_Core.Expression")
local Guard   = require("ShapeKeySystem_Core.Guard")
local Trail   = require("ShapeKeySystem_Core.Trail")
local Presets = require("ShapeKeySystem_Core.Presets")
local Sculpt  = require("ShapeKeySystem_Core.Sculpt")
local Identify = require("ShapeKeySystem_Core.Identify")
local Blink   = require("ShapeKeySystem_Core.Blink")
local Ext     = require("ShapeKeySystem_Core.External")
local Cnd     = require("ShapeKeySystem_Core.Conditions")
local CondExpr = require("ShapeKeySystem_Core.CondExpr")
local Touch   = require("ShapeKeySystem_Core.Touch")
local Playback = require("ShapeKeySystem_Core.Playback")
local NameHash = require("ShapeKeySystem_Core.NameHash")
local Labels  = require("ShapeKeySystem_Core.Labels")
local NativeSignals = require("ShapeKeySystem_Core.NativeSignals")
local ActorInstances = require("ShapeKeySystem_Core.ActorInstances")
local Proc    = require("ShapeKeySystem_Core.Procedural")
local Mocap   = require("ShapeKeySystem_Core.Mocap")
local Drivers = require("ShapeKeySystem_Core.Drivers")
local Export  = require("ShapeKeySystem_Core.Export")
local Actors  = require("ShapeKeySystem_Core.Actors")
local ActorView = require("ShapeKeySystem_Core.ActorView")
local FaceHold = require("ShapeKeySystem_Core.FaceHold")
local BoneReads = require("ShapeKeySystem_Core.BoneReads")

local Version = require("ShapeKeySystem_Core.Version")
local SKS = { version = Version.number }

local SETTINGS_PATH = U.path("settings.json")
local LEGACY_PATH = "ArkitFaceDriver.json"
local Perf = require("ShapeKeySystem_Core.Perf")
local timer = Perf.clock   -- 只用于计时；调度仍用 os.clock
local clock, max, min = os.clock, math.max, math.min

-- ---------------------------------------------------------------- settings
local DEFAULTS = {
    enabled = true, advanced = false,
    -- Delete: Home opens ArmorVariantManager's panel (same audience), End is the game's pause key,
    -- Insert is REFramework's menu. hotkey_rev 2 = the End -> Delete move has been applied.
    hotkey = "Delete", hotkey_migrated = false, hotkey_rev = 2, ui_scale = 1.0, language = "zh",
    -- Delete alone by default; with hotkey_combo the modifier must be held too
    hotkey_combo = false, hotkey_mod = "Ctrl",
    -- panel text size on top of ui_scale (ImGui draws small by default)
    font_scale = 1.0,
    -- block the game's controls while the panel is open
    block_input = true,
    -- show shape key labels (builtin/labels.json) instead of mesh names; Chinese only for now
    translate_keys = false,
    scene_search_always = true, periodic_scan_sec = 5, write_epsilon = 0.001, clamp = true,
    blink_correction = true,
    contact_correction = true,
    -- drive the hunter while a cutscene plays (released on skip / stop, re-armed per segment)
    cutscene_drive = true,
    -- off: the game's expression no longer reaches the shape keys (sculpt, conditions, touch and
    -- other plugins still do)
    expression_enabled = true,
    -- with face bone signals (Wilds): the game's shape-key raws and the bone raws, each switchable
    expression_shape_enabled = true, expression_bone_enabled = true,
    -- 表情每 N 帧读取和计算一次（主角色 / 其他角色），其余帧沿用上次的权重
    expression_interval = 1, actor_expression_interval = 1,
    -- 游戏中超过这个距离（米，0 = 不限）或在画面外的其他角色暂停表情更新，过场不受影响
    npc_distance = 20, npc_offscreen_pause = true, npc_auto_expression = true,
    -- 性能模式：定期重扫、全场景搜索、写入阈值和其他角色表情间隔改用更省的值（PERF_MODE）
    performance_mode = false,
    -- hold the face's expression bones at the neutral pose so only the shape keys show expression
    hold_face_bones = false,
    -- sculpt slider upper end, for every key (1 = the authored shape; 2 = exaggerated)
    sculpt_max = 1.0,
    -- conditional expression set used when no parent preset names one ("" = none); with
    -- characters, each one's own pick (actor id -> set id, "" = none) comes first
    conditions = "", conditions_by_actor = {},
    -- driver set in effect (user/drivers/ or mods/drivers/, "" = none) and the drivers' master switch
    drivers = "", drivers_enabled = true,
    -- face navigator art on the basic page: data/ShapeKeySystem/faces/<id>.json
    face_style = "portrait",
    -- panel drawing: "auto" (reframework-d2d when installed, else REFramework's ImGui) / "d2d" / "imgui"
    ui_backend = "auto",
    window = { x = 120, y = 120, w = 920, h = 640 },
    profile = "arkit",
    sculpt_autosave = true,
    outdated_noticed = {},   -- user bindings of earlier versions already reported as not applying
    -- M1: expression gains live here until per-part bindings exist (M2)
    expression = { master_gain = 1.0, gaze_gain = 1.0, smoothing = 0.0,
                   region_gains = { brow = 1.0, eye = 1.0, nose_cheek = 1.0, mouth = 1.0 },
                   -- bone expression strength per region, only the ones set (Expression.bone_gain)
                   bone_gains = {}, channel_gains = {} },
    -- automatic blinking, merged into the dictionary signals (Procedural.lua); not part of a binding's tuning
    procedural = U.copy(Proc.DEFAULTS),
    eyes = { full_deg = { yaw = 25.0, pitch = 20.0 }, invert = { yaw = false, pitch = false },
             neutral = { L = { yaw = 0, pitch = 0 }, R = { yaw = 0, pitch = 0 } },
             sets = { eye_look = true, look = true } },
}

local function merge(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" and type(dst[k]) == "table" and #v == 0 then merge(dst[k], v)
        elseif v ~= nil then dst[k] = v end
    end
    return dst
end

local cfg = U.copy(DEFAULTS)

-- 性能模式下每项取用户设置和这里的值中更省的一个，用户的设置本身不改。定期重扫 0（关闭）已是最省。
local PERF_MODE = { periodic_scan_sec = 30, write_epsilon = 0.003, actor_expression_interval = 2 }
local function eff(key)
    local v = cfg[key]
    if not cfg.performance_mode then return v end
    if key == "scene_search_always" then return false end
    if key == "periodic_scan_sec" and v == 0 then return 0 end
    return math.max(v, PERF_MODE[key])
end
local legacy_gains = nil

local hotkey_migrated_now = false
local function load_settings()
    local data = U.load_json(SETTINGS_PATH)
    if data then
        merge(cfg, data)
        -- once: the old defaults Home (ArmorVariantManager) and End (game pause) move to Delete
        if (tonumber(data.hotkey_rev) or 0) < 2 then
            if cfg.hotkey == "Home" or cfg.hotkey == "End" then
                cfg.hotkey = "Delete"
                hotkey_migrated_now = true
            end
            cfg.hotkey_migrated = true
            cfg.hotkey_rev = 2
        end
        return
    end
    -- first run: take over ArkitFaceDriver.json
    local old = U.load_json(LEGACY_PATH)
    if not old then return end
    cfg.enabled = old.enabled ~= false
    cfg.expression.master_gain = tonumber(old.gain) or 1.0
    if old.write_epsilon then cfg.write_epsilon = old.write_epsilon end
    if old.periodic_scan_sec then cfg.periodic_scan_sec = old.periodic_scan_sec end
    if old.scene_search_always ~= nil then cfg.scene_search_always = old.scene_search_always end
    cfg.eyes.full_deg.yaw = tonumber(old.eye_full_deg_yaw) or 25
    cfg.eyes.full_deg.pitch = tonumber(old.eye_full_deg_pitch) or 20
    cfg.eyes.invert.yaw = old.eye_invert_yaw == true
    cfg.eyes.invert.pitch = old.eye_invert_pitch == true
    if type(old.eye_neutral) == "table" then
        for _, s in ipairs({ "L", "R" }) do
            local n = old.eye_neutral[s]
            if type(n) == "table" then cfg.eyes.neutral[s] = { yaw = n[1] or 0, pitch = n[2] or 0 } end
        end
    end
    if old.eyes_enabled == false then cfg.eyes.sets = { eye_look = false, look = false } end
    legacy_gains = old.channel_gain   -- names resolved against the profile after compile
end

-- ---------------------------------------------------------------- state / live
local state = {
    runtime = { rev = 0, enabled = true, ui_open = false, advanced = false, notices = {} },
    scene = { rev = 0, last_scan = nil, rigs = {}, parts = {} },
    expression = { rev = 0, profile = nil, coverage = nil, binding_source = nil,
                   master_gain = 1, gaze_gain = 1, smoothing = 0,
                   regions = {}, groups = {}, channels = {} },
    eyes = { rev = 0 },
    mapping = { rev = 0, signals = {}, nodes = {}, edited = {} },
    sculpt = { rev = 0, scan = nil, edit_mode = false, ab_preview = false, dirty = false,
               can_undo = false, can_redo = false, preset = nil, groups = {}, keys = {} },
    presets = { rev = 0, binding = nil, expression = {}, sculpt = {}, pending_delete = nil },
    settings = { rev = 0 },
    procedural = { rev = 0 },
    -- keys other plugins hold through ShapeKeySystemAPI: held = {{name, owner, value}},
    -- by_norm[External.norm(name)] = owner
    external = { rev = 0, held = {}, by_norm = {} },
    -- conditional expressions: sets on disk, the set in effect (working copy), condition defs
    conditions = { rev = 0, sets = {}, current = nil, defs = {}, binding_name = nil },
    -- face-navigator interactions: zones = { forehead = bool, cheek = bool, eye = bool, mouth = bool }
    touch = { rev = 0, zones = {} },
    debug = { rev = 0, perf = { timings = Perf.metrics, read = 0, compute = 0, write = 0, scan = 0, total = 0, writes = 0, skipped = 0 },
              log = {}, status = "" },
}
local live = {
    weight = {}, region_activity = { 0, 0, 0, 0 }, signal = {},
    eye_angle = { L = { yaw = 0, pitch = 0 }, R = { yaw = 0, pitch = 0 } },
    procedural = { blink = 0, mouth = 0, gaze = { 0, 0 } },
}
SKS.state, SKS.live = state, live
state.playback = Playback.state
state.native_signals = NativeSignals.state
state.scene.additional = ActorInstances.state
NativeSignals.on_export = function() Playback.refresh() end
state.mocap = Mocap.view
state.drivers = Drivers.view
Drivers.clip_progress = CondExpr.alpha
-- condition clips read the key group options they link from the edited character's groups
CondExpr.key_groups = function() return Sculpt.K.groups, Sculpt.edit_mark() end
-- characters by person (Actors.lua): list = {{id, name, player, copies}}, selected (being edited),
-- wanted (picked in the panel, may be absent), player_id (the player's character), enabled (the
-- game tells people apart)
state.actors = { rev = 0, list = {}, selected = "", wanted = nil, player_id = "", enabled = false }

-- ---------------------------------------------------------------- internal
local C = {
    prog = nil, resolved = nil, original_resolved = nil, edits = {}, index = {},
    gains = {}, scales = {}, forced = {},
    rigs = {}, parts = {}, sig = "", cov_key = nil,
    frame = 0, scan_at = { 1 }, next_periodic = 0, preview_open = false,
    pending_zero = {}, save_at = nil,
    P = {}, Pbuf = {}, inv_full = 100, dict_params = {},
    want_signals = false,
    menu = false,         -- menu mode: master player not set up (title, save select, loading)
    prev_kind = nil,      -- Guard.game_stable kind of the previous frame (nil = stable)
    -- M2
    binding = nil,        -- the parent preset in effect (Presets.resolve_binding result)
    part_bindings = {},   -- part id -> resolve result
    legacy_bindings = {}, -- part files left by earlier versions (Presets.legacy_bindings)
    -- per-part tuning (gains + gaze); stash_* = the settings.json fallback while a binding is loaded
    tuning = { source = "settings", path = nil, dirty = false, mismatch = false, stash_expression = nil, stash_eyes = nil },
    sculpt_preset = nil, sculpt_preset_manual = false,
    edit_mode = false, preview = false,
    pending_delete = nil,
    warned = {},          -- binding problems already reported (one notice each)
}
local prof = { read = 0, compute = 0, write = 0, scan = 0, writes = 0, skipped = 0, frames = 0, window = 60 }

local function bump(section) state[section].rev = state[section].rev + 1 end

local function log(fmt, ...)
    local text = select("#", ...) > 0 and string.format(fmt, ...) or fmt
    Trail.event("%s", text)
    local l = state.debug.log
    l[#l + 1] = { time = os.date("%H:%M:%S"), text = text }
    if #l > 200 then table.remove(l, 1) end
    bump("debug")
end

local notice_seq = 0
local function notice(level, text)
    notice_seq = notice_seq + 1
    local n = state.runtime.notices
    n[#n + 1] = { id = notice_seq, level = level, text = text, time = os.time() }
    if #n > 20 then table.remove(n, 1) end
    bump("runtime")
    return notice_seq
end

-- sculpt presets left out of the list as invalid: one warning per file and reason
local reported_sculpt = {}
local function load_sculpt_presets()
    Presets.load_sculpt()
    for _, e in ipairs(Presets.sculpt_errors or {}) do
        local tag = e.path .. "|" .. tostring(e.msg)
        if not reported_sculpt[tag] then
            reported_sculpt[tag] = true
            notice("warn", I18n.f("捏脸配置「%s」有错误，没有列出：%s", e.id or e.path, tostring(e.msg)))
        end
    end
end

local function save_soon() C.save_at = C.frame + 60 end
-- gains as last saved: each save trails the gains that changed (a slider drag saves once, ~1 s
-- after it stops)
local function gains_of(e)
    local g = { master = e.master_gain, gaze = e.gaze_gain }
    for k, v in pairs(e.region_gains or {}) do g[k] = v end
    for k, v in pairs(e.bone_gains or {}) do g["bone." .. k] = v end
    return g
end
local function save_now()
    C.save_at = nil
    local out = cfg
    local t = C.tuning
    if t.source == "binding" and t.stash_expression then
        -- a binding's tuning is loaded: settings.json keeps the global fallback values
        out = {}
        for k, v in pairs(cfg) do out[k] = v end
        out.expression = t.stash_expression
        out.eyes = U.copy(cfg.eyes)
        for k, v in pairs(t.stash_eyes) do out.eyes[k] = v end
    end
    if not U.save_json(SETTINGS_PATH, out) then log("settings save failed") end
    local now, was, diff = gains_of(out.expression), C.saved_gains, {}
    if was then
        for k, v in pairs(now) do
            if was[k] and math.abs(was[k] - v) > 1e-6 then diff[#diff + 1] = string.format("%s %.2f -> %.2f", k, was[k], v) end
        end
    end
    table.sort(diff)
    if #diff > 0 then Trail.event("gains saved: %s", table.concat(diff, ", ")) end
    C.saved_gains = now
end

local function request_rescan(...)
    local delays = { ... }
    if #delays == 0 then delays = { 1 } end
    C.scan_force = true
    for _, d in ipairs(delays) do
        local at, found = C.frame + d, false
        for _, existing in ipairs(C.scan_at) do if existing == at then found = true; break end end
        if not found then C.scan_at[#C.scan_at + 1] = at end
    end
end

-- Let go of every engine object we hold (no writes). Used when parts are rebuilt or a cutscene
-- takes over; references that outlive the objects crashed the game (SKS_Mocap investigation).
local MENU_SCAN_FRAMES = 180
-- rescan delay after a part or mesh change while driving: meshes found again resume writing at once
-- (their warm-up survives the drop in C.warm), new ones still warm up
local QUICK_RESCAN = 2
-- another hunter's equipment rebuilds: longest wait for the rescan while they keep coming
local OTHER_SCAN_MAX_WAIT = 120
-- condition samples per second (SKS.cond_hz overrides it; the offline tests sample every frame)
local COND_HZ = 20

local function drop_rigs(reason, rescan_after)
    -- 角色接连卸载时（离开据点、换装），每次快速重扫都会被下一个卸载打断：相隔不到 SETTLE_FRAMES
    -- 的快速重扫合并成一次，等到最后一次丢弃之后 SETTLE_FRAMES 帧。丢弃本身照常立即进行。
    if rescan_after == QUICK_RESCAN then
        if C.quick_drop_at and C.frame - C.quick_drop_at < Guard.SETTLE_FRAMES then rescan_after = Guard.SETTLE_FRAMES end
        C.quick_drop_at = C.frame
    end
    C.scan_force = true
    Scene.clear_channel_cache()
    ActorInstances.release(reason)
    -- the character faces go with the rigs; they are collected again before the rescan
    Actors.clear(); Scene.override = nil; C.actors_at = C.frame
    Playback.stop(false, I18n.f("角色或场景变化，录制播放已停止：%s", tostring(reason)))
    if #C.rigs > 0 or #C.pending_zero > 0 then log("released rigs: %s", reason) end
    -- warm-up by mesh address only (numbers, no engine references); the next scan consumes it
    C.warm = C.warm or {}
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do
            if t.addr then C.warm[t.addr] = { stable = t.stable, ready = t.ready, name = t.name, layout = t.layout, channels = t.channels, sig = r.psig } end
        end
    end
    C.rigs, C.parts, C.instances, C.pending_zero = {}, {}, {}, {}
    Sculpt.clear_targets(C.cs_scene_search and SKS.adapter.segment_settle)
    Cnd.reset()
    Scene.no_targets = {}
    Scene.forget_search()
    Mocap.drop_refs()
    if SKS.adapter and SKS.adapter.face_mirror then SKS.adapter.face_mirror.drop_refs() end
    FaceHold.release(true)
    C.driven_frame, C.held_frame = nil, nil
    Guard.release_refs()
    if rescan_after then
        C.scan_after_frame = C.frame + rescan_after
        C.scan_at = { C.scan_after_frame }
    end
end

-- 稳定游戏中，猎人以外的一个角色（预览或场景里的副本）失效时只放掉它自己：不再写它的网格和骨骼，
-- 其余角色照常驱动，稍后重扫一次。它的网格与别的角色共用、或是第一个（信号来源）时返回 false，
-- 由调用方照旧全部丢弃。
local function retire_rig(i, why)
    local rig = C.rigs[i]
    if i == 1 or not rig or rig.primary or C.last_gate ~= "stable" or C.menu or C.preview_open
        or C.cs_scene_search then return false end
    local meshes = {}
    for _, t in ipairs(rig.targets) do meshes[t.mesh] = true end
    for _, p in ipairs(rig.parts or {}) do meshes[p.mesh] = true end
    for j, other in ipairs(C.rigs) do
        if j ~= i then
            if other.face == rig.face then return false end
            for _, t in ipairs(other.targets) do if meshes[t.mesh] then return false end end
        end
    end
    table.remove(C.rigs, i)
    for k = #C.instances, 1, -1 do
        if meshes[C.instances[k].mesh] then table.remove(C.instances, k) end
    end
    Sculpt.forget_meshes(meshes)
    for k = #C.pending_zero, 1, -1 do
        if meshes[C.pending_zero[k].mesh] then table.remove(C.pending_zero, k) end
    end
    local ok, addr = pcall(rig.face.get_address, rig.face)
    if ok and addr then FaceHold.forget(addr) end
    Trail.event("retired rig %s", why)
    request_rescan(Guard.SETTLE_FRAMES)
    return true
end

-- raw channel handles (the adapter's bind) / eye use per rig, limited to the channels its meshes
-- actually have
local function bind_raw(face, keys)
    local bind = SKS.adapter.bind
    if not bind then return {}, 0 end
    return bind(face, keys)
end

-- reuse (optional): face address -> rig of the previous scan. Its handles are reused when the
-- same face reads the same parameters: that rig was driven every frame since, no teardown dropped it.
local function refresh_rig_params(reuse)
    local prog = C.prog
    if not prog then return end
    for _, rig in ipairs(C.rigs) do
        local slots = {}
        for _, t in ipairs(rig.targets) do for k = 1, t.count do slots[t.slots[k]] = true end end
        local params, eyes = Profile.needs(prog, slots)
        local union
        if rig.primary then
            local seen = {}
            union = {}
            for _, list in ipairs({ C.dict_params, params }) do
                for _, p in ipairs(list) do if not seen[p] then seen[p] = true; union[#union + 1] = p end end
            end
        end
        local key = table.concat(params, ",") .. "|" .. (union and table.concat(union, ",") or "")
        local ok, addr = pcall(rig.face.get_address, rig.face)
        local old = reuse and ok and reuse[addr]
        if old and old.params_key == key and old.psig == rig.psig and old.primary == rig.primary then
            rig.params, rig.dict_params, rig.n_bound = old.params, old.dict_params, old.n_bound
        else
            rig.params, rig.n_bound = bind_raw(rig.face, params)
            if union then rig.dict_params = bind_raw(rig.face, union) end
        end
        rig.params_key = key
        rig.use_eyes = eyes
        rig.n_reads = (rig.n_bound or 0) + (eyes and 2 or 0)
    end
end

local function queue_zero_all()
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do C.pending_zero[#C.pending_zero + 1] = t end
    end
end

-- sculpt + expression targets of ready meshes back to 0 (disable / script reset)
local function zero_sculpt()
    if SKS.adapter.strict_bounds and Scene.runtime_signature(Scene.primary_root()) ~= C.sig then return end
    pcall(Sculpt.zero_all)
end

-- the two expression sources: whether the game reads face bones and which sources are on
local function source_switches()
    return { bones = Profile.signals.has_bone == true, shape = cfg.expression_shape_enabled ~= false,
             bone = cfg.expression_bone_enabled ~= false }
end

-- effective gain per slot, and the per-group source scales; a mapping switched off is not read at
-- all: no face bone, or no game raw (a game without bone signals in the dictionary has neither switch)
local function recompute_gains()
    local sw = source_switches()
    BoneReads.off = sw.bones and not sw.bone
    Profile.game_raws_off = sw.bones and not sw.shape
    local prog = C.prog
    if not prog then return end
    X.channel_gains(prog, cfg.expression, cfg.eyes.sets, sw, C.gains, C.scales)
end

-- ---------------------------------------------------------------- state builders
-- display label for a key while "translate shape keys" is on; the label tables are Chinese, so
-- another UI language keeps the mesh names
local function label_of(name)
    if cfg.translate_keys and cfg.language == "zh" then return Labels.of(name) end
    return nil
end

local function build_settings_state()
    local st = state.settings
    for _, k in ipairs({ "hotkey", "hotkey_combo", "hotkey_mod", "ui_scale", "language", "scene_search_always", "periodic_scan_sec",
                         "write_epsilon", "clamp", "blink_correction", "contact_correction", "cutscene_drive", "sculpt_max", "face_style", "ui_backend",
                         "translate_keys", "expression_enabled", "expression_shape_enabled", "expression_bone_enabled", "expression_interval", "actor_expression_interval", "hold_face_bones", "font_scale", "block_input",
                         "sculpt_autosave", "npc_distance", "npc_offscreen_pause", "npc_auto_expression", "performance_mode" }) do st[k] = cfg[k] end
    -- 性能模式下实际生效的值（与用户设置不同的项）
    local effective = {}
    for _, k in ipairs({ "periodic_scan_sec", "scene_search_always", "write_epsilon", "actor_expression_interval" }) do
        if eff(k) ~= cfg[k] then effective[k] = eff(k) end
    end
    st.effective = effective
    st.hold_available = SKS.adapter.expression_joints ~= nil and SKS.adapter.face_layers ~= nil
    st.hold_status = FaceHold.status
    st.scene_search_available = SKS.adapter.scene_search ~= false
    st.window = U.copy(cfg.window)
    state.runtime.enabled = cfg.enabled
    state.runtime.advanced = cfg.advanced
    bump("settings"); bump("runtime")
end

-- settings.json values out of range or of the wrong type fall back to the defaults
local function sanitize_procedural()
    local c, d = cfg.procedural, Proc.DEFAULTS
    if type(c.enabled) ~= "boolean" then c.enabled = d.enabled end
    if not Proc.MODE_NAMES[c.mode] then c.mode = d.mode end
    for grp, limits in pairs(Proc.LIMITS) do
        local t, dt = c, d
        if grp ~= "top" then
            if type(c[grp]) ~= "table" then c[grp] = U.copy(d[grp]) end
            t, dt = c[grp], d[grp]
            if type(t.enabled) ~= "boolean" then t.enabled = dt.enabled end
        end
        for k, lim in pairs(limits) do
            local v = tonumber(t[k])
            t[k] = v and v == v and U.clamp(v, lim[1], lim[2]) or dt[k]
        end
    end
end

local function build_procedural_state()
    local st, c = state.procedural, cfg.procedural
    st.enabled, st.mode, st.frequency, st.speed = c.enabled, c.mode, c.frequency, c.speed
    for _, grp in ipairs(Proc.GROUPS) do st[grp] = U.copy(c[grp]) end
    st.modes, st.mode_names = Proc.MODES, Proc.MODE_NAMES
    -- groups the game has no usable signal for: fallback mode fills them
    local lacking = {}
    for name in pairs(Proc.SIGNALS) do
        local sig = Profile.signals.by_name[name]
        lacking[name] = Proc.lacking(name, sig == nil or sig.no_signal)
    end
    -- gaze is decided per rig (eye joints): the panel shows the primary rig's, rebuilt on every scan
    local rig = C.rigs[1]
    lacking.gaze = Proc.lacking_group("gaze") or (rig ~= nil and Proc.gaze_lacking(rig))
    st.lacking = lacking
    bump("procedural")
end

local function build_eyes_state()
    local e = state.eyes
    e.full_deg = U.copy(cfg.eyes.full_deg)
    e.invert = U.copy(cfg.eyes.invert)
    e.neutral = U.copy(cfg.eyes.neutral)
    e.sets = U.copy(cfg.eyes.sets)
    bump("eyes")
end

local build_preview_state   -- defined below
local function build_expression_state()
    local prog = C.prog
    local ex = state.expression
    local eg = cfg.expression
    ex.master_gain, ex.gaze_gain, ex.smoothing = eg.master_gain, eg.gaze_gain, eg.smoothing
    if not prog then ex.channels, ex.regions, ex.groups = {}, {}, {}; bump("expression"); return end
    ex.profile = { id = prog.id, name = prog.name, source = prog.source, extends = prog.extends }
    local present = C.mesh_name_of or {}
    local channels = {}
    local by_group = {}
    for s, c in ipairs(prog.channels) do
        channels[s] = {
            slot = s, name = present[s] or c.name, canonical = c.name, group = c.group,
            label = label_of(present[s] or c.name) or label_of(c.name),
            source_text = c.source_text, has_signal = c.has_signal, no_signal = c.no_signal, guessed = c.guessed,
            extension = c.extension, gaze_set = c.gaze_set, note = c.note, edited = c.edited,
            gain = tonumber(eg.channel_gains[c.name]) or 1.0,
            forced = C.forced[s] == true, present = present[s] ~= nil,
            owner = "expression",
        }
        by_group[c.group] = by_group[c.group] or {}
        table.insert(by_group[c.group], s)
    end
    ex.channels = channels
    local regions = {}
    for i, r in ipairs(X.REGIONS) do
        local slots = {}
        for _, g in ipairs(X.GROUPS) do
            if g.region == r.key then for _, s in ipairs(by_group[g.key] or {}) do slots[#slots + 1] = s end end
        end
        regions[i] = { key = r.key, name = r.name, gain = eg.region_gains[r.key] or 1.0,
                       bone_gain = X.bone_gain(eg, r.key), channel_slots = slots }
    end
    ex.regions = regions
    -- which region strengths apply: shape keys (always without bones) and, while bones are read,
    -- each source whose mapping is on
    ex.has_bones = Profile.signals.has_bone == true
    ex.show_shape = not ex.has_bones or cfg.expression_shape_enabled ~= false
    ex.show_bone = ex.has_bones and cfg.expression_bone_enabled ~= false
    local groups = {}
    local known = {}
    for _, g in ipairs(X.GROUPS) do
        known[g.key] = true
        if by_group[g.key] then
            groups[#groups + 1] = { key = g.key, name = g.name, region = g.region, channel_slots = by_group[g.key] }
        end
    end
    for key, slots in pairs(by_group) do
        if not known[key] then groups[#groups + 1] = { key = key, name = key, channel_slots = slots } end
    end
    ex.groups = groups
    bump("expression")
    if C.preview_profile then build_preview_state() end
end

-- read-only view of a profile that is not in effect (表情 → 映射配置: choosing in the list shows it
-- before 应用). Channels matched against the worn parts' mesh names like apply_profile does.
function build_preview_state()
    local ex = state.expression
    local id = C.preview_profile
    if not id or (C.prog and C.prog.id == id) then
        if ex.preview ~= nil then ex.preview = nil; bump("expression") end
        C.preview_profile = nil
        return
    end
    local resolved = Profile.resolve(id)
    local prog = resolved and Profile.compile(resolved, {})
    if not prog then ex.preview = nil; C.preview_profile = nil; bump("expression"); return end
    local names = {}
    for i, c in ipairs(prog.channels) do names[i] = c.name end
    local idx = Names.build_index(names, resolved.aliases, resolved.channels)
    local present = {}
    for _, p in ipairs(C.parts or {}) do
        local ok, sel = pcall(Names.match_part, idx, p.names or {})
        if ok then
            for i, slot in ipairs(sel) do
                if slot and not present[slot] then present[slot] = p.names[i] end
            end
        end
    end
    local channels, by_group, hit = {}, {}, 0
    for sl, c in ipairs(prog.channels) do
        if present[sl] then hit = hit + 1 end
        channels[sl] = { slot = sl, name = present[sl] or c.name, canonical = c.name, group = c.group,
                         label = label_of(present[sl] or c.name) or label_of(c.name),
                         source_text = c.source_text, has_signal = c.has_signal, no_signal = c.no_signal, guessed = c.guessed,
                         extension = c.extension, note = c.note, present = present[sl] ~= nil }
        by_group[c.group] = by_group[c.group] or {}
        table.insert(by_group[c.group], sl)
    end
    local groups, known = {}, {}
    for _, g in ipairs(X.GROUPS) do
        known[g.key] = true
        if by_group[g.key] then groups[#groups + 1] = { key = g.key, name = g.name, channel_slots = by_group[g.key] } end
    end
    for key, slots in pairs(by_group) do
        if not known[key] then groups[#groups + 1] = { key = key, name = key, channel_slots = slots } end
    end
    ex.preview = { id = prog.id, name = prog.name, source = prog.source, extends = prog.extends,
                   channels = channels, groups = groups, present = hit, total = prog.n }
    bump("expression")
end

local function build_mapping_state()
    local m = state.mapping
    local sigs = {}
    for i, s in ipairs(Profile.signals.list) do
        sigs[i] = { slot = s.slot, name = s.name, label = s.label, no_signal = s.no_signal,
                    guessed = s.guessed, note = s.note }
    end
    m.signals = sigs
    local raw = SKS.adapter.raw
    m.raw = raw and { term = raw.term or "原始通道", slider = U.copy(raw.slider) } or nil
    local nodes, edited, entries, originals = {}, {}, {}, {}
    for _, e in ipairs(C.original_resolved and C.original_resolved.channels or {}) do originals[e.name] = e end
    if C.prog then
        local data = Profile.to_json(C.resolved, C.edits, C.prog.id, C.prog.name)
        for i, c in ipairs(C.prog.channels) do
            nodes[c.name] = U.copy(c.node)
            entries[c.name] = U.copy(data.channels[i])
            if U.signature(entries[c.name]) ~= U.signature(originals[c.name]) then edited[c.name] = true end
        end
    end
    m.nodes, m.edited, m.entries = nodes, edited, entries
    m.dirty = next(edited) ~= nil
    for name in pairs(originals) do if not entries[name] then m.dirty = true end end
    m.profile_id = C.prog and C.prog.id or nil
    bump("mapping")
end

-- hits: keys with a non-zero value in the preset or one of its key group options that are on the
-- scanned meshes (the condition page leaves out presets without any)
local function sculpt_entry_state(e)
    local groups, seen, hits = {}, {}, 0
    local function count(values)
        for k, v in pairs(type(values) == "table" and values or {}) do
            if not seen[k] and tonumber(v) and tonumber(v) ~= 0 and Sculpt.K.by_name[k] then seen[k] = true; hits = hits + 1 end
        end
    end
    count(e.values)
    for i, g in ipairs(e.key_groups or {}) do
        local options = {}
        for j, o in ipairs(g.options) do options[j] = o.name; count(o.values) end
        groups[i] = { name = g.name, options = options }
    end
    local over_mod = false
    for _, x in ipairs(e.source == "user" and Presets.sculpt_list or {}) do
        if x.source == "mods" and x.name == e.name and x.folder == e.folder then over_mod = true; break end
    end
    return { id = e.id, name = e.name, source = e.source, folder = e.folder, target_part = e.target_part, over_mod = over_mod,
        key_groups = groups, hits = hits }
end

-- readable name of a model ("ch03_032_501" -> "护锁刃龙 α/β") from builtin/<adapter id>/<A.model_names>
-- (Wilds: armor_names.json, generated from Modding-Toolkit's mhws_armor_sets.json); nil when unknown
local armor_names = nil
local function armor_name(model)
    local A = SKS.adapter
    if armor_names == nil then
        local d = A.id and A.model_names and U.load_json(U.path("builtin", A.id, A.model_names))
        armor_names = d and type(d.models) == "table" and d.models or false
    end
    local e = armor_names and model and armor_names[model]
    return e and (I18n.lang == "en" and e.en or e.zh or e.en) or (A.actor_name and A.actor_name(model))
end

-- "ch03_032_5012" -> "护锁刃龙 α/β", "躯干" (A.slot_names; the slot number without one); nil when
-- the model has no readable name
local function part_name(part)
    local model, slot = Presets.model_of(part)
    local name = model and armor_name(model)
    if not name then return nil end
    local sn = SKS.adapter.slot_names
    return name, sn and sn[slot] and I18n.tr(sn[slot]) or slot
end

local function part_display(part)
    local name, slot = part_name(part)
    return name and (name .. (slot and (" · " .. slot) or "")) or part
end

-- labels for a key's parts: only the slots when they all belong to one named model
local function part_labels(parts)
    local names, slots, same = {}, {}, true
    for i, p in ipairs(parts) do
        local name, slot = part_name(p)
        names[i], slots[i] = name, slot
        if not name or name ~= names[1] then same = false end
    end
    local out = {}
    for i, p in ipairs(parts) do
        if same and slots[i] then out[i] = slots[i]
        elseif names[i] then out[i] = names[i] .. (slots[i] and (" · " .. slots[i]) or "")
        else out[i] = p end
    end
    return out
end

-- where "绑定到" writes: the primary model's binding file. Returns base, model, display name, data
-- to start from (the binding in effect when it is that file), and the worn part ID
local function bind_target()
    local b = C.binding
    if b and b.base and b.base ~= "default" and b.data then
        local model = Presets.model_of(b.base) or b.base
        return b.base, model, b.data.name or armor_name(model) or model, U.copy(b.data), b.part
    end
    local best = Presets.primary_part(C.parts)
    if not best then return nil end
    local model = Presets.model_of(best.id) or best.id
    return Presets.binding_base(best.id), model, armor_name(model) or model, {}, best.id
end

local function build_presets_state()
    local list = {}
    for _, e in ipairs(Profile.list) do
        list[#list + 1] = { id = e.id, name = e.name, source = e.source, extends = e.extends }
    end
    state.presets.expression = list
    -- a user preset hides the mod's preset of the same name and folder (it is the one that loads);
    -- sculpt_list has user entries first
    local sc, taken = {}, {}
    for _, e in ipairs(Presets.sculpt_list) do
        local k = (e.folder or "") .. "\0" .. e.name
        if not taken[k] then taken[k] = true; sc[#sc + 1] = sculpt_entry_state(e) end
    end
    state.presets.sculpt = sc
    local b = C.binding
    if b then
        local d = b.data or {}
        local prof_entry = d.profile and Profile.registry[d.profile]
        local fp_ok = true
        local sp = d.sculpt and Presets.find_sculpt(d.sculpt, b.folder)
        if sp and sp.channel_hash then
            fp_ok = false
            for _, part in ipairs(C.parts) do if part.fingerprint == sp.channel_hash then fp_ok = true end end
        end
        state.presets.binding = {
            part = b.part, chain = b.chain, hit = b.hit, source = b.source, level = b.level,
            base = b.base, folder = b.folder,
            expression = prof_entry and prof_entry.name or d.profile,
            sculpt = d.sculpt, sculpt_found = sp ~= nil, fingerprint_ok = fp_ok,
            profile_id = d.profile, conditions = d.conditions,
        }
    else
        state.presets.binding = nil
    end
    -- "当前绑定": the name shown in the panel and where 绑定到 writes
    local base, model, display, _, part = bind_target()
    -- active: this outfit has its own binding in effect; global_default: only default.json applies
    local gd = C.binding ~= nil and C.binding.base == "default"
    state.presets.bind = base and { base = base, model = model, display = display, part = part,
                                    active = C.binding ~= nil and C.binding.base == base,
                                    global_default = gd } or nil
    state.presets.legacy = U.copy(C.legacy_bindings or {})
    state.presets.pending_delete = C.pending_delete and U.copy(C.pending_delete) or nil
    bump("presets")
end

local function build_sculpt_state()
    local sc = state.sculpt
    local keys, groups, gi = {}, {}, {}
    for i, k in ipairs(Sculpt.K.keys) do
        local o = {}
        for p, v in pairs(k.overrides) do o[p] = v end
        -- held_by: the key group option holding the key (value is then its fixed value)
        local kg = Sculpt.group_of(k.name)
        local held_by = k.held ~= nil and kg and { group = kg.name, option = kg.options[kg.value].name } or nil
        local label = label_of(k.raw_name or k.name)
        if k.raw_name then
            label = label and (label .. " · " .. k.raw_name) or k.raw_name
        end
        keys[i] = { name = k.name, raw_name = k.raw_name, label = label, group = k.group, parts = U.copy(k.parts), part_labels = part_labels(k.parts),
                    value = Sculpt.effective(k), free_value = k.value,
                    default = k.default, overrides = held_by and {} or o, owner = k.owner,
                    locked = held_by ~= nil, mixed = k.owner == "expression", in_preset = k.in_preset == true,
                    in_group = kg ~= nil, key_group = kg and kg.name or nil, held_by = held_by,
                    range = { Sculpt.RANGE[1], Sculpt.RANGE[2] }, section = k.section }
        local g = gi[k.group]
        if not g then
            local name, slot = part_name(k.group)
            g = { key = k.group, name = name and (name .. (slot and (" · " .. slot) or "")) or k.group, key_indices = {} }
            gi[k.group] = g; groups[#groups + 1] = g
        end
        g.key_indices[#g.key_indices + 1] = i
    end
    -- two keys of one part with the same label: both show their mesh name too
    for _, g in ipairs(groups) do
        local seen = {}
        for _, i in ipairs(g.key_indices) do
            local l = keys[i].label
            if l then seen[l] = (seen[l] or 0) + 1 end
        end
        for _, i in ipairs(g.key_indices) do
            local k = keys[i]
            if k.label and not k.raw_name and seen[k.label] > 1 then k.label = I18n.f("%s（%s）", I18n.tr(k.label), k.name) end
        end
    end
    sc.keys, sc.groups = keys, groups
    -- key groups: options list their keys (missing = not on the worn parts)
    local index = {}
    for i, k in ipairs(keys) do index[k.name] = i end
    local kg = {}
    for gi2, g in ipairs(Sculpt.K.groups) do
        local options = {}
        for oi, o in ipairs(g.options) do
            local list = {}
            for n, v in pairs(o.values) do
                local k = index[n] and keys[index[n]]
                list[#list + 1] = { name = n, raw_name = k and k.raw_name, label = k and k.label or label_of(n), value = v,
                                    mixed = k and k.mixed or false, missing = k == nil }
            end
            table.sort(list, function(a, b) return a.name < b.name end)
            options[oi] = { name = o.name, keys = list }
        end
        kg[gi2] = { name = g.name, value = g.value, options = options }
    end
    sc.key_groups, sc.max_options = kg, Sculpt.MAX_OPTIONS
    sc.edit_mode, sc.ab_preview = C.edit_mode, C.preview
    sc.dirty = Sculpt.is_dirty()
    sc.autosaves = cfg.sculpt_autosave and C.sculpt_touched == true and C.sculpt_preset ~= nil
    sc.can_undo, sc.can_redo = Sculpt.can_undo(), Sculpt.can_redo()
    sc.preset = C.sculpt_preset and sculpt_entry_state(C.sculpt_preset) or nil
    bump("sculpt")
end

-- ---------------------------------------------------------------- bindings (M2)
-- The binding in effect: the primary model's (Presets.primary_part), else default.json. Its profile
-- replaces cfg.profile while it is in effect. C.part_bindings keeps every worn part's own model
-- lookup; parts of other models only lend their mods sculpt preset as defaults (sculpt_presets_of).
-- key groups another plugin asked for that the config in effect lacks: wanted[actor][group] =
-- {option, scan}. The plugin asks again after every scan, so an entry not repeated is dropped.
C.wanted, C.scans = {}, 0

-- {[group name] = option}: the groups the character's picks need, met or not
function C.wanted_groups(actor)
    local out = {}
    local s = C.selection_of(actor)
    for ref, option in pairs(s and s.groups or {}) do
        if type(ref) == "string" then out[ref] = option end
    end
    for group, w in pairs(C.wanted[actor] or {}) do
        if C.scans - w.scan > 1 then C.wanted[actor][group] = nil else out[group] = w.option end
    end
    return out
end

-- the player (or a plugin's select_sculpt) chose the config or profile for these parts by hand
function C.hand_picked(parts)
    local actor = Actors.enabled() and Actors.selected or ""
    local s = C.selection_of(actor)
    if s and s.sculpt then return true end
    local choice = C.actor_choice(actor, parts)
    if choice and (choice.sculpt or choice.profile) then return true end
    local man = C.profile_manual
    if man and man.outfit == C.outfit_key(parts) then return true end
    return C.sculpt_preset_manual and C.sel_actor == actor and C.sculpt_parts_sig == C.parts_key(parts)
end

function C.parts_key(parts)
    local ids = {}
    for i, p in ipairs(parts) do ids[i] = p.id .. ":" .. tostring(p.fingerprint) end
    return table.concat(ids, "|")
end

local function resolve_bindings(parts)
    C.scans = C.scans + 1
    C.part_bindings = {}
    for _, p in ipairs(parts) do
        local r = C.part_bindings[p.id]
        if not r then
            r = Presets.resolve_binding(p.id, nil, p.fingerprint, parts)
            C.part_bindings[p.id] = r
            for _, e in ipairs(r.chain) do
                local detail = e.error or e.warning
                local key = detail and (p.id .. "|" .. e.path .. "|" .. detail)
                if key and not C.warned[key] then
                    C.warned[key] = true
                    notice("warn", I18n.f("%s：%s %s", p.id, e.path, I18n.tr(detail)))
                end
            end
        end
    end
    local primary = Presets.primary_part(parts)
    local r = primary and C.part_bindings[primary.id]
    C.found_binding = r and r.hit and r or nil
    local actor, outfit = Actors.enabled() and Actors.selected or "", C.outfit_key(parts)
    local groups = C.wanted_groups(actor)
    -- a preset the groups led to stays while the parts do, also when the player then switches a group
    local kept = C.auto_groups
    if kept and kept.actor == actor and kept.outfit == outfit then
        for name, option in pairs(kept.groups) do if groups[name] == nil then groups[name] = option end end
    end
    local auto = not C.hand_picked(parts) and Identify.binding(r, parts, groups) or nil
    if auto and auto.reason == "groups" then C.auto_groups = { actor = actor, outfit = outfit, groups = groups } end
    if auto then
        C.part_bindings[primary.id] = auto
        local key = auto.hit .. "|" .. outfit
        if C.auto_noticed ~= key then
            C.auto_noticed = key
            log("binding %s identified by %s", auto.hit, auto.reason)
            notice("info", I18n.f(auto.reason == "groups" and "按其他插件调用的键组换到捏脸配置：%s"
                or "按形态键识别到捏脸配置：%s", auto.preset.name))
        end
    end
    C.binding = auto or C.found_binding
    -- a user file that no longer applies because it names no mod: said once per file, ever
    for _, e in ipairs(r and r.chain or {}) do
        if e.outdated and not cfg.outdated_noticed[e.path] then
            cfg.outdated_noticed[e.path] = true
            save_soon()
            notice("warn", I18n.f("%s：%s", e.path, I18n.tr(e.note)))
        end
    end
    C.legacy_bindings = Presets.legacy_bindings(parts)
    for _, e in ipairs(C.legacy_bindings) do
        local key = "legacy|" .. e.path
        if not C.warned[key] then
            C.warned[key] = true
            notice("warn", I18n.f("%s 是旧的部件绑定，已不再生效", e.path))
        end
    end
end

-- ---------------------------------------------------------------- tuning (M2)
-- Expression gains and the gaze settings (full_deg / invert / sets) follow the part: while a
-- binding is in effect, cfg.expression / cfg.eyes hold that part's working copy (the binding's
-- values over the settings fallback) and edits are saved into the part's user binding by
-- save_tuning. Without a binding they are the global fallback in settings.json, as in M1.
-- Scoped actor bindings also carry their eye neutral pose; other adapters keep it global.
-- gains.for_profile: channel gains were tuned for that profile; another profile ignores them.
local EYE_TUNING = { "full_deg", "invert", "sets" }

local function eyes_subset(e)
    local t = {}
    for _, k in ipairs(EYE_TUNING) do t[k] = U.copy(e[k]) end
    if SKS.adapter.scoped_bindings then t.neutral = U.copy(e.neutral) end
    return t
end

-- the values settings.json keeps (the fallback), whatever is loaded right now
local function fallback_tuning()
    if C.tuning.source == "settings" then return cfg.expression, eyes_subset(cfg.eyes) end
    return C.tuning.stash_expression, C.tuning.stash_eyes
end

local function binding_profile_mismatch(g)
    return type(g) == "table" and g.for_profile ~= nil and C.prog ~= nil and g.for_profile ~= C.prog.id
end

local function build_tuning_state()
    local t = C.tuning
    state.expression.tuning = { source = t.source, path = t.path, dirty = t.dirty == true,
                                profile_mismatch = t.mismatch == true, for_profile = t.for_profile }
end

-- (re)load the working copy for the binding in effect; force: reload even if the path is the same
local function apply_tuning(force)
    local b = C.binding
    local path = b and b.hit or nil
    local t = C.tuning
    -- reload only when the file, its tuning content or the profile changed: a periodic rescan
    -- must not throw away unsaved edits
    local sig = b and (U.signature(b.data and b.data.gains) .. "|" .. U.signature(b.data and b.data.eyes)) or nil
    if not force and path == t.path and sig == t.sig and (not b or t.prog_id == (C.prog and C.prog.id)) then return end
    t.sig = sig
    if t.source == "settings" then
        t.stash_expression = U.copy(cfg.expression)
        t.stash_eyes = eyes_subset(cfg.eyes)
    end
    local e = U.copy(t.stash_expression)
    local eyes = U.copy(t.stash_eyes)
    t.mismatch, t.for_profile = false, nil
    if b then
        local g = b.data and b.data.gains
        if type(g) == "table" then
            for _, k in ipairs({ "master_gain", "gaze_gain", "smoothing" }) do
                if type(g[k]) == "number" then e[k] = g[k] end
            end
            if type(g.region_gains) == "table" then for k, v in pairs(g.region_gains) do e.region_gains[k] = v end end
            if type(g.bone_gains) == "table" then
                e.bone_gains = e.bone_gains or {}
                for k, v in pairs(g.bone_gains) do e.bone_gains[k] = v end
            end
            t.for_profile = g.for_profile
            if binding_profile_mismatch(g) then
                t.mismatch = true
                e.channel_gains = {}
                -- shown on the expression page (tuning.profile_mismatch), no notice
            elseif type(g.channel_gains) == "table" then
                e.channel_gains = U.copy(g.channel_gains)
            end
        end
        local be = b.data and b.data.eyes
        if type(be) == "table" then
            for _, k in ipairs(EYE_TUNING) do
                if type(be[k]) == "table" then
                    for kk, v in pairs(be[k]) do eyes[k][kk] = v end
                end
            end
        end
        if SKS.adapter.scoped_bindings and type(be) == "table" and type(be.neutral) == "table" then
            for side, pose in pairs(be.neutral) do
                for axis, value in pairs(pose) do eyes.neutral[side][axis] = value end
            end
        end
        t.source = "binding"
    else
        t.source = "settings"
    end
    t.path, t.prog_id, t.dirty = path, C.prog and C.prog.id, false
    e.channel_gains = e.channel_gains or {}
    cfg.expression = e
    for _, k in ipairs(EYE_TUNING) do cfg.eyes[k] = eyes[k] end
    if SKS.adapter.scoped_bindings then cfg.eyes.neutral = eyes.neutral end
    recompute_gains()
    C.tuning_rev = (C.tuning_rev or 0) + 1
    build_expression_state(); build_eyes_state(); build_tuning_state()
    if path then log("tuning from %s", path) end
end

-- an edit of gains / gaze: per part while a binding is in effect, else straight to settings
local function tuning_changed()
    C.tuning_rev = (C.tuning_rev or 0) + 1
    if C.tuning.source == "binding" then
        C.tuning.dirty = true
        build_tuning_state()
    else
        save_soon()
    end
end

local function current_gains()
    local e = cfg.expression
    local g = { master_gain = e.master_gain, gaze_gain = e.gaze_gain, smoothing = e.smoothing,
                region_gains = U.copy(e.region_gains), bone_gains = U.copy(e.bone_gains or {}), channel_gains = U.copy(e.channel_gains or {}),
                for_profile = C.prog and C.prog.id or nil }
    if C.tuning.mismatch then
        -- channel gains of the stored binding are kept untouched for their own profile
        local stored = C.binding and C.binding.data and C.binding.data.gains
        g.channel_gains = stored and U.copy(stored.channel_gains or {}) or {}
        g.for_profile = stored and stored.for_profile or g.for_profile
    end
    return g
end

-- ---------------------------------------------------------------- sculpt presets (M2)
local function fingerprint_of(part_id)
    for _, p in ipairs(C.parts) do if p.id == part_id then return p.fingerprint end end
end

local function mods_sculpt_of(part_id)
    local m = Presets.resolve_binding(part_id, "mods", fingerprint_of(part_id), C.parts)
    return m.data and m.data.sculpt and Presets.find_sculpt(m.data.sculpt, m.folder, "mods") or nil
end

-- ---------------------------------------------------------------- selections by other plugins
-- The public API's select_sculpt / select_group_option: per character, the sculpt config and key
-- group options another plugin picked. They act on the sculpt layer, not on external leases: the
-- values stay editable. The edited character takes a picked config once (now, or after the scan
-- that brings its keys) like a config loaded by hand; option picks follow it by group name into
-- whatever config is in effect. Other characters use the picks in place of their binding's
-- (ActorInstances.selection). In memory only: a script reset forgets every pick.
-- selections[actor] = { actor, owner, sculpt, folder, groups = {[group] = option},
--   sculpt_pending, groups_dirty (an option pick not applied yet), groups_ref (the K.groups the
--   options were last applied to), config, applied, skipped (what was last reported), mark }
local selections = {}
function C.selection_of(actor) return selections[actor] end

-- the character the sculpt layer edits ("" without characters)
local function edited_actor()
    return Actors.enabled() and Actors.selected or ""
end

-- 荒野的手选配置记录当前角色和建模。运行中的选择独立于磁盘绑定。
function C.actor_choice(actor, parts, create)
    if SKS.adapter.id ~= "mhwilds" or actor == "" then return nil end
    local part = Presets.primary_part(parts)
    if not part then return nil end
    local model = Presets.folder_of(part.id)
    local choice = C.actor_choices[actor]
    if not choice or choice.model ~= model then
        if not create then return nil end
        choice = { model = model }
        C.actor_choices[actor] = choice
    end
    return choice
end

function C.picked_profile(choice, binding, outfit)
    if not choice or choice.profile_outfit ~= outfit or (binding and choice.profile_hit ~= binding.hit) then return nil end
    return Profile.registry[choice.profile] and choice.profile
end

function C.picked_sculpt(choice)
    local pick = choice and choice.sculpt
    local preset = pick and Presets.find_sculpt(pick.id, pick.folder)
    return preset and preset.folder == pick.folder and preset or nil
end

local function primary_folder()
    local b = C.binding
    if b and b.folder then return b.folder end
    local p = Presets.primary_part(C.parts)
    return p and Presets.folder_of(p.id) or nil
end

-- the picked config entry; an explicit folder is not left for another one
local function selected_preset(s)
    if not s or not s.sculpt then return nil end
    return Presets.find_sculpt(s.sculpt, s.folder or primary_folder(), nil, s.folder == nil)
end

-- active: the preset another plugin picked, else the one the character's binding names; mod: the one the primary model's mods-only
-- chain names (defaults); fill: for a part of another model, the preset its own mod names, which
-- supplies defaults only for keys neither of the others names.
-- Names are looked up in the binding's model folder first, then among the general presets.
local function sculpt_presets_of(part_id, manual)
    local r = C.binding
    local active = selected_preset(selections[C.sel_actor or ""]) or manual
        or r and r.data and r.data.sculpt and Presets.find_sculpt(r.data.sculpt, r.folder) or nil
    local primary = r and r.part or part_id
    local mod = mods_sculpt_of(primary)
    local fill
    if Presets.folder_of(part_id) ~= Presets.folder_of(primary) then fill = mods_sculpt_of(part_id) end
    return active, mod, fill
end

local link_base_keys   -- defined with the expression writer below

-- ---- autosave: edits made in the open panel are written once, when another preset, outfit or
-- character takes over and when the panel closes. A preset is needed to save into; without one the
-- player names it first. Scans, key group picks by other plugins and calls made while the panel is
-- closed never start a save.
function C.flush_sculpt()
    local e = C.sculpt_preset
    if not (C.sculpt_touched and cfg.sculpt_autosave and e) then return end
    if not Sculpt.is_dirty() then C.sculpt_touched = false; return end
    -- options another plugin switched are its state, not the preset's
    local keep = {}
    local s = selections[C.sel_actor or ""]
    for ref in pairs(s and s.groups or {}) do
        local g = Sculpt.resolve_option(Sculpt.K.groups, ref, 0)
        if g then keep[g.name] = true end
    end
    local new = Presets.update_sculpt(e, Sculpt.export_onto(e, keep))
    if not new then   -- the edits stay unsaved and the next occasion tries again
        notice("error", I18n.f("自动保存失败：%s", e.name))
        return
    end
    C.sculpt_preset, C.sculpt_touched = new, false
    Sculpt.mark_saved()
    if s and (s.sculpt == new.name or s.sculpt == new.id) then s.mark = Sculpt.edit_mark() end
    build_presets_state(); build_sculpt_state()
end

function SKS.set_panel_open(on)
    C.panel_open = on
    if not on then C.flush_sculpt() end
end

local function sculpt_key(e) return e and (e.folder or "") .. "/" .. e.name or "" end
Sculpt.owner = function() return C.sculpt_preset end

-- Undo / redo across a preset change: the values belong to the preset they were made in again.
function C.sculpt_owner_changed(owner, clean)
    C.sculpt_preset = owner and Presets.find_sculpt(owner.id, owner.folder) or nil
    C.sculpt_preset_manual, C.sculpt_touched = true, not clean
    C.sculpt_key = sculpt_key(C.sculpt_preset)
    C.remember_sculpt(C.sculpt_preset)
    if clean then Sculpt.mark_saved() end
end

-- Applies the edited character's picks: a picked config once (sculpt first: it brings its own key
-- groups), then every option pick by group name whenever the groups in effect are another table
-- than at the last apply (a config loaded by hand, by a pick or by the binding; rebuilds of
-- untouched groups). A group the config lacks is skipped and kept for a later config.
-- on("selection") fires when a config was loaded, an option pick is new, or what is in effect
-- (config, options, skipped groups) differs from the last report.
-- The applied state counts as saved unless unsaved edits were there before; a config pick replaces
-- those edits (one undo brings them back). parts_changed: a pick no one edited since stays saved
-- when new parts bring keys.
local function apply_selection(parts_changed)
    local s = selections[C.sel_actor or ""]
    if not s or #Sculpt.K.keys == 0 then return false end
    local unedited = s.mark ~= nil and s.mark == Sculpt.edit_mark()
    if not s.sculpt_pending and not s.groups_dirty and s.groups_ref == Sculpt.K.groups then
        if parts_changed and unedited then Sculpt.mark_saved() end
        return false
    end
    local info = { actor = s.actor, owner = s.owner, groups = {}, errors = {} }
    local was_dirty = Sculpt.is_dirty()
    local loaded
    local explicit = s.groups_dirty or s.sculpt_pending
    Sculpt.end_gesture()
    if s.sculpt_pending then
        s.sculpt_pending = false
        loaded = selected_preset(s)
        if loaded then
            C.flush_sculpt()
            loaded = selected_preset(s) or loaded   -- it may just have been written
            was_dirty = Sculpt.is_dirty()
            Sculpt.apply_preset(loaded)
            C.sculpt_touched, C.sculpt_key = false, sculpt_key(loaded)
            C.sculpt_preset, C.sculpt_preset_manual = loaded, true
            info.sculpt = loaded.name
        else
            info.errors[#info.errors + 1] = { code = "E_NOT_FOUND", msg = "sculpt preset not found: " .. tostring(s.sculpt) }
        end
    end
    local skipped, applied = {}, {}
    for ref, option in pairs(s.groups) do
        local g, i, msg = Sculpt.resolve_option(Sculpt.K.groups, ref, option)
        if g then
            Sculpt.group_pick(g, i)
            info.groups[g.name] = i
            applied[#applied + 1] = g.name .. "=" .. i
        else
            info.errors[#info.errors + 1] = { code = i, msg = msg, group = ref }
            skipped[#skipped + 1] = tostring(ref)
        end
    end
    table.sort(skipped); table.sort(applied)
    skipped, applied = table.concat(skipped, "\n"), table.concat(applied, "\n")
    local cp = C.sculpt_preset
    info.config = cp and cp.name or nil
    local config = cp and ((cp.folder or "") .. "/" .. cp.id) or ""
    local report = explicit or loaded ~= nil or config ~= s.config or applied ~= s.applied or skipped ~= s.skipped
    s.groups_dirty, s.groups_ref = false, Sculpt.K.groups
    s.config, s.applied, s.skipped = config, applied, skipped
    if loaded or not was_dirty or (parts_changed and unedited) then Sculpt.mark_saved() end
    if loaded and was_dirty then
        notice("info", I18n.f("%s 切换了捏脸配置：%s，之前未保存的修改可以撤销找回", s.owner, loaded.name))
    end
    if loaded or s.mark == nil or unedited then s.mark = Sculpt.edit_mark() end
    build_sculpt_state()
    if not report then return false end
    Trail.event("selection by %s for %s: config %s, %d error(s)", s.owner, s.actor == "" and "-" or s.actor,
        tostring(info.config), #info.errors)
    C.fire("selection", info)
    return true
end
C.apply_selection = apply_selection

-- The user's own choice on the edited character ends another plugin's pick, until the next pick:
-- a key group switched, renamed or deleted by hand drops that group's option pick (group = its
-- name or index; true = every group: 重置全部 / 全部归零); group nil = another config loaded or saved
-- by hand, which drops only the config pick (option picks follow into the new config).
local function drop_selection(group, keep_config)
    local s = selections[C.sel_actor or ""]
    if not s then return end
    if group == nil then
        if not keep_config then s.sculpt, s.folder, s.sculpt_pending = nil, nil, false end
    else
        local target = group ~= true and Sculpt.resolve_option(Sculpt.K.groups, group, 0) or nil
        for ref in pairs(s.groups) do
            if group == true or ref == group or (target and Sculpt.resolve_option(Sculpt.K.groups, ref, 0) == target) then
                s.groups[ref] = nil
            end
        end
    end
    if not s.sculpt and next(s.groups) == nil then selections[s.actor] = nil end
    ActorInstances.refresh_soon()
end

local function rebuild_sculpt()
    local owned = {}
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do
            local o = owned[t.mesh] or {}
            for k = 1, t.count do o[t.idxs[k]] = true end
            owned[t.mesh] = o
        end
    end
    local actor, ids_sig = edited_actor(), C.parts_key(C.parts)
    local parts_changed = ids_sig ~= C.sculpt_parts_sig
    if actor ~= C.sel_actor or parts_changed then C.flush_sculpt() end
    -- another character became the edited one: the sculpt edits start over from its own presets,
    -- and its pick is applied again
    if actor ~= C.sel_actor then
        if C.sel_actor ~= nil then
            if Sculpt.is_dirty() then notice("warn", "编辑的角色已切换，之前未保存的捏脸修改已丢弃") end
            Sculpt.forget_edits()
            C.sculpt_preset_manual = false
        end
        C.sel_actor = actor
        local s = selections[actor]
        if s then s.sculpt_pending, s.groups_dirty, s.groups_ref = s.sculpt ~= nil, true, nil end
    end
    local manual = C.picked_sculpt(C.actor_choice(actor, C.parts))
    -- another preset takes over: saved edits belong to the previous one, so the values start over
    local b = C.binding
    local bound = b and b.data and b.data.sculpt and Presets.find_sculpt(b.data.sculpt, b.folder) or nil
    -- a preset loaded by hand stays while the part presets belong to does; accessories may change
    local main = Presets.primary_part(C.parts)
    local main_sig = main and main.id .. "|" .. tostring(main.fingerprint) or ""
    if parts_changed and main_sig ~= C.sculpt_main_sig then C.sculpt_preset_manual = false end
    C.sculpt_parts_sig, C.sculpt_main_sig = ids_sig, main_sig
    local coming = selected_preset(selections[actor]) or manual or bound
    if C.sculpt_preset_manual then coming = C.sculpt_preset end
    if cfg.sculpt_autosave and #C.parts > 0 then
        local key = sculpt_key(coming)
        if C.sculpt_key and C.sculpt_key ~= key then
            C.flush_sculpt()
            if not Sculpt.is_dirty() then Sculpt.forget_edits() end
        end
        C.sculpt_key = key
    end
    Sculpt.rebuild(C.instances or C.parts, owned, function(part_id) return sculpt_presets_of(part_id, manual) end)
    if SKS.adapter.attach_display_names then SKS.adapter.attach_display_names(C.parts, Sculpt.K.keys) end
    link_base_keys()
    C.update_touch_map()
    -- the preset shown as "current": the one loaded by hand (until the main part changes), else
    -- the one another plugin picked, else the binding's
    C.sculpt_preset = coming
    apply_selection(parts_changed)
    local sc = state.sculpt
    local ids = {}
    for _, p in ipairs(C.parts) do ids[#ids + 1] = p.id end
    local expr = 0
    for _, k in ipairs(Sculpt.K.keys) do if k.owner == "expression" then expr = expr + 1 end end
    sc.scan = { time = os.time(), parts = ids, keys = #Sculpt.K.keys, expression_keys = expr }
    build_sculpt_state()
end

-- ---------------------------------------------------------------- profile
local function apply_profile(id, keep_targets)
    local resolved, code, msg = Profile.resolve(id)
    if not resolved then return false, code, msg end
    local prog, code2, msg2 = Profile.compile(resolved, {})
    if not prog then return false, code2, msg2 end
    if not keep_targets then queue_zero_all() end
    C.resolved, C.original_resolved, C.prog, C.edits = U.copy(resolved), U.copy(resolved), prog, {}
    local names = {}
    for i, c in ipairs(prog.channels) do names[i] = c.name end
    C.index = Names.build_index(names, resolved.aliases, resolved.channels)
    C.forced = {}
    C.cov_key = nil
    if legacy_gains then
        local by_norm = {}
        for k, v in pairs(legacy_gains) do by_norm[U.norm(k)] = v end
        for _, c in ipairs(prog.channels) do
            local g = by_norm[U.norm(c.name)]
            if g and g ~= 1 then cfg.expression.channel_gains[c.name] = g end
        end
        legacy_gains = nil
        save_soon()
    end
    recompute_gains()
    -- per-part channel gains depend on the profile they were tuned for
    if C.binding then apply_tuning(true) end
    build_expression_state(); build_mapping_state()
    if not keep_targets then request_rescan(1) end
    log("profile: %s (%s, %d channels)", prog.name, prog.source, prog.n)
    return true
end

local function recompile(edits)
    local prog, code, msg = Profile.compile(C.resolved, edits)
    if not prog then return false, code, msg end
    C.prog, C.edits = prog, edits
    -- 节点由自动信号改为手动时，旧 V 值不能继续驱动网格；变更只在下一次 tick 写入。
    for _, rig in ipairs(C.rigs) do rig.V, rig.W = {}, {} end
    refresh_rig_params()   -- an edited node may read other raw channels
    link_base_keys()
    recompute_gains()
    build_expression_state(); build_mapping_state()
    return true
end

-- ---------------------------------------------------------------- scan
function C.outfit_key(parts)
    local fps = {}
    for _, p in ipairs(parts) do fps[#fps + 1] = p.id .. ":" .. p.fingerprint end
    table.sort(fps)
    return table.concat(fps, "|")
end

local function update_coverage(parts)
    C.outfit = C.outfit_key(parts)
    local key = C.outfit .. "#" .. (C.prog and C.prog.id or "")
    if key == C.cov_key then return end
    C.cov_key = key
    local all, ark = {}, {}
    local arkit_hit = 0
    for _, p in ipairs(parts) do
        for _, cn in ipairs(p.names) do
            all[#all + 1] = cn
            local a = Names.arkit_of(cn)
            if a and not ark[a] then ark[a] = true; arkit_hit = arkit_hit + 1 end
        end
    end
    local present = C.mesh_name_of or {}
    local extra = 0
    if C.prog then
        for s, c in ipairs(C.prog.channels) do
            if present[s] and not Names.ARKIT_BY_NORM[U.norm(c.name)] then extra = extra + 1 end
        end
    end
    local best, best_n = C.prog and C.prog.id, -1
    local hits = {}
    for _, e in ipairs(Profile.list) do
        local n = Profile.match_count(e.id, all, Names)
        hits[e.id] = n
        if n > best_n or (n == best_n and C.prog and e.id == C.prog.id) then best, best_n = e.id, n end
    end
    C.cov_hits = hits
    state.expression.coverage = { arkit_hit = arkit_hit, arkit_total = #Names.ARKIT52, extra = extra,
                                  recommended = (#parts > 0) and best or nil, recommended_hits = best_n }
end

-- Automatic match for an outfit without a binding profile: only when the global profile drives
-- none of the worn channels, so it never overrides a profile that works. Below 2 channels a
-- match is too likely a coincidence of generic names ("blink"); ties go to ARKit.
local AUTO_MIN_HITS = 2
local function auto_profile()
    local hits = C.cov_hits
    if not hits or C.outfit == "" then return nil end
    if (hits[cfg.profile] or 0) > 0 and Profile.registry[cfg.profile] then return nil end
    local best, best_n = nil, AUTO_MIN_HITS - 1
    for _, e in ipairs(Profile.list) do
        local n = hits[e.id] or 0
        if n > best_n or (n == best_n and e.id == "arkit") then best, best_n = e.id, n end
    end
    return best
end

-- a profile picked by hand; `outfit` keeps automatic matching off while those parts stay worn
local function mark_manual(id)
    -- NPC 的试用配置随编辑对象走，只有写入绑定后才成为该 NPC 的默认配置。
    local actor = edited_actor()
    local choice = C.actor_choice(actor, C.parts, true)
    if choice then
        choice.profile, choice.profile_hit = id, C.binding and C.binding.hit or nil
        choice.profile_outfit = C.outfit
        C.profile_manual, C.profile_override = nil, true
        if actor == "hunter" then cfg.profile = id; save_soon() end
        ActorInstances.refresh_soon()
        return
    end
    actor = SKS.adapter.primary_scene_face and Scene.override and actor or nil
    C.profile_manual = { id = id, hit = C.binding and C.binding.hit or nil, outfit = C.outfit, actor = actor }
    if actor then C.profile_override = true else cfg.profile = id; save_soon() end
end

-- hash -> name for engines that only keep channel-name hashes: every name SKS knows (ARKit, the
-- alias tables, every profile's channels and "any" lists, sculpt preset and condition clip keys)
-- plus the user / mod name tables. Rebuilt when one of those lists was reloaded.
local function known_names()
    local key = tostring(Profile.list) .. tostring(Presets.names_rev) .. tostring(Names.alias_sets) .. tostring(CondExpr.list) .. tostring(Labels.names)
    if C.known and C.known_key == key then return C.known end
    local list = {}
    local function add(n) if type(n) == "string" and n ~= "" and n:sub(1, 1) ~= "#" then list[#list + 1] = n end end
    local function add_keys(t) for k in pairs(type(t) == "table" and t or {}) do add(k) end end
    for _, n in ipairs(Names.ARKIT52) do add(n) end
    for _, n in ipairs(Names.alias_names) do add(n) end
    for _, e in ipairs(Profile.list) do
        for _, ch in ipairs(e.data and e.data.channels or {}) do
            if type(ch) == "table" then
                add(ch.name)
                for _, a in ipairs(type(ch.any) == "table" and ch.any or {}) do add(a) end
            end
        end
    end
    for _, e in ipairs(Presets.sculpt_list) do
        add_keys(e.values)
        for _, o in pairs(e.overrides or {}) do add_keys(o) end
    end
    for _, e in ipairs(CondExpr.list) do
        for _, c in pairs(e.data and e.data.clips or {}) do add_keys(c.values) end
    end
    for _, n in ipairs(NameHash.table_names()) do add(n) end
    for _, n in ipairs(Labels.names) do add(n) end
    C.known, C.known_key = NameHash.table(list), key
    return C.known
end

local function scan_full()
    local scan_start = timer()
    if not C.prog then return end
    local scan_copies = C.preview_open or C.menu or C.cs_scene_search
    -- NPC 的脸可以只有一个映射通道。猎人的全场景扫描仍要求三项匹配。
    local min_hits = Scene.override and SKS.adapter.primary_scene_face and 1 or 3
    local res = Scene.scan({ index = C.index, scene_search = scan_copies or eff("scene_search_always"), min_hits = min_hits,
                             known = (not Writer.M_CNAME or SKS.adapter.hash_names) and known_names() or nil })
    if cfg.enabled and SKS.adapter.prepare_parts then SKS.adapter.prepare_parts(res.instances or res.parts) end
    -- 扫描分段：查找部件 / 记录部件路径 / 场景其余部分；状态重建在函数末尾记录
    local rebuild_start = timer()
    Perf.record("scan_parts", res.parts_s or 0)
    Perf.record("scan_layout", res.layout_s or 0)
    Perf.record("scan_other", max(0, res.ms / 1000 - (res.parts_s or 0) - (res.layout_s or 0)))
    -- the same mesh found again keeps its warm-up count and last written values, so periodic
    -- rescans neither pause writing nor rewrite every channel. A mesh that was dropped keeps only
    -- its warm-up: every channel is written again.
    local old, warm = {}, C.warm or {}
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do if t.addr then old[t.addr] = t end end
    end
    for _, r in ipairs(res.rigs) do
        for _, t in ipairs(r.targets) do
            local o = t.addr and (old[t.addr] or warm[t.addr])
            if o and (old[t.addr] or not SKS.adapter.segment_settle or not C.cs_scene_search or
                (o.name == t.name and o.layout == t.layout and o.channels == t.channels
                    and o.sig == r.psig and Guard.mesh_ready(t.mesh))) then
                t.stable, t.ready = o.stable, o.ready
                if o.count == t.count and o.layout == t.layout then t.last = o.last end
            end
        end
    end
    old, C.warm = nil, nil
    local worn = res.parts
    -- 大集会所的 NPC 也可能穿带形态键的猎人装备。只有预览或过场缺少玩家部件时才从场景取套装。
    if SKS.adapter.id == "mhwilds" and (#res.primary_parts > 0 or not scan_copies) then worn = res.primary_parts end
    local reuse = {}
    for _, r in ipairs(C.rigs) do
        local ok, addr = pcall(r.face.get_address, r.face)
        if ok and addr then reuse[addr] = r end
    end
    C.rigs, C.parts, C.sig, C.mesh_name_of = res.rigs, worn, res.sig, res.mesh_name_of
    -- 场景里不重要的 NPC（adapter.minor_root）：游戏降低了它们的动画频率，读到的表情一顿一顿
    local minor = SKS.adapter.minor_root
    for _, r in ipairs(C.rigs) do
        local ok, is = false, false
        if minor and not r.primary and r.parent then ok, is = pcall(minor, r.parent) end
        r.minor = ok and is == true or nil
    end
    C.instances = res.instances or res.parts
    refresh_rig_params(reuse)
    -- menus spawn their preview hunters late: look again every 3 s there
    C.next_periodic = C.frame + (C.menu and MENU_SCAN_FRAMES or max(1, eff("periodic_scan_sec")) * 60)
    prof.scan = prof.scan + res.ms / 1000
    local sc = state.scene
    sc.last_scan = { time = os.time(), ms = res.ms, faces = res.faces, cached_skip = res.skipped, preview = C.preview_open }
    local rigs = {}
    for i, r in ipairs(res.rigs) do
        local ts = {}
        for j, t in ipairs(r.targets) do
            ts[j] = { name = t.name, display = part_display(t.name), channels = t.distinct, writes = t.count }
        end
        rigs[i] = { label = r.label, primary = r.primary, targets = ts, reads = r.n_reads }
    end
    sc.rigs = rigs
    build_procedural_state()
    resolve_bindings(worn)
    local parts = {}
    for i, p in ipairs(worn) do
        local r = C.part_bindings[p.id]
        parts[i] = { id = p.id, display = part_display(p.id), slot = nil, channels = p.n, fingerprint = p.fingerprint, binding = r and r.hit or nil,
                     weights = p.weights }
    end
    sc.parts = parts
    update_coverage(worn)
    -- a parent preset picks the expression profile while its part is worn
    local b = C.binding
    local choice = C.actor_choice(edited_actor(), worn)
    if choice and b and choice.profile_hit ~= b.hit then choice.profile = nil end
    local manual = C.picked_profile(choice, b, C.outfit)
    local want = not manual and b and b.data and b.data.profile
    local man = C.profile_manual
    -- other parts / preset. A scan that finds no binding (loading, menus, an equipment rebuild in
    -- progress) keeps the user's choice: only a different binding replaces it.
    if man and ((man.actor and man.actor ~= edited_actor()) or (b and man.hit ~= b.hit)) then
        C.profile_manual, man = nil, nil
    end
    if man and want and Profile.registry[man.id] then want = nil end                     -- the user's choice stands
    if want and not Profile.registry[want] then
        if C.missing_profile ~= want then
            C.missing_profile = want
            notice("warn", I18n.f("绑定 %s 指定的表情配置 %s 不存在", tostring(b.hit), want))
        end
        want = nil
    end
    state.expression.binding_source = want and b.hit or nil
    -- without one, an outfit the global profile cannot drive gets the best matching profile, unless
    -- the user picked a profile for these parts. A scan without parts (loading, menus) keeps it.
    local auto
    if not manual and not want and not (man and man.outfit == C.outfit) then
        auto = auto_profile()
        if not auto and C.outfit == "" and C.auto_profile == C.prog.id then auto = C.auto_profile end
    end
    local pick = manual or want or auto or (man and man.actor and Profile.registry[man.id] and man.id)
    -- 未保存的映射修改优先：换装或绑定不切换配置，提示一次，保存或恢复后下次扫描再切换。
    local switch = (pick and pick ~= C.prog.id) or
        (not pick and C.profile_override and C.prog.id ~= cfg.profile and Profile.registry[cfg.profile])
    if switch and state.mapping.dirty then
        if want and not C.unsaved_switch_noticed then
            C.unsaved_switch_noticed = true
            notice("warn", "映射修改未保存，暂不切换到绑定的表情配置：先保存或恢复配置")
        end
        pick, auto = nil, nil
    elseif not state.mapping.dirty then
        C.unsaved_switch_noticed = nil
    end
    C.auto_profile = auto
    state.expression.auto_source = auto ~= nil or nil
    -- C.profile_override: the profile in effect came from a binding or the automatic match, not cfg.profile
    if pick and pick ~= C.prog.id then
        if apply_profile(pick, false) then
            C.profile_override = true
            if want then log("profile %s from %s", want, b.hit)
            elseif auto then log("profile %s matched automatically", auto) end
            return
        end
    elseif not pick and not state.mapping.dirty and C.profile_override and C.prog.id ~= cfg.profile and Profile.registry[cfg.profile] then
        C.profile_override = false
        if apply_profile(cfg.profile, false) then return end
    end
    if pick then C.profile_override = true end
    apply_tuning(false)
    C.select_conditions()
    C.select_drivers()
    rebuild_sculpt()
    build_presets_state()
    bump("scene")
    build_expression_state()
    local tn = {}
    for _, r in ipairs(rigs) do
        local t = {}
        for _, x in ipairs(r.targets) do t[#t + 1] = x.name .. ":" .. x.channels end
        tn[#tn + 1] = (r.primary and "*" or "") .. r.label .. "[" .. table.concat(t, ",") .. "]"
    end
    state.debug.status = string.format("faces=%d (cached-skip %d)%s%s driven=%s  chars=%s  scan %.2f ms", res.faces, res.skipped,
        C.preview_open and " [preview]" or "", C.menu and " [menu]" or "", #tn > 0 and table.concat(tn, "  ") or "none",
        (res.parents and #res.parents > 0) and table.concat(res.parents, " ") or "none", res.ms)
    -- the primary character's parts whenever they change, so a part that later vanishes can be
    -- told apart from one that was never there
    if res.sig ~= C.parts_logged then
        C.parts_logged = res.sig
        Trail.event("primary parts: %s", res.sig ~= "" and (res.sig:gsub("|", " ")) or "none")
    end
    Trail.event("scan: %s", state.debug.status)
    C.fire("scan")
    Perf.record("scan_rebuild", timer() - rebuild_start)
    Perf.record("scan", timer() - scan_start)
end

local function root_address(root)
    local ok, addr = pcall(function() return root:get_address() end)
    return ok and addr or nil
end

local function do_scan()
    local A = SKS.adapter
    if not C.prog then return end
    -- inspect_gameplay_only: menus, previews and cutscene searches find faces outside the primary
    -- root, so there the root's signature cannot tell that nothing changed
    local copies = A.inspect_gameplay_only and (C.menu or C.preview_open or C.cs_scene_search)
    -- without a rig a scan is still worth running (a mesh may have loaded since), unless the signature
    -- names each mesh and its channel count (`signature_has_channels`)
    local known = #C.rigs > 0 or A.signature_has_channels and #(C.instances or {}) > 0
    if A.inspect_before_scan and not copies and not C.scan_force and known then
        local root = Scene.primary_root()
        local addr = root_address(root)
        local same = addr ~= nil and addr == C.scan_root_addr and Scene.children_signature(root) == C.sig
        if same and cfg.enabled and A.prepare_parts then A.prepare_parts(C.instances) end
        if same then
            C.next_periodic_at = clock() + (C.menu and 3 or max(1, eff("periodic_scan_sec")))
            return
        end
    end
    local released = C.scan_force
    C.scan_force = false
    Presets.begin_batch()
    local ok, err = pcall(scan_full)
    Presets.end_batch()
    if not ok then C.scan_force = true; error(err) end
    -- what made this scan run (an edited binding, a setting, a rebuild) may concern the other
    -- characters too: their next scan runs in full. After a release they were released as well and
    -- have just scanned again (this frame or the last two): a second scan would find the same.
    if not (released and ActorInstances.scanned_frame and C.frame - ActorInstances.scanned_frame <= 2) then
        ActorInstances.refresh_soon()
    end
    local root = Scene.primary_root()
    C.scan_root_addr = root_address(root)
    C.next_periodic_at = clock() + (C.menu and 3 or max(1, eff("periodic_scan_sec")))
end

-- ---------------------------------------------------------------- per frame
local function prof_flush()
    local n = prof.frames
    if n < prof.window then return end
    local a = state.debug.perf
    a.read, a.compute, a.write, a.scan = prof.read / n * 1000, prof.compute / n * 1000, prof.write / n * 1000, prof.scan / n * 1000
    a.stages = a.read + a.compute + a.write + a.scan
    a.total = Perf.metrics.tick and Perf.metrics.tick.avg or 0
    a.writes, a.skipped = prof.writes / n, prof.skipped / n
    prof.read, prof.compute, prof.write, prof.scan, prof.writes, prof.skipped, prof.frames = 0, 0, 0, 0, 0, 0, 0
end

-- rest values (sculpt) of the expression channels of a target, refreshed when sculpt changes
local function refresh_base(t)
    local base, any = t.base or {}, false
    for k = 1, t.count do
        local key = t.base_keys[k]
        local b = key and Sculpt.base_value(key, t.name, C.preview) or 0
        base[k] = b
        if b > 0 then any = true end
    end
    t.base = any and base or nil
    t.base_ver = Sculpt.version
end

-- after a sculpt rebuild: which sculpt key each expression channel belongs to
function link_base_keys()
    local names_of = {}
    for _, p in ipairs(C.instances or C.parts) do names_of[p.mesh] = p.names end
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do
            local names = names_of[t.mesh]
            local keys = {}
            if names then
                for k = 1, t.count do
                    local cn = names[t.idxs[k] + 1]
                    keys[k] = cn and Sculpt.K.by_name[Sculpt.key_of(cn)] or false
                end
            end
            t.base_keys, t.base_ver = keys, nil
            t.blink = (cfg.blink_correction or cfg.contact_correction) and
                Blink.bind(t, C.prog, nil, nil, cfg.contact_correction, cfg.blink_correction) or nil
        end
    end
end

-- 场景 NPC 的自动表情（游戏中）：各自错开的自动眨眼（时长取自动表情的眨眼设置）。
-- keep_mouth：NPC_NEAR 米内，读到的嘴部信号保留，只换掉眉眼（adapter.upper_face）；否则全部为 0。
-- 信号值 v 写成 P = (v - b) / a，与读到的原始值同一刻度。
local AUTO_BLINK_MIN, AUTO_BLINK_MAX = 3.0, 7.0
local NPC_NEAR = 5
-- the next blink gap from the rig's own LCG (b.seed)
local function auto_gap(b)
    b.seed = (b.seed * 1103515245 + 12345) % 2147483648
    return AUTO_BLINK_MIN + b.seed / 2147483648 * (AUTO_BLINK_MAX - AUTO_BLINK_MIN)
end
local function auto_signals(rig, P, keep_mouth)
    local upper = SKS.adapter.upper_face
    if keep_mouth and upper then
        for k in pairs(P) do if upper(k) then P[k] = nil end end
    else
        for k in pairs(P) do P[k] = nil end
    end
    if rig.angles then
        for _, side in ipairs({ "L", "R" }) do
            local a = rig.angles[side]
            if a then a[1], a[2] = 0, 0 end
        end
    end
    local now = clock()
    local b = rig.auto_blink
    if not b then
        -- 每个角色自己的随机数，眨眼时间互不相同
        local ok, addr = pcall(rig.face.get_address, rig.face)
        b = { seed = ((ok and tonumber(addr) or 0) + math.floor(now * 1000)) % 2147483648 }
        rig.auto_blink = b
    end
    if not b.at then b.at = now + auto_gap(b) end
    local bc = Proc.config().blink
    local speed = Proc.config().speed or 1
    local close, hold, open = bc.close / speed, bc.hold / speed, bc.open / speed
    local t, v = now - b.at, 0
    if t >= close + hold + open then
        b.at = now + auto_gap(b)
    elseif t >= 0 then
        if t < close then v = t / close elseif t < close + hold then v = 1 else v = 1 - (t - close - hold) / open end
    end
    if v <= 0 then return end
    for _, name in ipairs({ "blink.L", "blink.R" }) do
        local sig = Profile.signals.by_name[name]
        if sig and sig.key ~= nil and sig.a ~= 0 then P[sig.key] = (v - sig.b) / sig.a end
    end
end

-- index: the rig's place in `C.rigs`; rigs update on staggered frames when the interval is above 1.
local function drive(rig, primary, index)
    local prog = C.prog
    local t0 = timer()
    local P = primary and C.P or C.Pbuf
    local expr_on = cfg.expression_enabled ~= false
    -- 关闭表情时不读取面部、不计算 Profile：输出全为零，`rig.W` 保留关闭前的值供重新开启时平滑。
    -- 间隔大于 1 时仅在轮到的帧读取和计算，其余帧沿用 `rig.W`；`rig.W` 被清空或播放跳转后立即更新。
    local interval = math.floor(tonumber(cfg.expression_interval) or 1)
    local update = expr_on and (interval <= 1 or (C.frame + index) % interval == 0
        or (prog.n > 0 and rig.W[1] == nil) or (rig.primary and rig.playback_epoch ~= Playback.epoch))
    -- 场景 NPC：游戏中远处或画面外暂停，NPC_NEAR 米外只有自动眨眼，NPC_NEAR 米内读嘴部。
    -- 性能模式下任何时候（含过场、不论开关）都只用自动眨眼；关闭表情时 update 已为 false
    local perf = cfg.performance_mode == true
    local gameplay = C.last_gate == "stable"
    local minor = rig.minor and (perf or (cfg.npc_auto_expression ~= false and gameplay))
    local near = false
    if minor and gameplay then
        if rig.W[1] ~= nil and ActorView.paused(rig, clock(), SKS.adapter.primary_root) then
            update = false
        else
            local d = ActorView.distance_of(rig)
            near = not perf and d ~= nil and d <= NPC_NEAR
        end
    end
    if update and minor then
        if near then X.read(rig, P, C.inv_full, false, cfg.eyes, false) end
        auto_signals(rig, P, near)
    elseif update then
        X.read(rig, P, C.inv_full, primary and C.want_signals and state.runtime.ui_open, cfg.eyes, rig.use_eyes)
        if primary then Mocap.drive_signals(rig, P, cfg.eyes.full_deg.yaw, cfg.eyes.full_deg.pitch) end
    end
    -- 播放、循环和跳转改变 `Playback.epoch`，主角色不得沿用此前的平滑缓存。
    if rig.primary and rig.playback_epoch ~= Playback.epoch then
        rig.W, rig.V, rig.playback_epoch = {}, {}, Playback.epoch
    end
    -- panel gaze drag: both eyes look at the held angle instead of following the game
    Proc.apply_gaze(rig)
    local gh = C.gaze_hold
    if gh then
        if C.frame > gh.until_frame then
            C.gaze_hold = nil
        elseif rig.use_eyes then
            local a = rig.angles
            a.L[1], a.L[2], a.R[1], a.R[2] = gh.yaw, gh.pitch, gh.yaw, gh.pitch
        end
    end
    local t1 = timer()
    if update then
        Playback.apply(rig, P, C.inv_full, cfg.eyes)
        local s = cfg.expression.smoothing
        local alpha = (s > 0) and (1 - min(s, 1) * 0.9) or 1
        -- 每次更新补上间隔内的平滑步数，平滑时长不随间隔变化
        if interval > 1 and alpha < 1 then alpha = 1 - (1 - alpha) ^ interval end
        X.compute(prog, rig, P, C.gains, C.forced, cfg.clamp, alpha, cfg.eyes.full_deg.yaw, cfg.eyes.full_deg.pitch, C.scales)
    end
    -- conditional clips and other plugins change a copy of the expression weights: rig.W is also
    -- the smoothing state of the next frame and must stay the pure expression
    local out, ext_skip = rig.W, nil
    local cond_on = rig.primary and C.cond_live and CondExpr.any()
    local touch_on = Touch.any()
    local scoped = rig.primary and ActorInstances.expression_leases[Actors.selected]
    if not expr_on or cond_on or touch_on or Ext.any() or scoped then
        out = rig.O or {}
        rig.O = out
        local Wt = rig.W
        for s = 1, prog.n do out[s] = expr_on and Wt[s] or 0 end
        if cond_on then CondExpr.apply(prog, C.resolve_slot, out) end
        if touch_on then Touch.apply(prog, C.resolve_slot, out) end
        if Ext.any() then ext_skip = Ext.apply(prog, C.resolve_slot, out) end
        if scoped then
            local skip = {}
            for slot in pairs(ext_skip or {}) do skip[slot] = true end
            ext_skip = ActorInstances.overlay(Actors.selected, prog, out, skip)
        end
    end
    local t2 = timer()
    local eps = eff("write_epsilon")
    local bad
    for _, t in ipairs(rig.targets) do
        if t.stable >= Guard.STABLE_FRAMES then
            if Guard.mesh_still_ready(t.mesh) then
                if t.base_keys and t.base_ver ~= Sculpt.version then refresh_base(t) end
                local vals = t.blink and Blink.adjust(t, out, ext_skip, C.gains, C.preview) or out
                local w, sk = Writer.write_target(t, vals, false, eps, t.base, Sculpt.mix, ext_skip)
                prof.writes, prof.skipped = prof.writes + w, prof.skipped + sk
            else
                bad = "mesh no longer ready: " .. t.name
                break
            end
        elseif Guard.mesh_ready(t.mesh) then
            t.stable = t.stable + 1
            if t.stable == Guard.STABLE_FRAMES then Trail.event("start writing %s on %s", t.name, rig.label) end
        else
            if t.stable > 0 then Trail.event("warm-up reset %s on %s", t.name, rig.label) end
            t.stable = 0
        end
    end
    local t3 = timer()
    prof.read, prof.compute, prof.write = prof.read + (t1 - t0), prof.compute + (t2 - t1), prof.write + (t3 - t2)
    return bad
end

local function update_live()
    local prog = C.prog
    local rig = C.rigs[1]
    local lw = live.weight
    if rig then
        local W = rig.W
        for s = 1, prog.n do lw[s] = W[s] or 0 end
        local a, la = rig.angles, live.eye_angle
        la.L.yaw, la.L.pitch, la.R.yaw, la.R.pitch = a.L[1], a.L[2], a.R[1], a.R[2]
    else
        for s = 1, prog.n do lw[s] = 0 end
    end
    for s = prog.n + 1, #lw do lw[s] = nil end
    if state.runtime.ui_open then
        local ra = live.region_activity
        for i, r in ipairs(state.expression.regions) do
            local m = 0
            for _, s in ipairs(r.channel_slots) do local w = lw[s]; if w > m then m = w end end
            ra[i] = m
        end
        if C.want_signals then
            local sig = live.signal
            for i, sd in ipairs(Profile.signals.list) do
                sig[i] = Profile.signal_value(sd, C.P)
            end
        end
    end
end

-- ---------------------------------------------------------------- experimental cutscene mode
-- While a cutscene plays (IsBusy, not IsBusyLoad) and cfg.cutscene_drive is on, the hunter is
-- driven like in gameplay. Segment boundaries come from the adapter events (MH Wilds hooks):
--   onPlayStartTimeline(i)            a segment starts: drop everything, settle, search the whole
--                                     scene (the visible hunter is often the cutscene copy Pl000_00)
--   requestSkip / requestStop / unload  drop everything at once (pre-hook, before the game tears
--                                     the actors down) and stay off until the next segment starts
-- The timeline length is not used: one timeline can span several segments and some CGs have none.
local CS = { active = false, released = false, released_at = nil, seg_t0 = nil, seg = nil, scanned = false, status = "" }
-- after a skip / stop the next segment does not always report onPlayStartTimeline (multi-part
-- CGs keep IsBusy true straight through): re-arm once the cutscene is still playing this long
-- after the last release hook
local CS_REARM_FRAMES = 90

local function zero_ready_targets(why)
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do
            if t.stable >= Guard.STABLE_FRAMES and Guard.mesh_ready(t.mesh) then
                Writer.zero_target(t)
                Trail.event("zeroed %s on %s (%s)", t.name, r.label, tostring(why))
            end
        end
    end
end

-- a non-primary rig (preview / save select / cutscene character) whose parent's children changed:
-- its parts are being rebuilt or torn down
-- the index of the first rig whose parent's children changed, or nil
local function parents_changed()
    for i, r in ipairs(C.rigs) do
        if not r.primary and r.parent then
            local ok, sig = pcall(Scene.runtime_signature, r.parent)
            if not ok or sig ~= r.psig then return i end
        end
    end
    return nil
end

local function cs_end()
    if not CS.active then return end
    CS.active, CS.seg_t0, CS.scanned = false, nil, false
    CS.skipping, CS.finished, CS.retry = nil, nil, nil
    ActorInstances.forget_segment()
    C.cs_scene_search = false
end

-- segment bookkeeping for the cutscene mode: when to rescan for the cutscene copy
local function cutscene_gate(f)
    if not CS.active then
        CS.active = true
        C.cs_scene_search = true
        -- no segment hook seen recently: treat the start of playback as the segment start
        if not CS.seg_t0 or f - CS.seg_t0 > 600 then
            CS.seg_t0, CS.released, CS.scanned = f, false, false
            drop_rigs("cutscene started", nil)
            C.scan_at = {}
        end
    end
    if CS.released then
        if not CS.released_at or (not CS.finished and f - CS.released_at < CS_REARM_FRAMES) then return false end
        Trail.event("cutscene still playing %d frames after release: re-arm (%s)", f - CS.released_at,
            CS.finished or "timeout")
        CS.seg, CS.seg_t0, CS.released, CS.scanned = "?", f, false, false
        drop_rigs("cutscene re-arm", nil)
        C.scan_at = {}
    end
    CS.skipping, CS.finished = nil, nil
    if f - CS.seg_t0 < (SKS.adapter.segment_settle or Guard.SETTLE_FRAMES) then
        CS.status = "segment settling"
        return false
    end
    if not CS.scanned then
        CS.scanned = true
        -- 加载帧可能已把下一次角色搜索推到 math.huge。片段就绪时重新启动过场轮询。
        local search = SKS.adapter.actor_search
        if search and search.periodic and search.periodic() then
            C.actors_at = f
            ActorInstances.refresh_soon()
            CS.retry = 0
        end
        C.scan_at = { f }
    end
    CS.status = string.format("driving segment %s", tostring(CS.seg or "?"))
    return true
end

-- a mocap channel reaches the hunter: its expression slot drives a mesh key on the primary rig,
-- or a sculpt key carries its name (External.for_key matches those by normalised name)
local function mocap_reaches(name, slot)
    local r = C.rigs[1]
    if slot and r then
        for _, t in ipairs(r.targets) do
            for k = 1, t.count do if t.slots[k] == slot then return true end end
        end
    end
    local n = Ext.norm(name)
    for _, k in ipairs(Sculpt.K.keys) do
        if k.owner ~= "expression" and Ext.norm(k.name) == n then return true end
    end
    return false
end
C.mocap_ctx = { resolve = function(name) return C.resolve_slot(name) end, reaches = mocap_reaches,
                expr = live.weight }

-- Collects the characters again; the edited one's faces become the primary scan
local function refresh_actors()
    local previous = Scene.override
    local changed = Actors.refresh(armor_name, cfg.cutscene_drive)
    Scene.override = Actors.override()
    Drivers.current_actor, Drivers.default_actor = Actors.selected, Actors.player
    local a = state.actors
    a.list, a.selected, a.wanted, a.player_id, a.enabled = Actors.list, Actors.selected, Actors.wanted, Actors.player, true
    bump("actors")
    if changed then
        -- 猎人的主扫描由原有场景事件排期，角色列表刷新不能提前结束加载或过场等待。
        if not SKS.adapter.primary_scene_face or previous or Scene.override then request_rescan(1) end
        ActorInstances.refresh_soon()
    end
end

-- 当前规则配置和驱动器读到的条件 id；条件页打开时返回 nil（全部采样），页面上的实时值才完整。
local cond_wanted = {}
local function wanted_conditions()
    if C.want_conditions then return nil end
    for id in pairs(cond_wanted) do cond_wanted[id] = nil end
    local cur = CondExpr.current
    for _, st in ipairs(cur and cur.data.states or {}) do
        for _, rule in ipairs(st.rules or {}) do
            for _, c in ipairs(rule.conditions or {}) do cond_wanted[c.type] = true end
        end
    end
    Drivers.cond_ids(cond_wanted)
    return cond_wanted
end

-- ActorInstances 的选项：同一张表逐帧更新标量。调参和名字表以函数传入，只在其他角色扫描时求值，
-- 不再每帧复制眼部设置。
-- 引擎能直接给出通道名时（荒野）不建名字哈希表：首次建表要把所有已知名字哈希一遍
local actor_opts = { tuning = function() return fallback_tuning() end,
    tuning_rev = function() return C.tuning_rev or 0 end,
    known = function() return (not Writer.M_CNAME or SKS.adapter.hash_names) and known_names() or nil end }
local actor_now = 0
local function player_root() return SKS.adapter.primary_root and SKS.adapter.primary_root() end
-- 玩家自己的角色（编辑 NPC 时它在其他角色里）从不暂停
local function actor_paused(rig)
    if rig.actor ~= nil and rig.actor == Actors.player then return false end
    return ActorView.paused(rig, actor_now, player_root)
end

local function tick()
    local section = timer()
    -- 分段计时：调试页的细分耗时，各段互不重叠
    local function lap(name)
        local t = timer()
        Perf.record(name, t - section)
        section = t
    end
    Playback.tick(false)
    C.frame = C.frame + 1
    local f = C.frame
    for actor, entries in pairs(ActorInstances.expression_leases) do
        for name, e in pairs(entries) do
            if clock() > e.expires then entries[name] = nil end
        end
        if not next(entries) then ActorInstances.expression_leases[actor] = nil end
    end
    if Ext.expire() then Sculpt.mark_dynamic(); C.build_external_state() end
    local now = clock()
    local dt = min(now - (C.last_tick or now), 0.1)
    C.last_tick = now
    local ext_rev = Ext.rev
    local mc = C.mocap_ctx
    mc.prog, mc.gen = C.prog, state.scene.rev
    -- mocap first: a key it holds this tick is left alone by the drivers
    local held_changed = Mocap.tick(dt, mc)
    if Drivers.tick(dt, Sculpt.RANGE[2], SKS.adapter.channel_writable) then held_changed = true end
    if held_changed then
        Sculpt.mark_dynamic()
        if Ext.rev ~= ext_rev then C.build_external_state() end
    end
    Sculpt.frame = f
    lap("tick_lead")
    -- The gate pauses nothing: loading, rebuilds and cutscenes keep driving whatever rigs exist.
    -- Its kind only picks who is driven: "playing" searches the scene for the cutscene copy,
    -- "setup" (title / save select) drives the preview hunters.
    local stable, why, kind, stage = Guard.game_stable(f, cfg.cutscene_drive)
    if stage ~= nil then
        if C.stage ~= nil and C.stage ~= stage then
            drop_rigs(string.format("map changed (%d -> %d)", C.stage, stage), Guard.SETTLE_FRAMES)
            local search = SKS.adapter.actor_search
            if search and search.sequence then search.sequence() end
            -- 同地址的表情目标也须在新地图重新预热，然后才能绑定部件骨骼。
            C.warm = nil
            ActorInstances.forget_segment()
        end
        C.stage = stage
    end
    if SKS.adapter.strict_bounds and #(C.instances or {}) > 0
        and Scene.runtime_signature(Scene.primary_root()) ~= C.sig then
        drop_rigs("part signature changed", QUICK_RESCAN)
    end
    Trail.frame = f
    local gate_now = stable and "stable" or why
    if gate_now ~= C.last_gate then
        Trail.event("gate: %s -> %s", tostring(C.last_gate), gate_now)
        C.last_gate = gate_now
    end
    local prev_kind = C.prev_kind
    C.prev_kind = (not stable) and kind or nil
    local menu = (not stable) and kind == "setup"
    local cutscene = (not stable) and kind == "playing" and cfg.cutscene_drive
    local actors_ready = true
    if cutscene then
        -- a load finished: a new segment starts, whatever the hooks said before
        if prev_kind == "load" and CS.active then
            Trail.event("cutscene load -> playing: new segment")
            CS.seg, CS.seg_t0, CS.released, CS.scanned = "?", f, false, false
            drop_rigs("cutscene loaded", nil)
            C.scan_at = {}
        end
        local segment_ready = cutscene_gate(f)
        actors_ready = not SKS.adapter.primary_scene_face or segment_ready
        state.debug.status = "cutscene: " .. CS.status
    elseif CS.active then
        cs_end()
        drop_rigs("cutscene over", QUICK_RESCAN)
    end
    -- the recorder follows the driven face; in a cutscene between segments there is none yet
    -- (rigs are dropped at each segment start), so the take waits instead of ending
    lap("gate")
    local face = C.rigs[1] and C.rigs[1].face
    NativeSignals.tick(SKS.adapter, (face or not cutscene) and true or "hold", { face = face })
    lap("recorder")
    local finish_segment_scan = false
    if actors_ready and Actors.enabled() then
        local search = SKS.adapter.actor_search
        local due = f >= (C.actors_at or 0)
        if search then due = search.due(due) end
        if due then
            -- search.periodic: the adapter keeps the 60-frame search for now (Wilds cutscenes)
            C.actors_at = (search and not (search.periodic and search.periodic())) and math.huge or f + 60
            refresh_actors()
            if cutscene and CS.retry then
                ActorInstances.check_soon()
                if CS.retry < 2 and (#Actors.list <= 1 or ActorInstances.missing_copies(Actors.list)) then
                    CS.retry = CS.retry + 1
                    C.actors_at = f + CS.retry * 8
                else
                    CS.retry, finish_segment_scan = nil, true
                end
            end
        end
    end
    lap("actor_list")
    local o = actor_opts
    o.enabled, o.cutscene_drive, o.profile = cfg.enabled and actors_ready, cfg.cutscene_drive, cfg.profile
    o.expression_enabled, o.expression_interval = cfg.expression_enabled, eff("actor_expression_interval")
    o.sources = source_switches()
    o.inv_full, o.clamp, o.epsilon = C.inv_full, cfg.clamp, eff("write_epsilon")
    o.blink_correction = cfg.blink_correction
    o.contact_correction = cfg.contact_correction
    ActorView.distance, ActorView.offscreen = cfg.npc_distance, cfg.npc_offscreen_pause
    actor_now = clock()
    o.paused = (C.last_gate == "stable" and not C.menu and not C.preview_open) and actor_paused or nil
    ActorInstances.tick(f, o)
    if finish_segment_scan then ActorInstances.forget_segment() end
    lap("actors")
    -- menu mode (player not set up: title screen, save select, loading) drives whatever hunters
    -- the scene holds; entering or leaving it lets go of everything (the player is being built)
    if menu ~= C.menu then
        C.menu = menu
        Trail.event(menu and "menu mode on" or "menu mode off")
        drop_rigs(menu and "menu mode" or "player set up", nil)
        C.scan_at = {}
        request_rescan(Guard.SETTLE_FRAMES)
    end
    local ev = C.menu_event
    if ev then
        C.menu_event = nil
        if ev ~= C.last_menu_event then
            C.last_menu_event = ev
            Trail.event("hook %s (rigs %d)", ev, #C.rigs)
            drop_rigs("menu " .. ev, nil)
            C.scan_at = {}
            request_rescan(Guard.SETTLE_FRAMES, 60, 120, 240)
        end
    end
    if #C.pending_zero > 0 then
        for _, t in ipairs(C.pending_zero) do
            if t.stable >= Guard.STABLE_FRAMES and Guard.mesh_ready(t.mesh) then Writer.zero_target(t) end
        end
        C.pending_zero = {}
    end
    -- parts changed (load screen, equipment): stop touching the old meshes at once
    local now_sig = (f % 5 == 0 and #C.rigs > 0) and Scene.runtime_signature(Scene.primary_root()) or nil
    local changed_rig = (f % 30 == 15 and #C.rigs > 0) and parents_changed() or nil
    if now_sig and now_sig ~= C.sig then
        drop_rigs("hunter parts changed (" .. Scene.signature_diff(C.sig, now_sig) .. ")", QUICK_RESCAN)
    elseif changed_rig then
        if not retire_rig(changed_rig, C.rigs[changed_rig].label .. ": parts changed") then
            drop_rigs("preview hunter changed", QUICK_RESCAN)
        end
    elseif f % 30 == 0 and #C.rigs == 0 and #C.scan_at == 0 and Scene.runtime_signature(Scene.primary_root()) ~= C.sig then
        request_rescan(Guard.SETTLE_FRAMES)
    end
    -- 其他猎人重建装备：最后一次之后 SETTLE_FRAMES 帧重扫一次，连续不断时最多等 OTHER_SCAN_MAX_WAIT 帧
    if C.other_scan_at and (f >= C.other_scan_at or f - C.other_rebuilt_at >= OTHER_SCAN_MAX_WAIT) then
        C.other_scan_at, C.other_rebuilt_at = nil, nil
        request_rescan(1)
    end
    local due = false
    for i = #C.scan_at, 1, -1 do
        if f >= C.scan_at[i] then due = true; table.remove(C.scan_at, i) end
    end
    local periodic = SKS.adapter.inspect_before_scan and now >= (C.next_periodic_at or 0)
        or not SKS.adapter.inspect_before_scan and f >= C.next_periodic
    if not actors_ready and SKS.adapter.segment_settle then
        -- 跳过期间空列表的兜底扫描会提前取回即将卸载的对象。片段就绪时会重新排期。
        if #C.scan_at > 0 then C.scan_at = {} end
    elseif due or ((C.menu or eff("periodic_scan_sec") > 0) and periodic) then
        if C.scan_after_frame and f < C.scan_after_frame then
            C.scan_at = {C.scan_after_frame}
        elseif ActorInstances.scanned_frame == f then
            -- 其他角色这一帧刚扫描过：猎人的扫描挪到下一帧，两次扫描不叠在同一帧
            C.scan_at[#C.scan_at + 1] = f + 1
        else C.scan_after_frame = nil; do_scan() end
    end
    if C.probe_pending then
        C.probe_pending = false
        local probe = SKS.adapter.probe
        state.debug.probe = probe and probe("ShapeKeySystem\\hash_probe.txt") or { "no probe for this game" }
        bump("debug")
    end

    lap("scan_check")
    -- conditional expressions: master hunter in gameplay only
    C.cond_live = not C.menu and (CondExpr.current ~= nil or C.want_conditions or Drivers.wants_cond())
    local cond_start = timer()
    if C.cond_live then
        -- 没有被引用的条件时不调用游戏适配器
        -- 每秒采样 SKS.cond_hz 次（0 = 每帧），其余帧沿用上次的结果；中间有一帧没在采样时
        -- 血量基线重新建立
        if C.cond_live_frame ~= f - 1 then C.cond_gap = true end
        C.cond_live_frame = f
        local hz = SKS.cond_hz or COND_HZ
        if hz <= 0 or now >= (C.cond_next or 0) then
            local step = hz > 0 and 1 / hz or 0
            C.cond_next = (C.cond_next and now - C.cond_next < step) and C.cond_next + step or now + step
            local wanted = wanted_conditions()
            if wanted == nil or next(wanted) ~= nil then Cnd.sample(f, wanted, not C.cond_gap) else Cnd.clear() end
            C.cond_gap = false
        end
    end
    Perf.record("cond_sample", timer() - cond_start)
    if CondExpr.update(C.cond_live and CondExpr.current ~= nil) then Sculpt.mark_dynamic() end
    if Touch.update() then Sculpt.mark_dynamic() end
    if C.want_conditions then C.update_cond_live() end
    local lp = live.procedural
    lp.blink = Proc.tick(clock(), f)
    lp.mouth = Proc.out.jawOpen or 0
    lp.gaze[1], lp.gaze[2] = Proc.gaze[1], Proc.gaze[2]
    lap("conditions")
    if cfg.enabled and C.prog then
        -- the head turn after the next UpdateMotion may touch the master player only if this
        -- tick drove it (drop_rigs clears the mark)
        local r1 = C.rigs[1]
        C.driven_frame = (r1 and r1.primary) and f or nil
        C.held_frame = f
        -- 最终写回兜住 Motion 之后的骨骼更新；不重采样，信号仍使用固定前的动画姿势。
        if cfg.hold_face_bones then
            local ok, err = pcall(FaceHold.reapply)
            if not ok then
                FaceHold.release()
                FaceHold.status = I18n.f("禁用骨骼表情出错：%s", tostring(err))
                build_settings_state()
            end
        end
        -- while the face bones' neutral pose is captured fcParam reads 0: the meshes keep last
        -- frame's weights instead
        if not FaceHold.capturing() then
            local i = 1
            while C.rigs[i] do
                local rig = C.rigs[i]
                local ok, err = pcall(drive, rig, i == 1, i)
                if not ok or err then
                    if retire_rig(i, string.format("%s: %s", rig.label, tostring(err))) then
                        i = i - 1
                    else
                        drop_rigs(string.format("%s: %s", rig.label, tostring(err)), QUICK_RESCAN)
                        break
                    end
                end
                i = i + 1
            end
        end
        update_live()
    end
    lap("drive")
    -- sculpt layer: lazy static weights on the channels the profile does not drive
    if cfg.enabled and #Sculpt.K.targets > 0 then
        local t0 = timer()
        local ok, w, err = pcall(Sculpt.tick, C.edit_mode, C.preview, eff("write_epsilon"))
        if not ok or err then
            drop_rigs("sculpt: " .. tostring(ok and err or w), QUICK_RESCAN)
        else
            prof.writes = prof.writes + w
        end
        prof.write = prof.write + (timer() - t0)
    end
    lap("sculpt")
    if C.save_at and f >= C.save_at then save_now() end
end

local function update_hold()
    local want = cfg.enabled and cfg.hold_face_bones and C.held_frame and C.held_frame == C.frame
    if want then
        local faces, targets = {}, {}
        for _, rig in ipairs(C.rigs) do
            faces[#faces + 1] = rig.face
            if rig.primary then
                -- 切图后 mesh 可能先于部件骨架出现。预热完成的部件加入时，FaceHold 会重新采集中性姿势。
                local ready = {}
                for _, target in ipairs(rig.targets) do
                    if target.stable >= Guard.STABLE_FRAMES then ready[#ready + 1] = target end
                end
                if #ready > 0 then targets[rig.face:get_address()] = ready end
            end
        end
        local hold_start = timer()
        FaceHold.update(SKS.adapter, faces, targets)
        Perf.record("face_hold", timer() - hold_start)
    elseif FaceHold.active() then
        FaceHold.release()
    end
    if state.settings.hold_status ~= FaceHold.status then build_settings_state() end
end

-- 只读诊断固定姿势与最终渲染骨架，采样数由 FaceHold 限制。每次遍历全部面部骨并写日志，
-- 只在调试面板勾选审计日志时运行（cmds.hold_audit，不存入设置）。
function SKS.audit_face_hold(stage)
    if state.debug.hold_audit and cfg.enabled and cfg.hold_face_bones then FaceHold.audit(C.rigs, stage) end
end

-- 在动画求值前撤销上次骨骼固定，并重新应用采集静音；不在这里写形态键。
function SKS.prepare_motion()
    if not FaceHold.active() then return end
    local ok, err = pcall(function()
        if cfg.enabled and cfg.hold_face_bones then FaceHold.prepare() else FaceHold.release() end
    end)
    if not ok then
        FaceHold.release()
        FaceHold.status = I18n.f("禁用骨骼表情出错：%s", tostring(err))
    end
end

-- re.on_application_entry("UpdateMotion"): face bone hold on every driven rig, mocap head turn on
-- the master player
function SKS.update_motion()
    local ok, err = pcall(update_hold)
    if not ok then
        FaceHold.release()
        FaceHold.status = I18n.f("禁用骨骼表情出错：%s", tostring(err))
    end
    if not (C.driven_frame and C.driven_frame == C.frame and Mocap.wants_head()) then return end
    Mocap.update_motion(Scene.primary_root(), Writer.M_JBN)
end

-- 计时覆盖提前返回和延迟保存；游戏动画回调与面板绘制另行计量。
function SKS.tick()
    local started = timer()
    Scene.sig_time = 0
    tick()
    SKS.audit_face_hold("late")
    Perf.record("tick", timer() - started)
    Perf.record("sig_check", Scene.sig_time)
    prof.frames = prof.frames + 1
    prof_flush()
end

-- ---------------------------------------------------------------- commands
local cmds = {}

function cmds.native_signals(a)
    return NativeSignals.command(SKS.adapter, a)
end

local function num(v, lo, hi)
    v = tonumber(v)
    if not v or v ~= v then return nil end
    return U.clamp(v, lo, hi)
end

local function slot_of(name)
    return C.prog and type(name) == "string" and C.prog.slot_of[name] or nil
end

-- general
function cmds.set_enabled(a)
    if type(a.on) ~= "boolean" then return false, "E_BAD_ARGS", "on must be boolean" end
    cfg.enabled = a.on
    if not a.on then Playback.request("stop") end
    if not a.on then queue_zero_all(); zero_sculpt(); FaceHold.release() else Sculpt.mark_dirty(); request_rescan(1) end
    build_settings_state(); save_soon()
    return true
end

-- 绘制回调只提交播放命令，引擎操作由更新回调执行。
function cmds.playback(a)
    if a.action == "play" and not cfg.enabled then return false, "E_BAD_ARGS", "请先启用 ShapeKeySystem" end
    return Playback.request(a.action, a)
end

local SETTING_TYPES = {
    hotkey = "string", language = "string", ui_scale = { 0.5, 3 },
    scene_search_always = "boolean", periodic_scan_sec = { 0, 120 }, write_epsilon = { 0, 0.05 },
    clamp = "boolean", blink_correction = "boolean", contact_correction = "boolean", window = "table", advanced = "boolean",
    cutscene_drive = "boolean", sculpt_max = { 1, Sculpt.MAX_LIMIT }, face_style = "string",
    ui_backend = "string", translate_keys = "boolean",
    expression_enabled = "boolean", hold_face_bones = "boolean",
    expression_shape_enabled = "boolean", expression_bone_enabled = "boolean",
    expression_interval = { 1, 4 }, actor_expression_interval = { 1, 4 },
    sculpt_autosave = "boolean", npc_distance = { 0, 200 }, npc_offscreen_pause = "boolean", npc_auto_expression = "boolean", performance_mode = "boolean",
    font_scale = { 0.8, 1.6 }, block_input = "boolean",
    hotkey_combo = "boolean", hotkey_mod = "string",
}
local HOTKEY_MODS = { Ctrl = true, Shift = true, Alt = true }
local UI_BACKENDS = { auto = true, d2d = true, imgui = true }
function cmds.set_setting(a)
    local t = SETTING_TYPES[a.key]
    if not t then return false, "E_BAD_ARGS", "unknown setting: " .. tostring(a.key) end
    local v = a.value
    if type(t) == "table" then
        v = num(v, t[1], t[2]); if not v then return false, "E_BAD_ARGS", "number expected" end
    elseif type(v) ~= t then
        return false, "E_BAD_ARGS", t .. " expected"
    end
    if a.key == "hotkey_mod" and not HOTKEY_MODS[v] then return false, "E_BAD_ARGS", "hotkey_mod: Ctrl / Shift / Alt" end
    if a.key == "ui_backend" and not UI_BACKENDS[v] then return false, "E_BAD_ARGS", "ui_backend: auto / d2d / imgui" end
    if a.key == "language" and not I18n.set(v) then return false, "E_BAD_ARGS", "language: zh / en" end
    if a.key == "expression_interval" or a.key == "actor_expression_interval" then v = math.floor(v + 0.5) end
    if a.key == "window" then v = { x = tonumber(v.x) or 0, y = tonumber(v.y) or 0, w = tonumber(v.w) or 900, h = tonumber(v.h) or 640 } end
    cfg[a.key] = v
    if a.key == "blink_correction" or a.key == "contact_correction" then link_base_keys(); ActorInstances.refresh_soon() end
    if a.key == "scene_search_always" or a.key == "periodic_scan_sec" or a.key == "performance_mode" then request_rescan(1) end
    if a.key == "sculpt_autosave" then build_sculpt_state() end
    if a.key == "sculpt_max" then cfg.sculpt_max = Sculpt.set_max(v); build_sculpt_state() end
    if a.key == "hold_face_bones" and not v then FaceHold.release(); FaceHold.status = "" end
    if a.key == "translate_keys" or a.key == "language" then
        build_sculpt_state(); build_expression_state()   -- the expression build refreshes a preview too
    end
    if a.key == "expression_shape_enabled" or a.key == "expression_bone_enabled" then
        recompute_gains(); build_expression_state()
    end
    build_settings_state(); save_soon()
    return true
end

function cmds.hold_audit(a)
    state.debug.hold_audit = type(a) == "table" and a.on == true
    bump("debug")
    return true
end

function cmds.rescan()
    if SKS.adapter.actor_search then C.actors_at = C.frame end
    -- 显式重扫同时丢掉骨骼引用，同地址重建的模型也须重新采集中性姿势。
    FaceHold.release(true)
    Scene.clear_channel_cache()
    Presets.forget_files()
    request_rescan(1)
    return true
end

function cmds.dismiss_notice(a)
    local n = state.runtime.notices
    for i = #n, 1, -1 do
        if n[i].id == a.id then table.remove(n, i); bump("runtime"); return true end
    end
    return false, "E_NOT_FOUND", "no such notice"
end

-- expression
-- show a profile read-only without applying it; {} or the active id clears the view
function cmds.preview_profile(a)
    if a.id ~= nil and not Profile.registry[a.id] then return false, "E_NOT_FOUND", "profile not found: " .. tostring(a.id) end
    C.preview_profile = a.id
    build_preview_state()
    return true
end

-- 「自动匹配」: the profile with the most channels on the worn parts (coverage.recommended); scans
-- switch on their own only when the global profile drives none of them (auto_profile)
function cmds.auto_match_profile()
    local cov = state.expression.coverage
    local id = cov and cov.recommended
    if not id or (cov.recommended_hits or 0) <= 0 then return false, "E_NOT_FOUND", "当前部件没有能匹配的表情配置" end
    if C.prog and id == C.prog.id then return true, nil, nil, { id = id, changed = false } end
    local ok, code, msg = cmds.set_profile({ id = id })
    if not ok then return false, code, msg end
    notice("info", I18n.f("已切换到匹配度最高的表情配置：%s", C.prog.name))
    return true, nil, nil, { id = id, changed = true }
end

function cmds.set_profile(a)
    if not Profile.registry[a.id] then return false, "E_NOT_FOUND", "profile not found: " .. tostring(a.id) end
    if state.mapping.dirty and not a.discard then return false, "E_UNSAVED", "映射尚未保存，请先保存或恢复配置" end
    local ok, code, msg = apply_profile(a.id, false)
    if not ok then return false, code, msg end
    -- a choice made by hand wins over the parent preset's profile while that preset stays in effect
    -- (before, the rescan after apply_profile switched straight back to the preset's profile)
    mark_manual(a.id)
    return true
end

local function gain_cmd(field, lo, hi)
    return function(a)
        local v = num(a.value, lo, hi)
        if not v then return false, "E_BAD_ARGS", "value must be a number" end
        cfg.expression[field] = v
        recompute_gains(); build_expression_state(); tuning_changed()
        return true
    end
end
cmds.set_master_gain = gain_cmd("master_gain", 0, 2)
cmds.set_gaze_gain = gain_cmd("gaze_gain", 0, 2)
cmds.set_smoothing = gain_cmd("smoothing", 0, 1)

function cmds.set_region_gain(a)
    local v = num(a.value, 0, 2)
    if not v then return false, "E_BAD_ARGS", "value must be a number" end
    if cfg.expression.region_gains[a.region] == nil then return false, "E_NOT_FOUND", "unknown region" end
    cfg.expression.region_gains[a.region] = v
    recompute_gains(); build_expression_state(); tuning_changed()
    return true
end

function cmds.set_bone_gain(a)
    local v = num(a.value, 0, 2)
    if not v then return false, "E_BAD_ARGS", "value must be a number" end
    if X.BONE_GAIN_DEFAULT[a.region] == nil then return false, "E_NOT_FOUND", "unknown region" end
    cfg.expression.bone_gains = cfg.expression.bone_gains or {}
    cfg.expression.bone_gains[a.region] = v
    recompute_gains(); build_expression_state(); tuning_changed()
    return true
end

function cmds.set_channel_gain(a)
    local s = slot_of(a.name)
    if not s then return false, "E_NOT_FOUND", "unknown channel: " .. tostring(a.name) end
    local v = num(a.value, 0, 3)
    if not v then return false, "E_BAD_ARGS", "value must be a number" end
    cfg.expression.channel_gains[a.name] = (v ~= 1) and v or nil
    recompute_gains()
    state.expression.channels[s].gain = v
    bump("expression"); tuning_changed()
    return true
end

function cmds.force_channel(a)
    local s = slot_of(a.name)
    if not s then return false, "E_NOT_FOUND", "unknown channel: " .. tostring(a.name) end
    C.forced[s] = a.on and true or nil
    state.expression.channels[s].forced = a.on and true or false
    bump("expression")
    return true
end

-- gaze drag from the panel. Angles in degrees after invert (+yaw = the face's own right, +pitch =
-- up; full_deg = full weight). Held for `frames` (default 15) unless renewed: the panel sends it
-- every draw while the mouse is down, so a lost release cannot leave the eyes stuck.
function cmds.gaze_hold(a)
    local yaw, pitch = num(a.yaw, -90, 90), num(a.pitch, -90, 90)
    if not yaw or not pitch then return false, "E_BAD_ARGS", "yaw / pitch must be numbers" end
    local frames = num(a.frames, 1, 600) or 15
    C.gaze_hold = { yaw = yaw, pitch = pitch, until_frame = C.frame + frames }
    return true
end

function cmds.gaze_release()
    C.gaze_hold = nil
    return true
end

function cmds.set_eye_cfg(a)
    local p = a.patch
    if type(p) ~= "table" then return false, "E_BAD_ARGS", "patch must be a table" end
    local e = cfg.eyes
    if type(p.full_deg) == "table" then
        e.full_deg.yaw = num(p.full_deg.yaw, 1, 90) or e.full_deg.yaw
        e.full_deg.pitch = num(p.full_deg.pitch, 1, 90) or e.full_deg.pitch
    end
    if type(p.invert) == "table" then
        if type(p.invert.yaw) == "boolean" then e.invert.yaw = p.invert.yaw end
        if type(p.invert.pitch) == "boolean" then e.invert.pitch = p.invert.pitch end
    end
    if type(p.sets) == "table" then
        if type(p.sets.eye_look) == "boolean" then e.sets.eye_look = p.sets.eye_look end
        if type(p.sets.look) == "boolean" then e.sets.look = p.sets.look end
    end
    recompute_gains(); build_eyes_state(); tuning_changed()
    return true
end

-- patch = { enabled, mode, frequency, speed, blink = { interval_min, ... } }; unknown keys are ignored
-- face mocap (Mocap.lua): settings patch; user/mocap.json is written shortly after, unless only
-- the test pose moved
function cmds.mocap(a)
    local ok, err, msg = Mocap.patch(a.patch)
    if not ok then return ok, err, msg end
    local p = a.patch
    if next(p) ~= "test" or next(p, "test") ~= nil then Mocap.save_soon() end
    return true
end

-- look up this PC's LAN IPs again (state.mocap.native.ips, shown in the 基础配置 box)
function cmds.mocap_refresh_ips()
    Mocap.refresh_ips()
    return true
end

-- what = "face" (neutral face from the current frame) / "head" (straight-ahead head) / "clear"
function cmds.mocap_calibrate(a)
    if a.what == "face" then Mocap.calibrate_face()
    elseif a.what == "head" then Mocap.calibrate_head()
    elseif a.what == "clear" then Mocap.cfg.neutral = {}
    else return false, "E_BAD_ARGS", "what: face / head / clear" end
    if not Mocap.save() then return false, "E_IO", "mocap.json save failed" end
    return true
end

-- face mirror (adapter.face_mirror, on the games that have one): settings patch; user/face_mirror.json is written
-- shortly after
function cmds.face_mirror(a)
    local F = SKS.adapter.face_mirror
    if not F then return false, "E_BAD_ARGS", "this game has no face mirror" end
    local ok, err, msg = F.patch(a.patch)
    if not ok then return ok, err, msg end
    F.save_soon()
    return true
end

-- what = "aim" (aim at the anchor joint itself) / "rig" (current joint's defaults) / "all"
function cmds.face_mirror_reset(a)
    local F = SKS.adapter.face_mirror
    if not F then return false, "E_BAD_ARGS", "this game has no face mirror" end
    local ok, err, msg = F.reset(a.what)
    if not ok then return ok, err, msg end
    F.save_soon()
    return true
end

-- character to edit (Actors.lua): id from state.actors.list. Refused while sculpt, mapping or
-- tuning edits are unsaved: they belong to the character being edited now.
function cmds.select_actor(a)
    if not Actors.enabled() then return false, "E_BAD_ARGS", "this game has one character" end
    if type(a.id) ~= "string" or not Actors.has(a.id) then return false, "E_NOT_FOUND", "no such character" end
    if a.id == Actors.selected then Actors.wanted = a.id; return true end
    C.flush_sculpt()
    if Sculpt.is_dirty() or state.mapping.dirty or (C.tuning and C.tuning.dirty) then
        return false, "E_UNSAVED", "当前角色有未保存的修改，请先保存或撤销"
    end
    Actors.wanted = a.id
    Trail.event("edit character %s", a.id)
    drop_rigs("character switched", QUICK_RESCAN)
    refresh_actors()
    return true
end

-- shape key drivers (Drivers.lua): groups and driver sets; the set's file is written shortly after
-- an edit, the master switch goes to settings.json, and so does the selected set unless the
-- binding in effect names one ("drivers"): that pick only lasts until the binding changes.
local function bound_drivers()
    local b = C.binding
    return b and b.data and b.data.drivers or nil
end

local function sync_drivers_cfg()
    local id = Drivers.current and Drivers.current.id or ""
    local on = Drivers.config().enabled
    if bound_drivers() then id = cfg.drivers end
    if id ~= cfg.drivers or on ~= cfg.drivers_enabled then
        cfg.drivers, cfg.drivers_enabled = id, on
        save_soon()
    end
end

function cmds.drivers(a)
    local ok, code, msg = Drivers.command(a)
    if ok then sync_drivers_cfg() end
    return ok, code, msg
end

-- After a scan: a binding naming a driver set selects it when the binding (or the name) changes;
-- without one, settings.drivers comes back.
function C.select_drivers()
    local want = bound_drivers()
    local key = want and ((C.binding.base or "") .. " " .. want) or nil
    Drivers.view.binding_name = want
    if key == C.drivers_bound then return end
    C.drivers_bound = key
    local id = want or cfg.drivers
    if id == "" or (Drivers.current and Drivers.current.id == id) then return end
    if not Drivers.select(id) and want then
        local k = "drivers:" .. want
        if not C.warned[k] then C.warned[k] = true; notice("warn", I18n.f("驱动配置不存在：%s", want)) end
    end
end

function cmds.set_procedural(a)
    local p = a.patch
    if type(p) ~= "table" then return false, "E_BAD_ARGS", "patch must be a table" end
    if p.mode ~= nil and not Proc.MODE_NAMES[p.mode] then return false, "E_BAD_ARGS", "mode: game / fallback / add" end
    if p.enabled ~= nil and type(p.enabled) ~= "boolean" then return false, "E_BAD_ARGS", "enabled must be boolean" end
    local c = cfg.procedural
    -- validate everything before changing anything
    local writes, switched = {}, p.enabled ~= nil or p.mode ~= nil
    for grp, limits in pairs(Proc.LIMITS) do
        local src, dst = p, c
        if grp ~= "top" then
            src, dst = type(p[grp]) == "table" and p[grp] or {}, c[grp]
            if src.enabled ~= nil then
                if type(src.enabled) ~= "boolean" then return false, "E_BAD_ARGS", grp .. ".enabled must be boolean" end
                writes[#writes + 1] = { dst, "enabled", src.enabled }
                switched = true
            end
        end
        for k, lim in pairs(limits) do
            if src[k] ~= nil then
                local v = num(src[k], lim[1], lim[2])
                if not v then return false, "E_BAD_ARGS", k .. ": number expected" end
                writes[#writes + 1] = { dst, k, v }
            end
        end
    end
    if p.enabled ~= nil then c.enabled = p.enabled end
    if p.mode ~= nil then c.mode = p.mode end
    for _, w in ipairs(writes) do w[1][w[2]] = w[3] end
    -- the schedules restart on a switch; slider drags keep a motion in progress
    if switched then Proc.reset() else Proc.retime() end
    build_procedural_state(); save_soon()
    return true
end

function cmds.calibrate_eye_neutral()
    local rig = C.rigs[1]
    if not rig then return false, "E_NOT_FOUND", "no driven rig" end
    -- 关闭表情时不读取眼球角度，`rig.angles` 停在关闭前的值。
    if cfg.expression_enabled == false then return false, "E_BAD_ARGS", "请先打开表情总开关" end
    local e = cfg.eyes
    local iy, ip = e.invert.yaw and -1 or 1, e.invert.pitch and -1 or 1
    for _, s in ipairs({ "L", "R" }) do
        local a, n = rig.angles[s], e.neutral[s]
        e.neutral[s] = { yaw = n.yaw + a[1] * iy, pitch = n.pitch + a[2] * ip }
    end
    build_eyes_state()
    if SKS.adapter.scoped_bindings then tuning_changed() else save_soon() end
    return true
end

-- mapping
-- 结构变更先完整编译，成功才替换运行配置；旧写入目标仅在 tick 清零并重新扫描。
local function replace_mapping(resolved)
    local prog, code, msg = Profile.compile(resolved, {})
    if not prog then return false, code, msg end
    queue_zero_all()
    C.resolved, C.prog, C.edits = resolved, prog, {}
    local names = {}
    for i, c in ipairs(prog.channels) do names[i] = c.name end
    C.index = Names.build_index(names, resolved.aliases, resolved.channels)
    C.rigs, C.mesh_name_of, C.forced, C.cov_key = {}, {}, {}, nil
    live.weight = {}
    recompute_gains()
    build_expression_state(); build_mapping_state()
    request_rescan(1)
    return true
end

-- 页面提交一个完整映射；保留未编辑的元数据，不改变磁盘上的内置或 mod 配置。
function cmds.set_mapping(a)
    if not C.resolved then return false, "E_NOT_FOUND", "no profile" end
    local e = a.entry
    if type(e) ~= "table" or type(e.name) ~= "string" or e.name:match("^%s*$") then
        return false, "E_BAD_ARGS", "形态键名称不能为空"
    end
    local group_ok = false
    for _, g in ipairs(X.GROUPS) do if g.key == e.group then group_ok = true end end
    local slot = slot_of(e.name)
    if slot and C.prog.channels[slot].group == e.group then group_ok = true end
    if not group_ok then return false, "E_BAD_ARGS", "未知的面部类型" end
    if a.create and slot_of(e.name) then return false, "E_EXISTS", "该形态键已有映射，请展开编辑" end
    if a.create and Names.match(C.index, e.name) then return false, "E_EXISTS", "该网格名称已匹配另一条映射，请编辑已有映射" end
    if not a.create and not slot_of(e.name) then return false, "E_NOT_FOUND", "unknown channel" end
    local data = Profile.to_json(C.resolved, C.edits, C.prog.id, C.prog.name)
    local candidate = U.copy(C.resolved)
    candidate.channels = data.channels
    for i, other in ipairs(candidate.channels) do
        if other.name ~= e.name and U.norm(other.name) == U.norm(e.name) then
            return false, "E_EXISTS", I18n.f("存在名称匹配冲突：%s", other.name)
        end
        if other.name == e.name then candidate.channels[i] = U.copy(e) end
    end
    if a.create then candidate.channels[#candidate.channels + 1] = U.copy(e) end
    return replace_mapping(candidate)
end

-- 删除会编译校验引用关系；仍被其他映射引用时拒绝，运行中的配置保持原样。
function cmds.remove_mapping(a)
    if not slot_of(a.name) then return false, "E_NOT_FOUND", "unknown channel" end
    local candidate = U.copy(C.resolved)
    candidate.channels = Profile.to_json(C.resolved, C.edits, C.prog.id, C.prog.name).channels
    for i, e in ipairs(candidate.channels) do if e.name == a.name then table.remove(candidate.channels, i); break end end
    return replace_mapping(candidate)
end

-- 恢复整个配置到加载时的版本，包含被删除的通道；不读写任何玩家文件。
function cmds.revert_mappings()
    if not C.original_resolved then return false, "E_NOT_FOUND", "no profile" end
    return replace_mapping(U.copy(C.original_resolved))
end

function cmds.edit_node(a)
    if not slot_of(a.name) then return false, "E_NOT_FOUND", "unknown channel: " .. tostring(a.name) end
    if type(a.node) ~= "table" then return false, "E_BAD_ARGS", "node must be a table" end
    local edits = U.copy(C.edits)
    edits[a.name] = U.copy(a.node)
    return recompile(edits)
end

function cmds.revert_node(a)
    if not slot_of(a.name) then return false, "E_NOT_FOUND", "unknown channel: " .. tostring(a.name) end
    local edits = U.copy(C.edits)
    local original
    for _, e in ipairs(C.original_resolved.channels) do if e.name == a.name then original = e; break end end
    edits[a.name] = original and Profile.node_of(original) or {}
    return recompile(edits)
end

-- the profile shown under this name (ids of non-ASCII names differ from the name)
local function profile_named(name)
    for _, e in ipairs(Profile.list) do if e.name == name then return e end end
end

-- 创建独立的空白用户配置；先校验重名和未保存修改，旧网格权重仅在 tick 清零。
function cmds.create_profile(a)
    if state.mapping.dirty then return false, "E_UNSAVED", "映射尚未保存，请先保存或恢复配置" end
    if type(a.name) ~= "string" then return false, "E_BAD_ARGS", "配置名称不能为空" end
    local id = U.file_id(a.name)
    if id == "" or id == "." or id == ".." or id:match("[%.%s]$") then
        return false, "E_BAD_ARGS", "配置名称不能为空或以点结尾"
    end
    if Profile.registry[id] or profile_named(a.name) then return false, "E_EXISTS", "配置名称已存在，请使用新的名称" end
    local data = { schema = "sks.profile/1", id = id, name = a.name, aliases = {}, channels = {} }
    if not U.save_json(U.path("user", "profiles", id .. ".json"), data) then
        return false, "E_IO", "write failed"
    end
    Profile.load_all()
    build_presets_state()
    local ok, code, msg = apply_profile(id, false)
    if not ok then return false, code, msg end
    mark_manual(id)
    notice("info", I18n.f("已新建表情配置：%s", a.name))
    return true, nil, nil, { id = id }
end

function cmds.save_profile(a)
    local prog = C.prog
    if not prog then return false, "E_NOT_FOUND", "no profile" end
    local id, name
    if a.as_name ~= nil then
        id = U.file_id(a.as_name)
        if id == "" then return false, "E_BAD_ARGS", "empty name" end
        name = tostring(a.as_name)
        local same = profile_named(name)
        if same and same.id ~= prog.id then return false, "E_EXISTS", "配置名称已存在，请使用新的名称" end
        if same then id = same.id end   -- its own name again: the same file
    else
        if prog.source ~= "user" then return false, "E_READONLY", "builtin / mod profiles cannot be overwritten" end
        id, name = prog.id, prog.name
    end
    if id == "." or id == ".." or id:match("[%.%s]$") then return false, "E_BAD_ARGS", "配置名称不能以点或空白结尾" end
    local existing = Profile.registry[id]
    if existing and (existing.source ~= "user" or id ~= prog.id) then
        return false, "E_EXISTS", "配置名称已存在，请使用新的名称"
    end
    local data = Profile.to_json(C.resolved, C.edits, id, name)
    local path = existing and existing.source == "user" and existing.path or U.path("user", "profiles", id .. ".json")
    if not U.save_json(path, data) then
        return false, "E_IO", "write failed"
    end
    Profile.load_all()
    build_presets_state()
    local ok, code, msg = apply_profile(id, true)
    if not ok then return false, code, msg end
    mark_manual(id)
    notice("info", I18n.f("已保存表情配置：%s", name))
    return true, nil, nil, { id = id }
end

-- sculpt (M2)
local function scanned()
    if #Sculpt.K.keys == 0 and not state.sculpt.scan then return false, "E_NOT_SCANNED", "no sculpt scan yet" end
    return true
end

function cmds.sculpt_scan()
    load_sculpt_presets()
    request_rescan(1)
    return true
end

function cmds.set_edit_mode(a)
    if type(a.on) ~= "boolean" then return false, "E_BAD_ARGS", "on must be boolean" end
    C.edit_mode = a.on
    Sculpt.end_gesture()
    Sculpt.mark_dirty()   -- turning it off writes the final values once
    build_sculpt_state()
    return true
end

function cmds.set_sculpt_key(a)
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    local v = num(a.value, Sculpt.RANGE[1], Sculpt.RANGE[2])
    if not v then return false, "E_BAD_ARGS", "value must be a number" end
    local c, m = Sculpt.check_editable(a.name)
    if c then return false, c, m end
    Sculpt.set(a.name, v)
    build_sculpt_state()
    return true
end

function cmds.set_sculpt_override(a)
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    local v = nil
    if a.value ~= nil then
        v = num(a.value, Sculpt.RANGE[1], Sculpt.RANGE[2])
        if not v then return false, "E_BAD_ARGS", "value must be a number or nil" end
    end
    local r1, r2, r3 = Sculpt.set_override(a.name, a.part, v)
    if not r1 then return false, r2, r3 end
    build_sculpt_state()
    return true
end

-- every sculpt key back to its mod default; one undo step (sculpt_undo brings the values back)
function cmds.reset_sculpt_all()
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    drop_selection(true)
    local done = Sculpt.reset_all()
    build_sculpt_state()
    return true, nil, nil, { done = done }
end

-- every sculpt key to 0; one undo step
function cmds.zero_sculpt_all()
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    drop_selection(true)
    local done = Sculpt.clear_all()
    build_sculpt_state()
    return true, nil, nil, { done = done }
end

function cmds.reset_sculpt_key(a)
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    local c, m = Sculpt.check_editable(a.name)
    if c then return false, c, m end
    Sculpt.reset(a.name)
    build_sculpt_state()
    return true
end

-- ---------------------------------------------------------------- key groups (Sculpt.lua)
-- `group` is a key group's name or its 1-based index; `option` a 1-based option index.
local function group_ref(v)
    if type(v) == "string" and v ~= "" then return v end
    if math.type(v) == "integer" then return v end
    return nil
end

local function name_arg(v)
    local t = type(v) == "string" and v:match("^%s*(.-)%s*$") or ""
    return t ~= "" and t or nil
end

-- runs a Sculpt key group edit for the commands below
local function group_cmd(fn, ...)
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    local r1, r2, r3 = fn(...)
    if not r1 then return false, r2, r3 end
    build_sculpt_state()
    return true, nil, nil, r2 ~= nil and { option = r2 } or nil
end

function cmds.key_group_new(a)
    local name = name_arg(a.name)
    if not name then return false, "E_BAD_ARGS", "name required" end
    return group_cmd(Sculpt.group_new, name)
end

function cmds.key_group_rename(a)
    local g, name = group_ref(a.group), name_arg(a.name)
    if not g or not name then return false, "E_BAD_ARGS", "group and name required" end
    drop_selection(g)
    return group_cmd(Sculpt.group_rename, g, name)
end

function cmds.key_group_delete(a)
    local g = group_ref(a.group)
    if not g then return false, "E_BAD_ARGS", "group required" end
    drop_selection(g)
    return group_cmd(Sculpt.group_delete, g)
end

-- {group, value}: 0 = off, n = option n. Conditions and drivers will switch groups through this.
function cmds.key_group_set(a)
    local g = group_ref(a.group)
    local v = type(a.value) == "number" and math.tointeger(a.value) or nil
    if not g or not v then return false, "E_BAD_ARGS", "group and an integer value required" end
    drop_selection(g)
    return group_cmd(Sculpt.group_set, g, v)
end

function cmds.key_group_option_add(a)
    local g, name = group_ref(a.group), name_arg(a.name)
    if not g or not name then return false, "E_BAD_ARGS", "group and name required" end
    return group_cmd(Sculpt.option_add, g, name)
end

function cmds.key_group_option_rename(a)
    local g, name = group_ref(a.group), name_arg(a.name)
    if not g or not name then return false, "E_BAD_ARGS", "group, option and name required" end
    return group_cmd(Sculpt.option_rename, g, a.option, name)
end

function cmds.key_group_option_delete(a)
    local g = group_ref(a.group)
    if not g then return false, "E_BAD_ARGS", "group and option required" end
    return group_cmd(Sculpt.option_delete, g, a.option)
end

-- {group, option, names, values?}: names given = those keys; "modified" = every key whose own value
-- differs from its default, left out: keys a group holds now and keys already in this group (the
-- panel's 收入已修改的键)
function cmds.key_group_assign(a)
    local g = group_ref(a.group)
    if not g then return false, "E_BAD_ARGS", "group and option required" end
    local names = a.names
    if names == "modified" then
        names = {}
        local target = math.type(g) == "integer" and Sculpt.K.groups[g] or nil
        for _, kg in ipairs(Sculpt.K.groups) do if kg.name == g then target = kg end end
        for _, k in ipairs(Sculpt.K.keys) do
            local here = false
            for _, m in ipairs(Sculpt.K.member[k.name] or {}) do if m.group == target then here = true end end
            if k.held == nil and not here and math.abs(k.value - k.default) > 1e-6 then names[#names + 1] = k.name end
        end
        if #names == 0 then return false, "E_EMPTY", "没有可收入的已修改形态键" end
    elseif type(names) ~= "table" or #names == 0 then
        return false, "E_BAD_ARGS", "names must be a list of key names or \"modified\""
    end
    local values = type(a.values) == "table" and a.values or nil
    return group_cmd(Sculpt.option_assign, g, a.option, names, values)
end

-- {name | names, group?, option?}: out of that option, or (no group) out of the key group altogether
function cmds.key_group_unassign(a)
    local names = type(a.names) == "table" and a.names or (type(a.name) == "string" and { a.name }) or nil
    if not names or #names == 0 then return false, "E_BAD_ARGS", "name or names required" end
    local g = group_ref(a.group)
    if a.group ~= nil and not g then return false, "E_BAD_ARGS", "group must be a name or an index" end
    return group_cmd(Sculpt.unassign, names, g, a.option)
end

-- {group, option, name, value}: the fixed value of a key in one option
function cmds.key_group_set_key(a)
    local g = group_ref(a.group)
    local v = num(a.value, Sculpt.RANGE[1], Sculpt.RANGE[2])
    if not g or type(a.name) ~= "string" or not v then
        return false, "E_BAD_ARGS", "group, option, name and a number value required"
    end
    return group_cmd(Sculpt.option_set_value, g, a.option, a.name, v)
end

-- take keys back from other plugins: {owner?, name?}; nothing given = everything
function cmds.external_release(a)
    local n = 0
    if a.name then
        if Ext.release(a.owner, a.name) then n = 1 end
    else
        n = Ext.release_all(a.owner)
    end
    if n > 0 then
        Sculpt.mark_dirty(); C.build_external_state()
        log("external control released by the user: %s %s", tostring(a.owner or "*"), tostring(a.name or "*"))
    end
    return true, nil, nil, { released = n }
end

function C.sculpt_step(step)
    local done, back = step()
    if not done then return false end
    if sculpt_key(back.owner) ~= sculpt_key(C.sculpt_preset) then
        C.sculpt_owner_changed(back.owner, back.clean)
    elseif C.panel_open then
        C.sculpt_touched = true
    end
    return true
end

function cmds.sculpt_undo()
    -- nothing to undo is not an error: report it as a no-op
    if not C.sculpt_step(Sculpt.undo) then return true, nil, nil, { done = false } end
    build_sculpt_state()
    return true, nil, nil, { done = true }
end

function cmds.sculpt_redo()
    if not C.sculpt_step(Sculpt.redo) then return true, nil, nil, { done = false } end
    build_sculpt_state()
    return true, nil, nil, { done = true }
end

function cmds.set_ab_preview(a)
    if type(a.on) ~= "boolean" then return false, "E_BAD_ARGS", "on must be boolean" end
    C.preview = a.on
    Sculpt.mark_dirty()
    build_sculpt_state()
    return true
end

-- the part a preset is "for": the primary model's (Presets.primary_part)
local function primary_part()
    return Presets.primary_part(C.parts)
end

-- the model folder new user presets go to (nil = general)
local function current_folder()
    local part = primary_part()
    return part and Presets.folder_of(part.id) or nil
end

function C.remember_sculpt(preset)
    local choice = C.actor_choice(edited_actor(), C.parts, true)
    if not choice or not preset then return false end
    choice.sculpt = { id = preset.id, folder = preset.folder }
    ActorInstances.refresh_soon()
    return true
end

-- args: name, folder? (a model folder; nil = the current model's, then the general presets)
-- Loads the preset's values without writing any binding.
function cmds.load_sculpt(a)
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    local e = Presets.find_sculpt(a.name, a.folder or current_folder(), nil, true)
    if not e then return false, "E_NOT_FOUND", "sculpt preset not found: " .. tostring(a.name) end
    C.flush_sculpt()
    e = Presets.find_sculpt(a.name, a.folder or current_folder(), nil, true)   -- it may just have been written
    Sculpt.apply_preset(e)
    C.sculpt_preset, C.sculpt_preset_manual = e, true
    C.sculpt_touched, C.sculpt_key = false, sculpt_key(e)
    if cfg.sculpt_autosave then Sculpt.mark_saved() end
    -- another config ends a config pick; option picks are applied to this config's groups by name
    local s = selections[C.sel_actor or ""]
    drop_selection(nil, s and (s.sculpt == e.name or s.sculpt == e.id))
    apply_selection(false)
    if C.remember_sculpt(e) then Sculpt.mark_saved() end
    build_sculpt_state()
    notice("info", I18n.f("已加载捏脸配置：%s", e.name))
    return true
end

-- args: name, general? (true = a general preset in <src>/sculpt/, else the current model's folder)
function cmds.save_sculpt(a)
    local ok, code, msg = scanned(); if not ok then return false, code, msg end
    if type(a.name) ~= "string" or a.name == "" then return false, "E_BAD_ARGS", "name required" end
    local values, overrides = Sculpt.export_values()
    local part = primary_part()
    local folder = (a.general ~= true) and current_folder() or nil
    local r1, r2, r3, r4 = Presets.save_sculpt(a.name, folder, {
        target = part and { part = part.id, channel_hash = part.fingerprint } or nil,
        values = values, overrides = overrides, key_groups = Sculpt.export_groups(),
    })
    if not r1 then return false, r2, r3 end
    Sculpt.mark_saved()
    C.sculpt_preset = Presets.find_sculpt(a.name, folder, "user")
    C.sculpt_preset_manual = true
    C.sculpt_touched, C.sculpt_key = false, sculpt_key(C.sculpt_preset)
    C.remember_sculpt(C.sculpt_preset)
    -- saved over the picked config: the pick stays and counts as unedited again; saved under
    -- another name: the config pick ends, option picks stay
    local s = selections[C.sel_actor or ""]
    if s and s.sculpt == a.name then s.mark = Sculpt.edit_mark() else drop_selection() end
    build_presets_state(); build_sculpt_state()
    notice("info", I18n.f("已保存捏脸配置：%s", a.name))
    return true, nil, nil, r4
end

-- presets (M2)
local function resolve_profile_arg(v)
    if Profile.registry[v] then return v end
    for _, e in ipairs(Profile.list) do if e.name == v then return e.id end end
    return nil
end

-- 显式保存或恢复绑定时，该项设置改由绑定提供。
function C.clear_actor_choice(base, kind)
    local choice = C.actor_choice(edited_actor(), C.parts)
    if not choice or choice.model ~= Presets.folder_of(base) then return end
    if not kind or kind == "expression" then choice.profile = nil end
    if not kind or kind == "sculpt" then
        choice.sculpt = nil
        C.sculpt_preset_manual = false
    end
    ActorInstances.refresh_soon()
end

-- args: part, expression (profile id or name), sculpt (preset name), gains (table, or true =
-- the current gains + gaze settings). Writes the binding of the part's model,
-- user/<model>/<representative>.json.
function cmds.write_binding(a)
    if type(a.part) ~= "string" or a.part == "" then return false, "E_BAD_ARGS", "part required" end
    local base = Presets.binding_base(a.part)
    local data = {}
    if a.expression ~= nil then
        local id = resolve_profile_arg(a.expression)
        if not id then return false, "E_NOT_FOUND", "profile not found: " .. tostring(a.expression) end
        data.profile = id
    end
    if a.sculpt ~= nil then
        if not Presets.find_sculpt(a.sculpt, Presets.folder_of(a.part)) then
            return false, "E_NOT_FOUND", "sculpt preset not found: " .. tostring(a.sculpt)
        end
        data.sculpt = a.sculpt
    end
    if a.conditions ~= nil then
        if a.conditions ~= "" and not CondExpr.find(a.conditions) then
            return false, "E_NOT_FOUND", "condition set not found: " .. tostring(a.conditions)
        end
        data.conditions = a.conditions ~= "" and a.conditions or nil
    elseif C.binding and C.binding.base == base and C.binding.data then
        data.conditions = C.binding.data.conditions   -- callers that do not know it keep it
    end
    if C.binding and C.binding.base == base and C.binding.data then data.drivers = C.binding.data.drivers end
    if a.gains == true then
        data.gains, data.eyes = current_gains(), eyes_subset(cfg.eyes)
    elseif type(a.gains) == "table" then
        data.gains = U.copy(a.gains)
    end
    local ok, code, msg, res = Presets.write_binding(base, data, C.parts)
    if not ok then return false, code, msg end
    C.clear_actor_choice(base)
    request_rescan(1)
    notice("info", I18n.f("已写入绑定：%s", res.path))
    return true, nil, nil, res
end

-- save the tuning in effect (gains + gaze) into the user copy of the binding it came from;
-- keeps the binding's other fields (profile, sculpt, global, fingerprints)
-- bind_config {kind = "sculpt" | "expression" | "conditions" | "drivers", name}: make a config the default of
-- the outfit worn ("绑定到 ..."). Only that field changes; the binding's other fields are kept and
-- the result goes to user/ (a mod's binding is copied, never modified).
function cmds.bind_config(a)
    local base, model, display, data = bind_target()
    if not base then return false, "E_NOT_FOUND", "no parts with shape keys worn" end
    data.schema, data.part = nil, nil
    if a.kind == "sculpt" then
        local e = Presets.find_sculpt(a.name, Presets.folder_of(base), nil, true)
        if not e then return false, "E_NOT_FOUND", "sculpt preset not found: " .. tostring(a.name) end
        data.sculpt = e.name
    elseif a.kind == "expression" then
        local id = resolve_profile_arg(a.name)
        if not id then return false, "E_NOT_FOUND", "profile not found: " .. tostring(a.name) end
        data.profile = id
        C.profile_manual = nil
    elseif a.kind == "conditions" then
        if not CondExpr.find(a.name) then return false, "E_NOT_FOUND", "condition set not found: " .. tostring(a.name) end
        data.conditions = a.name
    elseif a.kind == "drivers" then
        local e = Drivers.find(a.name)
        if not e then return false, "E_NOT_FOUND", "driver set not found: " .. tostring(a.name) end
        data.drivers = e.id
        C.drivers_bound = nil   -- select it again on the next scan, even if it was picked by hand
    else
        return false, "E_BAD_ARGS", "kind"
    end
    local ok, code, msg, res = Presets.write_binding(base, data, C.parts)
    if not ok then return false, code, msg end
    if a.kind == "sculpt" or a.kind == "expression" then C.clear_actor_choice(base, a.kind) end
    request_rescan(1)
    build_presets_state()
    notice("info", I18n.f("已绑定到 %s", display))
    return true, nil, nil, res
end

function cmds.save_tuning()
    local b = C.binding
    if not b then return false, "E_NOT_FOUND", "no binding in effect: the global settings are saved automatically" end
    local data = U.copy(b.data or {})
    data.deleted = nil
    data.gains, data.eyes = current_gains(), eyes_subset(cfg.eyes)
    local ok, code, msg, res = Presets.write_binding(b.base, data, C.parts)
    if not ok then return false, code, msg end
    C.tuning.dirty = false
    build_tuning_state()
    request_rescan(1)
    notice("info", I18n.f("已保存到绑定：%s", res.path))
    return true, nil, nil, res
end

-- args: part (or "default"): drop the user file of the part's model so the mods one (or nothing)
-- applies again
function cmds.restore_mod_binding(a)
    if type(a.part) ~= "string" then return false, "E_BAD_ARGS", "part required" end
    local base = a.part == "default" and "default" or Presets.binding_base(a.part)
    if base == "default" then
        if not Presets.user_binding_exists(base) then return false, "E_NOT_FOUND", "no user binding for " .. base end
        if not Presets.tombstone_binding(base) then return false, "E_IO", "write failed" end
    else
        local dropped = Presets.tombstone_own(a.part, C.parts)
        if dropped == nil then return false, "E_IO", "write failed" end
        if not dropped then return false, "E_NOT_FOUND", "no user binding for " .. base end
    end
    C.clear_actor_choice(base)
    request_rescan(1)
    return true
end

-- use_binding {part, path}: a user binding of the model that does not apply (made for another mod, or
-- by an earlier version) becomes the worn model's own; the file itself stays as it is.
function cmds.use_binding(a)
    if type(a.part) ~= "string" or type(a.path) ~= "string" then return false, "E_BAD_ARGS", "part / path required" end
    local base = Presets.binding_base(a.part)
    local data = Presets.read_user_binding(base, a.path)
    if not data then return false, "E_NOT_FOUND", "not a user binding of " .. base .. ": " .. a.path end
    local ok, code, msg, res = Presets.write_binding(base, data, C.parts)
    if not ok then return false, code, msg end
    C.clear_actor_choice(base)
    C.profile_manual, C.sculpt_preset_manual = nil, false
    request_rescan(1)
    notice("info", I18n.f("已用到当前模型：%s", res.path))
    return true, nil, nil, res
end

-- export_mod {prefix}: the setup in effect (binding, sculpt values, profile, condition and driver
-- sets) as a mod's files under export/<prefix>/ (Export.lua), unsaved edits included.
function cmds.export_mod(a)
    if not Export.valid_prefix(a.prefix) then
        return false, "E_BAD_ARGS", "前缀只能用英文字母、数字、下划线和连字符，最多 24 个字符"
    end
    local base, _, display, binding = bind_target()
    if not base then return false, "E_NOT_FOUND", "no parts with shape keys worn" end
    local folder = Presets.folder_of(base)
    -- the profile with its unsaved mapping edits; an unedited builtin one is only referenced
    local prog, profile = C.prog, nil
    local pe = prog and Profile.registry[prog.id]
    if prog and C.resolved and (state.mapping.dirty or not pe or pe.source ~= "builtin") then
        profile = Profile.to_json(C.resolved, C.edits, prog.id, prog.name)
    end
    local values, overrides = Sculpt.export_values()
    local part = primary_part()
    local sp = C.sculpt_preset
    local sculpt = { schema = Presets.SCULPT_SCHEMA, name = sp and sp.name or display,
                     target = part and { part = part.id, channel_hash = part.fingerprint } or nil,
                     values = values, overrides = overrides, key_groups = Sculpt.export_groups() }
    local cur = CondExpr.current
    local dc, groups = Drivers.current, Drivers.config().groups
    local fps = {}
    for _, p in ipairs(C.parts) do
        if Presets.folder_of(p.id) == folder and p.fingerprint then fps[p.id] = p.fingerprint end
    end
    local files = Export.build({
        prefix = a.prefix, model = folder, base = base, binding = binding,
        profile_id = prog and prog.id, profile = profile, sculpt = sculpt,
        conditions = cur and { id = cur.id, name = cur.name, data = cur.data } or nil,
        drivers = dc and #groups > 0 and { id = dc.id, name = dc.name, groups = groups } or nil,
        fingerprints = fps, gains = current_gains(), eyes = eyes_subset(cfg.eyes),
    })
    local root = Export.root(a.prefix)
    local rels = {}
    for _, f in ipairs(files) do
        if not U.save_json(root .. "\\" .. f.rel, f.data) then return false, "E_IO", "write failed: " .. f.rel end
        rels[#rels + 1] = "mods/" .. f.rel:gsub("\\", "/")
    end
    local shown = "reframework/data/ShapeKeySystem/export/" .. a.prefix .. "/"
    notice("info", I18n.f("已导出到 %s", shown))
    return true, nil, nil, { path = shown, files = rels }
end

-- args: part, source ("user" default): a part file left by an earlier version becomes the binding of
-- its model; a user part file is then tombstoned
function cmds.adopt_legacy_binding(a)
    if type(a.part) ~= "string" then return false, "E_BAD_ARGS", "part required" end
    local source = a.source == "mods" and "mods" or "user"
    local base = Presets.binding_base(a.part)
    if base == a.part then return false, "E_BAD_ARGS", "not a part file: " .. a.part end
    local data = Presets.read_binding(source, a.part)
    if not data then return false, "E_NOT_FOUND", "no " .. source .. " part binding for " .. a.part end
    data = U.copy(data)
    data.global, data.part = nil, nil
    local ok, code, msg, res = Presets.write_binding(base, data, C.parts)
    if not ok then return false, code, msg end
    if source == "user" and not Presets.tombstone_binding(a.part) then return false, "E_IO", "write failed" end
    request_rescan(1)
    notice("info", I18n.f("已写入绑定：%s", res.path))
    return true, nil, nil, res
end

local DELETE_KINDS = { binding = true, sculpt = true, profile = true, conditions = true, drivers = true }

-- args: kind, name, folder? (sculpt: the model folder; nil = the current model's, then general)
function cmds.request_delete(a)
    if not DELETE_KINDS[a.kind] or type(a.name) ~= "string" then return false, "E_BAD_ARGS", "kind / name" end
    if a.kind == "sculpt" then
        local e = Presets.find_sculpt(a.name, a.folder or current_folder(), "user", true)
        if not e then return false, "E_READONLY", "only user sculpt presets can be deleted" end
        C.pending_delete = { kind = a.kind, name = a.name, base = e.id, folder = e.folder }
    elseif a.kind == "conditions" then
        local e = CondExpr.find(a.name)
        if not e or e.source ~= "user" then return false, "E_READONLY", "only user condition sets can be deleted" end
        C.pending_delete = { kind = a.kind, name = e.name, base = e.id, path = e.path }
    elseif a.kind == "drivers" then
        local e = Drivers.find(a.name)
        if not e or e.source ~= "user" then return false, "E_READONLY", "only user driver sets can be deleted" end
        C.pending_delete = { kind = a.kind, name = e.name, base = e.id, path = e.path }
    elseif a.kind == "binding" then
        if not Presets.user_binding_exists(a.name) then return false, "E_READONLY", "only user bindings can be deleted" end
        C.pending_delete = { kind = a.kind, name = a.name, base = a.name }
    else
        local e = Profile.registry[a.name]
        if not e or e.source ~= "user" then return false, "E_READONLY", "only user profiles can be deleted" end
        -- the file name need not equal the profile id
        local base = tostring(e.path or ""):match("([^\\/]+)%.json$") or a.name
        C.pending_delete = { kind = a.kind, name = a.name, base = base }
    end
    build_presets_state()
    return true
end

function cmds.confirm_delete()
    local d = C.pending_delete
    if not d then return false, "E_NOT_FOUND", "nothing pending" end
    C.pending_delete = nil
    local ok
    if d.kind == "sculpt" then
        ok = Presets.tombstone_sculpt(d.folder, d.base)
        if C.sculpt_preset and C.sculpt_preset.id == d.base and C.sculpt_preset.folder == d.folder then
            C.sculpt_preset, C.sculpt_preset_manual = nil, false
            -- the mod's version or the defaults take over instead of the deleted values
            if cfg.sculpt_autosave then C.sculpt_touched = false; Sculpt.forget_edits(); request_rescan(1) end
        end
    elseif d.kind == "conditions" then
        ok = U.save_json(d.path, { deleted = true })
        CondExpr.load_all()
        if CondExpr.current and CondExpr.current.id == d.base then CondExpr.current = nil end
        C.build_cond_state()
    elseif d.kind == "drivers" then
        ok = U.save_json(d.path, { deleted = true })
        Drivers.deleted(d.base)
        sync_drivers_cfg()
    elseif d.kind == "binding" then
        ok = Presets.tombstone_binding(d.base)
    else
        ok = U.save_json(U.path("user", "profiles", d.base .. ".json"), { deleted = true })
        Profile.load_all()
    end
    if not ok then return false, "E_IO", "write failed" end
    request_rescan(1)
    build_presets_state()
    notice("info", I18n.f("已删除：%s", d.name))
    return true
end

function cmds.cancel_delete()
    C.pending_delete = nil
    build_presets_state()
    return true
end

local IMPORT_KINDS = { binding = "bindings", sculpt = "sculpt", profile = "profiles" }
function cmds.import_preset(a)
    local kind = IMPORT_KINDS[a.kind]
    if not kind or type(a.path) ~= "string" then return false, "E_BAD_ARGS", "kind / path" end
    local ok, code, msg, res = Presets.import(kind, a.path, a.name, C.parts)
    if not ok then return false, code, msg end
    if kind == "profiles" then Profile.load_all() end
    build_presets_state()
    request_rescan(1)
    return true, nil, nil, res
end

-- the player's edits of the sculpt values and key groups
local SCULPT_EDITS = {}
for _, name in ipairs({ "set_sculpt_key", "set_sculpt_override", "reset_sculpt_all", "zero_sculpt_all", "reset_sculpt_key",
    "key_group_new", "key_group_rename", "key_group_delete", "key_group_set", "key_group_option_add",
    "key_group_option_rename", "key_group_option_delete", "key_group_assign", "key_group_unassign", "key_group_set_key" }) do
    SCULPT_EDITS[name] = true
end

function SKS.call(cmd, args)
    local f = cmds[cmd]
    if not f then return false, "E_BAD_ARGS", "unknown command: " .. tostring(cmd) end
    local ok, r1, r2, r3, r4 = pcall(f, args or {})
    if ok and r1 and C.panel_open and SCULPT_EDITS[cmd] then
        C.sculpt_touched = true
        state.sculpt.autosaves = cfg.sculpt_autosave and C.sculpt_preset ~= nil
    end
    if not ok then
        log("command %s crashed: %s", cmd, tostring(r1))
        return false, "E_BAD_ARGS", tostring(r1)
    end
    if not r1 then log("command %s -> %s %s", cmd, tostring(r2), tostring(r3)) end
    return r1, r2, r3, r4
end

-- want_signals: compute live.signal (mapping editor / debug page open)
-- want_conditions: 条件页打开，采样全部条件并更新 live.cond
function SKS.set_ui_open(open, want_signals, want_conditions)
    open = open and true or false
    NativeSignals.viewing = open and want_signals == true
    if state.runtime.ui_open ~= open then state.runtime.ui_open = open; bump("runtime") end
    C.want_signals = want_signals and true or false
    C.want_conditions = open and want_conditions == true
end

-- ---------------------------------------------------------------- init / hooks
-- adapter: the game adapter (ShapeKeySystem_Games/<Game>/Adapter.lua). Its init runs first: when it
-- returns false, reason (a type it needs is missing), nothing else starts and the data folder is
-- not touched. Returns true, or false, reason.
function SKS.init(adapter)
    -- the language before the adapter's init: a failed init returns a message for the menu
    local saved = U.load_json(SETTINGS_PATH)
    if type(saved) == "table" then I18n.set(saved.language) end
    ActorInstances.init(adapter)
    Actors.init(adapter)
    if Actors.enabled() then
        ActorInstances.faces = Actors.instance_faces
        ActorInstances.faces_rev = function() return Actors.rev end
    end
    for k in pairs(selections) do selections[k] = nil end
    C.sel_actor, C.actor_choices = nil, {}
    -- 后台也用同一份手选记录，切走时角色继续按当前配置写入。
    C.wanted, C.auto_groups = {}, nil
    ActorInstances.identify = function(actor, parts, binding)
        local s = actor and selections[actor]
        if s and s.sculpt then return nil end
        return Identify.binding(binding, parts, C.wanted_groups(actor or ""))
    end
    ActorInstances.selection = function(actor, parts, binding)
        local s = selections[actor]
        local choice = C.actor_choice(actor, parts)
        if not s and not choice then return nil end
        local profile = choice and choice.profile and C.picked_profile(choice, binding, C.outfit_key(parts))
        return { sculpt = s and s.sculpt, folder = s and s.folder, groups = s and s.groups,
                 profile = profile, manual = choice and choice.sculpt },
            C.picked_sculpt(choice)
    end
    if adapter.init then
        local ok, why = adapter.init({ release = SKS.on_release, segment = SKS.on_segment, rebuilt = SKS.on_rebuilt,
                                       menu = SKS.on_menu, preview = SKS.on_preview, skip_end = SKS.on_skip_end })
        if ok == false then return false, why end
    end
    SKS.adapter = adapter
    state.runtime.game = adapter.name   -- shown under 运行环境
    Writer.adapter = adapter
    Scene.adapter, Guard.adapter, Presets.adapter, Profile.adapter, X.adapter = adapter, adapter, adapter, adapter, adapter
    Proc.adapter = adapter
    -- no raw channels: rigs read nothing from the game; sculpt, presets and the external API still write
    state.expression.no_signals = adapter.raw == nil
    Cnd.install(adapter.conditions)
    Trail.open()
    load_settings()
    if not I18n.set(cfg.language) then cfg.language = "zh"; I18n.set("zh") end
    Playback.init(adapter, log, function() return C.prog and C.prog.params or {} end, function()
        return C.prog, Profile.signals.list, state.expression.channels,
            state.mapping.rev .. ":" .. state.expression.rev .. ":" .. state.scene.rev
    end)
    if hotkey_migrated_now then
        notice("info", "打开面板的按键改成了 Delete（End 是游戏的暂停键，Home 和 ArmorVariantManager 冲突），可在设置里修改")
        save_soon()
    end
    cfg.sculpt_max = Sculpt.set_max(cfg.sculpt_max)
    sanitize_procedural()
    Proc.seed(os.time())
    Proc.configure(cfg.procedural)
    Names.load_aliases()
    Labels.load()
    Mocap.load()
    Drivers.cond_value = function(id)
        if not C.cond_live then return 0 end
        local v = Cnd.V[id]
        if v == true then return 1 end
        return type(v) == "number" and v or 0
    end
    Drivers.cond_known = function(id) return next(Cnd.defs) == nil or Cnd.defs[id] ~= nil end
    if type(cfg.drivers) ~= "string" then cfg.drivers = "" end
    if type(cfg.drivers_enabled) ~= "boolean" then cfg.drivers_enabled = true end
    local driver_set, drivers_on = Drivers.start(cfg.drivers)
    if drivers_on == false then cfg.drivers_enabled = false; save_soon() end
    if driver_set ~= cfg.drivers then cfg.drivers = driver_set; save_soon() end
    Drivers.config().enabled = cfg.drivers_enabled
    if adapter.face_mirror then
        state.face_mirror = adapter.face_mirror.view
        adapter.face_mirror.attach({ stable = function() return C.last_gate == "stable" end,
                                     root = adapter.primary_root, log = log })
    end
    local sig = Profile.load_signals()
    C.inv_full = 1 / sig.full
    for _, s in ipairs(sig.list) do
        for _, k in ipairs(Profile.signal_keys(s)) do C.dict_params[#C.dict_params + 1] = k end
    end
    Profile.load_all()
    load_sculpt_presets()
    CondExpr.load_all()
    if cfg.conditions ~= "" then CondExpr.select(cfg.conditions) end
    build_settings_state(); build_eyes_state(); build_presets_state(); build_procedural_state()
    C.build_cond_state()
    -- the profile chosen last may have left with its mod: nothing to report, ARKit takes over
    if cfg.profile ~= "arkit" and not Profile.registry[cfg.profile] then
        log("profile %s is gone, using arkit", tostring(cfg.profile))
        cfg.profile = "arkit"
        save_soon()
    end
    local ok, code, msg = apply_profile(cfg.profile, false)
    if not ok and cfg.profile ~= "arkit" then
        notice("warn", I18n.f("表情配置加载失败，改用 ARKit：%s", I18n.tr(tostring(msg))))
        ok, code, msg = apply_profile("arkit", false)
        if ok then cfg.profile = "arkit" end
    end
    if not ok then
        notice("error", I18n.f("没有可用的表情配置：%s %s", tostring(code), I18n.tr(tostring(msg))))
    end
    if not U.load_json(SETTINGS_PATH) then save_now() end
    C.saved_gains = gains_of(cfg.expression)
    C.publish_api()
    return true
end

-- skip / stop / unload (pre-hook): let go before the game destroys the cutscene actors
function SKS.on_release(reason)
    -- MH Wilds calls requestStop on every monster hit, cutscene or not (HP loss from equipment
    -- skills does not); releasing there blanked the face for a full rescan delay. With no
    -- cutscene and only the master hunter driven nothing is torn down, so stop / skip are ignored.
    -- unload still releases: it follows a cutscene while the gate already reads stable, with the
    -- cutscene copy still driven.
    if reason ~= "unload" and C.last_gate == "stable" then
        local all_primary = true
        for _, r in ipairs(C.rigs) do if not r.primary then all_primary = false end end
        -- 每次受击都会走到这里：不写日志，直接返回
        if all_primary then return false end
    end
    Trail.event("hook %s (cs active %s, released %s, rigs %d)", tostring(reason), tostring(CS.active), tostring(CS.released), #C.rigs)
    zero_ready_targets(reason)   -- the meshes are still valid in the pre-hook
    local skipping = SKS.adapter.segment_settle and CS.active and (reason == "requestSkip" or reason == "execSkip")
    if skipping then
        if not CS.released then ActorInstances.save_segment() end
    else
        ActorInstances.forget_segment()
    end
    CS.skipping, CS.finished, CS.retry = skipping, nil, nil
    CS.released, CS.released_at = true, C.frame
    CS.status = tostring(reason) .. ": released until the next segment"
    drop_rigs("cutscene " .. tostring(reason), nil)
    C.scan_at = {}
    -- in case the game never reports the cutscene as busy afterwards
    if not CS.active then request_rescan(Guard.SETTLE_FRAMES * 4) end
    return true
end

function SKS.on_skip_end(name)
    if CS.released and CS.skipping and not CS.finished then CS.finished = name end
end

-- a cutscene segment starts (pre-hook)
function SKS.on_segment(index)
    Trail.event("hook segment(%s) (cs active %s, released %s, rigs %d)", tostring(index), tostring(CS.active), tostring(CS.released), #C.rigs)
    if SKS.adapter.segment_settle and CS.active and not CS.released then ActorInstances.save_segment() end
    CS.skipping, CS.finished, CS.retry = nil, nil, nil
    zero_ready_targets("segment start")
    CS.seg, CS.seg_t0, CS.released, CS.scanned = index, C.frame, false, false
    drop_rigs("cutscene segment " .. tostring(index), nil)
    C.scan_at = {}
end

-- other_root: transform address of another hunter whose equipment was rebuilt (other players and
-- the hunters in the gathering hub). In stable gameplay only the rigs on that hunter are let go,
-- the master hunter keeps driving and nothing runs a full GC; one rescan follows the last of a
-- burst (a hub fills with hunters over several seconds).
function SKS.on_rebuilt(other_root)
    if other_root and C.last_gate == "stable" and not C.menu and not C.preview_open and not C.cs_scene_search then
        local light = true
        for i = #C.rigs, 1, -1 do
            local r = C.rigs[i]
            if not r.primary and r.parent and root_address(r.parent) == other_root then
                if not retire_rig(i, r.label .. ": equipment rebuilt") then light = false; break end
            end
        end
        if light then
            local search = SKS.adapter and SKS.adapter.actor_search
            if search and search.changed then search.changed() end
            C.other_rebuilt_at = C.other_rebuilt_at or C.frame
            C.other_scan_at = C.frame + Guard.SETTLE_FRAMES
            return
        end
    end
    local search = SKS.adapter and SKS.adapter.actor_search
    if search then search.rebuilt() end
    ActorInstances.release("actor lifecycle changed")
    Actors.clear(); Scene.override = nil; C.actors_at = C.frame
    Trail.event("hook rebuilt (rigs %d)", #C.rigs)
    if #C.rigs > 0 then drop_rigs("equipment rebuilt", Guard.SETTLE_FRAMES)
    else C.scan_after_frame = C.frame + Guard.SETTLE_FRAMES; request_rescan(Guard.SETTLE_FRAMES) end
end

-- display name of a raw channel value (a `p` node), nil when the game has no such channel
function SKS.raw_label(v)
    local raw = SKS.adapter.raw
    local key = raw and raw.parse(v)
    return key ~= nil and raw.label(key) or nil
end

-- debug: run the blendshape hash-table probe on the next stable frame
function SKS.request_probe() C.probe_pending = true end

-- title / save-select GUI opened or closed: the preview characters are (re)built around it.
-- Only a flag here: the game may call these many times per frame (a hook that dropped refs and
-- ran a full GC on every call froze the title screen). tick() handles
-- the flag at most once per frame and only when it changes.
function SKS.on_menu(name, open)
    C.menu_event = name .. (open and " open" or " close")
end

-- the preview character screen (guild card) opened or closed
function SKS.on_preview(open)
    if C.preview_open == open then return end   -- repeated calls: nothing new
    C.preview_open = open
    if open then request_rescan(10, 30, 60, 120, 240, 480) else request_rescan(5, 60) end
end

function SKS.shutdown()
    -- 优先恢复骨骼与混合率，其他模块清理异常不能遗留游戏动画状态。
    FaceHold.release(true)
    ActorInstances.release("脚本重置")
    NativeSignals.finish("脚本重置")
    Playback.stop(true, "脚本重置，录制播放已停止")
    Trail.event("script reset")
    C.unpublish_api()
    if SKS.adapter.strict_bounds and Scene.runtime_signature(Scene.primary_root()) ~= C.sig then
        drop_rigs("shutdown after rebuild", nil)
    end
    for _, r in ipairs(C.rigs) do
        for _, t in ipairs(r.targets) do
            if t.stable >= Guard.STABLE_FRAMES and Guard.mesh_ready(t.mesh) then Writer.zero_target(t) end
        end
    end
    C.flush_sculpt()
    zero_sculpt()
    if C.save_at then save_now() end
    Mocap.flush()
    Drivers.flush()
    if SKS.adapter.face_mirror then SKS.adapter.face_mirror.shutdown() end
end

-- Optional pre-animation/render preparation uses the current scan only; it keeps no second
-- target cache and never touches a mesh after a changed signature.
function SKS.prepare_targets()
    ActorInstances.prepare()
    local A = SKS.adapter
    if not A.prepare_mesh or not cfg.enabled or #(C.instances or {}) == 0 then return end
    local changed = Scene.runtime_signature(Scene.primary_root()) ~= C.sig
    if changed then
        drop_rigs("preparation after rebuild", Guard.SETTLE_FRAMES)
        return
    end
    for _, part in ipairs(C.instances) do
        if Guard.mesh_ready(part.mesh) then A.prepare_mesh(part.mesh) end
    end
end

-- ---------------------------------------------------------------- conditional expressions
-- CondExpr.lua / Conditions.lua. The binding in effect names the set ("conditions"); without one
-- the global settings.conditions is used. Edits go to a working copy until cond_save.

function C.build_cond_state()
    local cs = state.conditions
    local sets = {}
    for i, e in ipairs(CondExpr.list) do sets[i] = { id = e.id, name = e.name, source = e.source } end
    cs.sets = sets
    local cur = CondExpr.current
    cs.current = cur and { id = cur.id, name = cur.name, source = cur.source, dirty = cur.dirty,
                           data = U.copy(cur.data) } or nil
    local defs = {}
    for i, d in ipairs(Cnd.order) do
        defs[i] = { id = d.id, label = d.label, kind = d.kind, options = d.options, min = d.min, max = d.max,
                    hidden = d.hidden, category = d.category }
    end
    cs.defs = defs
    local b = C.binding
    cs.binding_name = b and b.data and b.data.conditions or nil
    cs.binding_part = b and b.part or nil
    cs.global_name = cfg.conditions ~= "" and cfg.conditions or nil
    -- the edited character's own pick (C.picked_conditions is set further down, before any call)
    cs.picked_name = C.picked_conditions and C.picked_conditions() or nil
    bump("conditions")
    if C.update_touch_map then C.update_touch_map() end   -- a set may carry its own interactions
end

-- live values for the panel (only while it is open)
live.cond = { values = {}, status = {}, status_by = {}, playing = nil, alpha = {}, sampled = false }
function C.update_cond_live()
    local lc = live.cond
    for k in pairs(lc.values) do lc.values[k] = nil end
    for k, v in pairs(Cnd.V) do lc.values[k] = v end
    for k in pairs(lc.status) do lc.status[k] = nil end
    for k, v in pairs(CondExpr.status) do lc.status[k] = v end
    for k in pairs(lc.status_by) do lc.status_by[k] = nil end
    for k, v in pairs(CondExpr.status_by) do lc.status_by[k] = v end
    lc.playing = CondExpr.playing
    lc.playing_set = lc.playing_set or {}
    for k in pairs(lc.playing_set) do lc.playing_set[k] = nil end
    for _, id in ipairs(CondExpr.playing_set) do lc.playing_set[id] = true end
    for k in pairs(lc.alpha) do lc.alpha[k] = nil end
    local data = CondExpr.current and CondExpr.current.data
    if data then for id in pairs(data.clips) do lc.alpha[id] = CondExpr.alpha(id) end end
    lc.sampled = C.cond_live == true
end

-- the set picked by hand for the edited character, used when its binding names none: the
-- character's own pick, else the global one (characters never picked for, games without characters)
local function picked_conditions()
    local actor = edited_actor()
    local by = cfg.conditions_by_actor
    local v = actor ~= "" and type(by) == "table" and by[actor] or nil
    if type(v) ~= "string" then v = cfg.conditions end
    return v ~= "" and v or nil
end
C.picked_conditions = picked_conditions

-- a pick in the panel: the edited character's own, or the global one without characters
local function remember_conditions(id)
    local actor = edited_actor()
    if actor == "" then
        cfg.conditions = id
    else
        if type(cfg.conditions_by_actor) ~= "table" then cfg.conditions_by_actor = {} end
        cfg.conditions_by_actor[actor] = id
    end
    save_soon()
end

function C.select_conditions()
    local b = C.binding
    local want = b and b.data and b.data.conditions or picked_conditions()
    local cur = CondExpr.current
    local cs = state.conditions
    if cs.binding_name ~= (b and b.data and b.data.conditions or nil) or cs.binding_part ~= (b and b.part or nil) then
        C.build_cond_state()                        -- the binding in effect changed
    end
    if cur and cur.dirty then return end            -- never drop unsaved edits
    if want then
        if not cur or cur.id ~= want then
            if not CondExpr.select(want) then
                local key = "cond:" .. want
                if not C.warned[key] then C.warned[key] = true; notice("warn", I18n.f("条件规则配置不存在：%s", want)) end
            end
            C.build_cond_state()
        end
    elseif cur then
        CondExpr.current = nil
        CondExpr.reset()
        C.build_cond_state()
    end
end

function cmds.cond_select(a)
    if a.name == nil or a.name == "" then
        if CondExpr.current and CondExpr.current.dirty and not a.discard then return false, "E_BAD_ARGS", "unsaved edits" end
        CondExpr.current = nil; CondExpr.reset()
        if not (C.binding and C.binding.data and C.binding.data.conditions) then remember_conditions("") end
    else
        if CondExpr.current and CondExpr.current.dirty and CondExpr.current.id ~= a.name and not a.discard then
            return false, "E_BAD_ARGS", "unsaved edits"
        end
        if CondExpr.current and CondExpr.current.id ~= a.name then CondExpr.current = nil end
        if not CondExpr.select(a.name) then return false, "E_NOT_FOUND", "condition set not found: " .. tostring(a.name) end
        if not (C.binding and C.binding.data and C.binding.data.conditions) then remember_conditions(CondExpr.current.id) end
    end
    C.build_cond_state()
    return true
end

function cmds.cond_new(a)
    if type(a.name) ~= "string" then return false, "E_BAD_ARGS", "name" end
    local ok, code, msg = CondExpr.new_set(a.name)
    if not ok then return false, code, msg end
    C.build_cond_state()
    return true
end

function cmds.cond_edit(a)
    local ok, code, msg = CondExpr.edit(a.data)
    if not ok then return false, code, msg end
    C.update_touch_map()
    Sculpt.mark_dirty()
    C.build_cond_state()
    return true
end

-- a sculpt preset's non-zero values into one clip of the working copy
function cmds.cond_import_sculpt(a)
    if type(a.clip) ~= "string" or type(a.name) ~= "string" then return false, "E_BAD_ARGS", "clip, name" end
    local e = Presets.find_sculpt(a.name, a.folder or current_folder(), nil, true)
    if not e then return false, "E_NOT_FOUND", "sculpt preset not found: " .. tostring(a.name) end
    -- group / option: one option of a key group (name or 1-based index) instead of the whole preset
    local values, g, o = e.values, nil, nil
    if a.group ~= nil then
        for i, x in ipairs(e.key_groups or {}) do if x.name == a.group or i == a.group then g = x end end
        if not g then return false, "E_NOT_FOUND", "key group not found: " .. tostring(a.group) end
        for i, x in ipairs(g.options) do if x.name == a.option or i == a.option then o = x end end
        if not o then return false, "E_NOT_FOUND", "key group option not found: " .. tostring(a.option) end
        values = o.values
    end
    local ok, code, msg, n = CondExpr.import_values(a.clip, values)
    if not ok then return false, code, msg end
    if n > 0 then
        C.update_touch_map()
        Sculpt.mark_dirty()
    end
    C.build_cond_state()
    if o then
        notice("info", I18n.f("已从捏脸配置「%s」的键组「%s」选项「%s」导入 %d 个形态键", e.name, g.name, o.name, n))
    else
        notice("info", I18n.f("已从捏脸配置「%s」导入 %d 个形态键", e.name, n))
    end
    return true, nil, nil, { count = n }
end

function cmds.cond_save(a)
    local ok, code, msg, res = CondExpr.save(a.as_name)
    if not ok then return false, code, msg end
    if not (C.binding and C.binding.data and C.binding.data.conditions) then remember_conditions(res.id) end
    C.build_cond_state()
    notice("info", I18n.f("已保存条件规则：%s", CondExpr.current.name))
    return true, nil, nil, res
end

function cmds.cond_revert()
    CondExpr.revert()
    C.build_cond_state()
    return true
end

-- force one clip to play (panel preview); nil stops the preview
function cmds.cond_preview(a)
    CondExpr.preview = (type(a.clip) == "string" and a.clip ~= "") and a.clip or nil
    return true
end

-- ---------------------------------------------------------------- face interactions (Touch.lua)
-- mapping: the condition set's "interactions" section, zones it leaves out auto-detected from
-- the worn keys
function C.update_touch_map()
    local names = {}
    for i, k in ipairs(Sculpt.K.keys) do names[i] = k.name end
    local m = Touch.detect(names)
    local data = CondExpr.current and CondExpr.current.data
    local own = data and type(data.interactions) == "table" and data.interactions or nil
    if own then
        for _, z in ipairs({ "forehead", "cheek", "eye" }) do
            if type(own[z]) == "table" and type(own[z].values) == "table" and next(own[z].values) then m[z] = own[z] end
        end
        if type(own.mouth) == "table" then
            for _, d in ipairs({ "left", "right", "up", "down" }) do
                if type(own.mouth[d]) == "table" and next(own.mouth[d]) then m.mouth[d] = own.mouth[d] end
            end
        end
    end
    Touch.set_map(m)
    local z = {}
    for _, k in ipairs({ "forehead", "cheek", "eye" }) do z[k] = next(m[k].values) ~= nil end
    z.mouth = next(m.mouth.left) ~= nil or next(m.mouth.right) ~= nil or next(m.mouth.up) ~= nil or next(m.mouth.down) ~= nil
    state.touch.zones = z
    state.touch.map = U.copy(m)
    bump("touch")
end

function cmds.touch_poke(a)
    if type(a.zone) ~= "string" then return false, "E_BAD_ARGS", "zone" end
    return true, nil, nil, { played = Touch.poke(a.zone) }
end

-- x, y in -1..1 (viewer's right / down); call every frame while dragging
function cmds.touch_drag(a)
    local x, y = tonumber(a.x), tonumber(a.y)
    if not x or not y then return false, "E_BAD_ARGS", "x, y" end
    Touch.drag(U.clamp(x, -1, 1), U.clamp(y, -1, 1))
    return true
end

function cmds.touch_release()
    Touch.release()
    return true
end

-- ---------------------------------------------------------------- public API for other plugins
-- _G.ShapeKeySystemAPI (docs/plans/shape-key-system-api.md §11). Values override the expression
-- and sculpt layers; each set() is a lease (External.lua). Writes still go through the same
-- warm-up / cutscene / rebuild guards as everything else: nothing here touches the engine.

-- expression slot for an external key name: canonical name, else the profile's alias index
function C.resolve_slot(name)
    local prog = C.prog
    if not prog then return nil end
    local s = prog.slot_of[name]
    if s then return s end
    local ok, m = pcall(Names.match, C.index, name)
    return ok and m or nil
end

function C.build_external_state()
    local ex = state.external
    local held, by = {}, {}
    for k, e in pairs(Ext.entries) do
        held[#held + 1] = { name = e.name, owner = e.owner, value = e.value }
        by[k] = e.owner
    end
    table.sort(held, function(a, b) return a.name < b.name end)
    ex.held, ex.by_norm = held, by
    bump("external")
end

local listeners = { scan = {}, selection = {} }
local listener_seq = 0
function C.fire(event, ...)
    local l = listeners[event]
    if not l then return end
    for id, fn in pairs(l) do
        local ok, e = pcall(fn, ...)
        if not ok then log("API listener %s/%s failed: %s", event, tostring(id), tostring(e)) end
    end
end

local PUB = { version = "1.1", plugin_version = Version.number }   -- version = this API

local function bad(msg) return false, "E_BAD_ARGS", msg end
local function check_owner(owner)
    return type(owner) == "string" and owner ~= "" and #owner <= 64
end

-- set(owner, name, value, opts?) -> ok, err, msg.  opts.ttl: seconds the value stays without a
-- new set (default 0.5, 0 = until release, max 60). value is clamped to 0..settings.sculpt_max.
function PUB.set(owner, name, value, opts)
    if not check_owner(owner) then return bad("owner: non-empty string up to 64 chars") end
    if type(name) ~= "string" or name == "" then return bad("name: string") end
    if SKS.adapter.channel_writable and not SKS.adapter.channel_writable(name) then
        return bad("channel is read-only or unresolved")
    end
    value = tonumber(value)
    if not value or value ~= value then return bad("value: number") end
    local ttl = Ext.DEFAULT_TTL
    if type(opts) == "table" and opts.ttl ~= nil then
        ttl = tonumber(opts.ttl)
        if not ttl or ttl < 0 then return bad("opts.ttl: number >= 0") end
        ttl = math.min(ttl, Ext.MAX_TTL)
    end
    value = U.clamp(value, 0, Sculpt.RANGE[2])
    local old = Ext.get(name)
    local structural = Ext.set(owner, name, value, ttl)
    if structural or old ~= value then Sculpt.mark_dynamic() end
    if structural then C.build_external_state() end
    return true
end

-- release(owner, name): give the key back to expression / sculpt
function PUB.release(owner, name)
    if not check_owner(owner) or type(name) ~= "string" then return bad("owner, name") end
    if Ext.release(owner, name) then Sculpt.mark_dynamic(); C.build_external_state() end
    return true
end

function PUB.release_all(owner)
    if not check_owner(owner) then return bad("owner") end
    if Ext.release_all(owner) > 0 then Sculpt.mark_dynamic(); C.build_external_state() end
    return true
end

-- value written (or about to be written) for a key, and who controls it:
-- returns value, controller ("external:<owner>" | "expression" | "sculpt") or nil when unknown
function PUB.get(name)
    if type(name) ~= "string" then return nil end
    local xv, owner = Ext.get(name)
    if xv ~= nil then return xv, "external:" .. owner end
    local s = C.resolve_slot(name)
    if s and live.weight[s] ~= nil and #C.rigs > 0 then return live.weight[s], "expression" end
    local k = Sculpt.K.by_name[name]
    if not k then
        local n = Ext.norm(name)
        for _, kk in ipairs(Sculpt.K.keys) do if Ext.norm(kk.name) == n then k = kk; break end end
    end
    if k then return k.value, (k.owner == "expression") and "expression" or "sculpt" end
    return nil
end

-- every shape key on the worn parts (merged by name), after the latest scan:
-- { {name, parts = {ids}, value, controller, expression = bool} }
function PUB.channels()
    local out = {}
    for _, k in ipairs(Sculpt.K.keys) do
        local v, ctl = PUB.get(k.name)
        local parts = {}
        for i, p in ipairs(k.parts) do parts[i] = p end
        out[#out + 1] = { name = k.name, raw_name = k.raw_name, label = k.display_label, parts = parts, value = v, controller = ctl,
                          expression = k.owner == "expression" }
    end
    return out
end

-- on("scan", fn) -> id: fn() after every scan (equipment change, rescan); on("selection", fn):
-- fn(info) when a pick takes effect on the edited character (select_sculpt). off(id) removes it.
function PUB.on(event, fn)
    if not listeners[event] or type(fn) ~= "function" then return nil end
    listener_seq = listener_seq + 1
    listeners[event][listener_seq] = fn
    return listener_seq
end

function PUB.off(id)
    for _, l in pairs(listeners) do l[id] = nil end
end

function PUB.is_ready() return #Sculpt.K.keys > 0 end

-- ---- sculpt configs and key groups per character (v1.1)
local function known_actor(id)
    if Actors.has(id) then return true end
    for _, k in ipairs(SKS.adapter and SKS.adapter.actor_ids or {}) do if k == id then return true end end
    return false
end

-- opts.actor: a character id from actors() / actor_of(); nil = the character being edited.
-- Returns the id ("" for games with one character), or nil, error code, message.
local function actor_arg(opts)
    local a = type(opts) == "table" and opts.actor or nil
    if not Actors.enabled() then
        if a == nil or a == "" then return "" end
        return nil, "E_NOT_FOUND", "this game has one character: leave opts.actor out"
    end
    if a == nil then return Actors.selected end
    if a == "" and SKS.adapter.legacy_actor_id then return SKS.adapter.legacy_actor_id end
    if type(a) ~= "string" or a == "" then return nil, "E_BAD_ARGS", "opts.actor: character id string" end
    if not known_actor(a) then return nil, "E_NOT_FOUND", "unknown character: " .. a end
    return a
end

local function folder_arg(opts)
    local f = type(opts) == "table" and opts.folder or nil
    if f ~= nil and (type(f) ~= "string" or f == "") then return false end
    return true, f
end

local function live_actor(actor)
    return actor == C.sel_actor and actor == edited_actor() and #Sculpt.K.keys > 0
end

-- the edited character takes a pick now when its keys are there, others at their next scan
local function settle(actor)
    ActorInstances.refresh_soon()
    return live_actor(actor) and apply_selection(false) or false
end

local function forced(opts) return type(opts) == "table" and opts.force == true end

-- select_sculpt(owner, name, opts?) -> ok, err, msg, {applied}. Loads a sculpt config for a
-- character (opts.actor) like 加载 in the panel; opts.folder: a model folder, else the character's
-- own folder, then the general configs, then any folder. Picking the config already picked keeps
-- the user's edits unless opts.force. Earlier key group picks for that character are dropped.
function PUB.select_sculpt(owner, name, opts)
    if not check_owner(owner) then return bad("owner: non-empty string up to 64 chars") end
    if type(name) ~= "string" or name == "" then return bad("name: sculpt config name") end
    local fok, folder = folder_arg(opts)
    if not fok then return bad("opts.folder: string") end
    local actor, code, msg = actor_arg(opts)
    if not actor then return false, code, msg end
    if not Presets.find_sculpt(name, folder, nil, folder == nil) then
        return false, "E_NOT_FOUND", "sculpt preset not found: " .. name
    end
    local s = selections[actor]
    if s and s.sculpt == name and s.folder == folder and not forced(opts) then
        s.owner = owner
        return true, nil, nil, { applied = false, unchanged = true }
    end
    s = { actor = actor, owner = owner, sculpt = name, folder = folder, groups = {}, sculpt_pending = true }
    selections[actor] = s
    return true, nil, nil, { applied = settle(actor) }
end

-- select_group_option(owner, group, option, opts?) -> ok, err, msg, {applied}. group: key group
-- name or 1-based index; option: option name, 1-based index, or 0 = none. Checked against the
-- edited character's groups when its keys are there; otherwise when it is applied.
function PUB.select_group_option(owner, group, option, opts)
    if not check_owner(owner) then return bad("owner: non-empty string up to 64 chars") end
    if not (type(group) == "string" and group ~= "") and not (math.type(group) == "integer" and group >= 1) then
        return bad("group: key group name or 1-based index")
    end
    if not (type(option) == "string" and option ~= "") and not (math.type(option) == "integer" and option >= 0) then
        return bad("option: option name, 1-based index or 0")
    end
    local actor, code, msg = actor_arg(opts)
    if not actor then return false, code, msg end
    local s = selections[actor]
    if live_actor(actor) then
        local g, c2, m2 = Sculpt.resolve_option(Sculpt.K.groups, group, option)
        if type(group) == "string" and not Sculpt.resolve_option(Sculpt.K.groups, group, 0) then
            local want = C.wanted[actor] or {}
            C.wanted[actor] = want
            want[group] = { option = option, scan = C.scans }
            -- another config has the group: the next scan switches to it
            if not C.hand_picked(C.parts) then
                local found = Identify.binding(C.found_binding, C.parts, C.wanted_groups(actor))
                if found and not (C.binding and C.binding.hit == found.hit) then request_rescan(1) end
            end
        elseif C.wanted[actor] then
            C.wanted[actor][group] = nil
        end
        if not g then return false, c2, m2 end
        -- kept by name, so it follows into other configs; other spellings of the group go
        for ref in pairs(s and s.groups or {}) do
            if ref ~= g.name and Sculpt.resolve_option(Sculpt.K.groups, ref, 0) == g then s.groups[ref] = nil end
        end
        group = g.name
    end
    if s and s.groups[group] == option and not forced(opts) then
        s.owner = owner
        return true, nil, nil, { applied = false, unchanged = true }
    end
    if not s then
        s = { actor = actor, groups = {} }
        selections[actor] = s
    end
    s.owner, s.groups[group], s.groups_dirty = owner, option, true
    return true, nil, nil, { applied = settle(actor) }
end

-- clear_selection(owner, opts?) -> ok. Ends this owner's picks for opts.actor (nil = every
-- character). Other characters go back to their binding's config at once; the edited one goes back
-- to it only when no one edited it since the pick, else it keeps the values on screen.
function PUB.clear_selection(owner, opts)
    if not check_owner(owner) then return bad("owner") end
    local only
    if type(opts) == "table" and opts.actor ~= nil then
        local code, msg
        only, code, msg = actor_arg(opts)
        if not only then return false, code, msg end
    end
    for actor, s in pairs(selections) do
        if s.owner == owner and (only == nil or only == actor) then
            selections[actor] = nil
            -- option picks alone: those groups go back to the option the config saved
            if live_actor(actor) and not s.sculpt then
                local was_dirty = Sculpt.is_dirty()
                local saved = C.sculpt_preset and C.sculpt_preset.key_groups or {}
                for ref in pairs(s.groups) do
                    local g = Sculpt.resolve_option(Sculpt.K.groups, ref, 0)
                    local kept = g and Sculpt.resolve_option(saved, g.name, 0)
                    if g then Sculpt.group_pick(g, kept and kept.value or 0) end
                end
                if not was_dirty then Sculpt.mark_saved() end
                build_sculpt_state()
            elseif live_actor(actor) and s.mark == Sculpt.edit_mark() then
                local b = C.binding
                local e = C.picked_sculpt(C.actor_choice(actor, C.parts))
                    or b and b.data and b.data.sculpt and Presets.find_sculpt(b.data.sculpt, b.folder)
                if e then Sculpt.apply_preset(e) else Sculpt.reset_all() end
                Sculpt.mark_saved()
                C.sculpt_preset, C.sculpt_preset_manual = e, false
                build_sculpt_state()
            end
        end
    end
    ActorInstances.refresh_soon()
    return true
end

-- selection(opts?) -> the pick for a character, or nil:
-- { owner, sculpt, folder, groups = {[group] = option}, pending = bool,
--   skipped = {groups the edited character's config lacks} }
function PUB.selection(opts)
    local actor = actor_arg(opts)
    local s = actor and selections[actor]
    if not s then return nil end
    local skipped = {}
    for g in (s.skipped or ""):gmatch("[^\n]+") do skipped[#skipped + 1] = g end
    return { owner = s.owner, sculpt = s.sculpt, folder = s.folder, groups = U.copy(s.groups),
             pending = s.sculpt_pending == true or s.groups_dirty == true, skipped = skipped }
end

-- the characters SKS can drive: { {id, name, player, edited, present, folder} }; one entry with
-- id "" for games with one character. folder: the model folder of its configs (while absent: the
-- adapter's model for the id, if it names one).
function PUB.actors()
    if not Actors.enabled() then
        return { { id = "", name = "", player = true, edited = true, present = #C.parts > 0, folder = primary_folder() } }
    end
    local out, seen = {}, {}
    for _, e in ipairs(Actors.list) do
        local edited = e.id == Actors.selected
        local info = not edited and ActorInstances.actor_info(e.id) or nil
        out[#out + 1] = { id = e.id, name = e.name, player = e.player, edited = edited, present = true,
                          folder = edited and primary_folder() or (info and info.folder) or nil }
        seen[e.id] = true
    end
    for _, id in ipairs(SKS.adapter and SKS.adapter.actor_ids or {}) do
        if not seen[id] then
            local ok, folder = pcall(Presets.model_of, id)
            out[#out + 1] = { id = id, name = armor_name(id) or id, player = false, edited = false, present = false,
                              folder = ok and folder or nil }
        end
    end
    return out
end

-- actor_of(x) -> character id or nil. x: a character id, a part ID or mesh path (games whose
-- adapter names the person from it), or a GameObject / Transform of the character (its root, head
-- or a part under the root; the character must be in the scene).
function PUB.actor_of(x)
    if not Actors.enabled() then return "" end
    if type(x) == "string" then
        if known_actor(x) then return x end
        local f = SKS.adapter.actor_of_part
        local ok, id = pcall(f or function() end, x)
        return ok and id or nil
    end
    if x == nil then return nil end
    return Actors.object_actor(x)
end

local function groups_out(groups)
    local out = {}
    for i, g in ipairs(groups or {}) do
        local options = {}
        for j, o in ipairs(g.options) do options[j] = o.name end
        out[i] = { name = g.name, value = g.value, options = options }
    end
    return out
end

-- sculpt_presets(folder?) -> { {name, folder, source, key_groups} }. folder given: that model's
-- configs and the general ones (folder nil); else every config. A user config hides a mod's of the
-- same name and folder.
function PUB.sculpt_presets(folder)
    if folder ~= nil and type(folder) ~= "string" then return nil, "E_BAD_ARGS", "folder: string" end
    local out, taken = {}, {}
    for _, e in ipairs(Presets.sculpt_list) do
        local k = (e.folder or "") .. "\0" .. e.name
        if not taken[k] and (folder == nil or e.folder == nil or e.folder == folder) then
            taken[k] = true
            out[#out + 1] = { name = e.name, folder = e.folder, source = e.source, key_groups = groups_out(e.key_groups) }
        end
    end
    return out
end

-- key_groups(opts?) -> { {name, value, options = {names}} }: a character's key groups (opts.actor)
-- with the option in effect (value, 0 = none). opts.sculpt (+ opts.folder): that config's groups
-- as saved instead.
function PUB.key_groups(opts)
    if type(opts) == "table" and opts.sculpt ~= nil then
        local fok, folder = folder_arg(opts)
        if type(opts.sculpt) ~= "string" or not fok then return nil, "E_BAD_ARGS", "opts.sculpt / opts.folder: string" end
        local e = Presets.find_sculpt(opts.sculpt, folder, nil, folder == nil)
        if not e then return nil, "E_NOT_FOUND", "sculpt preset not found: " .. opts.sculpt end
        return groups_out(e.key_groups)
    end
    local actor, code, msg = actor_arg(opts)
    if not actor then return nil, code, msg end
    if live_actor(actor) then return groups_out(Sculpt.K.groups) end
    local info = ActorInstances.actor_info(actor)
    if info then return groups_out(info.key_groups) end
    return nil, "E_NOT_SCANNED", "character not scanned yet"
end

-- publish: _G.ShapeKeySystemAPI, and run callbacks other plugins queued before SKS loaded
-- (_G.ShapeKeySystemAPI_pending = { fn, ... }, each called with the API table)
-- 仅开放角色当前模型实际绑定的表情通道。每次查询重新定位角色，避免沿用上一个编辑对象的配置。
function PUB.actor_expression(id)
    if not Actors.enabled() or type(id) ~= "string" or not known_actor(id) then return nil end
    local leases = ActorInstances.expression_leases
    local api = {actor = id}
    local allowed = {}
    function api.channels()
        local rig, prog
        if id == Actors.selected then
            for _, r in ipairs(C.rigs) do if r.primary then rig = r; break end end
            prog = C.prog
        else
            rig = ActorInstances.expression_rig(id)
            prog = rig and rig.prog
        end
        local list = {}
        allowed = {}
        if not rig or not prog then return list end
        for _, target in ipairs(rig.targets) do
            for _, slot in ipairs(target.slots) do
                local name = prog.names[slot]
                if name then
                    if not allowed[name] then
                        allowed[name] = {name = name, parts = {}}
                        list[#list+1] = allowed[name]
                    end
                    local parts = allowed[name].parts
                    parts[#parts+1] = target.name
                end
            end
        end
        return list
    end
    function api.get(name)
        local e = leases[id] and leases[id][name]
        if e then return e.value, "external:" .. e.owner end
        if id == Actors.selected then return PUB.get(name) end
    end
    function api.set(owner, name, value, opts)
        if not allowed[name] or not check_owner(owner) or type(value) ~= "number" or value ~= value then return false end
        local ttl = type(opts) == "table" and opts.ttl or Ext.DEFAULT_TTL
        if type(ttl) ~= "number" or not (ttl > 0 and ttl <= Ext.MAX_TTL) then return false end
        leases[id] = leases[id] or {}
        local e = leases[id][name] or {}
        if e.owner and e.owner ~= owner then return false end
        e.owner, e.value, e.expires = owner, U.clamp(value, 0, 1), clock() + ttl
        leases[id][name] = e
        return true
    end
    function api.release(owner, name)
        local e = leases[id] and leases[id][name]
        if e and e.owner == owner then leases[id][name] = nil end
    end
    function api.release_all(owner)
        for name in pairs(leases[id] or {}) do api.release(owner, name) end
    end
    return api
end

function C.publish_api()
    rawset(_G, "ShapeKeySystemAPI", PUB)
    local pending = rawget(_G, "ShapeKeySystemAPI_pending")
    rawset(_G, "ShapeKeySystemAPI_pending", nil)
    if type(pending) == "table" then
        for _, fn in ipairs(pending) do
            local ok, e = pcall(fn, PUB)
            if not ok then log("API ready callback failed: %s", tostring(e)) end
        end
    end
end

function C.unpublish_api()
    if rawget(_G, "ShapeKeySystemAPI") == PUB then rawset(_G, "ShapeKeySystemAPI", nil) end
end

SKS.public = PUB
SKS.log = log
return SKS
