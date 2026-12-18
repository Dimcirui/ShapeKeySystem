-- Independent actor programs, binding precedence and lifecycle with real Core evaluation/writes.
local M = require("ShapeKeySystem_Core.ActorInstances")
local Scene = require("ShapeKeySystem_Core.Scene")
local W = require("ShapeKeySystem_Core.Writer")
local X = require("ShapeKeySystem_Core.Expression")
local P = require("ShapeKeySystem_Core.Profile")
local Presets = require("ShapeKeySystem_Core.Presets")
local U = require("ShapeKeySystem_Core.Util")
local assertions = 0
local function check(value, message)
    assertions = assertions + 1
    assert(value, message)
    print("ok   [instances] " .. message)
end
local function call(self, name, ...) return self[name:match("^([%w_]+)")](self, ...) end
local actors, serial = {}, 100
local function actor(name, prefix, amount, yaw)
    serial = serial + 100
    local address = serial
    local mesh = {count = 4, length = 4, ready = true, values = {}, writes = 0}
    local names = {prefix.."mouth", prefix.."blink", prefix.."look", prefix.."size"}
    mesh.get_address = function() return address + 1 end
    mesh.get_BlendShapeChannelNum = function() return #names end
    mesh.get_BlendShapeChannelWeightCount = function(self) return self.count end
    mesh.get_ChannelWeightList = function() return {call = function() return mesh.length end} end
    mesh.get_MeshReady = function(self) return self.ready end
    mesh.get_BlendShapeEnable = function() return true end
    mesh.get_BlendShapeReleasedBuffers = function(self) return self.released or false end
    mesh.getBlendShapeChannelName = function(_, i) return names[i+1] end
    mesh.setBlendShapeChannelWeightParam = function(self, i, value)
        assert(i >= 0 and i < self.count and i < self.length and self.ready and not self.released)
        self.values[i], self.writes = value, self.writes+1
    end
    mesh.getBlendShapeChannelWeightParam = function(self, i) return self.values[i] or 0 end
    mesh.call = call
    local root = {version = name .. "-1", get_address = function() return address + 2 end}
    local tr = {parent = root, mouth = amount, blink = 1-amount, yaw = yaw}
    tr.get_address = function() return address end
    tr.get_GameObject = function() return {call = function(_, method)
        if method == "get_Name" then return name .. "_head" end
        if method:find("getComponent") then return mesh end
    end} end
    tr.call = call
    root.face, root.mesh, root.names = tr, mesh, names
    local fp = {}; for i, value in ipairs(names) do fp[i] = value end; table.sort(fp)
    root.fingerprint = U.fnv(table.concat(fp, "\n"))
    return root
end
local a, b = actor("leon", "A_", .2, 15), actor("ada", "B_", .8, 30)
actors = {a.face, b.face}
local enabled = true
local adapter = {id = "synthetic_instances", scoped_bindings = true, strict_bounds = true,
    rewrite_active_weights = true, raw = {parse = tonumber, label = tostring},
    primary_root = function() return ROOT end, is_face = function() return true end,
    face_root = function(face) return face.parent end, face_rank = function() return 1 end,
    signature = function(root) return root.version end,
    parts = function(root) return {root.face} end,
    part_id = function(tr) return tr.parent == a and "leon_head" or "ada_head" end,
    model_of = function(part) return part:match("^([^_]+)") end,
    representative_of = function(part) return part:match("^([^_]+)") end,
    additional_faces = function() return actors end,
    instances_ready = function() return enabled end,
    eye_joints = function(face) return {L = face, R = face} end,
    eye_angles = function(face) return face.yaw, 0 end,
    bind = function(face, keys) return {face = face, keys = keys} end,
    read = function(handle, values) for _, key in ipairs(handle.keys) do
        values[key] = key == 1 and handle.face.mouth or handle.face.blink
    end end,
    prepare_mesh = function(mesh) mesh.lod = 0 end}
