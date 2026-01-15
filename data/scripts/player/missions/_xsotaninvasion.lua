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
local AsyncXsotanGenerator = include ("asyncxsotangenerator")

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
--========================= optional testing / scaling overrides
mission.data.custom.useManualScale = mission.data.custom.useManualScale or false
mission.data.custom.spawnSizeManual = mission.data.custom.spawnSizeManual or nil
-- whether summoners are allowed to be spawned (can be set via bulletin arguments)
mission.data.custom.allowSummoner = mission.data.custom.allowSummoner or false
-- danger level (0..10) - may be provided by bulletin arguments
mission.data.custom.DangerLevel = mission.data.custom.DangerLevel or nil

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
        -- read bulletin-provided parameters (if present)
        local argtbl = mission.data and mission.data.arguments and mission.data.arguments[1]
        if argtbl then
            -- DangerLevel passed from bulletin
            mission.data.custom.DangerLevel = argtbl.dangerLevel or mission.data.custom.DangerLevel
            mission.data.custom.allowSummoner = (argtbl.allowSummoner ~= nil) and argtbl.allowSummoner or mission.data.custom.allowSummoner
            -- allow explicit manual scale from bulletin for testing
            if argtbl.useManualScale ~= nil then mission.data.custom.useManualScale = argtbl.useManualScale end
            if argtbl.spawnSizeManual ~= nil then mission.data.custom.spawnSizeManual = argtbl.spawnSizeManual end
        end
    mission.data.description[2].arguments = { killed = 0 }
    mission.data.description[3].arguments = { bonus = 0 }

        dbg("Mission accepted. Danger %s", mission.data.custom.dangerLevel)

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
                    
                    -- use createEnemies with a composed volumes list based on danger level
                    local danger = mission.data.custom.DangerLevel or 0
                    dbg("Spawning wave %d with danger level %d", mission.data.custom.currentWave, danger)
                    
                    -- compose ship volumes list for this wave with type-specific parameters
                    local volumes = {
                        {size=2, title="Xsotan Fighter"%_t},
                        {size=3, title="Xsotan Corvette"%_t},
                        {size=4, title="Xsotan Cruiser"%_t},
                        {size=5, title="Xsotan Battlecruiser"%_t},
                        {size=5, title="Xsotan Quantum Destroyer"%_t, quantum=true},
                    }
                    
                    -- add summoner or carrier based on danger level
                    if danger > 5 then
                        table.insert(volumes, {size=7, title="Xsotan Summoner"%_t, summoner=true})
                    end
                    if danger > 7 then
                        table.insert(volumes, {size=6, title="Xsotan Carrier"%_t, carrier=true})
                    end

                    -- add World Destroyer: behemoth-scale ship
                    -- For testing: spawn every wave; for production: only when danger >= 9 or in last wave
                    -- TODO: Change condition to (danger >= 9 and mission.data.custom.currentWave == 3) for production
                    if true then  -- TEST: always spawn for testing
                        -- behemoth-like size: 120-150 (normal ships are 2-10)
                        table.insert(volumes, {size=100, title="Xsotan World Destroyer"%_t})
                        --dbg("World Destroyer spawned (TEST MODE - spawns every wave)")
                    end
                    
                    -- call main spawn function
                    createEnemies(volumes, danger, "Wave " .. mission.data.custom.currentWave)
                end)
                sync()
            end
        end
    end
end

