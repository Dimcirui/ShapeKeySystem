-- ShapeKeySystem: schedule MH Wilds character searches after scene changes.
--
-- Story NPCs do not respawn within a scene: a search after each load (retried while they stream
-- in), after another hunter's equipment build, and when the NPC manager reports an NPC coming or
-- going (one cheap read every 60 frames) replaces the full search that ran every 60 frames. Cutscenes keep the
-- periodic search: their actors are switched on and off from shot to shot.
local Search = require("ShapeKeySystem_Core.ActorSearch")
local M = {}

local LOAD_HOOKS = {
    { "app.EnvironmentManager", "evSceneLoadBefore" },
    { "app.EnvironmentManager", "evSceneLoadEnd" },
    { "app.EnvironmentManager", "evLoadBeforeFT" },
    { "app.EnvironmentManager", "setupExFieldFromLoadEnd" },
}
local NPC_CHECK_FRAMES = 60

-- kind(): the adapter's scene kind ("stable", "setup", "load", "playing")
-- npc_key(): a string that changes when a story NPC comes or goes
function M.install(kind, npc_key)
    local S = Search.new()
    local due = S.due
    local calls, last_npc = 0, nil

    -- Core keeps the 60-frame search while this returns true
    function S.periodic() return kind() == "playing" end

    -- Core calls due() once per frame
    function S.due(forced)
        if S.periodic() then return forced end
        calls = calls + 1
        if calls >= NPC_CHECK_FRAMES and kind() == "stable" then
            calls = 0
            local ok, key = pcall(npc_key)
            if ok and key ~= last_npc then
                local known = last_npc ~= nil
                last_npc = key
                -- an NPC came or went: search now, then retry while it finishes loading
                if known then S.changed(); return due(true) end
            end
        end
        return due(forced)
    end

    for _, h in ipairs(LOAD_HOOKS) do Search.hook(h[1], h[2], S.sequence) end
    return S
end

return M
