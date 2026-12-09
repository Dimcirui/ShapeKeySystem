-- ShapeKeySystem: 全场景组件搜索的逐个检查结果缓存。
--
-- 过场场景里绝大多数组件（道具、怪物、镜头）每次检查的结果都一样，而检查要调用好几次引擎方法。
-- 同一个组件连续 CONFIRM 次、跨越至少 SETTLE 秒都不是目标才跳过它：刚生成的对象在骨骼和网格
-- 就绪前会被重新检查。
-- 命中的组件每次都重新检查。组件数比上次少（有对象卸载，地址可能被新对象复用）或调用方 reset
-- 时缓存清空；每 AGE 秒把跳过的组件各重新检查一次。
local M = { CONFIRM = 3, SETTLE = 3, AGE = 10 }

-- stats: 自上次 report 以来的搜索次数、完整检查数、跳过数、因组件变少清空的次数
local function zero_stats() return { searches = 0, checked = 0, skipped = 0, resets = 0 } end

function M.new() return { misses = {}, first = {}, count = 0, until_t = nil, stats = zero_stats() } end

function M.reset(cache)
    cache.misses, cache.first, cache.until_t = {}, {}, nil
end

local function address(comp)
    local ok, addr = pcall(comp.get_address, comp)
    return ok and addr or nil
end

-- 一行统计（没有搜索过时为 nil），并清零
function M.report(cache, name)
    local st = cache.stats
    if st.searches == 0 then return nil end
    cache.stats = zero_stats()
    return string.format("%s: %d searches, %d checked, %d skipped, %d resets on fewer components, %d components",
        name, st.searches, st.checked, st.skipped, st.resets, cache.count)
end

local function scan(cache, n, item, check, now)
    local stats = cache.stats
    stats.searches = stats.searches + 1
    if n < cache.count then M.reset(cache); stats.resets = stats.resets + 1
    elseif cache.until_t and now >= cache.until_t then
        for addr in pairs(cache.misses) do cache.misses[addr] = M.CONFIRM - 1 end
        cache.until_t = nil
    end
    cache.count, cache.until_t = n, cache.until_t or now + M.AGE
    local misses, first, confirm, settled = cache.misses, cache.first, M.CONFIRM, now - M.SETTLE
    for i = 1, n do
        local comp = item(i)
        local addr = comp and address(comp)
        local missed = addr and misses[addr] or 0
        if comp and missed >= confirm and first[addr] <= settled then
            stats.skipped = stats.skipped + 1
        elseif comp then
            stats.checked = stats.checked + 1
            -- 检查出错不算一次“不是目标”，下次照常检查
            local checked, hit = pcall(check, comp)
            if checked and hit then
                if addr then misses[addr], first[addr] = nil, nil end
            elseif checked and addr then
                misses[addr] = missed + 1
                if missed == 0 then first[addr] = now end
            end
        end
    end
end

-- arr: findComponents 的结果；check(comp) 返回真值表示命中。now 为秒，默认 os.clock。
function M.each(cache, arr, check, now)
    local n = arr:call("get_Length") or 0
    local ok, list = pcall(function() return arr:get_elements() end)
    if ok and type(list) == "table" then
        scan(cache, n, function(i) return list[i] end, check, now or os.clock())
    else
        scan(cache, n, function(i) return arr:call("GetValue(System.Int32)", i - 1) end, check, now or os.clock())
    end
end

-- 同上，list 为 Lua 数组（插件列出的候选变换）
function M.each_list(cache, list, check, now)
    scan(cache, #list, function(i) return list[i] end, check, now or os.clock())
end

return M
