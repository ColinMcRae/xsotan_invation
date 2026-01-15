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
local AsyncXsotanGenerator = include("asyncxsotangenerator")
local SpawnUtility = include("spawnutility")
local Spawner = include("player/missions/xsotaninvation/spawner")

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
    if dangerLevel <= 3 then
        params.difficulty = "Easy" % _T
    elseif dangerLevel <= 6 then
        params.difficulty = "Medium" % _T
    elseif dangerLevel <= 8 then
        params.difficulty = "Hard" % _T
    else
        params.difficulty = "Insane" % _T
    end

    -- Calculate reward based on danger level
    params.baseReward = 50000 + (dangerLevel * 10000)
    params.relationReward = 2000 + (dangerLevel * 500)
    params.relationPunishment = 1 + math.floor(dangerLevel / 2)
    params.dangerLevel = dangerLevel
    params.totalWaves = 2 + random():getInt(1, math.floor(dangerLevel / 2))

    return params
end

-- Select mission sector with ally support nearby
-- Finds a sector with ally faction control and relevant stations within search radius
local function selectMissionSector()
    local searchRadius = 5 -- Configurable radius in sectors

    local sx, sy = Sector():getCoordinates()

    -- choose a random adjacent offset (one jump away)
    local offsets = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
    local off = offsets[random():getInt(1, #offsets)]
    local tx, ty = sx + off[1], sy + off[2]

    return tx, ty
end

-- Phase 1: mission lifecycle
mission.phases[1] = {}

-- Called when mission is accepted on server
mission.phases[1].onBeginServer = function()
    -- Select mission sector using improved logic
    local tx, ty = selectMissionSector()

    -- Set mission location (this is the required field for the mission system)
    mission.data.location = {
        x = tx,
        y = ty
    }

    -- Get danger level from bulletin arguments
    local dangerLevel = 5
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
    mission.data.custom.spawnDelay = 0

    -- Initialize kill tracking
    mission.data.custom.killedXsotan = 0
    mission.data.custom.bonus = 0
    mission.data.custom.playerKilledCount = 0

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
    mission.data.custom.spawnScheduled = true
    mission.data.custom.spawnDelay = 5.0

    sync()
end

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
    else
        if not mission.data.custom.spawnScheduled then
            mission.data.custom.spawnScheduled = true
            mission.data.custom.spawnDelay = 5.0            
            dbg("Player entered target sector: %s:%s - scheduling wave %d in %.1f seconds", mission.data.location.x,
                mission.data.location.y, (mission.data.custom.currentWave or 0) + 1, mission.data.custom.spawnDelay)
            sync()
        else
            mission.data.custom.spawnDelay = mission.data.custom.spawnDelay - timeStep
            if mission.data.custom.spawnDelay <= 0 then
                sendMessage("Debug: Spawning next wave now! (delay was %.1f)", mission.data.custom.spawnDelay)
                mission.data.custom.spawnScheduled = false
                mission.data.custom.waveActive = true
                spawnEnemyWave()
            end
        end
    end
end

-- Track phase 1 with a timer for spawning waves
mission.phases[1].updateServer = function(timeStep)
    safeCall(function()
        checkMissionStatus(timeStep)
    end)
end

-- Create wave composition based on danger level
function createWaveComposition(waveNum, totalWaves, dangerLevel)
    local volumes = {}
    local baseCount = 2 + math.floor(dangerLevel / 2)
    local waveScale = waveNum / totalWaves

    -- Scale ship count and types by wave number
    local shipCount = math.floor(baseCount * (0.5 + waveScale * 1.5))

    for i = 1, shipCount do
        local size = 2 + random():getInt(0, 3) + math.floor(dangerLevel / 3)
        local title = "Xsotan Fighter" % _t

        if dangerLevel > 5 and random():getInt(0, 100) < 30 then
            size = 5 + random():getInt(0, 2)
            title = "Xsotan Quantum Destroyer" % _t
            volumes[i] = {
                size = size,
                title = title,
                quantum = true
            }
        elseif dangerLevel > 4 and random():getInt(0, 100) < 20 then
            size = 4 + random():getInt(0, 1)
            title = "Xsotan Corvette" % _t
            volumes[i] = {
                size = size,
                title = title
            }
        else
            volumes[i] = {
                size = size,
                title = title
            }
        end
    end

    -- Add special ships in later waves or high danger
    if waveNum >= math.ceil(totalWaves / 2) and dangerLevel > 6 then
        table.insert(volumes, {
            size = 7,
            title = "Xsotan Summoner" % _t,
            summoner = true
        })
    end

    if waveNum == totalWaves and dangerLevel >= 8 then
        table.insert(volumes, {
            size = 10,
            title = "Xsotan Carrier" % _t,
            carrier = true
        })
    end

    return volumes
end

-- Spawn enemy wave
function spawnEnemyWave()
    safeCall(function()
        if not onServer() then
            sendMessage("Debug: spawnEnemyWave called on client, returning")
            return
        end

        mission.data.custom.currentWave = (mission.data.custom.currentWave or 0) + 1
        local waveNum = mission.data.custom.currentWave
        local totalWaves = mission.data.custom.totalWaves or 3
        local params = mission.data.custom.params or {
            dangerLevel = 5
        }
        local dangerLevel = params.dangerLevel or 5

        sendMessage("Wave %d/%d incoming! (Danger level: %d)", waveNum, totalWaves, dangerLevel)

        -- Create wave composition based on danger level and wave number
        local volumes = createWaveComposition(waveNum, totalWaves, dangerLevel)
        sendMessage("Debug: Created wave composition with %d ships", #volumes)

        -- Spawn the wave
        if Spawner and Spawner.createEnemies then
            sendMessage("Debug: Calling Spawner.createEnemies()")
            Spawner.createEnemies(volumes, dangerLevel)
            sendMessage("Debug: Spawner.createEnemies() completed")
        else
            sendError("Spawner module or createEnemies function not found!")
        end

        sync()
    end)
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
        sendMessage("Bonus reward: %d credits (%.0f credits per kill)", bonus,
            killedCount > 0 and (bonus / killedCount) or 0)
        sendMessage("Total reward: %d credits", totalReward)
        sendMessage("Relation reward: %d with proposer faction", relationReward)
        sendMessage("========================")

        -- Award credits to player
        pcall(function()
            player:receive("Xsotan Mission Reward", baseReward)
            sendMessage("Awarded base reward: %d credits", baseReward)
        end)

        -- Award bonus credits if any
        if bonus > 0 then
            pcall(function()
                player:receive("Xsotan Mission Bonus", bonus)
                sendMessage("Awarded bonus reward: %d credits", bonus)
            end)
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

        -- Complete the mission
        sendMessage("Mission accomplished! Returning to sector...")

        -- Unregister sector callback
        if mission.data.callbackRegistered and onServer() then
            pcall(function()
                Sector():unregisterCallback("onDestroyed", "Mission_onEntityDestroyed")
            end)
            mission.data.callbackRegistered = false
        end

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
            sendMessage("Player killed Xsotan! +%d credits bonus", bonus)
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

-- Count remaining xsotan ships in sector
function countXsotans()
    local xsotanEntities = {Sector():getEntitiesByScriptValue("is_xsotan_mission")}
    local remaining = 0
    for _, e in pairs(xsotanEntities) do
        if valid(e) then
            remaining = remaining + 1
        end
    end
    return remaining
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

        sendMessage("Wave %d cleared!", waveNum)
        mission.data.custom.waveActive = false

        if waveNum < totalWaves then
            -- Schedule next wave
            sendMessage("Next wave in 5 seconds...")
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
        local dangerLevel = random():getInt(0, 10)

        -- Initialize parameters
        local params = initMissionParams(dangerLevel)

        local bulletin = {
            brief = "Xsotan Invation v.2.14 Find fucking terminate" % _T, -- Do not touch it. I will update this name only manually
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
