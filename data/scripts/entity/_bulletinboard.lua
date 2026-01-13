
local BulletinBoardMissions_BulletinBoard_initialize = BulletinBoard.initialize
function BulletinBoard.initialize(...)
    BulletinBoardMissions_BulletinBoard_initialize(...)

    if onServer() then
        Entity():addScriptOnce("data/scripts/player/missions/xsotaninvasion.lua")
    end
end
