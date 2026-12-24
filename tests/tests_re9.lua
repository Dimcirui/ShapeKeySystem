-- The real RE9 adapter: signals from the facial Motion on part "10", custom keys on any part mesh.
local Hash = require("ShapeKeySystem_Core.NameHash")
local R = require("ShapeKeySystem_Games.RE9.Runtime")
local Signals = require("ShapeKeySystem_Games.RE9.Signals")
local failures, assertions = 0, 0
local function check(ok, label)
    assertions = assertions + 1
    print((ok and "ok   " or "FAIL ") .. "[re9] " .. label)
    if not ok then failures = failures + 1 end
end
local function call(self, signature, ...)
    local fn = self[signature:match("^([%w_]+)")]
    if fn then return fn(self, ...) end
end
local function near(a, b) return type(a) == "number" and math.abs(a - b) < 1e-6 end
local P_ = "HeadSkinned_blendShape."
local left, right = P_ .. "UprLdDn_00_L", P_ .. "UprLdDn_00_R"
local jaw_l, jaw_r = P_ .. "JwOpn_00_L", P_ .. "JwOpn_00_R"

-- Head mesh (part 10): native channels plus custom keys. Part 40 carries further custom keys.
CHANNELS = {left, right, jaw_l, jaw_r, "eyeBlinkLeft", "eyeBlinkRight", "jawOpen", "SKS_RE9_Test_NoseForward"}
local m = ARMOR._mesh
local wc, length, mesh_id, scene_id, generation, joint_count = #CHANNELS, #CHANNELS, 1000, 800, 1, 400
local active, visible = true, true
m.call = call
m.get_address = function() return mesh_id end
m.get_BlendShapeChannelWeightCount = function() return wc end
m.get_ChannelWeightList = function() return {call = call, get_Length = function() return length end} end
m.getMesh = function() return {call = call, get_ResourcePath = function() return "character/ch/ch01/0100/10/00/ch0100_10_00.mesh" end} end
m.get_ChannelNameHash = function()
    return {call = call, get_Item = function(_, i) return Hash.hash(CHANNELS[i + 1]) end,
        get_elements = function() error("RE9 only reads get_Item") end}
end
local m40 = {}
for k, v in pairs(m) do m40[k] = v end
CH40, WEIGHTS40 = {"eyeBlinkLeft", "eyeBlinkRight", "jawOpen", "BodyKey"}, {}
m40.get_address = function() return 4000 end
m40.get_BlendShapeChannelNum = function() return #CH40 end
local body_count, preparations = 0, 0
m40.get_BlendShapeChannelWeightCount = function() return body_count end
m40.set_BlendShapeChannelWeightCount = function(_, n)
    preparations = preparations + 1
    body_count = n