Scene.adapter, W.adapter, X.adapter, P.adapter, Presets.adapter = adapter, adapter, adapter, adapter, adapter
P.load_signals({full = 1, signals = {{name = "jawOpen", raw = 1}, {name = "blink.L", raw = 2}}})
local function profile(id, prefix)
    json.dump_file("ShapeKeySystem/mods/profiles/"..id..".json", {schema = "sks.profile/1", channels = {
        {name = prefix.."mouth", group = "mouth", s = "jawOpen"},
        {name = prefix.."blink", group = "eye", s = "blink.L"},
        {name = prefix.."look", group = "gaze", eye = "L", axis = "yaw", sign = 1}}})
end
profile("profile_a", "A_"); profile("profile_b", "B_"); P.load_all()
local function own(root, name, id, neutral, gain)
    json.dump_file("ShapeKeySystem/mods/"..name.."/"..name..".json", {
        schema = "sks.binding/1", profile = id, fingerprints = {[name.."_head"] = root.fingerprint},
        gains = {master_gain = gain}, eyes = {neutral = {L = {yaw = neutral, pitch = 0}}}})
end
own(a, "leon", "profile_a", 15, .5); own(b, "ada", "profile_b", 20, 1)
local r = Presets.resolve_binding("leon_head", nil, a.fingerprint)
check(r.data.profile == "profile_a" and r.base == "leon", "the actor's model binding is found through its head part")
json.dump_file("ShapeKeySystem/mods/leon/leon_head.json", {profile = "legacy_part"})
r = Presets.resolve_binding("leon_head", nil, a.fingerprint)
check(r.data.profile == "profile_a", "a part file left by an earlier version is ignored")
json.dump_file("ShapeKeySystem/mods/leon/leon_head.json", {deleted = true})
local siblings = {{id = "leon_head", fingerprint = a.fingerprint}, {id = "leon_body", fingerprint = "body"}}
json.dump_file("ShapeKeySystem/mods/leon/leon.json", {profile = "legacy_wrong", fingerprints = {leon_body = "stale"}})
r = Presets.resolve_binding("leon_head", nil, a.fingerprint, siblings)
local warned = false
for _, entry in ipairs(r.chain) do warned = warned or entry.error ~= nil end
check(not r.hit and warned, "a mod binding stale for any worn part of the model is skipped")
json.dump_file("ShapeKeySystem/user/leon/leon.json", {profile = "user_choice"})
r = Presets.resolve_binding("leon_head", nil, a.fingerprint, siblings)
check(r.source == "user" and r.data.profile == "user_choice", "the user's model binding stays above the mod's")
json.dump_file("ShapeKeySystem/user/leon/leon.json", {deleted = true})
own(a, "leon", "profile_a", 15, .5)
check(not Presets.validate_binding({eyes = {neutral = {L = {yaw = math.huge}}}}), "non-finite neutral calibration is rejected")
local options = {enabled = true, cutscene_drive = true, profile = "profile_a", inv_full = 1,
    clamp = true, epsilon = .001, expression = {master_gain = 1, gaze_gain = 1, smoothing = 0,
    region_gains = {}, channel_gains = {}}, eyes = {full_deg = {yaw = 10, pitch = 10},
    neutral = {L = {yaw = 99, pitch = 0}, R = {yaw = 99, pitch = 0}}, invert = {}, sets = {}}}
