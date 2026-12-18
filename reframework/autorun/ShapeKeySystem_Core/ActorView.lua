-- ShapeKeySystem: 游戏中远处或画面外的其他角色暂停表情更新。
--
-- 暂停只跳过读取和计算，最后一帧的权重留在网格上，捏脸和驱动器照常写入。每个角色每 REFRESH
-- 秒判断一次：离玩家超过 distance 米，或头部连续两次判在画面外（含 MARGIN 的边距）才暂停，
-- 回到范围内立即恢复。读不到位置、镜头或屏幕大小时不暂停。过场和菜单由调用方排除。
local V = { REFRESH = 0.1, MARGIN = 0.16 }
V.distance, V.offscreen = 20, true

local records = setmetatable({}, { __mode = "k" })
local origin, origin_at, screen_w, screen_h

local function vec(v)
    if not v then return nil end
    local x, y, z = v.x, v.y, v.z
    if type(x) == "number" and type(y) == "number" and type(z) == "number" then return x, y, z end
end

local function position(obj)
    local ok, v = pcall(obj.call, obj, "get_Position")
    if ok then return v end
end

-- 玩家位置和屏幕大小：同一个 now 只读一次（调用方每帧传同一个时刻）
local function refresh_shared(now, player_of)
    if origin_at == now then return end
    origin_at, origin = now, nil
    local ok, player = pcall(player_of)
    if ok and player then
        local x, y, z = vec(position(player))
        if x then origin = { x, y, z } end
    end
    screen_w, screen_h = nil, nil
    local ok, size = pcall(function() return imgui.get_display_size() end)
    if ok and size and type(size.x) == "number" and size.x > 0 and size.y > 0 then
        screen_w, screen_h = size.x, size.y
    end
end

local function outside_screen(head)
    if not screen_w then return false end
    local ok, s = pcall(function() return draw.world_to_screen(head) end)
    if not ok then return false end
    if s == nil then return true end                    -- 在镜头后面
    local mx, my = screen_w * V.MARGIN, screen_h * V.MARGIN
    return s.x < -mx or s.x > screen_w + mx or s.y < -my or s.y > screen_h + my
end

-- rig: 有 face（Transform）的角色。player_of() -> 玩家角色的 Transform 或 nil。now 为秒。
-- 同时记下离玩家的距离（V.distance_of），两项暂停都关掉时也照常测量
function V.paused(rig, now, player_of)
    local r = records[rig]
    if r and now - r.at < V.REFRESH and now >= r.at then return r.paused end
    if not r then r = { outside = false }; records[rig] = r end
    r.at, r.paused, r.dist = now, false, nil
    refresh_shared(now, player_of)
    local head = position(rig.face)
    local x, y, z = vec(head)
    if not x then return false end
    local d2
    if origin then
        local dx, dy, dz = x - origin[1], y - origin[2], z - origin[3]
        d2 = dx * dx + dy * dy + dz * dz
        r.dist = math.sqrt(d2)
    end
    if V.distance <= 0 and not V.offscreen then return false end
    if V.distance > 0 and d2 then
        if d2 > V.distance * V.distance then
            r.paused, r.outside = true, false
            return true
        end
    end
    if V.offscreen then
        local outside = outside_screen(head)
        r.paused = outside and r.outside
        r.outside = outside
    end
    return r.paused
end

-- 上次 V.paused 测得的距离（米）；没测过或读不到位置时为 nil
function V.distance_of(rig)
    local r = records[rig]
    return r and r.dist or nil
end

function V.reset() records = setmetatable({}, { __mode = "k" }); origin_at = nil end

return V