end
m40.get_ChannelWeightList = function() return {call = call, get_Length = function() return #CH40 end} end
m40.getMesh = function() return {call = call, get_ResourcePath = function() return "character/ch/ch01/0100/40/01/ch0100_40_01.mesh" end} end
m40.get_ChannelNameHash = function()
    return {call = call, get_Item = function(_, i) return Hash.hash(CH40[i + 1]) end}
end
m40.setBlendShapeChannelWeightParam = function(_, i, w)
    if math.type(w) ~= "float" then INT_WRITES = (INT_WRITES or 0) + 1 end
    assert(i < body_count, "body write before initialization")
    writes[#writes + 1] = {i, w, "40"}; WEIGHTS40[i] = w
end
m40.getBlendShapeChannelWeightParam = function(_, i) return WEIGHTS40[i] or 0 end

-- Facial Motion: parameter joints carry native values in X; clips play the same tracks.
NATIVE = {}           -- native name -> parameter joint value
local params = {left, right, jaw_l, jaw_r}
local param_index = {}
local removed = {}    -- native names whose parameter joint the head lacks
for i, name in ipairs(params) do param_index[Hash.hash(name)] = 100 + i end
local bone_clips = {}
CLIP = {}             -- native name -> clip track value
local mirrored, clip_passes, param_reads = false, 0, 0
local info = {call = call, clear = function(self) self.motion = nil end}
info.getAnimationTransform = function(self, hash, frame, data)
    data.pose = bone_clips[hash]
    if data.pose then return true end
    for name, v in pairs(CLIP) do
        if Hash.hash(name) == hash then data.value = v; return true end
    end
    return false
end
local data_obj = {call = call, clear = function(self) self.value, self.pose = nil, nil end,
    get_ValidRotation = function(self) return self.pose and self.pose.q ~= nil end,
    get_Rotation = function(self) return self.pose.q end,
    get_ValidPosition = function(self) return self.value ~= nil or self.pose and self.pose.p ~= nil end,
    get_Position = function(self) return self.pose and self.pose.p or {x = self.value, y = 0, z = 0} end}
local query_refs = {created = 0, permanent = 0}
sdk.create_instance = function(name)
    local o = name == "via.motion.MotionInfo" and info or data_obj
    query_refs.created = query_refs.created + 1
    o.add_ref_permanent = function(self) query_refs.permanent = query_refs.permanent + 1; return self end
    return o
end
local node = {call = call, get_Weight = function() return 1.0 end, get_Frame = function() return 3.0 end,
    getMotionInfo = function(_, i) clip_passes = clip_passes + 1; return true end,
    get_OutputMirrored = function() return mirrored end}
local layer = {call = call, getMotionNodeCount = function() return 1 end, get_BlendRate = function() return 1.0 end,
    get_BlendMode = function() return 1 end, getMotionNode = function() return node end}
local face_go, root_go
local motion = {call = call, get_address = function() return 1900 end,
    get_SkeletonConstructCount = function() return generation end,
    get_JointCount = function() return joint_count end,
    get_GameObject = function() return face_go end,
    getJointIndexByNameHash = function(_, hash)
        local i = param_index[hash]
        if i then
            for name in pairs(removed) do if Hash.hash(name) == hash then return -1 end end
            return i
        end
        return BONE_INDEX and BONE_INDEX[hash] or -1
    end,
    getCalculatedLocalPosition = function(_, i)
        for k, name in ipairs(params) do
            if 100 + k == i then param_reads = param_reads + 1; return {x = NATIVE[name] or 0, y = 0, z = 0} end
        end
        return MOTION_POSITION and MOTION_POSITION(i)
    end,
    getCalculatedLocalRotation = function(_, i) return MOTION_ROTATION and MOTION_ROTATION(i) end,
    getLayerCount = function() return 1 end, getLayer = function() return layer end}

local FACE, PART40 = ARMOR, {}
local face_name = "10"
local function make_go(tr, name, mesh, mot, address)
    return {call = call, get_address = function() return address end,
        get_Name = function() return type(name) == "function" and name() or name end,
        get_Valid = function() return active end, get_DrawSelf = function() return visible end,
        get_Transform = function() return tr end,
        getComponent = function(_, kind)
            if kind == "via.render.Mesh" then return mesh end
            if kind == "via.motion.Motion" then return mot end
        end}
end
root_go = make_go(ROOT, "cp_A000", nil, nil, 9)
face_go = make_go(FACE, function() return face_name end, m, motion, 19)
local shadow_go = make_go({}, "Shadow", m, nil, 29)
local part40_go = make_go(PART40, "40", m40, nil, 39)
local SHADOW = {call = call, get_address = function() return 30 end, get_GameObject = function() return shadow_go end,
    get_Child = function() return nil end, get_Next = function() return nil end}
ROOT.call = call; FACE.call = call; PART40.call = call
ROOT.get_address = function() return 10 end; FACE.get_address = function() return 20 end
PART40.get_address = function() return 40 end
ROOT.get_GameObject = function() return root_go end
FACE.get_GameObject = function() return face_go end
PART40.get_GameObject = function() return part40_go end
ROOT.get_Child = function() return FACE end
FACE.get_Child = function() return SHADOW end
FACE.get_Next = function() return PART40 end
PART40.get_Child = function() return nil end
PART40.get_Next = function() return FACE end -- cyclic sibling chain must terminate
FACE.get_Parent = function() return ROOT end
SCENE = {call = call, get_address = function() return scene_id end,
    findGameObject = function(_, name) return active and name == "cp_A000" and root_go end}
GAME_NAME = "re9"
json.dump_file("ShapeKeySystem/mods/names/re9_test.json", {schema = "sks.names/1", names = {
    "eyeBlinkLeft", "eyeBlinkRight", "jawOpen", "SKS_RE9_Test_NoseForward", "BodyKey"}})
dofile(ENTRY)
local SKS = require("ShapeKeySystem_Core.API")
local A = SKS.adapter

check(A.id == "re9" and A.primary_ready(), "RE9 is selected and the face part is ready")
local parts = A.parts(ROOT, FACE)
check(A.primary_root() == ROOT and #A.faces(ROOT) == 1 and A.faces(ROOT)[1] == FACE
    and #parts == 2 and parts[1] == FACE and parts[2] == PART40,
    "the face is part 10; every part mesh except Shadow copies is a write target")
check(A.part_id(FACE) == "ch0100_10_00" and A.part_id(PART40) == "ch0100_40_01", "part ids come from the mesh file")
local model, slot = A.model_of("ch0100_40_01")
check(model == "leon" and slot == "40" and A.model_of("ch0200_10_00") == "grace", "parts identify Leon and Grace by mesh number")
check(not A.scene_search and A.rewrite_active_weights and A.strict_bounds, "strict bounds and active-weight rewrites enabled")
check(not A.channel_writable(left) and not A.channel_writable("#FFFFFFFF"), "native and unresolved channels are protected")
check(not A.channel_writable("renamed native", m, 0), "a renamed native index is protected by its actual hash")
check(A.channel_writable(CHANNELS[5], m, 4), "matching custom name and index are writable")
check(not A.channel_writable(CHANNELS[5], m, 5), "custom name cannot authorize a different index")
check(A.active_sculpt and A.batch_weights and A.write_context, "sculpt visits active keys and writes share one batch")
do
    local fetches, plain_fetch = 0, m.get_ChannelNameHash
    m.get_ChannelNameHash = function(self) fetches = fetches + 1; return plain_fetch(self) end
    local context = A.write_context(m)
    local same = true
    for _, name in ipairs({left, "renamed native", CHANNELS[5], CHANNELS[8], CHANNELS[5]}) do
        for index = 0, #CHANNELS do
            if A.channel_writable(name, m, index, context) ~= A.channel_writable(name, m, index) then same = false end
        end
    end
    local before = fetches
    for index = 0, #CHANNELS do A.channel_writable(CHANNELS[8], m, index, context) end
    check(same and fetches == before, "a write batch reuses the hash array and decides like the per-write checks")
    length = #CHANNELS - 1
    check(not A.channel_writable(CHANNELS[5], m, 4, A.write_context(m)), "a batch over a short weight list writes nothing")
    length = #CHANNELS
    m.get_ChannelNameHash = plain_fetch
end
check(A.raw.parse("eyeBlinkLeft") == 1 and A.raw.parse("jawOpen") == 3 and not A.raw.parse("typo"), "raw channels are explicit semantic keys")
local native_key = A.raw.parse("re9.native.UprLdDn_00_L")
check(native_key and not A.raw.parse("re9.native.UprLdDn_00_L_LOD1") and not A.raw.parse("re9.native.Unknown"),
    "each LOD0 native name is one re9.native key")

-- reading
local h, count = A.bind(FACE, {1, 2, 3, native_key})
check(count == 4 and h.mesh == nil and h.face == nil and h.motion == nil, "signal handles retain no engine objects")
NATIVE[left], NATIVE[right], NATIVE[jaw_l], NATIVE[jaw_r] = .8, .6, .04, .09
local P = {}; A.read(h, P, 1)
check(near(P[1], .8) and near(P[2], .6) and near(P[3], .09) and near(P[native_key], .8),
    "blink sides are independent, jaw takes the larger native tap, re9.native exposes one value")
check(h.status[left] == "parameter" and h.status[jaw_r] == "parameter" and clip_passes == 1,
    "parameter joints serve every native the head has; one clip pass covers the rest (" .. tostring(h.status[left]) .. "," .. clip_passes .. ")")
NATIVE[left] = 1.4; A.read(h, P, 1)
check(near(P[1], 1) and near(P[native_key], 1), "native values clamp to 0..1")
NATIVE[left] = .8
-- a head without some parameter joints has its own skeleton, so the face binds afresh
removed[left] = true; CLIP[left] = .3; clip_passes = 0
h = A.bind(FACE, {1, 2, 3, native_key}); A.read(h, P, 1)
check(near(P[1], .3) and near(P[2], .6) and h.status[left] == "clip" and h.status[right] == "parameter",
    "a missing parameter joint is sampled from the playing clip; the others still read their joints ("
    .. tostring(P[1]) .. "," .. tostring(P[2]) .. "," .. tostring(h.status[left]) .. ")")
check(clip_passes == 1, "one clip pass serves every missing name of a read")
mirrored = true; CLIP[left], CLIP[right] = nil, .45; A.read(h, P, 1)
check(near(P[1], .45), "a mirrored clip node is sampled on the opposite side")
mirrored = false; CLIP[right] = nil; A.read(h, P, 1)
check(P[1] == 0 and near(P[2], .6) and h.sources.eyeBlinkLeft == "unavailable",
    "a native neither the joints nor the clips have contributes zero without disabling the others")
removed[left] = nil; CLIP = {}
do
    local key, scans, old = "first", 0, R.parts_signature
    sks_native = {part_key = function(addr) if addr == 10 then return key end end}
    R.parts_signature = function(...) scans = scans + 1; return old(...) end
    local before = A.signature(ROOT)
    for _ = 1, A.FULL_SIGNATURE_CHECK do A.signature(ROOT) end
    check(scans == 1, "unchanged part tree skips the full Lua scan")
    key, CH40[5] = "second", "Added"
    for _ = 1, A.FULL_SIGNATURE_CHECK do A.signature(ROOT) end
    check(scans == 2 and A.signature(ROOT) ~= before, "changed tree refreshes channel layout")
    sks_native.part_key = function() error("read failed") end
    CH40[5] = nil
    for _ = 1, A.FULL_SIGNATURE_CHECK do A.signature(ROOT) end
    check(scans == 3 and A.signature(ROOT) == before, "tree read failure falls back to Lua")
    R.parts_signature, sks_native = old, nil
end
local original_signature = A.signature(ROOT)
generation = 2; A.read(h, P, 1)
check(P[1] == 0 and P[3] == 0 and A.signature(ROOT) ~= original_signature,
    "a skeleton rebuild invalidates handles and the target signature")
generation = 1
local sig = A.signature(ROOT); CH40[5] = "Extra"
local changed_after
for i = 1, A.FULL_SIGNATURE_CHECK do
    if A.signature(ROOT) ~= sig then changed_after = i; break end
end
check(changed_after and changed_after > 1, "a key added to another part changes the signature at the next full check ("
    .. tostring(changed_after) .. ")")
CH40[5] = nil
for _ = 1, A.FULL_SIGNATURE_CHECK do A.signature(ROOT) end
do
    local sig0 = A.signature(ROOT)
    local plain = PART40.get_GameObject
    local moved_go = {}
    for k, v in pairs(part40_go) do moved_go[k] = v end
    moved_go.getComponent = function(_, kind) if kind == "via.render.Mesh" then return m end end
    PART40.get_GameObject = function() return moved_go end
    check(A.signature(ROOT) ~= sig0, "a part whose mesh component changed fails the route check at once")
    PART40.get_GameObject = plain
    A.signature(ROOT)
    local walked
    sks_native = {layout_walk = function(root_address, head, flat)
        walked = {root_address, head, #flat}
        return true
    end}
    local before_native = A.signature(ROOT)
    check(walked and walked[1] == 10 and walked[2] == 0 and walked[3] == 2 * 5 and before_native == A.signature(ROOT),
        "with the native plugin one call checks every part route")
    sks_native = nil
    local lookups, plain_find = 0, SCENE.findGameObject
    SCENE.findGameObject = function(...) lookups = lookups + 1; return plain_find(...) end
    A.cache_begin()
    local same = A.primary_root() == ROOT and A.primary_ready() and A.signature(ROOT) == A.signature(ROOT)
        and R.find() == R.find()
    A.cache_end()
    local outside = lookups
    R.find(); R.find()
    check(same and outside == 1 and lookups == 3, "one callback resolves Leon once; outside a callback every call resolves ("
        .. outside .. "," .. lookups .. ")")
    local plain_singleton, player_go = sdk.get_managed_singleton, root_go
    sdk.get_managed_singleton = function(name)
        if name ~= "app.CharacterManager" then return plain_singleton(name) end
        local context = {call = call, get_GameObject = function() return player_go end}
        return {call = call, getPlayerContextRefFast = function() return context end}
    end
    lookups = 0
    check(R.find() and R.find().root == ROOT and lookups == 0, "Leon as the player comes from the player context without a scene search")
    local grace = make_go(ROOT, "cp_A100", nil, nil, 98)
    player_go = grace
    check(R.find() and R.find().root == ROOT and lookups == 0, "Grace as the player also comes from the player context")
    player_go = make_go({}, "cp_A200", nil, nil, 99)
    check(R.find() and R.find().root == ROOT and lookups == 2, "another player character falls back to the scene search")
    local plain_scene_find = SCENE.findGameObject
    SCENE.findGameObject = function(self, name) lookups = lookups + 1; return name == "cp_A100" and grace or nil end
    lookups = 0
    local found_grace = R.find(); local after_one = lookups
    check(found_grace and after_one == 2, "the scene search tries Leon, then Grace")
    SCENE.findGameObject = plain_scene_find
    player_go = root_go
    -- photo mode: the photo copy's parts sit directly under PlayerPhotoObject
    local PHOTO, booted, photo_valid = {call = call, get_address = function() return 110 end,
        get_Child = function() return FACE end}, true, false
    local photo_go = {call = call, get_address = function() return 111 end, get_Name = function() return "PlayerPhotoObject" end,
        get_Valid = function() return photo_valid end, get_DrawSelf = function() return true end,
        get_Transform = function() return PHOTO end}
    PHOTO.get_GameObject = function() return photo_go end
    local selected, samples = -1, 0
    local ctrl = {get_field = function(_, key)
        return ({_CurrentBaseID=selected, _BaseBankID=7, _BaseObjectMotion=motion})[key]
    end}
    local player = {get_field = function(_, key) if key == "_FacialController" then return ctrl end end}
    local player_sig, with_player = A.signature(ROOT), sdk.get_managed_singleton
    sdk.get_managed_singleton = function(name)
        if name ~= "app.PhotoModeManager" then return with_player(name) end
        return {call = call, get_IsBoot = function() return booted end,
            get_field = function(_, key) if key == "_PlayerPhotoObjectController" then return player end end,
            getPlayerGameObjectPhotoMode = function() return photo_go end}
    end
    check(R.find() == nil and A.primary_root() == nil and A.gate() == false,
        "photo mode before the photo copy is built finds no character and does not fall back to the hidden player")
    photo_valid = true
    check(R.find() and R.find().root == PHOTO and A.primary_root() == PHOTO and A.gate() == true,
        "photo mode drives the photo copy once it is built (a later lookup retries)")
    check(A.signature(ROOT) == "RE9 face unavailable" and A.signature(PHOTO) ~= player_sig
        and #A.parts(PHOTO, FACE) > 0, "entering photo mode changes the signature, so the photo copy is scanned")
    check(R.photo_source(R.find()).root == ROOT and not R.find(ROOT),
        "only the photo copy can borrow the hidden player's animation without binding it")
    do
        local saved = CLIP
        local jaw = Signals.raw.parse("bone.jawOpen")
        local rig = Signals.bind(FACE, {1, jaw})
        motion.getMotionInfo = function(_, bank, id)
            samples = samples + 1
            CLIP = {[left] = id == 300 and .7 or .1}
            bone_clips[Hash.hash("C_Jaw")] = {q={x=math.sin(math.rad(9.15)/2),y=0,z=0,w=math.cos(math.rad(9.15)/2)}}
            return bank == 7 and id == selected
        end
        selected = 300
        Signals.read(rig,P,1)
        check(near(P[1],.7) and near(P[jaw],.5) and rig.native_sources[left]=="photo",
            "photo clip overrides native values and bone poses together")
        Signals.read(rig,P,1)
        check(samples == 1, "unchanged photo selection reuses the static pose")
        selected = 420
        Signals.read(rig,P,1)
        check(samples == 2 and near(P[1],.1), "switching expression samples the new photo clip")
        selected, CLIP, bone_clips, motion.getMotionInfo = -1, saved, {}, nil
        Signals.read(rig,P,1)
        check(not rig.photo and rig.native_sources[left]=="parameter" and samples==2,
            "none restores ordinary inputs without sampling an invalid clip")
    end
    booted = false
    check(not R.photo_source(R.find()), "photo source is discarded on exit")
    check(R.find() and R.find().root == ROOT and A.signature(ROOT) == player_sig,
        "leaving photo mode goes back to the player and rescans")
    sdk.get_managed_singleton = plain_singleton
    SCENE.findGameObject = plain_find
    check(A.inspect_before_scan, "periodic scans only compare the signature")
    local names, plain_name = 0, part40_go.get_Name
    part40_go.get_Name = function(...) names = names + 1; return plain_name(...) end
    R.find(); R.find()
    check(names == 0 and R.find().face == FACE, "a later lookup goes straight to the face's position without reading other parts")
    part40_go.get_Name = plain_name
    local face_to_hint = FACE.get_Next
    ROOT.get_Child = function() return PART40 end
    PART40.get_Next = function() return FACE end
    FACE.get_Next = function() return nil end
    check(R.find() and R.find().face == FACE, "a face that moved in the sibling chain is found again")
    ROOT.get_Child = function() return FACE end
    PART40.get_Next = function() return FACE end
    FACE.get_Next = face_to_hint
    R.find()
end
do
    local calls, seen = 0, nil
    sks_native = {motion_curves = function(address, indices)
        calls, seen = calls + 1, {address = address, n = #indices}
        local out = {}
        for i, index in ipairs(indices) do out[i] = NATIVE[params[index - 100]] or 0 end
        return out
    end}
    local nh = A.bind(FACE, {1, 2, 3, native_key})
    local before = param_reads
    local NP = {}; A.read(nh, NP, 1)
    check(calls == 1 and seen.address == 1900 and seen.n == 4 and param_reads == before
        and near(NP[1], .8) and near(NP[3], .09) and nh.status[left] == "parameter",
        "with the native plugin one call reads every parameter joint of a read")
    sks_native.motion_curves = function() error("plugin failed") end
    A.read(nh, NP, 1)
    check(near(NP[1], .8) and param_reads > before, "a failing plugin call falls back to Lua reads")
    sks_native = nil
end
face_name = "11"
check(not A.primary_ready() and #A.faces(ROOT) == 0, "without part 10 there is no face")
face_name = "10"; joint_count = 0
check(not A.primary_ready(), "part 10 without a skeleton is not a face")
joint_count = 400; visible = false
check(A.primary_root() == nil and not A.primary_ready(), "hidden Leon root is excluded")
visible = true

-- Core
local ok, _, msg = SKS.call("set_profile", {id = "re9_minimal"})
check(ok, "minimal automatic profile is available: " .. tostring(msg))
SKS.call("set_smoothing", {value = 0})
local function ticks(n) for _ = 1, n do CB.tick() end end
NATIVE[left] = .8
do
    local body = {mesh = m40, id = "ch0100_40_01", n = #CH40, names = CH40, has_writable = true}
    local function prepare() A.prepare_parts({body}) end
    local original = m40.get_ChannelWeightList
    m40.get_ChannelWeightList = function() return {call = call, get_Length = function() return #CH40 - 1 end} end
    prepare()
    m40.get_ChannelWeightList = original
    body_count = 1
    prepare()
    body_count = 0
    body.has_writable = false
    prepare()
    body.has_writable, body.names = true, {"unknown", left}
    prepare()
    body.names, body.n = CH40, #CH40 + 1
    prepare()
    body.n = #CH40
    local released = m40.get_BlendShapeReleasedBuffers
    m40.get_BlendShapeReleasedBuffers = function() return true end
    prepare()
    m40.get_BlendShapeReleasedBuffers = released
    check(preparations == 0, "no resize for short lists, partial counts, protected, stale or released parts")
    local writer = require("ShapeKeySystem_Core.Writer")
    check(not writer.set_weight(m40, 3, .5, "BodyKey", writer.begin_batch(m40)),
        "zero-count scan candidates are not writable")
end
check(body_count == 0 and not A.channel_writable("BodyKey", m40, 3), "no direct write before body initialization")
do
    local last, old = CHANNELS[#CHANNELS], sks_native
    CHANNELS[#CHANNELS] = "LooseOnly_116"
    sks_native = {mesh_names = function(path, n)
        if not path:find("ch0100_10_00.mesh", 1, true) or n ~= #CHANNELS then return end
        local out = {}
        for i=n,1,-1 do out[#out+1] = CHANNELS[i] end
        return out, "stamp"
    end}
    ticks(100)
    local found, forbidden
    for _, row in ipairs(ShapeKeySystemAPI.channels()) do
        if row.name == "LooseOnly_116" then found = row.raw_name end
        if row.name == CHANNELS[1] then forbidden = true end
    end
    check(found == "LooseOnly_116" and not forbidden, "loose mesh resolves a custom channel before native filtering")
    CHANNELS[#CHANNELS], sks_native = last, old
    SKS.call("rescan")
end
ticks(100)
check(body_count == #CH40 and preparations == 1, "first scan initializes the body once")
check(#SKS.state.scene.rigs == 1 and #SKS.state.scene.parts == 2, "Core scans one rig with the head and part 40")
check(near(WEIGHTS[4], .8) and near(WEIGHTS[5], .6) and near(WEIGHTS[6], .09),
    "native values drive the custom keys on the head mesh")
check(near(WEIGHTS40[0], .8) and near(WEIGHTS40[2], .09), "the same signals drive matching keys on part 40")
local native_writes = 0
for _, w in ipairs(writes) do if w[3] == nil and w[1] < 4 then native_writes = native_writes + 1 end end
check(native_writes == 0 and #writes > 0, "automatic output never writes native channels")
WEIGHTS[4], WEIGHTS[5], WEIGHTS[6], WEIGHTS40[0] = 0, 0, 0, 0
ticks(1)
check(near(WEIGHTS[4], .8) and near(WEIGHTS[5], .6) and near(WEIGHTS40[0], .8),
    "unchanged active outputs are restored after the game clears them")
ok, _, msg = SKS.call("set_sculpt_key", {name = "BodyKey", value = .5}); ticks(1)
check(ok and near(WEIGHTS40[3], .5), "a sculpt key on part 40 is written: " .. tostring(msg))
WEIGHTS40[3] = 0; ticks(1)
check(near(WEIGHTS40[3], .5), "the sculpt value survives per-frame engine clearing")
do
    local writer = require("ShapeKeySystem_Core.Writer")
    local calls, address, count, first, second = 0
    sks_native = {write_weights = function(mesh, indices, values, n)
        calls, address, count = calls + 1, mesh, n
        first, second = indices[1], indices[2]
        return n
    end}
    local batch = writer.begin_batch(m)
    check(not writer.set_weight(m, 0, .5, left, batch)
        and not writer.set_weight(m, #CHANNELS, .5, "jawOpen", batch), "native batch rejects protected and invalid slots")
    writer.set_weight(m, 4, .4, "eyeBlinkLeft", batch)
    writer.set_weight(m, 5, .6, "eyeBlinkRight", batch)
    writer.flush(batch)
    check(calls == 1 and address == mesh_id and count == 2 and first == 4 and second == 5,
        "two custom keys share one native write")
    sks_native.write_weights = function() error("unavailable") end
    batch = writer.begin_batch(m40)
    writer.set_weight(m40, 3, .25, "BodyKey", batch)
    writer.flush(batch)
    check(near(WEIGHTS40[3], .25), "failed native batch falls back to the Lua writer")
    sks_native = nil
end
check(not ShapeKeySystemAPI.set("test", left, 1), "public API cannot target a native name")
local before = #writes
active = false; ticks(1)
check(#writes == before, "root disappearance drops old targets before another write")
active = true; ticks(100)
before = #writes; mesh_id = 1001; ticks(1)
check(#writes == before, "a replaced head mesh stops writes before it warms up")
ticks(100)
check(#writes > before, "the replacement is rescanned and driven after warm-up")
before = #writes; scene_id = 801; ticks(1)
check(#writes == before, "a scene change invalidates the old targets even at the same addresses")
ticks(100)
check((INT_WRITES or 0) == 0, "all engine weights are System.Single-compatible Lua floats")
check(not SKS.state.debug.status:find("error", 1, true), "tick finishes without a runtime error")

-- face-bone rules (labels without taps) and diagnostics
local Bones = require("ShapeKeySystem_Games.RE9.Bones")
local function q(degrees)
    local a = math.rad(degrees) / 2
    return {x=math.sin(a),y=0,z=0,w=math.cos(a)}
end
local poses = {LU={base=q(11),value=q(36)},LL={base=q(-4),value=q(-14)}}
FACE.getJointByName = function(_, name)
    local pose = poses[name]
    if not pose then return end
    return {call=call,get_Name=function()return name end,
        get_BaseLocalRotation=function()return pose.base end,get_LocalRotation=function()return pose.value end,
        get_LocalPosition=function()return pose.position or{x=.01,y=.02,z=.03}end,
        get_BaseLocalPosition=function()return pose.base_position or{x=.011,y=.021,z=.031}end}
end
local function rule(a,b)
    local terms={{bone=a,axis={1,0,0},weight=1}}
    if b then terms[2]={bone=b,axis={1,0,0},weight=-1}end
    return {lo=5,hi=35,terms=terms}
end
check(Bones.configure({eyeWideLeft=rule('LU','LL')}), "bone rules validate")
local bv, angle = Bones.read(R.find(), 'eyeWideLeft')
check(near(bv, 1) and near(angle, 35), "a bone measurement subtracts each joint's own nonidentity base pose")
do
    check(A.instance_auto_profile and A.hold_faces()[1] == FACE, "unbound RE9 heads support hold and instance profile fallback")
    local native = {}
    for _, name in ipairs({"L_Brow_01","C_Chin_02","R_UprLdEdge_02","L_Eye","Head_0","FacialJnt_Face","L_Brow_01_extra"}) do
        native[#native+1] = {call=call,get_Name=function()return name end}
    end
    local face = {call=call,get_Joints=function()return {get_elements=function()return native end}end}
    check(#A.expression_joints(face)==3 and #A.face_layers(FACE)>0, "hold excludes eye, head, helpers and accessory joints")
    local hold = require("ShapeKeySystem_Core.FaceHold")
    local active, sample = hold.active, hold.pose
    hold.active = function()return true end
    hold.pose = function(addr,name) if addr==FACE:get_address() and name=="LU" then return {}, q(11) end end
    local _, captured = Bones.read(R.find(), 'eyeWideLeft')
    hold.active, hold.pose = active, sample
    check(near(captured,10), "bone driver reads the pose before hold")
end
local jq=poses.LU.value;poses.LU.value={x=-jq.x,y=-jq.y,z=-jq.z,w=-jq.w}
check(near(Bones.read(R.find(),'eyeWideLeft'), 1), "quaternion sign changes leave the measurement unchanged")
poses.LU.value={x=0,y=0,z=0,w=0}
local _, _, state = Bones.read(R.find(),'eyeWideLeft')
check(state and state:find('pose_unavailable',1,true), "invalid bone quaternions fail closed")
poses.LU.value=jq
check(not Bones.validate({jawOpen={lo=0,hi=0,terms={{bone='Jaw',axis={1,0,0}}}}}), "zero calibration ranges are rejected")
check(not Bones.validate({jawOpen={lo=0,hi=1,terms={{bone='Jaw',axis={2,0,0}}}}}), "nonunit projection axes are rejected")
local data = json.load_file('ShapeKeySystem/builtin/re9/leon.json')
do
    check(Signals.configure(data), "stock bone rules configure for stripped heads")
    local jaw, eye = Signals.raw.parse("bone.jawOpen"), Signals.raw.parse("bone.eyeBlinkLeft")
    local h = Signals.bind(FACE, {jaw, eye})
    bone_clips[Hash.hash("C_Jaw")] = {q=q(9.15)}
    bone_clips[Hash.hash("L_UprLdEdge_02")] = {p={x=0,y=-.00375,z=0}}
    bone_clips[Hash.hash("L_LwrLdEdge_02")] = {p={x=0,y=0,z=0}}
    local before = clip_passes
    Signals.read(h,P,1)
    check(near(P[jaw],.5) and near(P[eye],.5), "missing facial joints use relative clip rotation and translation")
    check(clip_passes == before + 1, "missing joints share one clip pass")
    bone_clips = {}
    Signals.read(h,P,1)
    check(not h.bone_joints.C_Jaw, "missing tracks never reuse a prior pose")
end
data.bone_fallbacks = {eyeWideLeft = rule('LU','LL'), eyeBlinkLeft = rule('LU','LL'), jawOpen = rule('LU','LL')}; data.expression_fallbacks = {}
check(Signals.configure(data), "a label measured from bones configures alongside native taps")
local wide = Signals.raw.parse('eyeWideLeft')
local bh = Signals.bind(FACE, {1, wide}); Signals.read(bh, P, 1)
check(near(P[1], .8) and near(P[wide], 1) and bh.sources.eyeWideLeft == 'bones' and bh.sources.eyeBlinkLeft == 'native',
    "native taps and bone rules feed one read")
do
    local profile = require("ShapeKeySystem_Core.Profile")
    local reads = require("ShapeKeySystem_Core.BoneReads")
    local blink, jaw = profile.signals.by_name["blink.L"], profile.signals.by_name.jawOpen
    local bone = A.raw.parse("bone.eyeBlinkLeft")
    check(profile.signals.has_bone and A.raw.is_bone(bone) and not A.raw.is_bone(1)
        and A.raw.label(bone) == "bone.eyeBlinkLeft" and blink.fallback[1] == bone,
        "dictionary binds distinct native and bone keys")
    local keys = profile.signal_keys(blink)
    for _, k in ipairs(profile.signal_keys(jaw)) do keys[#keys + 1] = k end
    local rig, raw = A.bind(FACE, keys), {}
    local now, clock = 0, os.clock
    os.clock = function() return now end
    local jl, jr = NATIVE[jaw_l], NATIVE[jaw_r]
    NATIVE[jaw_l], NATIVE[jaw_r] = 0, 0
    local function sample(t)
        now = t
        A.read(rig, raw, 1)
        return profile.signal_value(blink,raw), profile.signal_value(jaw,raw)
    end
    sample(0)
    local eye, mouth = sample(.55)
    check(near(eye,.8) and mouth>0 and mouth<1, "active eye keeps native priority while idle jaw fades in")
    sample(.65)
    eye, mouth = sample(.75)
    check(near(mouth,1) and near(eye,.8), "jaw reaches full bone strength independently")
    local other = A.bind(FACE, keys)
    local other_raw = {}
    A.read(other, other_raw, 1)
    check(near(profile.signal_value(jaw,other_raw),0), "each face starts with an independent gate")
    NATIVE[jaw_r] = .4
    eye,mouth = sample(.8)
    check(near(mouth,.4), "native jaw immediately takes priority without adding the bone value")
    local before = param_reads
    profile.game_raws_off = true
    sample(.9)
    check(param_reads == before and near(raw[1],0) and near(profile.signal_value(blink,raw,{0,1}),1),
        "bone only skips native curves and ignores the gate")
    profile.game_raws_off, reads.off = false, true
    local lookup, n = FACE.getJointByName, 0
    FACE.getJointByName = function(...) n=n+1; return lookup(...) end
    sample(1)
    check(n==0 and near(raw[bone],0) and near(raw[1],.8), "native only skips face joint reads and clears stale values")
    FACE.getJointByName, reads.off, os.clock = lookup, false, clock
    NATIVE[jaw_l], NATIVE[jaw_r] = jl, jr
end
data.expression_fallbacks = {eyeWideLeft = rule('LU')}
check(not Signals.configure(data), "a label cannot be measured by two bone rules")
data.taps.eyeBlinkLeft = {"HeadSkinned_blendShape.Unknown"}
check(not Signals.configure(data), "a tap outside the native names is rejected")
check(Signals.configure(json.load_file('ShapeKeySystem/builtin/re9/leon.json')), "the builtin data configures")
local diagnostic = A.native_snapshot({include_native_outputs = true})
check(diagnostic and near(diagnostic.taps[left], .8) and diagnostic.native_sources[left] == 'parameter'
    and diagnostic.outputs['re9.native.UprLdDn_00_L'] ~= nil and diagnostic.status[left] == nil
    and diagnostic.status[P_ .. 'NekTns_L'] == 'unavailable',
    'snapshots report native values and their source; status lists only unreadable natives')
local N=require('ShapeKeySystem_Core.NativeSignals')
check(N.command(A,{action='snapshot'}),'formal snapshot command is accepted')
local snapshot_ok,snapshot_error=pcall(N.tick,A,true,{})
check(snapshot_ok and N.state.file and json.load_file(N.state.file), 'the shared recorder saves RE9 snapshots: '..tostring(snapshot_error))
N.command(A,{action='start',label='RE9 integration'});N.tick(A,true,{})
check(N.state.recording and N.state.samples==1,'recording starts with a valid RE9 sample')
generation = 3
N.command(A,{action='snapshot'});N.tick(A,true,{})
check(not N.state.recording,'an identity change ends recording instead of joining two rigs')
check(query_refs.created == 2 and query_refs.permanent == 2, 'motion query objects are created once and held by the engine')
generation = 1

dofile('tests_re9_bulk.lua')({check=check,Signals=Signals,R=R,Hash=Hash,poses=poses,FACE=FACE,
    SKS=SKS,ticks=ticks,near=near,refresh_channels=function()
        wc,length,mesh_id=#CHANNELS,#CHANNELS,mesh_id+1
    end})
do
    local api = ShapeKeySystemAPI
    check(api.actor_of("ch0100_10_00") == "leon" and api.actor_of("ch0200_10_00") == "grace"
        and api.actor_of("Character/ch/ch02/0250/40/00/ch0250_40_00.mesh") == "grace"
        and api.actor_of("ch0900_10_00") == nil, "AVM head ids and paths resolve to separate actors")
    local plain = sdk.get_managed_singleton
    local function object(t) t.call = call; return t end
    local other = object({get_address = function() return 110 end})
    local face = object({get_address = function() return 120 end, get_Parent = function() return other end})
    local other_motion = setmetatable({
        get_address = function() return 2900 end,
        getCalculatedLocalPosition = function() return {x = .26, y = 0, z = 0} end,
    }, {__index = motion})
    local head_go = make_go(face, "10", nil, other_motion, 119)
    other_motion.get_GameObject = function() return head_go end
    face.get_GameObject = function() return head_go end
    local go = make_go(other, "cp_A100", nil, nil, 109)
    go.get_Draw = function() return true end
    other.get_GameObject = function() return go end
    other.get_Child = function() return face end
    local viewing, playing, partner = true, false, false
    local view = object({get_Active = function() return viewing end})
    local item = object({get_GameObject = function() return object({get_Transform = function()
        return object({get_Child = function() return other end})
    end}) end})
    local npc = object({get_GameObject = function() return root_go end})
    local list = object({get_Count = function() return partner and 1 or 0 end, get_Item = function() return npc end})
    local player = object({get_GameObject = function() return partner and go or root_go end})
    local event = object({get_BindGameObjects = function()
        return {get_elements = function() return {go, go} end}
    end})
    local events = object({get_Count = function() return 1 end, get_Item = function() return event end})
    local managers = {
        ["app.GuiManager"] = object({get_FigureView = function() return view end}),
        ["app.DetailSearchManager"] = object({get_CurrentItem = function() return item end}),
        ["app.CharacterManager"] = object({getPlayerContextRefFast = function() if not viewing then return player end end,
            get_NPCContextList = function() return list end}),
        ["app.TimelineEventMediator"] = object({get_IsPlayingCutScene = function() return playing end,
            get_field = function() return events end}),
    }
    sdk.get_managed_singleton = function(name) return managers[name] end
    check(A.primary_root() == other and A.actor_of(face) == "grace" and not R.find(ROOT),
        "a figure without a player excludes the old scene root")
    viewing, playing = false, true
    root_go.get_Draw = function() return true end
    go.get_Name = function() return "ch0200_00" end
    go.getComponent = function(_, t) if t == "app.TimelineEventActorFakeCharacter" then return go end end
    A.cache_begin()
    local extras = A.additional_faces()
    check(A.primary_root() == ROOT and #extras == 1 and extras[1] == face and A.face_root(face) == other,
        "timeline Grace and player Leon have independent roots")
    local Actors = require("ShapeKeySystem_Core.Actors")
    Actors.refresh(nil, true)
    check(#Actors.list == 2 and Actors.player == "leon" and api.actor_of(face) == "grace",
        "Core groups both characters and resolves the alternate face")
    local handle = A.bind(face, {1})
    local values = {}
    A.read(handle, values, 1)
    check(near(values[1], .26) and handle.root == "110", "other face samples its own Motion")
    local sig = A.signature(other)
    check(sig ~= A.signature(ROOT) and sig == A.signature(other), "signatures stay separate")
    A.cache_end()
    root_go.get_Draw = function() return false end
    check(A.primary_root() == other and not R.find(ROOT), "a hidden player yields to the visible timeline actor")
    root_go.get_Draw = function() return true end
    playing = false
    A.read(handle, values, 1)
    check(A.signature(other) == "RE9 face unavailable" and handle.sources.eyeBlinkLeft == "head_unavailable",
        "an absent actor cannot fall back to the player")
    partner = true
    go.get_Name = function() return "cp_A110" end
    local name = root_go.get_Name
    root_go.get_Name = function() return "cp_E800" end
    Actors.refresh(nil, true)
    check(A.primary_root() == other and A.additional_faces()[1] == FACE and Actors.player == "grace"
        and api.actor_of(FACE) == "leon", "Grace and partner Leon appear as different people")
    local copy = object({get_address = function() return 310 end, get_Child = function() return face end})
    local photo_go = make_go(copy, "PlayerPhotoObject", nil, nil, 311)
    managers["app.PhotoModeManager"] = object({get_IsBoot = function() return true end,
        getPlayerGameObjectPhotoMode = function() return photo_go end})
    A.cache_begin()
    check(A.primary_root() == copy and not R.find(other) and A.actor_of(face) == "grace"
        and A.additional_faces()[1] == FACE and A.actor_of(FACE) == "leon",
        "photo Grace replaces only the player while partner Leon stays on his own root")
    check(R.photo_source(R.find()).root == other and not R.photo_source(R.find(ROOT)),
        "partner Leon cannot borrow Grace's photo animation")
    A.cache_end()
    root_go.get_Draw = function() return false end
    check(#A.additional_faces() == 0, "hidden partner is excluded in photo mode")
    root_go.get_Draw = function() return true end
    managers["app.PhotoModeManager"] = nil
    check(A.primary_root() == other and A.additional_faces()[1] == FACE, "leaving photo mode restores both actors")
    do
        local profile = require("ShapeKeySystem_Core.Profile")
        local old, oldBody = CHANNELS, CH40
        CH40={"body_a","body_b","body_c","BodyKey"}
        CHANNELS={old[1],old[2],old[3],old[4],"re9_background_a","re9_background_b","re9_background_c",old[8]}
        json.dump_file("ShapeKeySystem/mods/profiles/re9_partner.json",{schema="sks.profile/1",channels={
            {name=CHANNELS[5],group="eye",const=.33},{name=CHANNELS[6],group="mouth",const=.66},
            {name=CHANNELS[7],group="mouth",const=.5}}})
        profile.load_all()
        SKS.call("select_actor",{id="grace"})
        SKS.on_rebuilt()
        ticks(180)
        local found=false
        for _, entry in ipairs(SKS.state.scene.additional.instances or {}) do
            if entry.profile=="re9_partner" and entry.channels==3 then found=true end
        end
        check(found, "unbound partner uses its own matching profile while Grace is selected")
        CHANNELS, CH40=old,oldBody
        SKS.on_rebuilt()
    end
    local revision, reads, slot, shown = 1, 0, 1, true
    list.get_address = function() return 101 end
    list.get_field = function(_, field) if field == "_version" then return revision end end
    list.get_Count = function() return 4 end
    list.get_Item = function(_, i)
        reads = reads + 1
        return i == slot and npc or player
    end
    root_go.get_Draw = function() return shown end
    local function partners()
        A.cache_begin()
        local faces = A.additional_faces()
        A.cache_end()
        return #faces
    end
    check(partners() == 1 and reads == 4, "new list scans NPCs")
    shown = false
    check(partners() == 0 and reads == 5, "stable list rechecks only the partner and notices hiding")
    slot, revision, shown = 2, 2, true
    check(partners() == 1 and reads == 9, "same-size list revision updates the partner slot")
    slot = nil
    check(partners() == 0, "a stale slot cannot retain Leon")
    slot = 3
    local perf = require("ShapeKeySystem_Core.Perf")
    perf.frame = perf.frame + 15
    check(partners() == 1, "in-place replacement is discovered on periodic refresh")
    root_go.get_Name, sdk.get_managed_singleton = name, plain
end
do
    local original = sdk.get_managed_singleton
    local function obj(o)
        o.call = function(self, name) return self[name] end
        o.get_field = o.call
        o.get_address = function(self) return tostring(self) end
        return o
    end
    local function test_actions(signals)
        local saved, clock = sdk, os.clock
        local now, hooks = 10, {}
        os.clock = function() return now end
        sdk = {
            typeof=function(n) return n end,
            find_type_definition=function() return {get_method=function(_,name) return name end} end,
            hook=function(m,pre) hooks[m]=pre end, to_int64=function(x) return x end
        }
        signals.init()
        local action, sub = obj({get_Hash=2959876627}), obj({get_Hash=4170644924})
        local board = obj({get_ActionState=obj({get_Action=action}), get_SubActionState=obj({get_Action=sub})})
        local parry = obj({get_IsJustParry=true})
        local units = obj({ContainsKey=true, get_Item=parry})
        local updater = obj({get_ActionBlackboardUnit=board,get_Blackboard=obj({_Units=units})})
        updater.get_address=function() return 77 end
        updater.get_Blackboard.get_field=updater.get_Blackboard.call
        local player = obj({get_Updater=updater})
        local function read() return signals.read(player) end
        assert(not read().is_fatal_kick and not read().is_parry and read().parry==0)
        action.get_Hash=3873251877
        assert(read().is_parry and read().parry==2)
        parry.get_IsJustParry=false
        assert(read().parry==1)
        action.get_Hash=4021829840
        parry.get_IsJustParry=true
        assert(read().is_fatal_kick and not read().is_big_parry)
        local node=obj({get_MotionName="ch0100_ch4000g1600_Revolver_head_shot_die_F_c00"})
        local layer=obj({getMotionNodeCount=1,["getMotionNode(System.UInt32)"]=node})
        updater.get_Motion=obj({["getLayer(System.UInt32)"]=layer})
        action.get_Hash=1001403660
        assert(read().melee_action==4 and read().is_gun_finisher)
        node.get_MotionName="ch0100_ch4000g1340_shotgun3_head_shot_die_F"
        assert(read().melee_action==4 and read().is_gun_finisher)
        node.get_MotionName="ch0100_ch4000g1440_machinegun3_head_shot_die_F_c00"
        assert(read().melee_action==4 and read().is_gun_finisher)
        node.get_MotionName="ch0100_Grapple_ch4000g1110_handgun_head_Shoot_die"
        assert(read().melee_action==4 and read().is_gun_finisher)
        node.get_MotionName="ch0100_ch4000g1102_wall_head_Stomping_F_R_c00"
        assert(read().melee_action==4 and not read().is_gun_finisher)
        node.get_MotionName="ch0100_ch4000g1101_wall_head_Stomping_F_L_c00"
        assert(read().melee_action==4 and not read().is_gun_finisher)
        node.get_MotionName="ch0100_ch4000g1000_Axe_kneeling_down_Front_F"
        assert(read().melee_action==4 and not read().is_gun_finisher)
        node.get_MotionName="ch0100_Grapple_ch4000g1020_Axe_floor_down_Front_F"
        assert(read().melee_action==4 and not read().is_gun_finisher)
        node.get_MotionName="ch0100_Grapple_ch4000g1041_Axe00_Sneak_Kill_Front_L"
        assert(read().melee_action==4 and not read().is_gun_finisher)
        node.get_MotionName="ch0100_Grapple_ch4000g1043_Axe00_Sneak_Kill_Front_VerB"
        assert(read().melee_action==4 and not read().is_gun_finisher)
        node.get_MotionName="ch0100_ch4000g1162_axe_pursuit_R"
        assert(read().is_pursuit_melee and read().melee_action==4 and read().is_fatal_kill)
        action.get_Hash=2154304614
        assert(read().is_pursuit_melee and read().melee_action==1 and not read().is_fatal_kill)
        action.get_Hash=1001403660
        node.get_MotionName="ch0100_ch4000g0002_damage_bite_wp4000_escape_c08"
        assert(read().melee_action==0 and not read().is_fatal_kill)
        node.get_MotionName="ch0100_ch4000g0002_damage_bite_dead_c10"
        assert(read().melee_action==0 and not read().is_fatal_kill)
        node.get_MotionName="ch0100_ch0900g0040_EM_Axe_Kalambit_c00"
        assert(read().melee_action==0)
        action.get_Hash=2880481415
        assert(read().is_dodging)
        sub.get_Hash=946853737
        assert(read().is_pump_action)
        hooks.execDryFire({[2]=77})
        assert(read().is_shoot_dry_fire)
        updater.get_address=function() return 78 end
        assert(not read().is_shoot_dry_fire)
        updater.get_address=function() return 77 end
        now=11
        assert(not read().is_shoot_dry_fire)
        assert(signals.read(nil).is_parry==nil)
        sdk,os.clock=saved,clock
    end
    local path = "ShapeKeySystem_Games.RE9.ActionSignals"
    local original_signals = package.loaded[path]
    package.loaded[path] = nil
    test_actions(require(path))
    package.loaded[path] = original_signals
    local hp = obj({get_CurrentHitPoint=484, get_CurrentMaximumHitPoint=1200, get_HitPointRatio=484/1200, get_Invincible=false})
    local common = obj({get_IsCrouch=true, get_IsIdle=true, get_IsRun=false, get_EquipWeaponID=obj({["asValue()"]=103})})
    local state = obj({get_CurrentBattleState=2, get_IsBattleState=false})
    local ctx = obj({get_Common=common, get_GameObject=obj({get_Name="cp_A000"}), get_HitPoint=hp,
        get_IsDead=false, get_HitPointVital=1, get_CurrentViewMode=0,
        get_Updater=obj({get_BattleStateBlackboardUnit=state})})
    local facial = obj({_CurrentBaseID=420})
    local pm = obj({get_IsBoot=true, _PlayerPhotoObjectController=obj({_FacialController=facial})})
    local manager = obj({getPlayerContextRefFast=ctx})
    local managers = {["app.CharacterManager"]=manager, ["app.PhotoModeManager"]=pm,
        ["app.TimelineEventMediator"]=obj({get_IsPlayingCutScene=false}),
        ["app.GuiManager"]=obj({get_FigureView=obj({get_Active=false})})}
    sdk.get_managed_singleton = function(name) return managers[name] end
    local C = require("ShapeKeySystem_Core.Conditions")
    check(#A.conditions.defs == 44 and C.defs.photo_expression, "RE9 adapter installs the condition catalog")
    C.clear()
    C.sample(1)
    local v = C.V
    check(near(v.hp_pct,484/12) and v.hp_vital==1 and v.is_invincible==false, "native health and vital")
    check(v.is_idle and v.is_crouch and v.is_run==false and v.weapon_id==103, "independent actions and weapon ID")
    check(v.is_battle==false and v.battle_phase==2 and v.player_character==0 and v.view_mode==0, "battle and player state")
    check(C.eval_condition({type="photo_expression",value=420}) and not C.eval_condition({type="is_shooting",value=false}),
        "photo selection and unavailable actions")
    local aim={logic="OR",conditions={{type="hold_state",op="==",value=1},{type="is_wheel",value=true}}}
    check(C.migrate(aim.conditions[2]) and aim.conditions[2].type=="is_hold_idle", "RE4 wheel maps to stationary aim")
    local wanted={hp_change=true,hold_state=true,is_hold_idle=true}
    common.get_IsHoldWalk, common.get_IsHoldIdle, common.get_IsHolding = true,false,true
    hp.get_CurrentHitPoint=450
    C.sample(2,wanted)
    check(C.eval_rule(aim) and C.eval_condition({type="hp_change",op="==",value=1}), "RE4 moving aim and damage work with selective sampling")
    common.get_IsHoldWalk,common.get_IsHoldIdle = false,true
    C.sample(2,wanted,true)
    check(C.eval_rule(aim) and v.hold_state==2 and v.hp_change==0, "standing aim and stable health")
    common.get_IsHoldIdle=false
    C.sample(2,wanted,true)
    check(not C.eval_rule(aim) and v.hold_state==3, "raising the weapon does not trigger the aiming rule")
    hp.get_CurrentHitPoint=440
    C.sample(2,nil,true)
    check(v.hp_decreased and not v.hp_increased, "damage is a one-sample event")
    ctx.get_address=function() return "new" end
    hp.get_CurrentHitPoint=600
    C.sample(3)
    check(not v.hp_increased, "changing player resets the health baseline")
    C.sample(4,{is_idle=true})
    check(v.is_idle and v.weapon_id==nil and v.hp_pct==nil, "only requested groups are sampled")
    manager.getPlayerContextRefFast=nil
    facial._CurrentBaseID=-1
    C.sample(5)
    check(v.photo_expression==-1 and v.is_photo_mode and v.is_idle==nil, "scene values survive an absent player")
    pm.get_IsBoot=false
    C.sample(6)
    check(v.photo_expression==nil and v.is_photo_mode==false, "leaving photo mode clears the selection")
    C.clear()
    sdk.get_managed_singleton=original
end
print(string.format("RE9 %d assertions; FAILS: %d", assertions, failures))
if failures > 0 then error("RE9 adapter tests failed") end
