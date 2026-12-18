-- ShapeKeySystem: schedule RE4R character searches after scene changes.
--
-- The scheduling is ShapeKeySystem_Core.ActorSearch; this file only picks the game's hooks.
local Search = require("ShapeKeySystem_Core.ActorSearch")
local S = Search.new()
local installed = false

local function hook(class, name, notify) return Search.hook("chainsaw." .. class, name, notify) end

function S.install()
    if installed then return S end
    if not hook("CharacterManager", "registerHead", S.changed)
        or not hook("CharacterManager", "unregisterHead", S.changed) then return nil end
    for _, name in ipairs({"registerBody", "unregisterBody", "registerContext", "unregisterContext",
                            "restoreContext", "requestControl", "requestCostumeChange", "clearAll", "loadGameSaveData"}) do
        hook("CharacterManager", name, S.changed)
    end
    hook("CharacterHeadUpdater", "onChangedBodyGameObject", S.changed)
    hook("TimelineEventWork", "setPuppetList", S.sequence)
    hook("TimelineEventWork", "initializeSequenceForActor", S.sequence)
    installed = true
    return S
end

return S
