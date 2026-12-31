-- ShapeKeySystem: drive additional actors with their own bindings, profiles and signal handles.
--
-- The player's editable profile stays in API.lua. Additional actors own their compiled program,
-- smoothing, eye settings and sculpt bases. Lifecycle events discard handles before actor teardown.
-- With Core/Actors.lua the faces are every character but the edited one (`M.faces`), and the
-- drivers of a rig's character (`Drivers.actor_values`) override its channels.
local U = require("ShapeKeySystem_Core.Util")
local L = require("ShapeKeySystem_Core.I18n")
local Scene = require("ShapeKeySystem_Core.Scene")
local Names = require("ShapeKeySystem_Core.Names")
local Profile = require("ShapeKeySystem_Core.Profile")
local Presets = require("ShapeKeySystem_Core.Presets")
local X = require("ShapeKeySystem_Core.Expression")
local Guard = require("ShapeKeySystem_Core.Guard")
local Writer = require("ShapeKeySystem_Core.Writer")
local Sculpt = require("ShapeKeySystem_Core.Sculpt")
local Blink = require("ShapeKeySystem_Core.Blink")
local Drivers = require("ShapeKeySystem_Core.Drivers")
local Ext = require("ShapeKeySystem_Core.External")
local Perf = require("ShapeKeySystem_Core.Perf")
local Trail = require("ShapeKeySystem_Core.Trail")
local M = { state = { rev = 0, instances = {}, errors = {} } }
M.faces = nil   -- function returning the faces to drive (API sets it with Core/Actors.lua)
M.faces_rev = nil   -- function returning a number that changes whenever M.faces may (Actors.rev)
-- function(actor) -> the sculpt config / key group options another plugin picked for that character
-- ({sculpt, folder, groups = {[group] = option}}) or nil; replaces the binding's choice here
M.selection = nil
local adapter, rigs, frame, next_scan = nil, {}, 0, 0
-- 上次完整扫描的输入（scan_key）。定期扫描时输入未变即跳过；释放、选择变化和部件失效时清空。
local scanned_key = nil
-- periodic check (M.tick): fresh = the last full check ran without errors and nothing asked for a
-- new one since
local quick_seen, checks, fresh = nil, 0, false
local auto_profiles, auto_registry, auto_count = {}, nil, 0

function M.init(game)
    adapter = game
    rigs, frame, next_scan, scanned_key, fresh = {}, 0, 0, nil, false
    M.state.instances, M.state.errors = {}, {}
    auto_profiles, auto_registry, auto_count = {}, nil, 0
end

function M.release(reason)
    rigs, scanned_key, M.scanned_frame, fresh = {}, nil, nil, false
    next_scan = frame + Guard.SETTLE_FRAMES
    M.state.instances, M.state.reason = {}, reason
    M.state.rev = M.state.rev + 1
end

-- 只保存标量。新片段必须重新找到同一角色、部件和通道布局，并通过完整缓冲区检查。
local segment
function M.forget_segment() segment = nil end

function M.save_segment()
    segment = { expires = frame + 150, meshes = {}, expected = {} }
    for _, rig in ipairs(rigs) do
        if rig.actor then segment.expected[rig.actor] = (segment.expected[rig.actor] or 0) + 1 end
        local function save(t)
            if t.addr and t.layout and t.stable >= Guard.STABLE_FRAMES then
                segment.meshes[t.addr] = { id = rig.id, sig = rig.psig, name = t.name, layout = t.layout, n = t.channels }
            end
        end
        for _, t in ipairs(rig.targets) do save(t) end
        for _, t in ipairs(rig.manual) do save(t) end
    end
end

function M.missing_copies(list)
    if not segment then return false end
    for actor, count in pairs(segment.expected) do
        local present = 0
        for _, entry in ipairs(list) do
            if entry.id == actor then present = entry.copies; break end
        end
        if present < count then return true end
    end
    return false
end

local function resume_target(rig, t)
    local old = segment and frame <= segment.expires and segment.meshes[t.addr]
    if old and old.id == rig.id and old.sig == rig.psig and old.name == t.name
        and old.layout == t.layout and old.n == t.channels and Guard.mesh_ready(t.mesh) then
        t.stable = Guard.STABLE_FRAMES
        segment.resumed = (segment.resumed or 0) + 1
    end
end

