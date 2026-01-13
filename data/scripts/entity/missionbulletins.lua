local XsotanInvasion_getPossibleMissions = MissionBulletins.getPossibleMissions
function MissionBulletins.getPossibleMissions()
	local station = Entity()
	local stationTitle = station.title

	local scripts = XsotanInvasion_getPossibleMissions()
	local _prob = 10000

	local _Tokens = {    
        "Research Station",
        "Trading Post",
        "Shipyard",
        "Repair Dock",
        "Smuggler",
        "Equipment Dock",
        "Casino",
        "Biotope",
        "Fighter Factory",
        "Resource Depot",
        "Turret Factory",
        "Mine",
        "Scrapyard"
    }
    local _Add = false
    for _k, _v in pairs(_Tokens) do
        if string.find(stationTitle, _v) then
            _Add = true
            break --If one is true, don't need to check the rest.
        end
    end

	_Add = true -- TEST 


	if _Add then
        --table.insert(scripts, {path = "data/scripts/player/missions/xsotaninvasion.lua", prob = 10})
        table.insert(scripts, {path = "data/scripts/player/missions/xsotaninvasion.lua", prob = _prob})
    end

	return scripts
end
