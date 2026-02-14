-- Xsotan Invasion Mission
-- Mission spawns ally ships and waves of Xsotan enemies in a target sector
-- Player must defend and eliminate Xsotan forces to complete the mission
package.path = package.path .. ";data/scripts/lib/?.lua"
package.path = package.path .. ";data/scripts/?.lua"

include("utility")
include("structuredmission")
include("player")
include("randomext")
include("faction")
include("callable")

local Xsotan = include("story/xsotan")
-- local SpawnUtility = include("spawnutility")
local Spawner = include("player/missions/xsotaninvation/spawner")
local SectorSpecifics = include("sectorspecifics")

-- Debug flag for chat messages
local Debug = true

-- Send messages to chat
local function sendMessage(msg, ...)
    --Sector():broadcastChatMessage(Entity(), ChatMessageType.Chatter, randomEntry(texts))
    if not Debug and select('#', ...) == 0 and string.sub(msg, 1, 5) ~= "Debug" then
        return
    end

    local text = msg
    if select('#', ...) > 0 then
        text = string.format(msg, ...)
    end

    if onServer() then
        local ok, err = pcall(function()
            Sector():broadcastChatMessage("", 3, text)
        end)
        if not ok then
            pcall(function()
                if Terminal then
                    Terminal():print(text)
                end
            end)
        end
    else
        local p = Player()
        if p then
            p:sendChatMessage("Mission", 3, text)
        end
    end
end

-- Send error message with stacktrace to chat
local function sendError(errMsg)
    local trace = debug.traceback(tostring(errMsg), 2)

    if onServer() then
        pcall(function()
            Sector():broadcastChatMessage("", 3, "[XSOTAN MISSION ERROR] " .. tostring(errMsg))
            Sector():broadcastChatMessage("", 3, trace)
        end)
    else
        local p = Player()
        if p then
            p:sendChatMessage("MISSION ERROR", 3, tostring(errMsg))
            p:sendChatMessage("STACKTRACE", 3, trace)
        end
    end

    -- Try to print to terminal if available
    pcall(function()
        if Terminal then
            Terminal():print("[XSOTAN MISSION ERROR] " .. tostring(errMsg))
            Terminal():print(trace)
        end
    end)
end

-- Safe call wrapper with error handling
local function safeCall(func, ...)
    local args = {...}
    local ok, result = xpcall(function()
        return func(table.unpack(args))
    end, function(err)
        sendError(err)
    end)
    return ok, result
end

-- Count remaining xsotan ships in sector
local function countXsotans()
    local xsotanEntities = {Sector():getEntitiesByScriptValue("is_xsotan_mission")}
    local remaining = 0
    for _, e in pairs(xsotanEntities) do
        if valid(e) then
            remaining = remaining + 1
        end
    end
    return remaining
end

-- Mission metadata
mission.data.title = "Xsotan Invation" % _T
mission.data.brief = "Defend the Sector" % _T
mission.data.autoTrackMission = true
mission.data.accomplishMessage = "The sector has been successfully defended!" % _T
mission.data.failMessage = "The sector has fallen to the Xsotan invasion." % _T

-- Initialize reward and punishment (will be set during onBeginServer)
mission.data.reward = {
    credits = 0,
    relations = 0
}
mission.data.punishment = {
    relations = 0
}

mission.data.description = {}
mission.data.description[1] = {
    text = "Defend the sector from Xsotan invasion." % _T
}
mission.data.description[2] = {
    text = "Xsotan killed: ${killed}",
    bulletPoint = true,
    visible = true,
    fulfilled = false
}
mission.data.description[3] = {
    text = "Total bonus: ${bonus}",
    bulletPoint = true,
    visible = true,
    fulfilled = false
}

-- Initialize mission parameters based on danger level
local function initMissionParams(dangerLevel)
    local params = {}

    -- Map danger level (0-10) to difficulty
    -- When in barrier, than 10-20
    if dangerLevel <= 3 then
        params.difficulty = "Easy" % _T
    elseif dangerLevel <= 6 then
        params.difficulty = "Medium" % _T
    elseif dangerLevel <= 8 then
        params.difficulty = "Hard" % _T
    elseif dangerLevel <= 11 then
        params.difficulty = "Extreme" % _T
    else
        params.difficulty = "Deadly" % _T
    end

    -- params.difficulty = "Testing" % _T

    -- Calculate reward based on danger level
    params.baseReward = 100000 + (dangerLevel * 100000)
    params.relationReward = 2000 + (dangerLevel * 500)
    params.relationPunishment = 1 + math.floor(dangerLevel / 2)
    params.dangerLevel = dangerLevel
    params.totalWaves = 2 + random():getInt(1, math.floor(dangerLevel / 2))

    return params