-- Sector-wide destroyed callback registered with Sector():registerCallback
function Mission_onEntityDestroyed(index)
    safeCall(function()
        local entity = Entity(index)
        if not valid(entity) then return end

        -- only care about our mission xsotan ships
        if not entity:getValue("is_xsotan_mission") then return end

    local idstr = entity:getValue("xsotan_mission_id") or (index.string)

       -- read last kill info (populated by player callbacks when available)
    local killInfo = mission.data.custom.lastKillInfo and mission.data.custom.lastKillInfo[idstr]
        local killer_name = "Unknown"
        local player_assisted = false
        local killerIsPlayer = false
        local assistedByPlayer = false
        --dbg("killinfo for entity %s", tostring(killInfo))
        if killInfo then
            killer_name = killInfo.killerName or killer_name
            player_assisted = killInfo.player_assisted
            killerIsPlayer = killInfo.killerIsPlayer
        end

        -- fallback: if we still don't have a killer name, try to infer from damage contributors
        if killer_name == "Unknown" then
            pcall(function()
                local player = Player()
                local playerFactionIndex = player and player.index or nil

                -- try contributor factions first (player/alliance factions)
                local contribs = {entity:getDamageContributorPlayerFactions()}
                for _, idx in pairs(contribs) do
                    if playerFactionIndex and idx == playerFactionIndex then
                        killerIsPlayer = true
                        assistedByPlayer = false
                    end
                    local f = Faction(idx)
                    if f then
                        if f.translatedTitle and f.translatedTitle ~= "" then killer_name = f.translatedTitle end
                        if killer_name == "Unknown" and f.name and f.name ~= "" then killer_name = f.name end
                    end
                    if killer_name ~= "Unknown" then break end
                end

                -- try generic damage contributors if still unknown
                if killer_name == "Unknown" then
                    local contribs2 = {entity:getDamageContributors()}
                    for _, idx in pairs(contribs2) do
                        if playerFactionIndex and idx == playerFactionIndex then
                            killerIsPlayer = false
                            assistedByPlayer = true
                        end
                        local f = Faction(idx)
                        if f then
                            if f.translatedTitle and f.translatedTitle ~= "" then killer_name = f.translatedTitle end
                            if killer_name == "Unknown" and f.name and f.name ~= "" then killer_name = f.name end
                        end
                        if killer_name ~= "Unknown" then break end
                    end
                end
            end)
        end

        -- if player delivered final blow, add estimated ship price to bonus
        local ok, price_raw = pcall(function() return getShipEstimatedValue(entity) end)
        dbg("Ship value computed: %s", tostring(price_raw))

        -- sanitize price: ensure numeric, integer and non-negative
        local price = 0
        if ok and price_raw then
            price = tonumber(price_raw) or 0
            price = math.floor(price)
            if price < 0 then price = 0 end
        end

        if killerIsPlayer then
            local add = math.max(price, 5000)
            mission.data.custom.bonus = (mission.data.custom.bonus or 0) + add
            mission.data.custom.playerKilledCount = (mission.data.custom.playerKilledCount or 0) + 1
            --dbg("Player final-blow on xsotan. Added %s credits to bonus (total bonus now %s)", add, mission.data.custom.bonus)
        end

        -- assisted: add half the (sanitized) ship price
        if assistedByPlayer and (not killerIsPlayer) then
            local add = math.floor(price / 2)         
            mission.data.custom.bonus = (mission.data.custom.bonus or 0) + add
            --dbg("Player assisted in killing xsotan. Added %s credits to bonus (total bonus now %s)", add, mission.data.custom.bonus)
        end

        -- increment mission killed counter (server-side authoritative)
        mission.data.custom.killedXsotan = (mission.data.custom.killedXsotan or 0) + 1

        -- broadcast per-ship kill message
        --pcall(function() Sector():broadcastChatMessage("", 3, string.format("Xsotan ship was killed by %s. Player assisted: %s", killer_name, tostring(player_assisted))) end)

        -- update mission description values and sync (server to client)
        local killed = mission.data.custom.killedXsotan or 0
        local bonus = mission.data.custom.bonus or 0
        mission.data.description[2].arguments = { killed = killed }
        mission.data.description[3].arguments = { bonus = bonus }
        sync()

        -- count remaining mission xsotan in sector (subtract 1 to account for this destroyed entity)
        local remaining = math.max(0, countXsotans() - 1)
        --pcall(function() Sector():broadcastChatMessage("", 3, string.format("Target destroyed. %d xsotans left", remaining)) end)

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

    safeCall(function()
        dbg("Mission about to end. Rewarding: %s; bonus: %s", money, mission.data.custom.killedXsotan, mission.data.custom.bonus)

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

--[[
        Behavior implemented by createEnemies(volumes, dangerLevel):
            - volumes: array of ship definitions {size, title, [summoner], [quantum], [carrier]}
              * size: numeric scale passed to generator methods (2-10 normal, 100+ for behemoths)
              * title: display name stored as custom value on spawned entity (xsotan_ship_title)
              * summoner/quantum/carrier: boolean flags to spawn specific ship types
            - each volume entry is spawned as the appropriate ship type:
              * if summoner=true: spawn a summoner ship
              * if quantum=true: spawn a quantum destroyer
              * if carrier=true: spawn a carrier ship
              * otherwise: spawn a regular xsotan ship
            - all spawned ships:
              * get their title stored in xsotan_ship_title for reference
              * get marked with is_xsotan_mission and xsotan_mission_id
              * are made aggressive and register player factions as enemies
            - dangerLevel: difficulty scaling (0..10) affects composition

        Example:
        createEnemies({
                                    {size=2, title="Xsotan Fighter"%_t},
                                    {size=3, title="Xsotan Corvette"%_t},
                                    {size=5, title="Xsotan Summoner"%_t, summoner=true},
                                    {size=5, title="Xsotan Quantum Destroyer"%_t, quantum=true},
                                    {size=120, title="Xsotan World Destroyer"%_t},
                                    }, DangerLevel)
]]

function createEnemies(volumes, dangerLevel, message)
    local sector = Sector()
    local xsotanFaction = Xsotan.getFaction()

    local xsotanPresent = Sector():getNumEntitiesByScriptValue("is_xsotan")
    if xsotanPresent > 0 then
        terminate()
        return
    end

    local galaxy = Galaxy()

    -- worsen relations to all present players and alliances
    local factions = {sector:getPresentFactions()}
    for _, factionIndex in pairs(factions) do
        local faction = Faction(factionIndex)
        if faction then
            if faction.isAIFaction then
                galaxy:setFactionRelations(xsotanFaction, faction, -100000)
                galaxy:setFactionRelationStatus(xsotanFaction, faction, RelationStatus.War)
            else
                galaxy:setFactionRelations(xsotanFaction, faction, 0, false, false)
                galaxy:setFactionRelationStatus(xsotanFaction, faction, RelationStatus.Neutral, false, false)
            end
        end
    end

    -- create the enemies
    local generator = AsyncXsotanGenerator(nil, function(generated)
        -- mark all spawned ships with mission-specific metadata and make aggressive
        if generated then
            for i, entity in pairs(generated) do
                if valid(entity) then
                    -- store ship title/name from volume definition as a custom value
                    -- (entity:setName() is not available in async callback context)
                    local volumeEntry = volumes[i]
                    if volumeEntry and volumeEntry.title then                        
                        entity.title = volumeEntry.title
                        entity.crew = entity.idealCrew
                        dbg("Spawned ship: %s (size=%s)", volumeEntry.title, tostring(volumeEntry.size))
                        
                        -- register World Destroyer as a boss so its health bar appears on UI
                        if volumeEntry.title and string.match(volumeEntry.title, "Xsotan World Destroyer") then
                            pcall(function() registerBoss(entity.id) end)
                            dbg("World Destroyer registered as boss")
                        end
                    end

                    -- mark as mission xsotan
                    entity:setValue("is_xsotan_mission", true)
                    -- store mission-specific id for callback tracking
                    local mid = entity.index and entity.index.string or tostring(entity.id)
                    entity:setValue("xsotan_mission_id", mid)

                    -- make aggressive towards all factions in sector
                    ShipAI(entity.id):setAggressive()

                    -- register all player factions as enemies
                    local sector = Sector()
                    local players = {sector:getPlayers()}
                    for _, player in pairs(players) do
                        if player and player.index then
                            pcall(function() ShipAI(entity.id):registerEnemyFaction(player.index) end)
                        end
                    end
                end
            end
        end

        -- add enemy buffs
        SpawnUtility.addEnemyBuffs(generated)

        AlertAbsentPlayers(ChatMessageType.Warning, "Xsotan forces incoming! \\s(%1%:%2%)!"%_t, sector:getCoordinates())
        terminate()
    end)

    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local right = normalize(cross(dir, up))
    local pos = dir * 1500

    generator:startBatch()

    for _, p in pairs(volumes) do
        -- spawn the appropriate ship type based on volume parameters
        local spawnPos = MatrixLookUpPosition(-dir, up, pos)
        
        if p.summoner then
            -- spawn a summoner ship
            if generator.createSummoner then
                pcall(function() generator:createSummoner(spawnPos, p.size) end)
            else
                dbg("Warning: createSummoner not available, falling back to regular ship")
                generator:createShip(spawnPos, p.size)
            end
        elseif p.quantum then
            -- spawn a quantum destroyer
            if generator.createQuantum then
                pcall(function() generator:createQuantum(spawnPos, p.size) end)
            else
                dbg("Warning: createQuantum not available, falling back to regular ship")
                generator:createShip(spawnPos, p.size)
            end
        elseif p.carrier then
            -- spawn a carrier ship
            if generator.createCarrier then
                pcall(function() generator:createCarrier(spawnPos, p.size) end)
            else
                dbg("Warning: createCarrier not available, falling back to regular ship")
                generator:createShip(spawnPos, p.size)
            end
        else
            -- spawn a regular xsotan ship
            generator:createShip(spawnPos, p.size)
        end
        
        pos = pos + right * 100
    end

    generator:endBatch()
end

-- makeBulletin: the mission appears at stations; when accepted it will compute the target sector
mission.makeBulletin = function(station)
    if not station then return end

    local _difficulty = "Medium"
    local reward = 100000
    local _relations_reward = 4000
    local _punishment = 1
    -- determine a random danger level for this bulletin (0..10)
    local dangerLevel = random():getInt(0, 10)

    

    local bulletin = {
        brief = "!Xsotan v.16.3 world destoryer Now should be a boss! Blya boodoo!"%_T,
        title = "Defend the Sector"%_T,
        difficulty = _difficulty,    
        reward = createMonetaryString(reward),
        description = "Our sensors detected a large Xsotan force approaching the sector. Defend it!"%_T,        
        script = "data/scripts/player/missions/xsotaninvasion.lua",
    
        formatArguments = { reward = createMonetaryString(reward), danger = tostring(dangerLevel) },

        -- data that's important for our own mission
        arguments = {{
            giver = station.index,            
            -- This is such a common mission. It's like free the slaves all over again!
            reward = { credits = reward, relations = _relations_reward, paymentMessage = "Earned %1% credits for eliminating enemies." },
            punishment = { relations = _punishment },
            -- mission tuning parameters passed into mission on accept
            dangerLevel = dangerLevel   
        }},
        onAccept = [[
            local self, player = ...
            player:sendChatMessage("Mission accepted: Investigate nearby sector")
        ]],
    }

    return bulletin
end


function getShipEstimatedValue(entity)
    if not valid(entity) then return 0 end
    local ok, plan = pcall(function() return entity:getMovePlan() end)
    if not ok or not plan then return 0 end

    local sum = 0
    pcall(function()
        local moneyVal = math.abs(plan:getMoneyValue()) or 0       
        sum = sum + (moneyVal * 0.05)
    end) -- take 5% of ship money value
  
    return math.floor(sum)
end