local function ready(options)
    if not adapter or not adapter.additional_faces then return false end
    if not options.enabled then return false end
    local allowed, in_cutscene = adapter.instances_ready(options.cutscene_drive)
    return allowed == true, in_cutscene == true
end

local function identity(rig)
    return tostring(rig.face:get_address()) .. ":" .. tostring(rig.parent:get_address())
end

-- the character's binding is its primary model's (Presets.primary_part), as for the edited one
local function binding_of(parts)
    local bindings, warnings = {}, {}
    for _, part in ipairs(parts) do
        local r = Presets.resolve_binding(part.id, nil, part.fingerprint, parts)
        bindings[part.id] = r
        for _, entry in ipairs(r.chain) do
            local detail = entry.error or entry.warning
            if detail then warnings[#warnings+1] = part.id .. " · " .. entry.path .. " · " .. detail end
        end
    end
    local primary = Presets.primary_part(parts)
    local best = primary and bindings[primary.id]
    return best and best.hit and best or nil, bindings, warnings
end

local function tuning(prog, binding, options)
    local e = U.copy(options.expression)
    local eyes = U.copy(options.eyes)
    -- The player's saved neutral pose must not become another actor's calibration.
    eyes.neutral = { L = {yaw = 0, pitch = 0}, R = {yaw = 0, pitch = 0} }
    local data = binding and binding.data or {}
    local g = data.gains or {}
    for _, k in ipairs({"master_gain", "gaze_gain", "smoothing"}) do
        if type(g[k]) == "number" then e[k] = g[k] end
    end
    for k, v in pairs(g.region_gains or {}) do e.region_gains[k] = v end
    if type(g.bone_gains) == "table" then
        e.bone_gains = e.bone_gains or {}
        for k, v in pairs(g.bone_gains) do e.bone_gains[k] = v end
    end
    e.channel_gains = g.for_profile and g.for_profile ~= prog.id and {} or U.copy(g.channel_gains or e.channel_gains or {})
    for k, values in pairs(data.eyes or {}) do
        if type(eyes[k]) == "table" and type(values) == "table" then
            for key, value in pairs(values) do
                if type(value) == "table" then
                    for axis, number in pairs(value) do eyes[k][key][axis] = number end
                else eyes[k][key] = value end
            end
        end
    end
    local gains, scales = {}, {}
    X.channel_gains(prog, e, eyes.sets, options.sources or {}, gains, scales)
    return e, eyes, gains, scales
end

local function preset_values(preset, part, values)
    for name, value in pairs(preset.values) do values[Sculpt.key_of(name)] = value end
    for name, value in pairs(preset.overrides[part.id] or {}) do values[Sculpt.key_of(name)] = value end
end

-- The character's sculpt config: the one another plugin picked (M.selection), else the binding's.
-- Its key groups come with the options in effect (the picked ones over the saved ones).
local function sculpt_preset(binding, parts, sel, manual)
    local data = binding and binding.data or {}
    local preset
    if sel and sel.sculpt then
        local primary = Presets.primary_part(parts)
        local folder = sel.folder or (binding and binding.folder) or (primary and Presets.folder_of(primary.id))
        preset = Presets.find_sculpt(sel.sculpt, folder, nil, sel.folder == nil)
    end
    preset = preset or manual or Presets.find_sculpt(data.sculpt, binding and binding.folder)
    local groups = U.copy(preset and preset.key_groups or {})
    for ref, option in pairs(sel and sel.groups or {}) do
        local g, i = Sculpt.resolve_option(groups, ref, option)
        if g then g.value = i end
    end
    return preset, groups
end

-- the fixed values of the selected options; the first group in the list naming a key wins
local function held_values(groups, values)
    for i = #groups, 1, -1 do
        local g = groups[i]
        local o = g.options[g.value]
        for name, value in pairs(o and o.values or {}) do values[Sculpt.key_of(name)] = tonumber(value) or 0 end
    end
end

-- the character's preset; a part of another model takes its own mod's preset for keys that preset
-- does not name, like Sculpt.rebuild for the edited character
local function sculpt_values(part, binding, parts, preset, groups)
    local values = {}
    -- `target` names the part the preset was made on, not the only part it applies to
    if preset then preset_values(preset, part, values) end
    if binding and Presets.folder_of(part.id) ~= Presets.folder_of(binding.part) then
        local m = Presets.resolve_binding(part.id, "mods", part.fingerprint, parts)
        local fill = m.data and m.data.sculpt and Presets.find_sculpt(m.data.sculpt, m.folder, "mods")
        if fill then
            local own = {}
            preset_values(fill, part, own)
            for k, v in pairs(own) do if values[k] == nil then values[k] = v end end
        end
    end
    held_values(groups, values)
    return values
end

local function automatic_profile(raw, fallback)
    if not adapter.instance_auto_profile then return fallback end
    if auto_registry ~= Profile.registry or auto_count >= 128 then
        auto_profiles, auto_registry, auto_count = {}, Profile.registry, 0
    end
    local key = tostring(fallback) .. "|" .. raw.psig
    for _, part in ipairs(raw.parts) do key = key .. "|" .. tostring(part.layout or part.fingerprint) end
    local cached = auto_profiles[key]
    if cached then return cached end
    local all = {}
    for _, part in ipairs(raw.parts) do
        for _, name in ipairs(part.names) do if name ~= "" then all[#all + 1] = name end end
    end
    local chosen = fallback
    if Profile.match_count(fallback, all, Names) == 0 then
        local best = 1
        for _, entry in ipairs(Profile.list) do
            local hits = Profile.match_count(entry.id, all, Names)
            if hits > best or hits == best and hits >= 2 and entry.id == "arkit" then
                chosen, best = entry.id, hits
            end
        end
    end
    auto_profiles[key], auto_count = chosen, auto_count + 1
    return chosen
end

-- 同一个表情配置只解析、编译一次，各角色共用编译结果和名字索引（都只读）。配置列表或信号表换了就重来。
local programs, programs_of = {}, nil
local function program_of(id)
    local key = tostring(Profile.registry) .. tostring(Profile.signals)
    if programs_of ~= key then programs, programs_of = {}, key end
    local hit = programs[id]
    if hit then return hit[1], hit[2], hit[3] end
    local resolved, _, message = Profile.resolve(id)
    if not resolved then error(L.f("实例 Profile %s：%s", tostring(id), L.tr(tostring(message))), 0) end
    local program, _, why = Profile.compile(resolved, {})
    if not program then error(why, 0) end
    local index = Names.build_index(program.names, resolved.aliases, resolved.channels)
    programs[id] = { resolved, program, index }
    return resolved, program, index
end

local function build(raw, options, old)
    local t0 = Perf.clock()
    local binding, bindings, warnings = binding_of(raw.parts)
    local actor = adapter.actor_of and adapter.actor_of(raw.face) or nil
    if M.identify then binding = M.identify(actor, raw.parts, binding) or binding end
    local sel, manual_sculpt
    if actor and M.selection then sel, manual_sculpt = M.selection(actor, raw.parts, binding) end
    -- An unbound background actor matches its own mesh, just like the edited character.
    local id = sel and sel.profile or binding and binding.data.profile or automatic_profile(raw, options.profile)
    local _, program, index = program_of(id)
    local t1 = Perf.clock()
    Perf.record("actor_binding", t1 - t0)
    local e, eyes, gains, scales = tuning(program, binding, options)
    local token = raw.psig .. U.signature({profile = id, binding = binding and binding.data,
        bindings = bindings, expression = e, eyes = eyes, sel = sel, sources = options.sources,
        blink = options.blink_correction, contact = options.contact_correction}) .. tostring(Profile.registry) .. tostring(Presets.sculpt_list)
    local t2 = Perf.clock()
    Perf.record("actor_token", t2 - t1)
    if old and old.token == token then return old end
    raw.token, raw.prog, raw.binding, raw.bindings = token, program, binding, bindings
    raw.warnings = warnings
    raw.expression, raw.eye_settings, raw.gains, raw.scales = e, eyes, gains, scales
    raw.P, raw.W, raw.V, raw.forced = {}, {}, {}, {}
    raw.index, raw.driven = index, {}
    raw.actor = actor
    local preset, groups = sculpt_preset(binding, raw.parts, sel, manual_sculpt)
    raw.key_groups = groups
    raw.folder = binding and binding.folder
    if not raw.folder then
        local primary = Presets.primary_part(raw.parts)
        raw.folder = primary and Presets.folder_of(primary.id) or nil
    end
    raw.targets, raw.manual = {}, {}
    local slots = {}
    for _, part in ipairs(raw.parts) do
        local base = sculpt_values(part, binding, raw.parts, preset, groups)
        local target = Scene.build_target(part, index, 1, {})
        local owned = {}
        if target then
            target.base = {}
            for k, slot in ipairs(target.slots) do
                local idx = target.idxs[k]
                owned[idx], slots[slot] = true, true
                target.base[k] = base[Sculpt.key_of(part.names[idx + 1])] or 0
            end
            if options.blink_correction or options.contact_correction then
                target.blink = Blink.bind(target, program, base, raw.driven, options.contact_correction, options.blink_correction)
            end
            resume_target(raw, target)
            raw.targets[#raw.targets + 1] = target
        end
        local manual = {mesh = part.mesh, n = part.n, stable = 0, values = {}, last = {}}
        for i, name in ipairs(part.names) do
            local value = base[Sculpt.key_of(name)]
            if not owned[i-1] and name ~= "" and value ~= nil then
                manual.values[#manual.values + 1] = {idx = i-1, name = name, value = value}
            end
        end
        if #manual.values > 0 then
            local ok, addr = pcall(part.mesh.get_address, part.mesh)
            manual.addr, manual.layout, manual.name, manual.channels = ok and addr or nil, part.layout, part.id, part.n
            resume_target(raw, manual)
            raw.manual[#raw.manual + 1] = manual
        end
    end
    local t3 = Perf.clock()
    Perf.record("actor_targets", t3 - t2)
    local keys, use_eyes = Profile.needs(program, slots)
    -- 没有可写目标的角色（过场里大多数人）先不查关节，第一次有事可做时再绑定
    if adapter.skip_empty_actors and #raw.targets == 0 and #raw.manual == 0 then
        raw.params, raw.bind_keys = nil, keys
    else
        raw.params = adapter.bind(raw.face, keys)
    end
    raw.use_eyes = use_eyes
    Perf.record("actor_joints", Perf.clock() - t3)
    return raw
end

local function publish()
    local rows = {}
    for _, rig in ipairs(rigs) do
        local count, stable = 0, true
        for _, target in ipairs(rig.targets) do
            count = count + target.count
            stable = stable and target.stable >= Guard.STABLE_FRAMES
        end
        for _, target in ipairs(rig.manual) do
            count = count + #target.values
            stable = stable and target.stable >= Guard.STABLE_FRAMES
        end
        rows[#rows + 1] = {id = rig.id, label = rig.label, profile = rig.prog.id,
            binding = rig.binding and rig.binding.hit, channels = count, ready = stable,
            status = rig.status, warnings = U.copy(rig.warnings), eyes = U.copy(rig.eye_settings), gains = U.copy(rig.gains)}
    end
    M.state.instances, M.state.rev = rows, M.state.rev + 1
end

-- options.tuning / options.known may be functions (API passes them so a frame without a scan
-- builds neither); a scan resolves them once into a copy
local function scan_options(options)
    if not options.tuning and type(options.known) ~= "function" then return options end
    local o = {}
    for k, v in pairs(options) do o[k] = v end
    if options.tuning then o.expression, o.eyes = options.tuning() end
    if type(options.known) == "function" then o.known = options.known() end
    return o
end

-- The periodic check without serializing the tuning: identities and revision numbers only
-- (options.tuning_rev and M.faces_rev). nil when either is missing: every check is a full one.
local FULL_CHECK_EVERY = 10
local function quick_key(options)
    if not options.tuning_rev or not M.faces_rev then return nil end
    local known = options.known
    if type(known) == "function" then known = known() end
    return table.concat({ tostring(options.profile), tostring(options.tuning_rev()), tostring(known),
        tostring(Profile.registry), tostring(Presets.sculpt_list), tostring(M.faces_rev()) }, "|")
end

-- Everything a scan's result depends on that can change without a part rebuild: the faces, the
-- profile and tuning, and the loaded profile / sculpt lists. Parts are checked every frame by
-- valid(); edited bindings and every full scan of the edited character call refresh_soon.
-- nil: cannot tell.
local function scan_key(o, faces)
    local addrs = {}
    for i, face in ipairs(faces) do
        local ok, addr = pcall(face.get_address, face)
        if not ok or addr == nil then return nil end
        addrs[i] = tostring(addr)
    end
    table.sort(addrs)
    return table.concat({ tostring(o.profile), tostring(o.known), tostring(Profile.registry),
        tostring(Presets.sculpt_list), U.signature(o.expression), U.signature(o.eyes), tostring(o.blink_correction), tostring(o.contact_correction),
        table.concat(addrs, ",") }, "|")
end

local function scan_rigs(options, faces)
    local old = {}
    for _, rig in ipairs(rigs) do old[rig.id] = rig end
    local result = Scene.scan({faces = faces, include_empty = true,
        index = Names.build_index({}), known = options.known, min_hits = 1})
    Perf.record("actor_scene", (result.ms or 0) / 1000)
    local started = Perf.clock()
    local found, errors = {}, {}
    for _, raw in ipairs(result.rigs) do
        if not raw.primary then
            local ok, rig = pcall(function()
                raw.id = identity(raw)
                if adapter.prepare_parts then adapter.prepare_parts(raw.parts) end
                return build(raw, options, old[raw.id])
            end)
            if ok then found[#found + 1] = rig else errors[#errors+1] = tostring(rig) end
        end
    end
    if segment then
        Trail.event("cutscene actors: resumed %d targets, %d rigs", segment.resumed or 0, #found)
        for _, rig in ipairs(found) do
            for _, t in ipairs(rig.targets) do if t.addr then segment.meshes[t.addr] = nil end end
            for _, t in ipairs(rig.manual) do if t.addr then segment.meshes[t.addr] = nil end end
        end
        segment.resumed = 0
    end
    rigs, M.state.errors = found, errors
    local built = Perf.clock() - started
    Perf.record("actor_build", built)
    -- 慢的扫描记一行：角色数决定后续排查方向
    if built + (result.ms or 0) / 1000 > 0.01 then
        Trail.event("actors: %d faces, %d rigs, scene %.1f ms, build %.1f ms", #(faces or {}), #found, result.ms or 0, built * 1000)
    end
end

-- 同一次扫描内每个绑定文件只读一次（Presets 批处理）
local function scan(options, faces)
    Presets.begin_batch()
    local ok, err = pcall(scan_rigs, options, faces)
    Presets.end_batch()
    if not ok then error(err, 0) end
end

-- Where a driven key lands on this rig: { slot } for a profile channel, { mesh, idx } for another
-- channel of the same name, false when the rig has neither. Cached per rig.
local function driver_target(rig, norm, name)
    local hit = rig.driven[norm]
    if hit ~= nil then return hit end
    local slot = rig.prog.slot_of[name]
    if not slot then
        local ok, m = pcall(Names.match, rig.index, name)
        slot = ok and m or nil
    end
    if slot then hit = { slot = slot }
    else
        hit = false
        for _, part in ipairs(rig.parts) do
            for i, n in ipairs(part.names) do
                if n ~= "" and Ext.norm(n) == norm then hit = { mesh = part.mesh, idx = i - 1, name = n, stable = 0, base = 0 }; break end
            end
            if hit then break end
        end
    end
    if hit and hit.mesh then
        for _, m in ipairs(rig.manual) do
            if m.mesh == hit.mesh then
                for _, v in ipairs(m.values) do if v.idx == hit.idx then hit.base = v.value end end
            end
        end
    end
    rig.driven[norm] = hit
    return hit
end

-- 每帧核对角色树的签名：部件一换就不再写旧网格。荒野有原生插件时只是一次调用加缓存比较
local function valid(rig)
    return Scene.runtime_signature(rig.parent) == rig.psig
end

-- 预热完成后每帧只做 2 次调用的检查（Guard.mesh_still_ready）
local function target_ready(target)
    if target.stable >= Guard.STABLE_FRAMES then return Guard.mesh_still_ready(target.mesh) end
    return Guard.mesh_ready(target.mesh)
end

-- 编辑焦点切换时实例会重建。按角色保存短期权重，不保存模型引用。
M.expression_leases = {}
function M.overlay(actor, prog, out, skip)
    local leases = M.expression_leases[actor]
    if not leases then return skip end
    for name, entry in pairs(leases) do
        local slot = prog.slot_of[name]
        if slot then
            out[slot] = entry.value
            skip = skip or {}
            skip[slot] = true
        end
    end
    return skip
end

local function has_work(rig)
    if not adapter.skip_empty_actors then return true end
    -- Empty actors remain discoverable and selectable. Only their per-frame work sleeps.
    if #rig.targets > 0 or #rig.manual > 0 then return true end
    local values = rig.actor and Drivers.actor_values[rig.actor]
    if values and next(values) then return true end
    for _, hit in pairs(rig.driven) do if hit and hit.held then return true end end
    return false
end

-- index: the rig's place in `rigs`; rigs update on staggered frames when the interval is above 1.
local function drive(rig, options, index, in_cutscene)
    if not has_work(rig) then return true end
    if not valid(rig) then return false end
    if rig.params == nil and rig.bind_keys then rig.params = adapter.bind(rig.face, rig.bind_keys) end
    local out = rig.W
    -- 关闭表情时跳过读取和计算，只写零；驱动值和捏脸仍照常写入。
    -- 间隔大于 1 时仅在轮到的帧读取和计算，其余帧沿用 `rig.W`。
    local interval = math.max(1, math.floor(options.expression_interval or 1))
    local first = rig.prog.n > 0 and rig.W[1] == nil
    local update = interval == 1 or (frame + index) % interval == 0 or first
    -- 远处或画面外（options.paused）沿用上次的权重
    if update and not first and not in_cutscene and options.paused and options.paused(rig) then update = false end
    if options.expression_enabled ~= false then
        if update then
            for key in pairs(rig.P) do rig.P[key] = nil end
            X.read(rig, rig.P, options.inv_full, false, rig.eye_settings, rig.use_eyes)
            local smoothing = rig.expression.smoothing
            local alpha = smoothing > 0 and 1 - math.min(smoothing, 1) * 0.9 or 1
            if interval > 1 and alpha < 1 then alpha = 1 - (1 - alpha) ^ interval end
            X.compute(rig.prog, rig, rig.P, rig.gains, rig.forced, options.clamp, alpha,
                rig.eye_settings.full_deg.yaw, rig.eye_settings.full_deg.pitch, rig.scales)
        end
    else
        rig.O = rig.O or {}
        for slot = 1, rig.prog.n do rig.O[slot] = 0 end
        out = rig.O
    end
    -- this character's drivers: a profile channel is overridden (not mixed with its sculpt base),
    -- another channel is written directly; one no driver holds any more goes back to its base once
    local skip, raws = nil, nil
    local values = rig.actor and Drivers.actor_values[rig.actor]
    if values then
        for norm, e in pairs(values) do
            local hit = driver_target(rig, norm, e.name)
            if hit and hit.slot then
                if out ~= rig.O then rig.O = rig.O or {}; for s = 1, rig.prog.n do rig.O[s] = out[s] end; out = rig.O end
                out[hit.slot] = e.value
                skip = skip or {}; skip[hit.slot] = true
            elseif hit then
                raws = raws or {}; raws[hit] = e.value
            end
        end
    end
    if M.expression_leases[rig.actor] then
        if out ~= rig.O then
            rig.O = rig.O or {}
            for i = 1, rig.prog.n do rig.O[i] = out[i] end
            out = rig.O
        end
        skip = M.overlay(rig.actor, rig.prog, out, skip)
    end
    for _, target in ipairs(rig.targets) do
        if not target_ready(target) then target.stable = 0
        elseif target.stable < Guard.STABLE_FRAMES then target.stable = target.stable + 1
        else
            local vals = target.blink and Blink.adjust(target, out, skip, rig.gains, false, raws) or out
            local writes = Writer.write_target(target, vals, false, options.epsilon, target.base, Sculpt.mix, skip)
            if adapter.actor_search then
                if writes > 0 then rig.has_written = true end
                if rig.has_written then adapter.actor_search.written() end
            end
        end
    end
    for _, target in ipairs(rig.manual) do
        if not target_ready(target) then target.stable = 0
        elseif target.stable < Guard.STABLE_FRAMES then target.stable = target.stable + 1
        else
            for _, value in ipairs(target.values) do
                local previous = target.last[value.idx] or 0
                if adapter.rewrite_active_weights and (value.value ~= 0 or previous ~= 0)
                    or math.abs(value.value - previous) > options.epsilon then
                    if Writer.set_weight(target.mesh, value.idx, value.value, value.name) then
                        target.last[value.idx] = value.value
                    end
                end
            end
        end
    end
    -- after the sculpt values, every frame: those are rewritten while active on some games
    for _, hit in pairs(rig.driven) do
        if hit and hit.mesh then
            local v = raws and raws[hit]
            local restore = v == nil and hit.held
            if restore then v = hit.base end
            if v ~= nil then
                if not target_ready(hit) then hit.stable = 0
                elseif hit.stable < Guard.STABLE_FRAMES then hit.stable = hit.stable + 1
                elseif Writer.set_weight(hit.mesh, hit.idx, v, hit.name) then hit.held = not restore end
            end
        end
    end
    return true
end

function M.tick(current_frame, options)
    if not adapter or not adapter.additional_faces then return end
    frame = current_frame
    if not options.enabled and #rigs > 0 then
        for _, rig in ipairs(rigs) do
            pcall(function()
                if not valid(rig) then return end
                for _, target in ipairs(rig.targets) do
                    if target.stable >= Guard.STABLE_FRAMES and Guard.mesh_ready(target.mesh) then Writer.zero_target(target) end
                end
                for _, target in ipairs(rig.manual) do
                    if target.stable >= Guard.STABLE_FRAMES and Guard.mesh_ready(target.mesh) then
                        for _, value in ipairs(target.values) do Writer.set_weight(target.mesh, value.idx, 0, value.name) end
                    end
                end
            end)
        end
        M.release("总开关关闭")
    end
    local ok, allowed, in_cutscene = pcall(ready, options)
    if not ok or not allowed then
        if #rigs > 0 then M.release("实例驱动暂停") end
        return
    end
    -- 每 60 帧复查一次：只比较版本号和身份（quick_key），没变就跳过；每 FULL_CHECK_EVERY 次仍
    -- 完整比较一次，兜住没有记版本号的改动
    if frame >= next_scan then
        next_scan = frame + 60
        checks = checks + 1
        local okq, quick = pcall(quick_key, options)
        if not okq then quick = nil end
        local skip = fresh and quick ~= nil and quick == quick_seen and checks % FULL_CHECK_EVERY ~= 0
        quick_seen = quick
        if not skip then
            Guard.hold()
            local scanned, why = pcall(function()
                local o = scan_options(options)
                local faces = M.faces and M.faces() or adapter.additional_faces()
                local key = scan_key(o, faces)
                if key and key == scanned_key and #M.state.errors == 0 then return end
                M.scanned_frame = frame
                scan(o, faces)
                scanned_key = #M.state.errors == 0 and key or nil
            end)
            if not scanned then M.release("实例扫描中断"); M.state.errors = {tostring(why)}; return end
            fresh = #M.state.errors == 0
        end
    end
    for i = #rigs, 1, -1 do
        local rig = rigs[i]
        local idle = adapter.actor_search and #rig.targets == 0 and #rig.manual == 0
            and not (rig.actor and Drivers.actor_values[rig.actor]) and not next(rig.driven)
        local driven, alive = true, true
        if not idle then driven, alive = pcall(drive, rig, options, i, in_cutscene) end
        if not driven or not alive then
            if not driven then M.state.errors[#M.state.errors+1] = tostring(alive) end
            table.remove(rigs, i)
            scanned_key, fresh = nil, false
            next_scan = math.min(next_scan, frame + Guard.SETTLE_FRAMES)
        end
    end
    if frame % 15 == 0 then publish() end
end

-- the next tick scans again in full (a selection or binding changed); rigs whose token is
-- unchanged are kept
function M.check_soon()
    next_scan = math.min(next_scan, frame + 1)
end

function M.refresh_soon()
    scanned_key, fresh = nil, false
    next_scan = math.min(next_scan, frame + 1)
end

-- the first rig of a character: its key groups (options in effect) and model folder
function M.expression_rig(actor)
    for _, rig in ipairs(rigs) do
        if rig.actor == actor and #rig.targets > 0 then return rig end
    end
end

function M.actor_info(actor)
    for _, rig in ipairs(rigs) do
        if rig.actor == actor then return { key_groups = rig.key_groups, folder = rig.folder } end
    end
end

function M.prepare()
    if not adapter or not adapter.prepare_mesh then return end
    for i = #rigs, 1, -1 do
        local ok, alive = pcall(function()
            if not has_work(rigs[i]) then return true end
            if not valid(rigs[i]) then return false end
            for _, part in ipairs(rigs[i].parts) do
                if Guard.mesh_ready(part.mesh) then adapter.prepare_mesh(part.mesh) end
            end
            return true
        end)
        if not ok or not alive then table.remove(rigs, i) end
    end
end

return M