end

-- Select mission sector with ally support nearby
-- Finds a sector with ally faction control and relevant stations within search radius
-- TODO - recheck this method
-- use MissionUT.getSectorWithStations(centerX, centerY, minDist, maxDist, isRegular, isOffgrid, isBlocked, isHome, isInsideBarrier, excludedSectors, stationType)
local function selectMissionSector()
    local specs = SectorSpecifics()
    local x, y = Sector():getCoordinates()
    local coords = specs.getShuffledCoordinates(random(), x, y, 1, 10)
    local serverSeed = Server().seed
    local target = nil
    local destinations = specs.getRegularStationSectors()
    local giverInsideBarrier = Balancing_InsideRing(x, y)

    for _, coord in pairs(coords) do
        local regular, offgrid, blocked, home = specs:determineContent(coord.x, coord.y, serverSeed)
        if giverInsideBarrier == Balancing_InsideRing(coord.x, coord.y) then
            if regular or home then
                specs:initialize(coord.x, coord.y, serverSeed)

                if destinations[specs.generationTemplate.path] then
                    target = {
                        x = coord.x,
                        y = coord.y
                    }
                    break
                end
            end
        end
    end

    if not target then
        target = {
            x = x,
            y = y
        }
    end

    return target
end

local _initialize = initialize
function initialize(_Data_in, bulletin)
    if onServer() and not _restoring then
        mission.data.custom.params = _Data_in.mission_params
        mission.data.custom.ExtraXsotanProbability = 5 -- math.max(20 - dangerLevel, 1)
        -- Initialize wave tracking
        mission.data.custom.currentWave = 0
        mission.data.custom.totalWaves = _Data_in.mission_params.totalWaves
        mission.data.custom.waveActive = false
        mission.data.custom.timeInPhaseOne = 0

        -- Ally spawner tracking
        mission.data.custom.allySpawned = false

        -- Initialize kill tracking
        mission.data.custom.killedXsotan = 0
        mission.data.custom.bonus = 0
        mission.data.custom.playerKilledCount = 0

        -- Set mission reward and punishment in mission.data (required for structuredmission)
        mission.data.reward = {
            credits = _Data_in.mission_params.baseReward,
            relations = _Data_in.mission_params.relationReward,
            paymentMessage = "Earned %1% credits for eliminating enemies." % _T
        }
        mission.data.punishment = {
            relations = _Data_in.mission_params.relationPunishment
        }

        -- Update description
        mission.data.description[2].arguments = {
            killed = 0
        }
        mission.data.description[3].arguments = {
            bonus = 0
        }

        sendMessage("Mission accepted. Danger level: %d. Waves: %d", _Data_in.dangerLevel, _Data_in.mission_params.totalWaves)

    end
    _initialize(_Data_in, bulletin)
end

-- Phase 1: mission lifecycle
mission.phases[1] = {}
mission.phases[1].timers = {}
mission.phases[1].triggers = {}

-- When player enters target location, start first wave
mission.phases[1].onTargetLocationEntered = function()
    if onClient() then
        return
    end

    sendMessage("Xsotan invasion starts! Prepare for incoming forces...")

    -- Schedule first wave spawn
    mission.data.custom.waveActive = false

    sync()
end

mission.phases[1].updateTargetLocationServer = function(timeStep)
    mission.data.custom.timeInPhaseOne = (mission.data.custom.timeInPhaseOne or 0) + timeStep
end

if onServer() then
    mission.phases[1].triggers[1] = {
        condition = function()
            if atTargetLocation() and mission.data.custom.timeInPhaseOne >= 15 then
                return true
            else
                return false
            end
        end,
        callback = function()
            sendMessage("Phase 1: Spawning ally support ships!")
            if not mission.data.custom.allySpawned then
                mission.data.custom.allySpawned = true
                Spawner.spawnAlly(mission.data.custom.params.dangerLevel)
            end
        end,
        repeating = false
    }
end

-- Spawning ally

mission.phases[1].timers[1] = {
    time = 20,
    callback = function()
        if mission.data.custom.allySpawned then
            sendMessage("Phase 1 ended. Moving to phase 2")
            nextPhase()
        end
    end,
    repeating = true
}