M.init(adapter)
for frame = 1, 60 do M.tick(frame, options); M.prepare() end
check(#M.state.errors == 0 and #M.state.instances == 2, "two distinct instances are discovered")
check(M.state.instances[1].profile == "profile_a" and M.state.instances[2].profile == "profile_b", "each actor keeps its own compiled profile")
check(math.abs(a.mesh.values[0] - .1) < 1e-6 and math.abs(b.mesh.values[0] - .8) < 1e-6, "different source signals and gains reach only their own mesh")
check(math.abs(a.mesh.values[1] - .4) < 1e-6 and math.abs(b.mesh.values[1] - .2) < 1e-6, "actors do not copy the player's blink pulse")
check(a.mesh.values[2] == 0 and b.mesh.values[2] == 1, "bound neutral poses are isolated from player calibration and each other")
check(a.mesh.lod == 0 and b.mesh.lod == 0, "render preparation includes secondary instances")
local previous = a.mesh.writes
a.mesh.length = 0
M.tick(61, options)
check(a.mesh.writes == previous, "lost weight list blocks all writes")
a.mesh.length = 4
for frame = 62, 100 do M.tick(frame, options) end
check(a.mesh.writes > previous, "ready buffers warm up again after allocation returns")
previous = b.mesh.writes
b.version = "replaced"
M.tick(101, options)
check(b.mesh.writes == previous, "signature replacement releases actor before any weight write")
M.release("skip")
previous = a.mesh.writes
actors = {}
for frame = 102, 130 do M.tick(frame, options) end
check(a.mesh.writes == previous and #M.state.instances == 0, "skip/removal releases all old references")
actors = {a.face, b.face}
for frame = 131, 230 do M.tick(frame, options) end
check(#M.state.instances == 2, "new scene actors rebuild after lifecycle settling")
-- drivers of a character not being edited (Drivers.actor_values) land on that character's rigs
local Dr = require("ShapeKeySystem_Core.Drivers")
local norm = require("ShapeKeySystem_Core.External").norm
adapter.actor_of = function(face) return face.parent == a and "leon" or "ada" end
M.release("actor ids")
for frame = 300, 400 do M.tick(frame, options) end
Dr.actor_values.ada = { [norm("B_mouth")] = {name = "B_mouth", value = .3}, [norm("B_size")] = {name = "B_size", value = .7} }
for frame = 401, 440 do M.tick(frame, options) end
check(math.abs(b.mesh.values[0] - .3) < 1e-6 and math.abs(a.mesh.values[0] - .1) < 1e-6,
    "a driven profile channel overrides only its own character's computed value")
check(math.abs((b.mesh.values[3] or 0) - .7) < 1e-6, "a driven channel outside the profile is written directly")
Dr.actor_values.ada = nil
for frame = 441, 445 do M.tick(frame, options) end
check(math.abs(b.mesh.values[0] - .8) < 1e-6 and b.mesh.values[3] == 0, "without the driver both channels return to their own values")
-- a sculpt preset made on another part (its `target`) still reaches this character's parts
json.dump_file("ShapeKeySystem/mods/ada/sculpt/made_on_body.json", {schema = "sks.sculpt/1",
    name = "made_on_body", target = {part = "ada_body"}, values = {B_size = .6}})
json.dump_file("ShapeKeySystem/mods/ada/ada.json", {schema = "sks.binding/1", profile = "profile_b",
    sculpt = "made_on_body", fingerprints = {ada_head = b.fingerprint}, gains = {master_gain = 1},
    eyes = {neutral = {L = {yaw = 20, pitch = 0}}}})
Presets.load_sculpt()
M.release("sculpt preset")
for frame = 446, 520 do M.tick(frame, options) end
check(math.abs((b.mesh.values[3] or 0) - .6) < 1e-6, "a sculpt preset's target part does not limit which parts it reaches")
-- another plugin's pick (M.selection) replaces the binding's config for that character only,
-- with its key groups: the picked option over the saved one, the first group naming a key wins
json.dump_file("ShapeKeySystem/user/ada/sculpt/picked.json", {schema = "sks.sculpt/1", name = "picked",
    values = {B_size = .2}, key_groups = {
        {name = "G", value = 1, options = {{name = "big", values = {B_size = .9}}, {name = "mid", values = {B_size = .5}}}},
        {name = "Low", value = 1, options = {{name = "on", values = {B_size = .1}}}}}})
Presets.load_sculpt()
local sel = {sculpt = "picked", groups = {Low = 0}}
M.selection = function(actor) return actor == "ada" and sel or nil end
local leon_size = a.mesh.values[3]
local f = 1000
local function run(n) for _ = 1, n do f = f + 1; M.tick(f, options) end end
M.refresh_soon(); run(80)
check(math.abs((b.mesh.values[3] or 0) - .9) < 1e-6 and a.mesh.values[3] == leon_size,
    "a picked config and its saved key group option reach only that character")
sel = {sculpt = "picked", groups = {G = "mid", Low = 0}}
M.refresh_soon(); run(80)
check(math.abs((b.mesh.values[3] or 0) - .5) < 1e-6, "a picked option by name replaces the saved one")
sel = {sculpt = "picked", groups = {G = 0, Low = 1}}
M.refresh_soon(); run(80)
check(math.abs((b.mesh.values[3] or 0) - .1) < 1e-6, "option 0 frees the key; another group's option still holds it")
sel = {sculpt = "picked", groups = {G = 1, Low = 1}}
M.refresh_soon(); run(80)
check(math.abs((b.mesh.values[3] or 0) - .9) < 1e-6, "the first group naming a key wins")
local info = M.actor_info("ada")
check(info and info.folder == "ada" and info.key_groups[1].value == 1 and info.key_groups[2].value == 1,
    "actor_info lists the character's folder and the options in effect")
sel = nil
M.refresh_soon(); run(80)
check(math.abs((b.mesh.values[3] or 0) - .6) < 1e-6, "without a pick the binding's config comes back")
M.selection = nil
local real_read, reads = X.read, 0
X.read = function(...) reads = reads + 1; return real_read(...) end
for frame = 521, 524 do M.tick(frame, options) end
local every = reads
local before = a.mesh.values[0]
reads, options.expression_interval = 0, 2
for frame = 525, 528 do M.tick(frame, options) end
check(every > 0 and reads * 2 == every and a.mesh.values[0] == before,
    "actor interval 2 halves face reads and keeps the weights in between")
reads, options.expression_interval = 0, nil
local paused_rigs = {}
options.paused = function(rig) paused_rigs[rig] = true; return rig.targets[1] ~= nil and rig.targets[1].mesh == a.mesh end
for frame = 528, 528 do M.tick(frame, options) end
reads = 0
for frame = 529, 532 do M.tick(frame, options) end
check(reads == 4 and next(paused_rigs) ~= nil and a.mesh.values[0] == before,
    "a paused actor keeps its last weights and skips its face reads; the other keeps reading")
options.paused, reads = nil, 0
options.expression_enabled = false
for frame = 529, 531 do M.tick(frame, options) end
X.read, options.expression_enabled = real_read, nil
check(reads == 0 and (a.mesh.values[0] or 0) == 0, "expression off skips actor face reads and writes zero")
-- periodic scans: skipped while faces and settings are unchanged, in full otherwise
local scans, real_scan = 0, Scene.scan
Scene.scan = function(...) scans = scans + 1; return real_scan(...) end
M.refresh_soon(); run(2)
scans = 0; run(130)
check(scans == 0 and #M.state.instances == 2, "a periodic scan with unchanged faces and settings is skipped")
options.expression.master_gain = .9
run(61)
check(scans == 1, "a changed tuning scans again")
options.expression.master_gain = 1
run(61)
scans = 0
actors = {a.face}
run(61)
check(scans == 1 and #M.state.instances == 1, "a face leaving the scene scans again")
actors = {a.face, b.face}
run(61)
scans = 0; M.refresh_soon(); run(1)
check(scans == 1, "refresh_soon forces a full scan")
local tuned = 0
options.tuning = function() tuned = tuned + 1; return options.expression, options.eyes end
scans = 0; run(130)
options.tuning = nil
check(scans == 0 and tuned >= 2 and tuned <= 3, "tuning given as a function is read only when a scan is due")
local seen, repeated, real_load = {}, 0, U.load_json
U.load_json = function(path, ...)
    if seen[path] then repeated = repeated + 1 end
    seen[path] = true
    return real_load(path, ...)
end
Presets.forget_files()   -- 前面的扫描读过的文件不再沿用，这一次从盘上读
M.refresh_soon(); run(1)
U.load_json = real_load
check(next(seen) ~= nil and repeated == 0, "one scan reads each binding file once")
Scene.scan = real_scan
adapter.actor_of = nil
options.enabled = false
M.tick(532, options)
check(a.mesh.values[0] == 0 and b.mesh.values[0] == 0, "disable clears only valid owned weights in update")
check(#M.state.instances == 0, "disable releases independent instances")
M.init({id = "other_game"})
M.tick(533, options)
check(#M.state.instances == 0, "adapters without the capability do not scan or drive extra actors")
-- 同一配置只编译一次，之后的扫描共用
do
    local compiles, real_compile = 0, P.compile
    P.compile = function(...) compiles = compiles + 1; return real_compile(...) end
    options.enabled = true
    local registry, copy = P.registry, {}
    for k, v in pairs(registry) do copy[k] = v end
    P.registry = copy   -- a new list: the cache starts over
    M.init(adapter); M.refresh_soon()
    for frame = 900, 960 do M.tick(frame, options) end
    local first = compiles
    M.refresh_soon()
    for frame = 961, 963 do M.tick(frame, options) end
    check(first > 0 and first <= 2 and compiles == first, "a profile is compiled once and shared by later scans")
    P.compile, P.registry = real_compile, registry
    M.init(adapter)
    options.enabled = false
end
-- 定期复查：版本号和身份没变时不读角色列表、不序列化调参；调参版本一变，下次复查就完整比较
do
    options.enabled = true
    local rev, reads = 1, 0
    M.faces = function() reads = reads + 1; return actors end
    M.faces_rev = function() return 7 end
    options.tuning_rev = function() return rev end
    M.init(adapter); M.refresh_soon()
    for frame = 1000, 1060 do M.tick(frame, options) end
    local first = reads
    for frame = 1061, 1540 do M.tick(frame, options) end
    local idle = reads - first
    rev = 2
    for frame = 1541, 1601 do M.tick(frame, options) end
    local after = reads - first - idle
    M.refresh_soon(); M.tick(1602, options); M.tick(1603, options)
    local forced = reads - first - idle - after
    check(first == 1 and idle <= 1 and after == 1 and forced == 1,
        "the periodic check skips while nothing changed (one full check in ten), and a tuning edit or refresh_soon checks in full")
    M.faces, M.faces_rev, options.tuning_rev = nil, nil, nil
    M.init(adapter)
    options.enabled = false
end
-- 全场景搜索的检查缓存（Core/MotionScan）
do
    local MotionScan = require("ShapeKeySystem_Core.MotionScan")
    local function comp(addr) return {get_address = function() return addr end} end
    local list = {comp(1), comp(2), comp(3)}
    local arr = {call = function(_, name, i)
        if name == "get_Length" then return #list end
        return list[i + 1]
    end}
    local cache, checked, hits = MotionScan.new(), {}, {[2] = true}
    local function search(now)
        checked = {}
        MotionScan.each(cache, arr, function(c)
            local addr = c:get_address()
            checked[#checked + 1] = addr
            return hits[addr]
        end, now)
    end
    search(0); search(1); search(2)
    check(#checked == 3, "a component is checked again until it has missed three times")
    search(2.5)
    check(#checked == 3, "a miss is checked again until three seconds have passed")
    search(3.5)
    check(#checked == 1 and checked[1] == 2, "settled misses are skipped, hits are checked every time")
    hits[1] = true; search(4)
    check(#checked == 1, "a skipped component is not checked again before the recheck")
    search(10.5)
    check(#checked == 3, "every skipped component is checked once after ten seconds")
    hits[1] = nil; search(11)
    check(#checked == 2 and checked[1] == 1 and checked[2] == 2, "after the recheck the misses are skipped again")
    table.remove(list, 3); search(12)
    check(#checked == 2, "fewer components than before forgets every miss")
    MotionScan.each(cache, arr, function() error("boom") end, 13)
    search(14); search(15); search(16)
    check(#checked == 1 and cache.misses[1] == 3, "a check error does not count as a miss")
    MotionScan.reset(cache); search(17)
    check(#checked == 2, "reset forgets every miss")
    local line = MotionScan.report(cache, "test")
    check(line and line:find("^test: %d+ searches") and line:find("1 resets on fewer", 1, true) and MotionScan.report(cache, "test") == nil,
        "the stats line counts searches and resets, then starts over")
end
-- 插件列出的候选（Lua 数组）用同一份缓存规则
do
    local MotionScan = require("ShapeKeySystem_Core.MotionScan")
    local function comp(addr) return {get_address = function() return addr end} end
    local list, cache, checked = {comp(1), comp(2)}, MotionScan.new(), 0
    local function search(now)
        MotionScan.each_list(cache, list, function(c) checked = checked + 1; return c:get_address() == 2 end, now)
    end
    search(0); search(1); search(2); checked = 0; search(3.5)
    check(checked == 1, "a candidate list skips settled misses and checks hits every time")
end
-- 远处或画面外的其他角色暂停表情（Core/ActorView）
do
    local V = require("ShapeKeySystem_Core.ActorView")
    local function obj(x, y, z)
        local o = {pos = {x = x, y = y, z = z}}
        o.call = function(self, m) if m == "get_Position" then return self.pos end end
        return o
    end
    local player = obj(0, 0, 0)
    local function player_of() return player end
    local keep_draw, keep_imgui = rawget(_G, "draw"), rawget(_G, "imgui")
    local screen = {x = 960, y = 540}
    draw = {world_to_screen = function() return screen end}
    imgui = {get_display_size = function() return {x = 1920, y = 1080} end}
    V.reset(); V.distance, V.offscreen = 20, true
    local near, far = {face = obj(5, 0, 0)}, {face = obj(30, 0, 0)}
    check(not V.paused(near, 1, player_of) and V.paused(far, 1, player_of), "an actor beyond the distance pauses, a near one does not")
    check(math.abs((V.distance_of(near) or 0) - 5) < 1e-6 and math.abs((V.distance_of(far) or 0) - 30) < 1e-6,
        "the distance to the player is kept for each actor")
    screen = nil
    check(not V.paused(near, 1.05, player_of), "a result holds for the refresh interval")
    check(not V.paused(near, 1.2, player_of), "one sample off screen does not pause yet")
    check(V.paused(near, 1.4, player_of), "two samples off screen in a row pause")
    screen = {x = 1920 + 200, y = 540}
    check(not V.paused(near, 1.6, player_of), "a head within the screen margin counts as on screen")
    screen = {x = 960, y = 540}
    check(V.paused(far, 2, player_of), "distance still pauses an actor on screen")
    V.distance = 0
    check(not V.paused(far, 3, player_of), "distance 0 means no limit")
    draw = nil
    check(not V.paused(near, 4, player_of), "without a screen projection nothing pauses")
    draw = {world_to_screen = function() return nil end}
    near.face.call = function() error("gone") end
    V.paused(near, 5, player_of)
    check(not V.paused(near, 5.2, player_of), "an unreadable head position never pauses")
    V.offscreen = false
    check(not V.paused(far, 6, player_of), "both off: nothing pauses")
    V.distance, V.offscreen = 20, true
    draw, imgui = keep_draw, keep_imgui
end
print("ACTOR INSTANCE ASSERTIONS:", assertions)
print("ACTOR INSTANCE FAILS:", 0)
