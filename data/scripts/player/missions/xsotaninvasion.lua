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

--local Xsotan = include("story/xsotan")
--local AsyncXsotanGenerator = include("asyncxsotangenerator")
--local SpawnUtility = include("spawnutility")
local Spawner = include("player/missions/xsotaninvation/spawner")
local SectorSpecifics = include("sectorspecifics")

-- Debug flag for chat messages
local Debug = true

-- Send messages to chat
local function sendMessage(msg, ...)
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
    else
        params.difficulty = "Insane" % _T
    end

    params.difficulty = "Testing" % _T

    -- Calculate reward based on danger level
    params.baseReward = 100000 + (dangerLevel * 35000)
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
                        target = {x=coord.x, y=coord.y}
                        break
                    end
                end
            end
        end

        if not target then
            print ("no target location found!")
            terminate()
            return
        end

    return target
end

-- Phase 1: mission lifecycle
mission.phases[1] = {}
mission.phases[1].timers = {}
mission.phases[1].triggers = {}

-- Called when mission is accepted on server
mission.phases[1].onBeginServer = function()
    -- Set mission location (this is the required field for the mission system)
    mission.data.location = selectMissionSector()

    -- Get danger level from bulletin arguments
    local dangerLevel = 10
    if mission.data.arguments and mission.data.arguments[1] then
        dangerLevel = mission.data.arguments[1].dangerLevel or 5
    end

    -- Initialize mission parameters
    local params = initMissionParams(dangerLevel)
    mission.data.custom = mission.data.custom or {}
    mission.data.custom.params = params

    -- Initialize wave tracking
    mission.data.custom.currentWave = 0
    mission.data.custom.totalWaves = params.totalWaves
    mission.data.custom.waveActive = false
    mission.data.custom.spawnScheduled = false
    mission.data.custom.spawnDelay = 40

    --Ally spawner tracking
    mission.data.custom.allySpawned = false    

    -- Initialize kill tracking
    mission.data.custom.killedXsotan = 0
    mission.data.custom.bonus = 0
    mission.data.custom.playerKilledCount = 0

    mission.data.custom.waveActive = false

    -- Set mission reward and punishment in mission.data (required for structuredmission)
    mission.data.reward = {
        credits = params.baseReward,
        relations = params.relationReward,
        paymentMessage = "Earned %1% credits for eliminating enemies." % _T
    }
    mission.data.punishment = {
        relations = params.relationPunishment
    }

    -- Update description
    mission.data.description[2].arguments = {
        killed = 0
    }
    mission.data.description[3].arguments = {
        bonus = 0
    }

    -- Send acceptance message
    sendMessage("Mission accepted. Danger level: %d. Waves: %d (Sector: %d:%d)", dangerLevel, params.totalWaves, tx, ty)

    sync()

    if onServer() then
        pcall(function()
            Sector():registerCallback("onDestroyed", "Mission_onEntityDestroyed")
        end)
        mission.data.callbackRegistered = true
    end
end

-- When player enters target location, start first wave
mission.phases[1].onTargetLocationEntered = function()
    if onClient() then
        return
    end

    sendMessage("Xsotan invasion starts! Prepare for incoming forces...")

    -- Schedule first wave spawn
    mission.data.custom.waveActive = false
    mission.data.custom.spawnScheduled = true
    mission.data.custom.spawnDelay = 5.0
  
    sync()
end


--Spawning ally

mission.phases[1].timers[1] = {
    time = 30, 
    callback = function()
        sendMessage("Phase 1: Spawning ally support ships!")     
        if not mission.data.custom.allySpawned then                   
            mission.data.custom.allySpawned = true 
            Spawner.spawnAlly(mission.data.custom.params.dangerLevel)                         
        end
        nextPhase()
    end,
    repeating = true
}

mission.phases[2] = {}
mission.phases[2].timers = {}
mission.phases[2].timers[1] = {
    time = 30,
    callback = function()
        if countXsotans() <= 1 then
            mission.data.custom.currentWave = mission.data.custom.currentWave + 1
            sendMessage("Phase 2: Spawning Enemies. Wave %s/%s", mission.data.custom.currentWave, mission.data.custom.totalWaves)
            Spawner.spawnEnemyWave(mission.data.custom.params.dangerLevel, mission.data.custom.currentWave, mission.data.custom.totalWaves)
        end
        if mission.data.custom.currentWave >= mission.data.custom.totalWaves then
            nextPhase()
        end
    end,
    repeating = true
}

