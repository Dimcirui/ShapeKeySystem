local Hash = require("ShapeKeySystem_Core.NameHash")
local Labels = require("ShapeKeySystem_Core.Labels")
local M = {}
local cache = setmetatable({}, {__mode = "v"})

local function resolve(part, read, next_cache)
    local path = part.mesh:call("getMesh"):call("get_ResourcePath"):gsub("\\", "/"):lower()
    path = path:gsub("^@?/?", ""):gsub("^natives/stm/", ""):gsub("%.mesh%.%d+$", ".mesh")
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
    if next_cache then
        next_cache[path] = entry
    else
        -- RE9 rebuilds channel lists without a per-renderer cache.
        cache[path] = entry
    end
    local seen = {}
    for _, name in ipairs(part.names) do
        -- NameHash.names_of returns either the exact matched spelling or #XXXXXXXX.
        local id = name:sub(1,1) == "#" and name or Hash.label(Hash.hash(name))
        if not entry.by_id[id] or seen[id] then return end
        seen[id] = true
    end
    return entry.by_id
end

-- RE4 and RE9 discard unresolved hashes before sculpt keys exist. Only fill those
-- gaps, then let the adapter reject native names and protected indices as usual.
function M.complete(mesh, n, names)
    local native = rawget(_G, "sks_native")
    local read = type(native) == "table" and native.mesh_names
    if not read then return end
    for _, name in ipairs(names) do
        if name:sub(1,1) == "#" then
            local ok, by_id = pcall(resolve, {mesh=mesh, n=n, names=names}, read)
            if not ok or not by_id then return end
            local recovered = {}
            for i, id in ipairs(names) do
                if id:sub(1,1) == "#" then
                    names[i] = by_id[id]
                    recovered[names[i]] = true
                end
            end
            return recovered
        end
    end
end

function M.attach_completed(parts, keys)
    local recovered = {}
    for _, part in ipairs(parts) do
        for name in pairs(part.recovered or {}) do recovered[name] = true end
    end
    for _, k in ipairs(keys) do
        k.raw_name = recovered[k.name] and k.name or nil
        k.display_label = Labels.of(k.name)
    end
end

-- Rise and Onimusha already accept #XXXXXXXX in presets and external controls.
function M.attach(parts, keys)
    local native = rawget(_G, "sks_native")
    local read = type(native) == "table" and (native.mesh_names or native.rise_names)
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
