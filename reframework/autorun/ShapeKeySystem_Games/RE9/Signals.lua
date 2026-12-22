-- ShapeKeySystem: RE9 expression inputs from the engine's own native face values.
--
-- The facial clips animate 96 native values (HeadSkinned_blendShape.*). The face Motion keeps them
-- as parameter joints (value in local X) on vanilla and mod heads alike; names a head lacks are
-- sampled from the playing clips instead. Labels with taps take the largest of their native
-- values; re9.native.* labels expose one value. The dictionary pairs taps with bone.* inputs
-- by region. Each binding has its own gate and resolves the current face on every read.
local Profile = require("ShapeKeySystem_Core.Profile")
local BoneReads = require("ShapeKeySystem_Core.BoneReads")
local R = require("ShapeKeySystem_Games.RE9.Runtime")
local Bones = require("ShapeKeySystem_Games.RE9.Bones")
local Motion = require("ShapeKeySystem_Games.RE9.Motion")
local Clips = require("ShapeKeySystem_Games.RE9.Clips")
local Hash = require("ShapeKeySystem_Core.NameHash")
local Names = require("ShapeKeySystem_Core.Names")
local Vowels = require('ShapeKeySystem_Games.RE9.Vowels')
local Eyes = require('ShapeKeySystem_Games.RE9.Eyes')
local L = require("ShapeKeySystem_Core.I18n")
local Pose = require("ShapeKeySystem_Games.RE4R.NativePose")
local vowel_features, clip_bones, native_names = {}, {}, {}
local S = {}
local PREFIX = "HeadSkinned_blendShape."
local labels = {"eyeBlinkLeft", "eyeBlinkRight", "jawOpen"}
local keys = {eyeBlinkLeft = 1, eyeBlinkRight = 2, jawOpen = 3}
for _,name in ipairs(Names.ARKIT52)do
    if not keys[name]then labels[#labels+1]=name;keys[name]=#labels end
end
local vowel_keys={re9VowelA=1,re9VowelI=2,re9VowelU=3,re9VowelE=4,re9VowelO=5}
for _,name in ipairs({'re9BrowInLeft','re9BrowInRight','re9VowelA','re9VowelI','re9VowelU','re9VowelE','re9VowelO'})do
    labels[#labels+1]=name;keys[name]=#labels
end
local fixed_key_count=#labels
local protected, taps, natives, bone_rules = {}, {}, {}, {}
local function finite(value) return type(value) == "number" and value == value and math.abs(value) < math.huge end
local function clamp(v) return math.max(0, math.min(1, v)) end
-- 与原始表情分开编号，同一个动作可同时绑定原生权重和面骨测量值。
local function is_bone(key)
    if key >= BoneReads.BASE then return true end
    local name = labels[key]
    return vowel_keys[name] ~= nil or (bone_rules[name] and #(taps[name] or {}) == 0) or false
end
local function raw_label(key)
    if key >= BoneReads.BASE then return "bone." .. labels[key - BoneReads.BASE] end
    return labels[key]
end
S.raw = {term = "原生表情", is_bone = is_bone, parse = function(value)
    local name = type(value) == "string" and value:match("^bone%.(.+)$")
    if name and bone_rules[name] and keys[name] then return BoneReads.BASE + keys[name] end
    if keys[value]and(taps[value]and #taps[value]>0 or natives[value]or bone_rules[value]
        or vowel_keys[value]and Vowels.configured())then return keys[value] end
    return nil, "RE9 未配置该表情输入"
end, label = raw_label}

function S.configure(data)
    if type(data) ~= "table" or data.schema ~= "sks.re9-native/1" or type(data.native_names) ~= "table"
        or type(data.taps) ~= "table" then return false, "RE9 原生通道表无效" end
    for _,name in ipairs({'bone_fallbacks','expression_fallbacks'})do
        if data[name]~=nil and type(data[name])~='table'then return false,'RE9 面部来源表无效'end
    end
    local names, native_labels, label_native = {}, {}, {}
    for _, name in ipairs(data.native_names) do
        if type(name) ~= "string" or name == "" then return false, "RE9 原生通道名称无效" end
        names[Hash.hash(name)] = true
        local suffix = name:sub(1, #PREFIX) == PREFIX and name:sub(#PREFIX + 1)
        if suffix and suffix:match("^[%w_]+$") and not suffix:find("_LOD%d+$") then
            local label = "re9.native." .. suffix
            if not label_native[label] then native_labels[#native_labels + 1] = label end
            label_native[label] = name
        end
    end
    local configured = {}
    for _, label in ipairs(labels) do
        local list = data.taps[label]
        if list==nil then list={}end
        if type(list) ~= "table" then return false, L.f("RE9 原生表情来源无效：%s", label) end
        configured[label] = {}
        for _, name in ipairs(list) do
            if type(name) ~= "string" or not names[Hash.hash(name)] then return false, "RE9 来源不属于原生通道" end
            configured[label][#configured[label] + 1] = name
        end
    end
    -- face-bone rules: every label the data measures from bones (taps win where both exist)
    local combined = {}
    for _, set in ipairs({data.bone_fallbacks or {}, data.expression_fallbacks or {}}) do
        for label, rule in pairs(set) do
            if combined[label] then return false, 'RE9 扩展表情不能覆盖基础输入' end
            combined[label] = rule
        end
    end
    local extra={re9BrowInLeft=true,re9BrowInRight=true}
    local ok, why = Bones.validate(combined,extra)
    if not ok then return false, why end
    ok,why=Vowels.validate(data.vowels)
    if not ok then return false,why end
    if data.eye_neutrals~=nil then
        if type(data.eye_neutrals)~='table'then return false,'RE9 眼球静止位无效'end
        for _,side in ipairs({'L','R'})do
            local eye=data.eye_neutrals[side]
            if eye~=nil and(type(eye)~='table'or not eye.rotation or not Bones.validate({jawOpen={lo=0,hi=1,
                terms={{bone=side..'_Eye',axis={1,0,0},motion_neutral=eye.rotation}}}}))then
                return false,'RE9 眼球静止位无效'
            end
        end
    end
    Bones.configure(combined,extra);Vowels.configure(data.vowels)
    while #labels>fixed_key_count do keys[labels[#labels]]=nil;table.remove(labels)end
    table.sort(native_labels)
    for _,label in ipairs(native_labels)do labels[#labels+1]=label;keys[label]=#labels;configured[label]={}end
    protected, taps, natives, native_names = names, configured, label_native, data.native_names
    bone_rules, vowel_features, clip_bones = combined, data.vowels and data.vowels.features or {}, {}
    local function register(terms)
        for _, term in ipairs(terms) do
            clip_bones[term.bone] = {name = term.bone, neutral = {0,0,0,0,0,0,1}}
        end
    end
    for _, rule in pairs(combined) do register(rule.terms) end
    for _, terms in ipairs(vowel_features) do register(terms) end
    local watched = {}
    for name in pairs(clip_bones) do watched[#watched + 1] = name end
    require("ShapeKeySystem_Core.FaceHold").watch(watched)
    Eyes.configure(data.eye_neutrals, true)
    return true
end

-- One write batch reads the bounds and the hash array once; it never outlives the callback.
function S.write_context(mesh)
    -- Scene 在 prepare_parts 之前用这份表识别自定义键。实际写入另受 Writer.limit 限制。
    local cn = R.channel_layout(mesh)
    return {count = cn or false, hashes = cn and R.call(mesh, "get_ChannelNameHash")}
end

function S.writable(name, mesh, index, context)
    if type(name) ~= "string" or name == "" or name:sub(1, 1) == "#"
        or name:find("_blendShape", 1, true) then return false end
    local name_hash = Hash.hash(name)
    if protected[name_hash] then return false end
    if mesh and index ~= nil then
        local cn
        if context then cn = context.count else cn = R.bounds(mesh) end
        if not cn or not R.integer(index, cn - 1) then return false end
        local hashes
        if context then hashes = context.hashes else hashes = R.call(mesh, "get_ChannelNameHash") end
        local hash = Hash.hash_at(hashes, index, true)
        return hash == name_hash and not protected[hash]
    end
    return true
end

function S.bind(face, requested)
    local head = R.for_face(face)
    local h = {keys = requested, root = head and head.root_address, identity = head and head.identity, status = {}, motion_cache = {}}
    if not head or R.address(face) ~= R.address(head.face) then h.identity = nil; return h, 0 end
    local needed = {}
    local function include(terms)
        for _, term in ipairs(terms) do needed[term.bone] = true end
    end
    for _, key in ipairs(requested) do
        if is_bone(key) then
            local label = labels[key - BoneReads.BASE] or labels[key]
            if vowel_keys[label] then
                for _, terms in ipairs(vowel_features) do include(terms) end
            elseif bone_rules[label] then include(bone_rules[label].terms) end
        end
    end
    if next(needed) then h.needed = needed end
    return h, #requested
end

-- Native values for one read: parameter joints first, one clip pass for the names they miss.
local function native_reader(h, open_motion)
    local values, sources, missing = {}, {}, nil
    local function sample_missing()
        local context = open_motion()
        local list = {}
        for name in pairs(missing) do list[#list + 1] = name end
        missing = false
        if not context or #list == 0 then return end
        h.clip_requests = (h.clip_requests or 0) + 1
        for name, v in pairs(Clips.sample(context.motion, list)) do
            if finite(v) then values[name], sources[name] = v, 'clip' end
        end
    end
    -- reads the parameter joints of every name not read yet in one batch
    local function prefetch(names)
        local list, seen = {}, {}
        for _, name in ipairs(names) do
            if sources[name] == nil and not seen[name] then seen[name] = true; list[#list + 1] = name end
        end
        if #list == 0 then return end
        local context = open_motion()
        local read = context and Motion.scalars(context, list) or {}
        for _, name in ipairs(list) do
            local v = read[name]
            if finite(v) then values[name], sources[name] = v, 'parameter' else sources[name] = false end
        end
    end
    local function get(name)
        if sources[name] == nil then
            local context = open_motion()
            local v = context and Motion.scalar(context, name)
            if finite(v) then values[name], sources[name] = v, 'parameter'
            else sources[name] = false end
        end
        if sources[name] == false and missing ~= false then
            missing = missing or {}
            missing[name] = true
            return nil, 'pending'
        end
        return values[name], sources[name]
    end
    return get, sample_missing, values, sources, function() return missing end, prefetch
end

function S.read(h, P, inv_full, diagnostic)
    local head = h.identity and R.find(h.root)
    local valid = head and h.identity ~= nil and head.identity == h.identity
    local values, observed, frame = {}, {}, {}
    local motion_context,motion_error
    h.motion_requests, h.clip_requests = 0, 0
    local function open_motion()
        if motion_context==nil then
            motion_context,motion_error=Motion.open(head,h.motion_cache)
            motion_context=motion_context or false
        end
        return motion_context or nil
    end
    local clips
    local function fallback(term,detail)
        if not open_motion()then return nil,motion_error end
        h.motion_requests=h.motion_requests+1
        local pos = term.kind == 'pos'
        local pose, why
        if pos and not term.motion_neutral_position then why = 'motion_position_neutral_unavailable'
        else
            pose, why = Motion.read(motion_context, term.bone, term.motion_neutral, detail,
                pos and term.motion_neutral_position or nil)
        end
        if pose or not h.needed then return pose, why end
        -- 换头可能同时移除实体关节与 Motion 索引。片段仍有相对位移和旋转，每批只采一次。
        if not clips then
            h.pose = h.pose or Pose.bind(nil, clip_bones)
            clips = Pose.read(h.pose, nil, h.needed, motion_context.motion)
            if not next(clips) then
                local original = R.photo_source(head)
                if original then
                    local poses = Pose.read(h.pose, nil, h.needed, original.motion)
                    if R.call(original.motion, "get_SkeletonConstructCount") == original.generation
                        and R.call(original.motion, "get_JointCount") == original.count then clips = poses end
                end
            end
        end
        pose = clips[term.bone]
        if not pose or (pos and not pose.position) or (not pos and not pose.rotation) then return nil, why end
        pose.source, pose.clip = 'motion', true
        pose.base_position, pose.base_rotation = {0,0,0}, {0,0,0,1}
        return pose
    end
    local get, sample_missing, native_values, native_sources, pending, prefetch = native_reader(h, open_motion)
    h.sources, h.measurements, h.bone_status, h.bone_joints = {}, {}, {}, {}
    -- first pass registers every native name the requested labels need, so one clip pass covers them
    local game_on = diagnostic or not Profile.game_raws_off
    local bone_on = diagnostic or not BoneReads.off
    if valid and head.photo and (game_on or bone_on and h.needed) then
        local photo = Clips.photo(h, game_on and native_names or nil, bone_on and h.needed or nil)
        if photo then
            for name, value in pairs(photo.values) do native_values[name], native_sources[name] = value, "photo" end
            for key, entry in pairs(photo.frame) do frame[key] = entry end
        end
    else h.photo = nil end
    if valid and game_on then
        local wanted = {}
        for _, key in ipairs(h.keys) do
            local label = labels[key]
            for _, name in ipairs(taps[label] or {}) do wanted[#wanted + 1] = name end
            if natives[label] then wanted[#wanted + 1] = natives[label] end
        end
        prefetch(wanted)
        for _, name in ipairs(wanted) do get(name) end
        if pending() then sample_missing() end
    end
    for _, key in ipairs(h.keys) do
        local label, value = raw_label(key), 0
        local list = taps[label] or {}
        local from_bone = is_bone(key)
        if not valid then
            h.sources[label] = 'head_unavailable'
        elseif (from_bone and not bone_on) or (not from_bone and not game_on) then
            h.sources[label] = 'disabled'
        elseif not from_bone then
            local any = false
            if #list == 0 then list = {natives[label]} end
            for _, name in ipairs(list) do
                local v, source = get(name)
                if finite(v) then
                    any = true
                    observed[name] = v
                    value = math.max(value, clamp(v))
                    h.status[name] = source
                else h.status[name] = 'unavailable' end
            end
            h.sources[label] = any and 'native' or 'unavailable'
        else
            local bone, measured, state, joints, source
            if vowel_keys[label] then
                local weights
                weights,state,joints,source=Vowels.read(head,diagnostic,fallback,h.omitted,frame)
                bone=weights and weights[vowel_keys[label]]
            else
                bone,measured,state,joints,source=Bones.read(head,labels[key - BoneReads.BASE] or label,diagnostic,fallback,h.omitted,frame)
            end
            h.bone_status[label], h.measurements[label] = state, measured
            if finite(bone) then
                value, h.sources[label] = bone, source
                for name, pose in pairs(joints or {}) do h.bone_joints[name] = pose end
            else h.sources[label] = 'unavailable' end
        end
        values[label] = value
        P[key] = value * inv_full
    end
    if motion_context and not Motion.finish(motion_context)then
        h.bone_joints={}
        for _,key in ipairs(h.keys)do
            local label = raw_label(key)
            values[label],P[key]=0,0
            h.sources[label],h.bone_status[label]='unavailable','motion_changed_during_read'
        end
    end
    if not diagnostic and Profile.signals.has_bone then
        BoneReads.gate(h, P, Profile.signals.groups, Profile.FALLBACK_MIX)
    end
    h.native_sources = native_sources
    return values, observed
end

function S.snapshot(context)
    local face = type(context) == "table" and context.face
    local head
    if face then head = R.for_face(face) else head = R.find() end
    if not head then return nil, "角色面部尚未就绪" end
    local requested={}
    for key,label in ipairs(labels)do
        if S.raw.parse(label)and(not label:match('^re9%.native%.')or type(context)=='table'and context.include_native_outputs)then
            requested[#requested+1]=key
        end
    end
    local h = S.bind(head.face, requested)
    -- Omissions are confined to read-only diagnostics; normal adapter bindings never set them.
    h.omitted=type(context)=='table'and context.omit_bones or nil
    local values, observed = S.read(h, {}, 1, true)
    local joints,joint_status={},{}
    for name,pose in pairs(h.bone_joints)do
        if pose.position and pose.rotation then
            joints[name]={table.unpack(pose.position)}
            for _,v in ipairs(pose.rotation)do joints[name][#joints[name]+1]=v end
        else joint_status[name]='local_position_unavailable'end
    end
    -- status lists only the natives that could not be read; the diagnostics page counts it as missing
    local native_sources, missing = {}, {}
    for name, source in pairs(h.native_sources or {}) do
        native_sources[name] = source or 'unavailable'
        if not source then missing[name] = 'unavailable' end
    end
    return {source = head.identity..':'..tostring(h.motion_cache.identity),
        simulated_missing_bones=h.omitted~=nil,
        motion_requests=h.motion_requests, clip_requests=h.clip_requests,
        joints = joints, bone_poses=h.bone_joints, joint_status=joint_status,
        measurements = h.measurements, outputs = values, taps = observed, native_sources = native_sources,
        sources = h.sources, bone_status = h.bone_status, status = missing, eyes=Eyes.diagnostics()}
end
return S
