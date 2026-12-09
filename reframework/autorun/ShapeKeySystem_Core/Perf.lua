-- 记录更新、绘制和录制播放的独立耗时窗口。
--
-- 由 Lua 回调调用，仅持有最多 60 个样本；分类可能重叠，不得相加作为总耗时。
local P = { metrics = {} }
local windows = {}
local SIZE = 60

-- 计时用的时钟（秒）：原生插件的 QueryPerformanceCounter，没有插件时退回 os.clock（Windows 上只精确到毫秒）。
-- 插件在 Lua 状态创建时注册，脚本加载时已可用；时间基准与 os.clock 不同，不得混用。
local native = rawget(_G, "sks_native")
P.clock = type(native) == "table" and type(native.now) == "function" and native.now or os.clock
P.precise = P.clock ~= os.clock

-- 最慢帧：各回调的耗时（`P.section`）按帧累加，相加即为该帧总耗时；`P.record` 的分项只作说明，
-- 与回调重叠，不计入总耗时。两组表在当前帧与最慢帧之间交换，不在每帧新建。
P.SLOW_WINDOW, P.SLOW_MIN_MS = 10, 2
local cur = { sections = {}, details = {}, ms = 0 }
local slow = { sections = {}, details = {}, ms = 0 }
local slow_until = nil
P.frame = 0
-- 每个窗口结束时调用的说明函数：返回一行文字或 nil，随最慢帧一起写进日志
local reporters = {}
function P.reporter(fn) reporters[#reporters + 1] = fn end

function P.section(name, elapsed)
    cur.sections[name] = (cur.sections[name] or 0) + elapsed * 1000
end

local function top(t, n)
    local list = {}
    for name, ms in pairs(t) do
        if ms >= 0.05 then list[#list + 1] = { name, ms } end
    end
    table.sort(list, function(a, b) return a[2] > b[2] end)
    local parts = {}
    for i = 1, math.min(n, #list) do parts[i] = string.format("%s %.2f", list[i][1], list[i][2]) end
    return table.concat(parts, ", ")
end

-- 每帧调用一次。窗口结束时返回该窗口最慢帧的说明（不足 SLOW_MIN_MS 时为 nil）和各说明函数的结果。
function P.end_frame(now)
    P.frame = P.frame + 1
    local total = 0
    for _, ms in pairs(cur.sections) do total = total + ms end
    cur.ms, cur.frame = total, P.frame
    if total > slow.ms then cur, slow = slow, cur end
    for k in pairs(cur.sections) do cur.sections[k] = nil end
    for k in pairs(cur.details) do cur.details[k] = nil end
    cur.ms = 0
    if not slow_until then slow_until = now + P.SLOW_WINDOW; return nil end
    if now < slow_until then return nil end
    slow_until = now + P.SLOW_WINDOW
    local notes
    for _, fn in ipairs(reporters) do
        local ok, note = pcall(fn)
        if ok and note then notes = notes or {}; notes[#notes + 1] = note end
    end
    local text
    if slow.ms >= P.SLOW_MIN_MS then
        text = string.format("slowest frame in the last %d s: f%d %.2f ms (%s); inside: %s",
            P.SLOW_WINDOW, slow.frame, slow.ms, top(slow.sections, 8), top(slow.details, 8))
    end
    for k in pairs(slow.sections) do slow.sections[k] = nil end
    for k in pairs(slow.details) do slow.details[k] = nil end
    slow.ms = 0
    return text, notes
end

-- 输入为秒，公开指标为毫秒；P95 每满一窗更新，平均值和峰值随调用更新。
function P.record(name, elapsed)
    cur.details[name] = (cur.details[name] or 0) + elapsed * 1000
    local window = windows[name]
    if not window then
        window = { values = {}, next = 1, sum = 0, max = 0, calls = 0 }
        windows[name] = window
        P.metrics[name] = { avg = 0, max = 0, p95 = 0, last = 0, count = 0 }
    end
    local ms = elapsed * 1000
    local values, slot = window.values, window.next
    local old = values[slot] or 0
    values[slot], window.sum = ms, window.sum - old + ms
    if ms >= window.max then window.max = ms
    elseif old == window.max then
        window.max = 0
        for _, v in ipairs(values) do window.max = math.max(window.max, v) end
    end
    window.next, window.calls = slot % SIZE + 1, window.calls + 1
    local metric = P.metrics[name]
    metric.avg, metric.max, metric.last, metric.count = window.sum / #values, window.max, ms, #values
    if window.calls == 1 or window.calls % SIZE == 0 then
        local sorted = {}
        for i, v in ipairs(values) do sorted[i] = v end
        table.sort(sorted)
        metric.p95 = sorted[math.ceil(#sorted * 0.95)]
    end
end
return P