mission.phases[3] = {}
mission.phases[3].timers = {}
mission.phases[3].timers[1] = {
    time = 10,
    callback = function()
        sendMessage("Phase 3: Spawning boss wave")
        Spawner.spawnEnemyWave(mission.data.custom.params.dangerLevel, mission.data.custom.currentWave, mission.data.custom.totalWaves)
        nextPhase()
    end,
    repeating = true
}

mission.phases[4] = {}
mission.phases[4].timers = {}
mission.phases[4].timers[1] = {
    time = 10,
    callback = function()
        if countXsotans() <= 0 then
            sendMessage("All waves defeated! Rewarding")
            mission.data.reward.credits = mission.data.custom.params.baseReward + mission.data.custom.bonus
            reward()
        end
    end,
    repeating = true
}

-- Track phase 1 with a timer for spawning waves
--[[ mission.phases[1].updateServer = function(timeStep)
    safeCall(function()
        checkMissionStatus(timeStep)
    end)
end ]]

-- Check mission status and handle wave spawning and completion
function checkMissionStatus(timeStep)
    -- Only proceed if we have a location
    if not mission.data.location then
        return
    end

    -- Get player
    local player = Player()
    if not player then
        return
    end

    -- Check if player is in the target sector
    if not MissionUT.playerInTargetSector(player, mission.data.location) then
        return
    end


        
    if mission.data.custom.waveActive then
        local remaining = countXsotans()
        if remaining <= 0 then
            checkWaveComplete()
        end
        
        if random():getInt(1,500) == 1 then
            sendMessage("Xsotan extra wave incoming!")
            Spawner.spawnEnemyWave(mission.data.custom.params.dangerLevel, mission.data.custom.currentWave, mission.data.custom.totalWaves)
        end

    else
        if not mission.data.custom.spawnScheduled then
            mission.data.custom.spawnScheduled = true
            mission.data.custom.spawnDelay = 30
            dbg("Player entered target sector: %s:%s - scheduling wave %d in %.1f seconds", mission.data.location.x,
                mission.data.location.y, (mission.data.custom.currentWave or 0) + 1, mission.data.custom.spawnDelay)
            sync()
        else
            mission.data.custom.spawnDelay = mission.data.custom.spawnDelay - timeStep
            if mission.data.custom.spawnDelay <= 0 then
                sendMessage("Debug: Spawning next wave now! (delay was %.1f)", mission.data.custom.spawnDelay)
                mission.data.custom.spawnScheduled = false
                mission.data.custom.waveActive = true
                mission.data.custom.currentWave = (mission.data.custom.currentWave or 0) + 1
                sendMessage("Wave %d/%d incoming! (Danger level: %d)", mission.data.custom.currentWave, 
                                                                       mission.data.custom.totalWaves, 
                                                                       mission.data.custom.params.dangerLevel)
                Spawner.spawnEnemyWave(mission.data.custom.params.dangerLevel, mission.data.custom.currentWave, mission.data.custom.totalWaves)
            end
        end
    end
end



-- Reward and finish mission
-- Called when all Xsotan enemies are destroyed
function rewardAndFinish()
    safeCall(function()
        if not onServer() then
            return
        end

        local player = Player()
        if not player then
            sendError("No player found when trying to finish mission")
            return
        end

        local params = mission.data.custom.params or {
            baseReward = 50000,
            relationReward = 2000
        }
        local baseReward = params.baseReward or 50000
        local relationReward = params.relationReward or 2000
        local relationPunishment = params.relationPunishment or 1

        -- Calculate total bonus from killed xsotan
        local bonus = mission.data.custom.bonus or 0
        local totalReward = baseReward + bonus
        local killedCount = mission.data.custom.killedXsotan or 0

        -- Send debug message
        sendMessage("=== MISSION COMPLETE ===")
        sendMessage("Xsotan killed: %d", killedCount)
        sendMessage("Base reward: %d credits", baseReward)
        sendMessage("Bonus reward: %d credits (%.0f credits per kill)", bonus, killedCount > 0 and (bonus / killedCount) or 0)
        sendMessage("Total reward: %d credits", totalReward)
        sendMessage("Relation reward: %d with proposer faction", relationReward)
        sendMessage("========================")

        -- Award credits to player
        pcall(function()
            player:receive("Xsotan Mission Reward", baseReward)
            --sendMessage("Awarded base reward: %d credits", baseReward)
        end)

        -- Award bonus credits if any
        if bonus > 0 then           
            player:receive("Xsotan Mission Bonus", bonus)
            --sendMessage("Awarded bonus reward: %d credits", bonus)       
        end

        -- Award relations with proposer faction
        if mission.giver and mission.giver.factionIndex then
            pcall(function()
                local faction = Faction(mission.giver.factionIndex)
                if faction then
                    faction:modifyRelations(player.index, relationReward)
                    sendMessage("Faction relations improved by %d with %s", relationReward,
                        faction.translatedTitle or faction.name or "Unknown")
                end
            end)
        end

                
        -- Unregister sector callback
        if mission.data.callbackRegistered and onServer() then
            pcall(function()
                Sector():unregisterCallback("onDestroyed", "Mission_onEntityDestroyed")
            end)
            mission.data.callbackRegistered = false
        end
        reward()
        accomplish()
    end)
