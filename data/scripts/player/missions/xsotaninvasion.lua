-- data/scripts/player/missions/xsotan_invasion.lua
-- Оновлена місія: Xsotan Invasion - спавнить 3 хвилі Xsotan у секторі після прийняття (onBeginServer).
-- Місія активна до кінця хвиль (updateServer чекає alive==0 на wave==3, потім accomplish).
-- Спавн одразу після прийняття (в onBeginServer phase 1).
-- Додано sync() для клієнта, оновлення опису при хвилях, перевірка сектора.
-- Simple mission: a single Xsotan spawns in a random sector 1 jump away from the accept point
-- Player must jump into the target sector; when the Xsotan is destroyed the mission completes.
-- Tracks whether player dealt the final blow and awards a bonus.

package.path = package.path .. ";data/scripts/lib/?.lua"
include("utility")
include("structuredmission")
include("player")
include("randomext")
include("faction")
local Placer = include("placer")

local SectorGenerator = include("SectorGenerator")
local Xsotan = include("story/xsotan")

-- Debug toggle
local Debug = true

-- utility: send debug message to chat when Debug is true
local function dbg(msg, ...)
    if not Debug then return end
    local text = msg
    if select('#', ...) > 0 then
        text = string.format(msg, ...)
    end
    if onServer() then
        local ok, err = pcall(function() Sector():broadcastChatMessage("", 3, text) end)
        if not ok then Terminal():print(text) end
    else
        local p = Player()
        if p then p:sendChatMessage("Debug", 3, text) end
    end
end

local function handleError(err)
    local ok, trace = pcall(function() return debug.traceback(tostring(err), 2) end)
    local traceMsg = ok and trace or tostring(err)
    local line = tostring(err):match(":(%d+):")
    local msg = "Xsotan mission error: " .. tostring(err)
    if line then msg = msg .. " (line " .. line .. ")" end
    if onServer() then
        pcall(function() Sector():broadcastChatMessage("", 3, msg) end)
        pcall(function() Sector():broadcastChatMessage("", 3, traceMsg) end)
    else
        local p = Player()
        if p then
            p:sendChatMessage("Error", 3, msg)
            p:sendChatMessage("ErrorTrace", 3, traceMsg)
        end
    end
end

local function safeCall(func, ...)
    local args = {...}
    local function f()
        return func(table.unpack(args))
    end
    local ok, res = xpcall(f, function(e) handleError(e) end)
    return ok, res
end

-- Mission metadata
mission.data.title = "Xsotan Invation"%_T
mission.data.brief = "Investigate a nearby sector"%_T
mission.data.autoTrackMission = true

mission.data.description = {}
mission.data.description[1] = {text = "Jump to the target sector and destroy the Xsotan scout."%_T}

-- Configurable rewards (can be tuned)
mission.data.custom = mission.data.custom or {}
mission.data.custom.baseReward = 20000      -- base money reward (credits)
mission.data.custom.baseRelations = 3000    -- base relations reward to the proposer faction
mission.data.custom.killedXsotan = 0        -- number of xsotan killed (should be 0 or 1)
mission.data.custom.playerKilled = false    -- whether player dealt final blow
mission.data.custom.xsotanSpawned = false
mission.data.custom.spawnScheduled = false
mission.data.custom.spawnDelay = 0
mission.data.custom.totalXsotan = 0
mission.data.custom.playerKilledCount = 0
mission.data.custom.damagedEntities = mission.data.custom.damagedEntities or {}

-- Phase 1: mission lifecycle
mission.phases[1] = {}

