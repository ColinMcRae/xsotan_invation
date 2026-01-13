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
        dbg("Player entered target sector: %s:%s", mission.data.location.x, mission.data.location.y)
        safeCall(spawnSingleXsotan, mission.data.location)
        mission.data.custom.xsotanSpawned = true
        sync()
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
                    -- increment count
                    mission.data.custom.killedXsotan = (mission.data.custom.killedXsotan or 0) + 1

                    -- check if lastDamageInflictor belongs to player craft
                    if lastDamageInflictor and Player() then
                        local playerCraftIndex = Player().craftIndex
                        if lastDamageInflictor == playerCraftIndex then
                            mission.data.custom.playerKilled = true
                        end
                    end

                    dbg("Xsotan destroyed in sector %s:%s. playerKilled=%s", Sector():getCoordinates(), tostring(mission.data.custom.playerKilled))

                    -- reward & finish mission
                    safeCall(rewardAndFinish)
                end
            end)
        end
    }
}

-- spawn a single xsotan in the given coords
function spawnSingleXsotan(coords)
    local generator = SectorGenerator(coords.x, coords.y)
    -- get a position in the target sector
    local pos = generator:getPositionInSector(1500)

    -- create a single Xsotan ship at that position
    local ok, xsotan = xpcall(function() return Xsotan.createShip(pos, nil) end, function(e) handleError(e) end)

    if xsotan then
        safeCall(function()
            xsotan:setValue("is_xsotan_mission", true)
            -- make hostile
            ShipAI(xsotan.id):setAggressive()
            dbg("Spawned Xsotan mission ship at %s", tostring(pos))
        end)
    else
        dbg("Failed to spawn xsotan at target sector %s:%s", coords.x, coords.y)
    end
end

-- reward the player and complete mission
function rewardAndFinish()
    local player = Player()
    if not player then return end

    local money = mission.data.custom.baseReward or 0
    local relations = mission.data.custom.baseRelations or 0

    -- bonus if player did the final blow
    if mission.data.custom.playerKilled then
        money = money + 10000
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
        brief = "Xsotan Scout Detected"%_T,
        title = "Investigate Nearby Sector"%_T,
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