-- Spawner Module for Xsotan Invasion Mission
-- Manages spawning of ally ships and Xsotan enemies

package.path = package.path .. ";data/scripts/lib/?.lua"
include("randomext")
include("utility")

local AsyncShipGenerator = include("asyncshipgenerator")
local AsyncXsotanGenerator = include("asyncxsotangenerator")
local Xsotan = include("story/xsotan")
local SpawnUtility = include("spawnutility")

local Spawner = {}

-- Check if we're inside a barrier (for future use)
local function checkInsideBarrier()
    local insideBarrier = false
    -- TODO: Implement barrier checking logic later
    return insideBarrier
end

-- Spawn an ally ship from the sector's controlling faction
function Spawner.spawnAlly(dangerLevel)
    local sector = Sector()
    if not sector then return nil end
    
    -- Check if inside barrier
    local insideBarrier = checkInsideBarrier()
    
    -- Get the faction that controls this sector, or nearest faction if none
    local controllingFaction = Galaxy():getNearestFaction(Sector():getCoordinates())
  
      
    local faction = Faction(controllingFaction)
    if not faction then return nil end
    
    -- Generate ally ship with size based on danger level
    local shipSize = 5 + math.floor(dangerLevel / 2)
    
    -- Create async generator for ally ship
    local generator = AsyncShipGenerator(nil, function(generated)
        if generated and #generated > 0 then
            local ship = generated[1]
            if valid(ship) then
                ship.faction = controllingFaction
                ship:setName("Ally"%_T)
                ship:getAI():setMode(AIMode.Patrol)
                
                -- Mark as ally
                ship:setValue("is_mission_ally", true)
            end
        end
    end)
    
    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local spawnPos = MatrixLookUpPosition(-dir, up, dir * 1500)
    
    generator:startBatch()
    generator:createShip(spawnPos, shipSize)
    generator:endBatch()
end

-- Create Xsotan enemies with support for special ship types
function Spawner.createEnemies(volumes, dangerLevel)
    local sector = Sector()
    local xsotanFaction = Xsotan.getFaction()
    
    if not sector or not xsotanFaction then return end
    
    -- Set Xsotan relations to war with all present factions
    local factions = {sector:getPresentFactions()}
    local galaxy = Galaxy()
    
    for _, factionIndex in pairs(factions) do
        local faction = Faction(factionIndex)
        if faction then
            -- Set Xsotan faction as aggressive towards all
            if faction.isAIFaction then
                galaxy:setFactionRelations(xsotanFaction, faction, -100000)
                galaxy:setFactionRelationStatus(xsotanFaction, faction, RelationStatus.War)
            else
                galaxy:setFactionRelations(xsotanFaction, faction, 0, false, false)
                galaxy:setFactionRelationStatus(xsotanFaction, faction, RelationStatus.Neutral, false, false)
            end
        end
    end
    
    -- Create the enemies
    local generator = AsyncXsotanGenerator(nil, function(generated)
        if generated then
            for i, entity in pairs(generated) do
                if valid(entity) then
                    local volumeEntry = volumes[i]
                    if volumeEntry and volumeEntry.title then
                        entity.title = volumeEntry.title
                        entity.crew = entity.idealCrew
                    end
                    
                    -- Mark as mission xsotan
                    entity:setValue("is_xsotan_mission", true)
                    local mid = entity.index and entity.index.string or tostring(entity.id)
                    entity:setValue("xsotan_mission_id", mid)
                    
                    -- Make aggressive towards all factions
                    ShipAI(entity.id):setAggressive()
                    
                    -- Register all player factions as enemies
                    local players = {sector:getPlayers()}
                    for _, player in pairs(players) do
                        if player and player.index then
                            pcall(function() ShipAI(entity.id):registerEnemyFaction(player.index) end)
                        end
                    end
                end
            end
        end
        
        -- Add enemy buffs
        SpawnUtility.addEnemyBuffs(generated)
    end)
    
    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local right = normalize(cross(dir, up))
    local pos = dir * 1500
    
    generator:startBatch()
    
    for _, p in pairs(volumes) do
        local spawnPos = MatrixLookUpPosition(-dir, up, pos)
        
        if p.summoner then
            pcall(function() generator:createSummoner(spawnPos, p.size) end)
        elseif p.quantum then
            pcall(function() generator:createQuantum(spawnPos, p.size) end)
        elseif p.carrier then
            pcall(function() generator:createCarrier(spawnPos, p.size) end)
        else
            generator:createShip(spawnPos, p.size)
        end
        
        pos = pos + right * 100
    end
    
    generator:endBatch()
end

return Spawner