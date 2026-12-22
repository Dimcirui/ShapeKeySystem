-- Loose .mesh names are display metadata only. Never feed them to known_names,
-- Sculpt.key_of, expression matching, group resolution or the external controller.
local Hash = require("ShapeKeySystem_Core.NameHash")
local Labels = require("ShapeKeySystem_Core.Labels")
local M = {}
local cache = {}

local function resolve(part, read, next_cache)
    local path = part.mesh:call("getMesh"):call("get_ResourcePath"):gsub("\\", "/"):lower()
    local entry = cache[path]
    local names, stamp = read(path, part.n, entry and entry.stamp)
    if names == false and entry and entry.stamp == stamp then
        -- Same file. Still validate against this renderer, including same-count replacements.
    elseif type(names) == "table" and #names == part.n then
        entry = {stamp = stamp, by_id = {}}
        for _, s in ipairs(names) do
            if s == "" or s:find("%c") then return end
            local id = Hash.label(Hash.murmur3(s))
            if entry.by_id[id] then return end
            entry.by_id[id] = s
        end
    else
        return
    end
    next_cache[path] = entry
    local seen = {}
    for _, name in ipairs(part.names) do
        -- NameHash.names_of returns either the exact matched spelling or #XXXXXXXX.
        local id = name:sub(1,1) == "#" and name or Hash.label(Hash.hash(name))
        if not entry.by_id[id] or seen[id] then return end
        seen[id] = true
    end
    return entry.by_id
end

function M.attach(parts, keys)
    local native = rawget(_G, "sks_native")
    local read = type(native) == "table" and native.rise_names
    local next_cache, by_part = {}, {}
    for _, part in ipairs(parts or {}) do
        if read then
            for _, name in ipairs(part.names) do
                if name:sub(1,1) == "#" then
                    local ok, resolved = pcall(resolve, part, read, next_cache)
                    if ok then by_part[part.id] = resolved end
                    break
                end
            end
        end
    end
    cache = next_cache
    for _, k in ipairs(keys) do
        local raw
        if k.name:sub(1,1) == "#" then
            for _, id in ipairs(k.parts) do
                local s = by_part[id] and by_part[id][k.name]
                if not s or (raw and raw ~= s) then raw = nil; break end
                raw = s
            end
        end
        k.raw_name = raw
        k.display_label = Labels.of(raw or k.name)
    end
end

return M
