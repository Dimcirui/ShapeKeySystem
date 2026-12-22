-- ShapeKeySystem: RE9 player parts. Facial animation plays on part "10" whatever mesh a mod puts
-- there, so that part's Motion is the signal source; any part mesh may carry the custom keys.
--
-- In photo mode the parts come from the photo copy instead of the hidden player. The root address
-- is part of the face identity, so entering or leaving photo mode rescans like a part rebuild.
--
-- Shadow copies, sticky props and weapon meshes are excluded. Engine objects are returned to the
-- caller; the lookup cache keeps them only until the engine callback ends.
local Perf = require("ShapeKeySystem_Core.Perf")
local R = {}
local mesh_type, motion_type, scene_type
R.FACE_PART = "10"
local EXCLUDED = {Shadow = true, ShadowBody = true, StickyPropObject = true}

-- 单次引擎回调内的查找缓存：场景、玩家根对象与面部只解析一次，回调结束即丢弃。
local memo, memo_token = nil, 0
function R.cache_begin() memo_token = memo_token + 1; memo = {token = memo_token} end
function R.cache_end() memo = nil end
-- 当前缓存窗口的编号，窗口外为 nil；只用于比较，不含引擎对象
function R.cache_token() return memo and memo.token end

function R.call(object, method, ...)
    if type(object)~='table'and type(object)~='userdata'then return nil end
    local ok, value = pcall(object.call, object, method, ...)
    if ok then return value end
end
local call = R.call
function R.address(object)
    if type(object)~='table'and type(object)~='userdata'then return nil end
    local ok, value = pcall(object.get_address, object)
    return ok and tostring(value) or nil
end
local function raw_address(object)
    if type(object)~='table'and type(object)~='userdata'then return nil end
    local ok, value = pcall(object.get_address, object)
    return ok and math.type(value) == "integer" and value or nil
end
function R.integer(value, cap)
    return type(value) == "number" and value >= 0 and value <= cap and value % 1 == 0
end
-- 遍历部件树时反复调用相同方法。只缓存方法定义，节点和组件每次从当前树取得。
local function accessor(type_name, name)
    local def = sdk.find_type_definition(type_name)
    local method = def and def:get_method(name)
    if not method then return function(obj, ...) return call(obj, name, ...) end end
    local invoke = method.call
    return function(obj, ...)
        if not obj then return end
        local ok, value = pcall(invoke, method, obj, ...)
        if ok then return value end
    end
end
local first_child, next_child, owner, go_name
function R.mesh(tr) return R.component(owner(tr), mesh_type) end
function R.motion(tr) return R.component(owner(tr), motion_type) end
function R.name(tr) return go_name(owner(tr)) end
function R.path(mesh)
    local path = call(call(mesh, "getMesh"), "get_ResourcePath")
    return type(path) == "string" and path:gsub("\\", "/"):lower():gsub("^@?/?", ""):gsub("%.mesh%.%d+$", ".mesh") or ""
end
local function current_scene()
    local manager = sdk.get_native_singleton("via.SceneManager")
    if not manager or not scene_type then return nil end
    local ok, scene = pcall(sdk.call_native_func, manager, scene_type, "get_CurrentScene")
    return ok and scene or nil
end
function R.scene()
    if not memo then return current_scene() end
    if memo.scene == nil then memo.scene = current_scene() or false end
    return memo.scene or nil
end
R.ROOT_NAMES = {"cp_A000", "cp_A100", "cp_A110"}
local players = {cp_A000 = "leon", cp_A100 = "grace", cp_A110 = "grace"}
local function singleton(name)
    local ok, manager = pcall(sdk.get_managed_singleton, "app." .. name)
    if ok then return manager end
end
local function drawn(go)
    return call(go, "get_Valid") == true and call(go, "get_DrawSelf") == true