end

-- Callback for when xsotan ships are destroyed
function Mission_onEntityDestroyed(index)
    safeCall(function()

        local entity = Entity(index)
        if not valid(entity) then
            return
        end

        -- Only care about mission xsotan
        if not entity:getValue("is_xsotan_mission") then
            return
        end

        local idstr = entity:getValue("xsotan_mission_id") or (index.string)

        -- Determine who killed this ship
        local player = Player()
        local playerFactionIndex = player and player.index or nil
        local killerIsPlayer = false
        local assistedByPlayer = false

        -- Check if player dealt final blow
        local contribs = {entity:getDamageContributorPlayerFactions()}
        for _, idx in pairs(contribs) do
            if playerFactionIndex and idx == playerFactionIndex then
                killerIsPlayer = true
                break
            end
        end

        -- Check if player assisted
        if not killerIsPlayer then
            local allContribs = {entity:getDamageContributors()}
            for _, idx in pairs(allContribs) do
                if playerFactionIndex and idx == playerFactionIndex then
                    assistedByPlayer = true
                    break
                end
            end
        end

        -- Calculate bonus based on ship value
        local bonus = 5000 -- Base bonus per kill
        pcall(function()
            local plan = entity:getMovePlan()
            if plan then
                local value = math.abs(plan:getMoneyValue()) or 0
                bonus = math.max(bonus, math.floor(value * 0.05))
            end
        end)

        if killerIsPlayer then
            mission.data.custom.bonus = (mission.data.custom.bonus or 0) + bonus
            mission.data.custom.playerKilledCount = (mission.data.custom.playerKilledCount or 0) + 1
            --sendMessage("Player killed Xsotan! +%d credits bonus", bonus)
        elseif assistedByPlayer then
            local assistBonus = math.floor(bonus / 2)
            mission.data.custom.bonus = (mission.data.custom.bonus or 0) + assistBonus
            sendMessage("Player assisted in kill! +%d credits bonus", assistBonus)
        end

        -- Increment killed counter
        mission.data.custom.killedXsotan = (mission.data.custom.killedXsotan or 0) + 1

        -- Update description
        local killed = mission.data.custom.killedXsotan or 0
        local totalBonus = mission.data.custom.bonus or 0
        mission.data.description[2].arguments = {
            killed = killed
        }
        mission.data.description[3].arguments = {
            bonus = totalBonus
        }
        sync()

        -- Check if wave is complete
        local remaining = countXsotans() - 1
        if remaining <= 0 then
            checkWaveComplete()
        end
    end)
end



-- Check if wave is complete and schedule next wave or finish
function checkWaveComplete()
    safeCall(function()
        if not onServer() then
            return
        end


        local remaining = countXsotans() - 1

        if remaining > 0 then return end

        local waveNum = mission.data.custom.currentWave
        local totalWaves = mission.data.custom.totalWaves

        --sendMessage("Wave %d cleared!", waveNum)
        mission.data.custom.waveActive = false

        if waveNum < totalWaves then
            -- Schedule next wave
          --  sendMessage("Next wave in 5 seconds...")
            mission.data.custom.spawnScheduled = true
            mission.data.custom.spawnDelay = 5.0
            sync()
        else
            -- Mission complete
            sendMessage("All waves defeated!")
            rewardAndFinish()
        end
    end)
end

-- makeBulletin: Create mission bulletin at stations
mission.makeBulletin = function(station)
    if not station then
        sendError("makeBulletin called with no station")
        return
    end

    local ok, result = safeCall(function()
        -- Determine danger level
        local dangerLevel = 10 --random():getInt(0, 10) -- when inside barrier, it will be 10 - 20

        -- Initialize parameters
        local params = initMissionParams(dangerLevel)

        local bulletin = {
            brief = "Xsotan Invation v.7 Refactored and using phases" % _T,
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
                dangerLevel = dangerLevel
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