-- Phase 2 - xsotan waves
mission.phases[2] = {}
mission.phases[2].timers = {}
mission.phases[2].timers[1] = {
    time = 10,
    callback = function()
        if random():getInt(1, mission.data.custom.ExtraXsotanProbability) == 1 then
            sendMessage("Xsotan extra wave incoming!")
            mission.data.custom.ExtraXsotanProbability = (mission.data.custom.ExtraXsotanProbability or 0) +
                                                             random():getInt(3, 8)
            Spawner.spawnEnemyWave(mission.data.custom.params.dangerLevel, mission.data.custom.currentWave,
                mission.data.custom.totalWaves)
        end
        if countXsotans() <= 1 then
            mission.data.custom.currentWave = (mission.data.custom.currentWave or 0) + 1
            sendMessage("Phase 2: Spawning Enemies. Wave %s/%s", mission.data.custom.currentWave,
                mission.data.custom.totalWaves)
            Spawner.spawnEnemyWave(mission.data.custom.params.dangerLevel, mission.data.custom.currentWave,
                mission.data.custom.totalWaves)
        end
        if mission.data.custom.currentWave >= mission.data.custom.totalWaves then
            nextPhase()
        end
    end,
    repeating = true
}
mission.phases[2].onEntityDestroyed = function(_ID, _LastDamageInflictor)
    local _DestroyedEntity = Entity(_ID)
    local _Killer = Entity(_LastDamageInflictor)
    -- sendMessage("Killer valid: %s, destroyed valid: %s", valid(_Killer), valid(_DestroyedEntity))
    -- send message with killer and killed info
    -- _valid_entity = _valid_entity and (_DestroyedEntity.type == EntityType.Ship or _DestroyedEntity.type == EntityType.Station) and (_Killer.type == EntityType.Ship or _Killer.type == EntityType.Station)

    if valid(_Killer) and valid(_DestroyedEntity) then
        if _DestroyedEntity.factionIndex == Xsotan.getFaction().index and _Killer.factionIndex == Player().index then
            -- Increment killed counter
            mission.data.custom.killedXsotan = (mission.data.custom.killedXsotan or 0) + 1

            local bonus = 5000 -- minimal kill bonus bonus for

            local plan = _DestroyedEntity:getMovePlan()
            if plan then
                local value = math.abs(plan:getMoneyValue()) or 0
                bonus = math.max(bonus, math.floor(value * 0.05))
            end
            mission.data.custom.bonus = (mission.data.custom.bonus or 0) + bonus

            -- Update description
            mission.data.description[2].arguments = {
                killed = mission.data.custom.killedXsotan
            }
            mission.data.description[3].arguments = {
                bonus = mission.data.custom.bonus
            }
        end
    end
end

-- Phase 3 - reward
mission.phases[3] = {}
mission.phases[3].timers = {}
mission.phases[3].timers[1] = {
    time = 10,
    callback = function()
        if countXsotans() <= 0 then
            sendMessage("All waves defeated! Rewarding")
            mission.data.reward.credits = mission.data.custom.params.baseReward + mission.data.custom.bonus
            -- Sector():unregisterCallback("onEntityDestroyed", "Mission_onEntityDestroyed")
            reward()
            accomplish()
        end
    end,
    repeating = true
}

-- makeBulletin: Create mission bulletin at stations
mission.makeBulletin = function(station)
    if not station then
        sendError("makeBulletin called with no station")
        return
    end

    local ok, result = safeCall(function()
        -- Determine danger level
        local dangerLevel = random():getInt(0, 10) -- when inside barrier, it will be 10 - 20

        -- Initialize parameters
        local params = initMissionParams(dangerLevel)

        local bulletin = {
            brief = "Xsotan Invation v0.81 ExtraCore" % _T,
            title = "Defend the Sector" % _T,
            difficulty = params.difficulty,
            reward = createMonetaryString(params.baseReward),
            description = "Our sensors detected a large Xsotan force approaching the sector. Defend it!" % _T,
            script = "missions/xsotaninvasion.lua",

            formatArguments = {
                reward = createMonetaryString(params.baseReward),
                danger = tostring(dangerLevel)
            },

            -- Data for the mission
            arguments = {{
                giver = station.index,
                reward = {
                    credits = params.baseReward,
                    relations = params.relationReward,
                    paymentMessage = "Earned %1% credits for eliminating enemies." % _T
                },
                punishment = {
                    relations = params.relationPunishment
                },
                dangerLevel = params.dangerLevel,
                mission_params = params,
                location = selectMissionSector(),
            }},

            onAccept = [[
                local self, player = ...
                player:sendChatMessage("Mission", 0, "Mission accepted. Defend the sector!")
            ]]
        }

        return bulletin
    end)

    return result
end
