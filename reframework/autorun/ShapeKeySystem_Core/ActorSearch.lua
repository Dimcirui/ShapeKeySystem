-- ShapeKeySystem: schedule the search for other characters after scene changes (adapter.actor_search).
--
-- The adapter hooks the game's character lifecycle; hooks only queue work. Core calls due() every
-- frame and searches when it returns true. Keep addresses as strings while comparing consecutive casts.
local Perf = require("ShapeKeySystem_Core.Perf")
local M = {}

function M.new()
    local S = {}
    local pending, next_check, retry_until, backup = 0, nil, 0, 0
    local settle, deadline = 0, 0
    local timeline, rebuilt, last_cast, stable, written = false, false, nil, 0, false
    local new_sequence, retried = false, false

    -- a character came or went: search soon, retry for a short while
    function S.changed() pending = math.max(pending, 1) end

    -- a cutscene or a load begins: characters appear over several frames, retry for longer
    function S.sequence()
        new_sequence = true
        pending, timeline, last_cast, stable, written = 2, true, nil, 0, false
    end

    function S.rebuilt()
        -- Several parts can be replaced together. Limit the delay even during a burst.
        local now = Perf.clock()
        if now >= deadline then deadline = now + 0.105 end
        settle = math.min(deadline, now + 0.042)
        pending, rebuilt = 2, true
    end

    function S.due(forced)
        local now = Perf.clock()
        if pending > 0 then
            if rebuilt and not new_sequence then timeline, written = false, false end
            rebuilt, new_sequence = false, false
            next_check = math.min(next_check or (now + 0.08), now + 0.1)
            retry_until = math.max(retry_until, now + (pending == 2 and 12 or 1.6))
            pending = 0
        end
        if forced and now < settle then return false end
        if forced then deadline, settle = 0, 0 end
        -- Timeline actors may appear over several frames. Stop retrying after a stable cast writes.
        if timeline and written and stable >= 2 and next_check then
            timeline, written, retry_until = false, false, now
        end
        if not forced and now < backup and (not next_check or now < next_check) then return false end
        backup = now + 30
        if now < retry_until then
            next_check = now + (retried and 1 or 0.35)
            retried = true
        else
            next_check, retried, timeline, written = nil, false, false, false
        end
        return true
    end

    function S.cast(groups, address)
        if not timeline then return end
        local rows = {}
        for actor, group in pairs(groups) do
            for _, face in ipairs(group.faces) do rows[#rows + 1] = actor .. ":" .. address(face) end
        end
        table.sort(rows)
        local key = table.concat(rows, ",")
        if key ~= last_cast then stable, written = 0, false end
        last_cast, stable = key, stable + 1
    end

    function S.written()
        if timeline and stable >= 2 then written = true end
    end

    return S
end

-- pre-hook on type_name:method calling notify; false when the method is missing or the hook failed
function M.hook(type_name, method_name, notify)
    local found, method = pcall(function()
        local t = sdk.find_type_definition(type_name)
        return t and t:get_method(method_name)
    end)
    if not found or not method then return false end
    local ok, result = pcall(sdk.hook, method, function() notify() end, nil)
    return ok and result ~= false
end

return M
