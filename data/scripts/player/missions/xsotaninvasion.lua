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
local SellableInventoryItem = include("sellableinventoryitem")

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
mission.data.description[2] = {text = "Xsotans killed: ${killed}", bulletPoint = true, visible = true, fulfilled = false}
mission.data.description[3] = {text = "Total bonus: ${bonus}", bulletPoint = true, visible = true, fulfilled = false}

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
mission.data.custom.bonus = mission.data.custom.bonus or 0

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
            mission.data.custom.currentWave = 0
            mission.data.custom.totalWaves = 3
            mission.data.custom.waveActive = false
            mission.data.custom.spawnAmountPerWave = mission.data.custom.spawnAmount or 5
            mission.data.custom.spawnSize = mission.data.custom.spawnSize or 1.0
    mission.data.description[2].arguments = { killed = 0 }
    mission.data.description[3].arguments = { bonus = 0 }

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
            -- schedule spawn in 5 seconds for next wave
            mission.data.custom.spawnScheduled = true
            mission.data.custom.spawnDelay = 5.0
            -- amount and size are taken from spawnAmountPerWave/spawnSize
            dbg("Player entered target sector: %s:%s - scheduling wave %d in %.1f seconds", mission.data.location.x, mission.data.location.y, (mission.data.custom.currentWave or 0) + 1, mission.data.custom.spawnDelay)
            sync()
        else
            -- countdown
            mission.data.custom.spawnDelay = mission.data.custom.spawnDelay - timeStep
            if mission.data.custom.spawnDelay <= 0 then
                -- spawn next wave
                safeCall(function()
                    mission.data.custom.currentWave = (mission.data.custom.currentWave or 0) + 1
                    mission.data.custom.waveActive = true
                    mission.data.custom.spawnScheduled = false
                    mission.data.custom.xsotanSpawned = true
                    local amt = mission.data.custom.spawnAmountPerWave or 5
                    local size = mission.data.custom.spawnSize or 1.0
                    safeCall(spawnXsotanGroup, mission.data.location, amt, size, mission.data.custom.currentWave)
                end)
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
                    local idstr = entity:getValue("xsotan_mission_id") or (index.string)
                    local player_assisted = false
                    mission.data.custom.damagedEntities = mission.data.custom.damagedEntities or {}
                    for _, v in pairs(mission.data.custom.damagedEntities) do
                        if v == idstr then player_assisted = true break end
                    end

                    -- determine killer faction info and whether killer was player
                    local killer_name = "Unknown"
                    local killerIsPlayer = false
                    local killerFactionIndex = nil
                    if lastDamageInflictor then
                        local resolved = resolveKillerEntity(lastDamageInflictor)
                        if resolved and valid(resolved) then
                            killerFactionIndex = resolved.factionIndex
                            if killerFactionIndex then
                                local ok, fname = pcall(function()
                                    local f = Faction(killerFactionIndex)
                                    if f then
                                        if f.translatedTitle and f.translatedTitle ~= "" then return f.translatedTitle end
                                        if f.name and f.name ~= "" then return f.name end
                                        return tostring(killerFactionIndex)
                                    end
                                    return tostring(killerFactionIndex)
                                end)
                                if ok and fname then killer_name = fname end
                            end

                            local player = Player()
                            if player then
                                if resolved.index == player.craftIndex then killerIsPlayer = true end
                                if resolved.factionIndex == player.index then killerIsPlayer = true end
                            end
                        end
                    end

                    -- store last-kill info for sector callback to use (sector callback is reliable)
                    mission.data.custom.lastKillInfo = mission.data.custom.lastKillInfo or {}
                    mission.data.custom.lastKillInfo[idstr] = { killerName = killer_name, killerFactionIndex = killerFactionIndex, player_assisted = player_assisted, killerIsPlayer = killerIsPlayer }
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
                    local idstr = damaged:getValue("xsotan_mission_id") or (objectIndex.string)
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
    mission.data.custom.totalXsotan = (mission.data.custom.totalXsotan or 0) + (amount or 1)
    mission.data.custom.playerKilledCount = mission.data.custom.playerKilledCount or 0
    mission.data.custom.damagedEntities = {}

    local spawned = {}
    for i = 1, (amount or 1) do
        -- get a random position in the sector for each ship so they're not all at the exact same spot
        local pos = generator:getPositionInSector(1500)

        local ok, xsotan = xpcall(function() return Xsotan.createShip(pos, size) end, function(e) handleError(e) end)
        if xsotan then
            xsotan:setValue("is_xsotan_mission", true)
            -- store a mission-specific id on the entity so callbacks can reliably reference it
            local mid = xsotan.index and xsotan.index.string or tostring(xsotan.id)
            xsotan:setValue("xsotan_mission_id", mid)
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

    if #spawned > 0 then
        local firstPos = spawned[1] and spawned[1].translationf or nil
        dbg("Spawned %d Xsotan ships (first at %s)", #spawned, firstPos and tostring(firstPos) or "unknown")
    else
        dbg("Spawned 0 Xsotan ships")
    end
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

    local idstr = entity:getValue("xsotan_mission_id") or (index.string)

    dbg("Killer value: %s", idstr)

    -- read last kill info (populated by player callbacks when available)
    local killInfo = mission.data.custom.lastKillInfo and mission.data.custom.lastKillInfo[idstr]
        local killer_name = "Unknown"
        local player_assisted = false
        local killerIsPlayer = false
        if killInfo then
            killer_name = killInfo.killerName or killer_name
            player_assisted = killInfo.player_assisted or false
            killerIsPlayer = killInfo.killerIsPlayer or false
        end

        -- fallback: if we still don't have a killer name, try to infer from damage contributors
        if killer_name == "Unknown" then
            pcall(function()
                -- try contributor factions first
                local contribs = {entity:getDamageContributorPlayerFactions()}
                for _, idx in pairs(contribs) do
                    local f = Faction(idx)
                    if f then
                        if f.translatedTitle and f.translatedTitle ~= "" then killer_name = f.translatedTitle; return end
                        if f.name and f.name ~= "" then killer_name = f.name; return end
                    end
                end

                -- try generic damage contributors (may return faction indices)
                local contribs2 = {entity:getDamageContributors()}
                for _, idx in pairs(contribs2) do
                    local f = Faction(idx)
                    if f then
                        if f.translatedTitle and f.translatedTitle ~= "" then killer_name = f.translatedTitle; return end
                        if f.name and f.name ~= "" then killer_name = f.name; return end
                    end
                end
            end)
        end

        -- if player delivered final blow, add estimated ship price to bonus
        if killerIsPlayer then
            local ok, price = pcall(function() return getShipEstimatedValue(entity) end)
            price = (ok and price) and price or 0
            mission.data.custom.bonus = (mission.data.custom.bonus or 0) + (price or 0)
            mission.data.custom.playerKilledCount = (mission.data.custom.playerKilledCount or 0) + 1
            dbg("Player final-blow on xsotan. Added %s credits to bonus (total bonus now %s)", price, mission.data.custom.bonus)
        end

        -- increment mission killed counter (server-side authoritative)
        mission.data.custom.killedXsotan = (mission.data.custom.killedXsotan or 0) + 1

        -- broadcast per-ship kill message
        pcall(function() Sector():broadcastChatMessage("", 3, string.format("Xsotan ship was killed by %s. Player assisted: %s", killer_name, tostring(player_assisted))) end)

        -- update mission description values and sync (server to client)
        local killed = mission.data.custom.killedXsotan or 0
        local bonus = mission.data.custom.bonus or 0
        mission.data.description[2].arguments = { killed = killed }
        mission.data.description[3].arguments = { bonus = bonus }
        sync()

        -- count remaining mission xsotan in sector (subtract 1 to account for this destroyed entity)
        local remaining = math.max(0, countXsotans() - 1)
        pcall(function() Sector():broadcastChatMessage("", 3, string.format("Target destroyed. %d xsotans left", remaining)) end)

        -- when none left, trigger next wave/finish
        if remaining <= 0 then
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

        -- mark wave not active anymore
        mission.data.custom.waveActive = false

        -- if we still have waves remaining, schedule next wave
        mission.data.custom.currentWave = mission.data.custom.currentWave or 0
        local total = mission.data.custom.totalWaves or 3
        if mission.data.custom.currentWave < total then
            -- schedule next wave in 5 seconds (player must remain in sector)
            mission.data.custom.spawnScheduled = true
            mission.data.custom.spawnDelay = 5.0
            mission.data.custom.xsotanSpawned = false
            pcall(function() Sector():broadcastChatMessage("", 3, string.format("Wave %d cleared. Next wave incoming in %.1f seconds.", mission.data.custom.currentWave, mission.data.custom.spawnDelay)) end)
            sync()
            return
        end

        -- no more waves: unregister callback and finish mission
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

        -- give accumulated bonus (price-based)
        local bonus = mission.data.custom.bonus or 10
        if bonus > 0 then
            player:receive("Xsotan Bonus Reward", bonus)
            player:sendChatMessage("Bonus Paid", 0, "Bonus: %s credits", bonus)
        end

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
        brief = "!Xsotan 5"%_T,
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

-- Try to resolve the actual killer entity and faction from a lastDamageInflictor value.
local function resolveKillerEntity(lastDamageInflictor)
    if not lastDamageInflictor then return nil end
    local ok, inf = pcall(function() return Entity(lastDamageInflictor) end)
    if not ok or not valid(inf) then return nil end

    -- If the inflictor itself is a ship with a faction, return it
    if inf.factionIndex then return inf end

    -- Try common fields that may point to the creator/owner (projectiles, drones, etc.)
    local candidates = {}
    pcall(function()
        if inf.creatorIndex then table.insert(candidates, inf.creatorIndex) end
    end)
    pcall(function()
        if inf.creator then table.insert(candidates, inf.creator) end
    end)
    pcall(function()
        if inf.ownerIndex then table.insert(candidates, inf.ownerIndex) end
    end)
    pcall(function()
        if inf.owner then table.insert(candidates, inf.owner) end
    end)
    pcall(function()
        if inf.parentIndex then table.insert(candidates, inf.parentIndex) end
    end)

    for _, cid in pairs(candidates) do
        local ok2, ent = pcall(function() return Entity(cid) end)
        if ok2 and valid(ent) and ent.factionIndex then return ent end
    end

    -- fallback: return the inflictor if nothing else
    return inf
end

-- Compute an estimated money value for a ship entity by reading its move plan
local function getShipEstimatedValue(entity)
    if not valid(entity) then return 0 end
    local ok, plan = pcall(function() return entity:getMovePlan() end)
    if not ok or not plan then return 0 end

    local sum = 0
    pcall(function() sum = sum + (plan:getMoneyValue() or 0) end)
    local resourceValue = nil
    pcall(function() resourceValue = {plan:getResourceValue()} end)
    if resourceValue then
        for i, v in pairs(resourceValue) do
            local mat = Material(i - 1)
            if mat then
                sum = sum + (mat.costFactor or 0) * v * 10
            end
        end
    end

    return math.floor(sum)
end