end
-- 照相模式里原玩家被隐藏，屏幕上是 PlayerPhotoObject：按当前服装另建的一整套部件，直接挂在它下面。
-- 第一个结果为 true 表示照相模式开着；副本还没建好时第二个结果为 nil，这时也不退回原玩家。
local function photo_root()
    local ok, manager = pcall(sdk.get_managed_singleton, "app.PhotoModeManager")
    if not ok or call(manager, "get_IsBoot") ~= true then return false end
    local go = call(manager, "getPlayerGameObjectPhotoMode")
    return true, drawn(go) and go or nil
end
-- 过场的演员表可能只含隐藏的主控。绑定对象中有同名特效,用替身组件区分。
local hints = {}
local fake_type
local puppet_models = {ch0100 = "leon", ch0200 = "grace"}
local event_hints = {}
local function timeline(manager, add)
    local events = manager:get_field("_ActiveEvents")
    local active = {}
    fake_type = fake_type or sdk.typeof("app.TimelineEventActorFakeCharacter")
    if not fake_type then return end
    for i = 0, (call(events, "get_Count") or 0) - 1 do
        local objects = call(call(events, "get_Item", i), "get_BindGameObjects")
        if objects then
            -- 一段过场会绑定上百个物体。只缓存候选下标,每次从当前数组取对象并核对组件。
            local key = R.address(objects)
            local slots = key and event_hints[key]
            local array = objects:get_elements()
            if not slots or slots.expires <= memo_token then
                slots = {expires = memo_token + 30}
                for index, go in pairs(array) do
                    local name = go_name(go)
                    if name and puppet_models[name:match("^(ch%d%d%d%d)_%d+$")] then
                        slots[#slots + 1] = index
                    end
                end
                table.sort(slots)
            end
            if key then active[key] = slots end
            for _, index in ipairs(slots) do
                local go = array[index]
                local name = go_name(go)
                local actor = name and puppet_models[name:match("^(ch%d%d%d%d)_%d+$")]
                if actor and call(go, "get_Draw") and R.component(go, fake_type) then add(go, actor) end
            end
        end
    end
    event_hints = active
end

-- NPC 列表的版本不随角色显隐变化。只记里昂的下标，每次重取对象并检查名字和可见性。
local npc_hint
local function collect_partner(list, add)
    local count = tonumber(call(list, "get_Count")) or 0
    if count == 0 then npc_hint = nil; return end
    local address = raw_address(list)
    local ok, version = pcall(list.get_field, list, "_version")
    local cacheable = memo and address and ok and type(version) == "number"
    local function inspect(i)
        local go = call(call(list, "get_Item", i), "get_GameObject")
        if go_name(go) ~= "cp_E800" then return false end
        if call(go, "get_Draw") then add(go, "leon") end
        return true
    end
    local hint = npc_hint
    if cacheable and hint and hint.address == address and hint.version == version and hint.count == count
        and Perf.frame - hint.frame < 15 then
        local valid = true
        for _, i in ipairs(hint) do if not inspect(i) then valid = false; break end end
        if valid then return end
    end
    hint = {address = address, version = version, count = count, frame = Perf.frame}
    for i = 0, count - 1 do
        if inspect(i) then hint[#hint + 1] = i end
    end
    npc_hint = cacheable and hint or nil
end

local function collect(scene)
    local roots = {actors = {}}
    local function add(go, actor)
        if not drawn(go) then return end
        local tr = call(go, "get_Transform")
        local key = R.address(tr)
        if key and not roots.actors[key] then
            roots[#roots + 1] = tr
            roots.actors[key] = actor or "photo"
        end
    end
    if not scene then
        local photo, copy = photo_root()
        local manager = singleton("CharacterManager")
        local player = call(call(manager, "getPlayerContextRefFast"), "get_GameObject")
        local actor = players[call(player, "get_Name")]
        if photo then
            add(copy, actor)
            -- 拍照副本可能只保留参数关节。原主控仅用来读取动画，不加入写入列表。
            if roots[1] and actor then roots.photo_source = call(player, "get_Transform") end
            -- 主控副本尚未建好时，同行里昂不能占用主控的配置。
            if roots[1] then collect_partner(call(manager, "get_NPCContextList"), add) end
            return roots
        end
        local view = call(singleton("GuiManager"), "get_FigureView")
        if call(view, "get_Active") == true then
            local item = call(singleton("DetailSearchManager"), "get_CurrentItem")
            local root = call(call(item, "get_GameObject"), "get_Transform")
            local child = call(root, "get_Child")
            for _ = 1, 256 do
                if not child then break end
                local id = players[R.name(child)]
                if id then add(call(child, "get_GameObject"), id) end
                child = next_child(child)
            end
            return roots
        end
        local mediator = singleton("TimelineEventMediator")
        roots.playing = call(mediator, "get_IsPlayingCutScene") == true
        if actor and (not roots.playing or call(player, "get_Draw")) then add(player, actor) end
        if roots.playing then
            local ok, err = pcall(timeline, mediator, add)
            if not ok and not R.timeline_error then log.warn("[SKS RE9] " .. tostring(err)) end
            R.timeline_error = not ok
        elseif next(event_hints) then
            event_hints = {}
        end
        collect_partner(call(manager, "get_NPCContextList"), add)
        if roots.playing and actor and roots.actors[R.address(roots[1])] ~= actor then
            for index, tr in ipairs(roots) do
                if roots.actors[R.address(tr)] == actor then
                    roots[1], roots[index] = tr, roots[1]
                    break
                end
            end
        end
        if roots.playing or #roots > 0 then return roots end
    end
    scene = scene or R.scene()
    for _, name in ipairs(R.ROOT_NAMES) do
        add(call(scene, "findGameObject(System.String)", name), players[name])
        if #roots > 0 then break end
    end
    return roots
end

function R.roots(scene)
    if not scene and memo and memo.roots then return memo.roots end
    local started = Perf.clock()
    local roots = collect(scene)
    Perf.record("root_lookup", Perf.clock() - started)
    if not scene then
        local source = R.address(roots.photo_source)
        for key in pairs(hints) do if not roots.actors[key] and key ~= source then hints[key] = nil end end
        if memo then memo.roots = roots end
    end
    return roots
end
function R.root(scene) return R.roots(scene)[1] end
-- The face is the part the facial driver animates: a direct child named "10" with a skeleton.
function R.is_face(tr)
    if R.name(tr) ~= R.FACE_PART then return false end
    local count = call(R.motion(tr), "get_JointCount")
    return R.integer(count, 8192) and count > 0
end
-- 非面部部件可能已有完整通道表和权重列表,但可写数量为 0。扫描时仍需核对通道名。
function R.channel_layout(mesh)
    local cn = call(mesh, "get_BlendShapeChannelNum")
    local wc = call(mesh, "get_BlendShapeChannelWeightCount")
    local length = call(call(mesh, "get_ChannelWeightList"), "get_Length")
    if call(mesh, "get_MeshReady") ~= true or call(mesh, "get_BlendShapeEnable") ~= true
        or call(mesh, "get_BlendShapeReleasedBuffers") ~= false then return nil end
    if not R.integer(cn, 8192) or cn == 0 or not R.integer(wc, 8192)
        or not R.integer(length, 8192) or (wc ~= 0 and wc < cn) or length < cn then return nil end
    return cn, wc, length
end

function R.bounds(mesh)
    local cn, wc, length = R.channel_layout(mesh)
    if cn and wc >= cn then return cn, wc, length end
end

-- visit(child, index): index counts from 0 along the sibling chain
local function children(tr, visit)
    local child, seen, n = first_child(tr), {}, 0
    while child and n < 256 do
        local id = R.address(child)
        if not id or seen[id] then break end
        seen[id], n = true, n + 1
        visit(child, n - 1)
        child = next_child(child)
    end
end

-- 上次找到的面部在根节点子链中的位置；只存地址字符串与序号，每次仍重新取对象并核对
local function find_face(current, root_address)
    local hint = hints[root_address]
    if hint and hint.root == root_address then
        local child = first_child(current)
        for _ = 1, hint.index do child = next_child(child) end
        if child and R.address(child) == hint.face and R.name(child) == R.FACE_PART then
            local motion = R.motion(child)
            local count = call(motion, "get_JointCount")
            if R.integer(count, 8192) and count > 0 then return child, motion, count end
        end
    end
    local face, index
    children(current, function(child, i)
        if not face and R.is_face(child) then face, index = child, i end
    end)
    hints[root_address] = face and {root = root_address, index = index, face = R.address(face)} or nil
    return face
end

local function find_head(current)
    local scene = R.scene()
    if not current then return nil end
    local root_address = R.address(current)
    local face, motion, count = find_face(current, root_address)
    if not face then return nil end
    motion = motion or R.motion(face)
    count = count or call(motion, "get_JointCount")
    local generation = call(motion, "get_SkeletonConstructCount")
    if not R.integer(generation, 0xFFFFFFFF) or not R.integer(count, 8192) or count == 0 then return nil end
    local id = table.concat({R.address(scene), root_address, R.address(face), R.address(motion),
        tostring(generation), tostring(count)}, ":")
    return {root = current, face = face, identity = id, root_address = root_address,
        motion = motion, generation = generation, count = count}
end
-- 缓存窗口内各调用方共享同一结果，不得修改或跨回调保存
local function head_at(roots, current)
    local key = R.address(current)
    if not key then return end
    if roots[key] == nil then
        local started = Perf.clock()
        local head = find_head(current)
        if head then
            head.actor = roots.actors[key]
            head.photo = roots.photo_source ~= nil and current == roots[1]
        end
        roots[key] = head or false
        Perf.record("face_lookup", Perf.clock() - started)
    end
    return roots[key] or nil
end

-- 绑定只记录根地址和骨架身份。读写前从本次回调的在场列表重新取得对象。
function R.hold_faces()
    local faces = {}
    local roots = R.roots()
    for _, root in ipairs(roots) do
        local h = head_at(roots, root)
        if h then faces[#faces + 1] = h.face end
    end
    return faces
end
function R.find(root)
    local roots = R.roots()
    if root == nil then return head_at(roots, roots[1]) end
    local key = type(root) == "string" and root or R.address(root)
    for _, current in ipairs(roots) do
        if R.address(current) == key then return head_at(roots, current) end
    end
end

function R.photo_source(head)
    local roots = R.roots()
    if not roots.photo_source or R.address(roots[1]) ~= head.root_address
        or roots.actors[head.root_address] ~= head.actor then return end
    local source = find_head(roots.photo_source)
    if source and source.root_address ~= head.root_address then return source end
end

function R.for_face(face)
    local roots = R.roots()
    local key = R.address(face)
    for _, current in ipairs(roots) do
        local head = head_at(roots, current)
        if head and R.address(head.face) == key then return head end
    end
end

-- Every player part below the root that may carry custom keys; Core keeps those with channels.
-- routes[i]: the child indices from the root to found[i].
function R.parts(root)
    local found, routes, visited, route = {}, {}, 0, {}
    local function visit(tr, depth)
        if depth > 8 or visited >= 256 then return end
        visited = visited + 1
        local go = owner(tr)
        if EXCLUDED[go_name(go)] then return end
        if depth > 0 then
            local mesh = R.component(go, mesh_type)
            if mesh and not R.path(mesh):match("^character/wp/") then
                found[#found + 1] = tr
                routes[#found] = {table.unpack(route)}
            end
        end
        children(tr, function(child, index)
            route[depth + 1] = index
            visit(child, depth + 1)
            route[depth + 1] = nil
        end)
    end
    visit(root, 0)
    return found, routes
end

-- "character/ch/ch01/0100/40/01/ch0100_40_01.mesh" -> "ch0100_40_01"
function R.part_id(tr)
    local file = R.path(R.mesh(tr)):match("([^/]+)%.mesh$")
    return file or R.name(tr) or "?"
end

-- Part membership, channel counts and channel name lists: a mesh or resource swap, or an added key
-- part, rescans the rig. The second result holds the numeric routes R.routes_valid checks between
-- full reads (nil when a part has no readable address).
function R.parts_signature(root)
    local out, layout = {}, {}
    local parts, routes = R.parts(root)
    for i, tr in ipairs(parts) do
        local mesh = R.mesh(tr)
        local cn = call(mesh, "get_BlendShapeChannelNum")
        local names = R.integer(cn, 8192) and cn > 0 and R.address(call(mesh, "get_ChannelNameHash")) or "-"
        out[#out + 1] = (R.address(mesh) or "?") .. "/" .. tostring(cn) .. "/" .. names
        local transform, mesh_address = raw_address(tr), raw_address(mesh)
        if layout and transform and mesh_address then
            layout[#layout + 1] = {steps = routes[i], transform = transform, mesh = mesh_address}
        else layout = nil end
    end
    return table.concat(out, "|"), layout
end

-- 只在定期复查时比较整棵树。旧版插件和读取失败均沿用 Lua 扫描。
function R.part_key(root)
    local native = rawget(_G, "sks_native")
    if type(native) ~= "table" or type(native.part_key) ~= "function" then return nil end
    local addr = raw_address(root)
    if not addr then return nil end
    local ok, key = pcall(native.part_key, addr)
    if ok and type(key) == "string" and #key > 0 then return key end
end

-- Whether every route still reaches the same transform and mesh. Channel counts and name lists are
-- left to the full signature; writes check their own bounds in between.
function R.routes_valid(root, layout)
    local root_address = raw_address(root)
    if not root_address then return false end
    local native = rawget(_G, "sks_native")
    if type(native) == "table" and type(native.layout_walk) == "function" then
        local flat = layout.native
        if not flat then
            flat = {}
            for _, route in ipairs(layout) do
                flat[#flat + 1] = 0
                flat[#flat + 1] = #route.steps
                for _, index in ipairs(route.steps) do flat[#flat + 1] = index end
                flat[#flat + 1] = route.transform
                flat[#flat + 1] = route.mesh
            end
            layout.native = flat
        end
        local ok, same = pcall(native.layout_walk, root_address, 0, flat, true)
        if ok and type(same) == "boolean" then return same end
    end
    -- routes sharing a parent walk its sibling chain once: {[index] = node, last = highest index, route}
    local tree = layout.tree
    if not tree then
        tree = {last = -1}
        for _, route in ipairs(layout) do
            local node = tree
            for _, index in ipairs(route.steps) do
                if index > node.last then node.last = index end
                node[index] = node[index] or {last = -1}
                node = node[index]
            end
            node.route = route
        end
        layout.tree = tree
    end
    local function walk(tr, node)
        local route = node.route
        if route and (raw_address(tr) ~= route.transform or raw_address(R.mesh(tr)) ~= route.mesh) then return false end
        local child = node.last >= 0 and first_child(tr) or nil
        for index = 0, node.last do
            if not child then return false end
            if node[index] and not walk(child, node[index]) then return false end
            if index < node.last then child = next_child(child) end
        end
        return true
    end
    return walk(root, tree)
end

function R.init()
    first_child = accessor("via.Transform", "get_Child")
    next_child = accessor("via.Transform", "get_Next")
    owner = accessor("via.Component", "get_GameObject")
    go_name = accessor("via.GameObject", "get_Name")
    R.component = accessor("via.GameObject", "getComponent(System.Type)")
    scene_type = sdk.find_type_definition("via.SceneManager")
    if not scene_type or not sdk.find_type_definition("via.render.Mesh")
        or not sdk.find_type_definition("via.motion.Motion") then return false, "RE9 场景或网格类型不可用" end
    mesh_type, motion_type = sdk.typeof("via.render.Mesh"), sdk.typeof("via.motion.Motion")
    return mesh_type ~= nil and motion_type ~= nil
end
return R