-- onBeginServer: determine target sector (1 jump away) and store it
mission.phases[1].onBeginServer = function()
    safeCall(function()
        local sx, sy = Sector():getCoordinates()

        -- choose a random adjacent offset (one jump away)
        local offsets = {{1,0},{-1,0},{0,1},{0,-1},{1,1},{1,-1},{-1,1},{-1,-1}}
        local off = offsets[random():getInt(1, #offsets)]
        local tx, ty = sx + off[1], sy + off[2]

        mission.data.location = {x = tx, y = ty}
        mission.data.description[1].visible = true

        -- ensure tracking values
        mission.data.custom.killedXsotan = 0
        mission.data.custom.playerKilled = false
        mission.data.custom.xsotanSpawned = false

        dbg("Mission accepted. Base reward: %s credits, Relations: %s", mission.data.custom.baseReward or 20000, mission.data.custom.baseRelations or 3000)

        sync()
        -- register sector destroyed callback so we get notified for any ship destroyed in this sector
        if onServer() then
            pcall(function() Sector():registerCallback("onDestroyed", "Mission_onEntityDestroyed") end)
            mission.data.callbackRegistered = true
        end
    end)
end

-- updateServer: if player is in the target sector and xsotan not spawned yet, spawn it
mission.phases[1].updateServer = function(timeStep)
    -- only proceed if we have a target
    if not mission.data.location then return end

    local player = Player()
    if not player then return end

    -- only act when the player is in the target sector
    if not MissionUT.playerInTargetSector(player, mission.data.location) then return end

    if not mission.data.custom.xsotanSpawned then
        if not mission.data.custom.spawnScheduled then
            -- schedule spawn in 5 seconds
            mission.data.custom.spawnScheduled = true
            mission.data.custom.spawnDelay = 5.0
            mission.data.custom.spawnAmount = 5
            mission.data.custom.spawnSize = 1.0
            dbg("Player entered target sector: %s:%s - spawning in %.1f seconds", mission.data.location.x, mission.data.location.y, mission.data.custom.spawnDelay)
            sync()
        else
            -- countdown
            mission.data.custom.spawnDelay = mission.data.custom.spawnDelay - timeStep
            if mission.data.custom.spawnDelay <= 0 then
                safeCall(spawnXsotanGroup, mission.data.location, mission.data.custom.spawnAmount or 5, mission.data.custom.spawnSize or 1.0)
                mission.data.custom.xsotanSpawned = true
                mission.data.custom.spawnScheduled = false
                sync()
            end
        end
    end
end

-- player callback: detect destroyed entities
mission.phases[1].playerCallbacks = {
    {
        name = "onEntityDestroyed",
        func = function(index, rare, lastDamageInflictor)
            safeCall(function()
                local entity = Entity(index)
                if not valid(entity) then return end

                if entity:getValue("is_xsotan_mission") then
                    -- determine if player assisted this specific ship
                    local idstr = index.string
                    local player_assisted = false
                    mission.data.custom.damagedEntities = mission.data.custom.damagedEntities or {}
                    for _, v in pairs(mission.data.custom.damagedEntities) do
                        if v == idstr then player_assisted = true break end
                    end

                    -- determine killer faction name
                    local killer_name = "Unknown"
                    if lastDamageInflictor then
                        local killerEntity = Entity(lastDamageInflictor)
                        if valid(killerEntity) and killerEntity.factionIndex then
                            local ok, fname = pcall(function()
                                local f = Faction(killerEntity.factionIndex)
                                if f then
                                    if f.translatedTitle and f.translatedTitle ~= "" then return f.translatedTitle end
                                    if f.name and f.name ~= "" then return f.name end
                                    return tostring(killerEntity.factionIndex)
                                end
                                return tostring(killerEntity.factionIndex)
                            end)
                            if ok and fname then killer_name = fname end
                        end
                    end

                    -- broadcast kill message
                    pcall(function() Sector():broadcastChatMessage("", 3, string.format("Xsotan ship was killed by %s. Player assisted: %s", killer_name, tostring(player_assisted))) end)

                    -- increment counters
                    mission.data.custom.killedXsotan = (mission.data.custom.killedXsotan or 0) + 1
                    if lastDamageInflictor and Player() then
                        local playerCraftIndex = Player().craftIndex
                        if lastDamageInflictor == playerCraftIndex then
                            mission.data.custom.playerKilledCount = (mission.data.custom.playerKilledCount or 0) + 1
                        end
                    end

                    dbg("Xsotan destroyed in sector %s:%s. killed=%d/%d", Sector():getCoordinates(), tostring(mission.data.custom.killedXsotan), tostring(mission.data.custom.totalXsotan))

                    -- if all killed, finish
                    if mission.data.custom.killedXsotan >= (mission.data.custom.totalXsotan or 1) then
                        safeCall(rewardAndFinish)
                    end
                end
            end)
        end
    }
    ,
    {
        name = "onEntityDamaged",
        func = function(objectIndex, amount, inflictor, damageType)
            safeCall(function()
                -- inflictor is the entity that caused the damage (index)
                if not inflictor then return end
                local damaged = Entity(objectIndex)
                if not valid(damaged) then return end

                if not damaged:getValue("is_xsotan_mission") then return end

                -- try to resolve the inflictor entity
                local dealer = Entity(inflictor)
                if not dealer then return end

                local player = Player()
                if not player then return end

                -- mark playerDamaged if dealer is player's craft or belongs to player's faction
                if dealer.index == player.craftIndex or dealer.factionIndex == player.index then
                    mission.data.custom.playerDamaged = true
                    -- track this damaged entity for assist checks
                    mission.data.custom.damagedEntities = mission.data.custom.damagedEntities or {}
                    local idstr = objectIndex.string
                    local found = false
                    for _, v in pairs(mission.data.custom.damagedEntities) do
                        if v == idstr then found = true break end
                    end
                    if not found then table.insert(mission.data.custom.damagedEntities, idstr) end
                    dbg("Player damaged Xsotan (assist) in sector %s:%s", Sector():getCoordinates())
                end
            end)
        end
    }
}

-- spawn a single xsotan in the given coords
-- spawn multiple xsotan ships at a single point (no collisions)
function spawnXsotanGroup(coords, amount, size)
    local generator = SectorGenerator(coords.x, coords.y)
    local placer = Placer

    -- choose a distance from center
    local dist = 1500
    local centerPos = generator:getPositionInSector(dist)

    mission.data.custom.totalXsotan = amount or 1
    mission.data.custom.killedXsotan = 0
    mission.data.custom.playerKilledCount = 0
    mission.data.custom.damagedEntities = {}

    local spawned = {}
    for i = 1, (amount or 1) do
        local offset = vec3(0, 0, 0) -- spawn at same point; placer will resolve intersections
        local pos = centerPos + offset

        local ok, xsotan = xpcall(function() return Xsotan.createShip(pos, nil) end, function(e) handleError(e) end)
        if xsotan then
            xsotan:setValue("is_xsotan_mission", true)
            table.insert(spawned, xsotan)
        end
    end

    -- resolve collisions and ensure ships separated
    pcall(function() Placer.resolveIntersections() end)

    -- make them aggressive towards player
    local sector = Sector()
    local players = {sector:getPlayers()}
    local targetPlayer = players[1]
    for _, s in pairs(spawned) do
        if valid(s) then
            ShipAI(s.id):setAggressive()
            -- register player's faction as enemy to be sure
            if targetPlayer and s.factionIndex then
                pcall(function() ShipAI(s.id):registerEnemyFaction(targetPlayer.index) end)
            end
        end
    end

    dbg("Spawned %d Xsotan ships at %s", #spawned, tostring(centerPos))
end

-- legacy single spawn kept for compatibility
function spawnSingleXsotan(coords)
    spawnXsotanGroup(coords, 1, 1.0)
end

-- Sector-wide destroyed callback registered with Sector():registerCallback
function Mission_onEntityDestroyed(index)
    safeCall(function()
        local entity = Entity(index)
        if not valid(entity) then return end

        -- only care about our mission xsotan ships
        if not entity:getValue("is_xsotan_mission") then return end

        -- count remaining mission xsotan in sector
        local remaining = countXsotans()
      
        pcall(function() Sector():broadcastChatMessage("", 3, string.format("Target destroyed. %d xsotans left", remaining)) end)

        if remaining <= 1 then
            safeCall(checkNextWave)
        end
    end)
end

function countXsotans()
    local xsotanEntities = {Sector():getEntitiesByScriptValue("is_xsotan_mission")}
    local remaining = 0
    for _, e in pairs(xsotanEntities) do
        if valid(e) then remaining = remaining + 1 end
    end
    return remaining
end

function checkNextWave()
    safeCall(function()
        pcall(function() Sector():broadcastChatMessage("", 3, "Sector cleared from Xsotan") end)

        -- unregister callback to avoid future notifications
        if mission.data.callbackRegistered and onServer() then
            pcall(function() Sector():unregisterCallback("onDestroyed", "Mission_onEntityDestroyed") end)
            mission.data.callbackRegistered = false
        end

        -- finish mission (reward & accomplish)
        safeCall(rewardAndFinish)
    end)
end

-- reward the player and complete mission
function rewardAndFinish()
    local player = Player()
    if not player then return end

    local money = mission.data.custom.baseReward or 0
    local relations = mission.data.custom.baseRelations or 0

    -- bonus: 10k per ship the player delivered final blow to
    local playerKills = mission.data.custom.playerKilledCount or 0
    if playerKills > 0 then
        money = money + (10000 * playerKills)
    end

    safeCall(function()
        dbg("Mission about to end. Rewarding %s credits (playerKilled=%s).", money, tostring(mission.data.custom.playerKilled))

        -- give credits
        player:receive("Xsotan Mission Reward", money)

        -- modify relations with proposer faction if available
        if mission.giver and mission.giver.factionIndex then
            local faction = Faction(mission.giver.factionIndex)
            if faction then
                faction:modifyRelations(player.index, relations)
            end
        end

        player:sendChatMessage("Mission Complete", 0, "You have defeated the Xsotan. Reward: %s credits", money)

        -- unregister sector callback if we registered one
        if mission.data.callbackRegistered and onServer() then
            pcall(function() Sector():unregisterCallback("onDestroyed", "Mission_onEntityDestroyed") end)
            mission.data.callbackRegistered = false
        end

        accomplish()
    end)
end

-- makeBulletin: the mission appears at stations; when accepted it will compute the target sector
mission.makeBulletin = function(station)
    if not station then return end

    local _difficulty = "Medium"
    local reward = 100000
    local _relations_reward = 4000
    local _punishment = 1
    

    local bulletin = {
        brief = "111Xsotan Scout Detected"%_T,
        title = "Defend the Sector"%_T,
        difficulty = _difficulty,
        reward = "¢${reward}"%_T,
        description = "A lone Xsotan ship was detected one jump away from this station. Jump to the sector and destroy it."%_T,        
        script = "data/scripts/player/missions/xsotaninvasion.lua",
        --formatArguments = {x = target.x, y = target.y, reward = createMonetaryString(reward)},
        
        -- data that's important for our own mission
        arguments = {{
            giver = station.index,
            location = target,
            --This is such a common mission. It's like free the slaves all over again!
            reward = {credits = _reward, relations = _relations_reward, paymentMessage = "Earned %1% credits for eliminating enemies."}, 
            punishment = { relations = _punishment },
            --dangerLevel = _DangerLevel, --probably, will be used later
            
        }},
        onAccept = [[
            local self, player = ...
            player:sendChatMessage("Mission accepted: Investigate nearby sector")
        ]],
    }

    return bulletin
end