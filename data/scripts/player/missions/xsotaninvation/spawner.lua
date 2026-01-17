-- Spawner Module for Xsotan Invasion Mission
-- Manages spawning of ally ships and Xsotan enemies
package.path = package.path .. ";data/scripts/lib/?.lua"
package.path = package.path .. ";data/scripts/?.lua"
include("randomext")
include("utility")

local Debug = true

include("galaxy")
include("captaingenerator")
local AsyncShipGenerator = include("asyncshipgenerator")
local ShipGenerator = include("shipgenerator")
local AsyncXsotanGenerator = include("asyncxsotangenerator")
local Xsotan = include("story/xsotan")
local SpawnUtility = include("spawnutility")
local ShipUtility = include ("shiputility")
local SectorTurretGenerator = include ("sectorturretgenerator")
local UpgradeGenerator = include ("upgradegenerator")

local Spawner = {}

-- Send messages to chat
------------------------
------------------------
------------------------
------------------------
-- TODO: Remove later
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
------------------------
------------------------
------------------------
------------------------

-- Check if we're inside a barrier (for future use)
local function checkInsideBarrier()
    local insideBarrier = false
    -- TODO: Implement barrier checking logic later
    return insideBarrier
end

local function equipShip(ship, expectedOmicron, x, y, rarity, params)
    local params = params or {}
    sendMessage("Debug: Trying to equip ship. %s", ship.title)
    local rarity = Rarity(RarityType.Exceptional)  -- For Exceptional (3); use RarityType.Legendary for 5

    if not ship then return end

    --[[     Rarity(RarityType.Exceptional)
    Rarity(RarityType.Exceptional)
    Rarity(RarityType.Legendary) ]]
    ship.crew = ship.idealCrew
    --ship:setCaptain(CaptainGenerator():generate()) -- Include captaingenerator
    local neededSockets = ship:getNumArmedTurrets()

    for i = 2, neededSockets, 4 do
        local turretSubystem = SystemUpgradeTemplate("data/scripts/systems/militarytcs.lua", rarity, UpgradeGenerator():getUpgradeSeed(x, y, "data/cripts/systems/militarytcs.lua", rarity))
        ShipSystem(ship.id):addUpgrade(turretSubystem, true)
    end
  
    -- weapons is array of objects. Fix it propertly, so we can have access to turrets like weapons [i]
    --WeaponType.Cannon
    --PulseCannon
    local weapons = {        
        SectorTurretGenerator():generate(x, y, nil, rarity, WeaponType.Laser),
        SectorTurretGenerator():generate(x, y, nil, rarity, WeaponType.PlasmaGun),
        SectorTurretGenerator():generate(x, y, nil, rarity, WeaponType.RailGun),
        SectorTurretGenerator():generate(x, y, nil, rarity, WeaponType.Cannon),
        SectorTurretGenerator():generate(x, y, nil, rarity, WeaponType.PulseCannon)
    }
    
   
    --ShipUtility.addTurretsToCraft(entity, turret, numTurrets, maxNumTurrets)
    
    local randomIndex = random():getInt(1, #weapons)
    local turret = weapons[randomIndex]
    ShipUtility.addTurretsToCraft(ship, turret, random():getInt(2, 10), 20)

    --TODO: make loop with prevention against infinity
    --repeat
    --    randomIndex = random():getInt(1, #weapons)
    --    turret = weapons[randomIndex]
    --    ShipUtility.addTurretsToCraft(ship, turret, random():getInt(1, 3), 20)
    --until(ship.firePower > expectedOmicron )   
end

local function getShipOmicron(x, y)
    local dist = length(vec2(x, y))
    -- damage scales from 50 to 125000
    return math.floor(((501 - dist) / 10) ^ 3.0) + 50
end

local function getShipShields(x, y)
    local dist = length(vec2(x, y))
    -- Shields goes from 0 to 1.000.000
    return math.floor(((501 - dist) / 10) ^ 4.0 / 4)
end

local function getShipVolume()
    return Balancing_GetSectorShipVolume(Sector():getCoordinates()) * Balancing_GetShipVolumeDeviation()
end


-- Spawn an ally ship from the sector's controlling faction
function Spawner.spawnAlly(dangerLevel)
    local sector = Sector()
    if not sector then
        return nil
    end

    local x, y = sector:getCoordinates()
    local dist = length(vec2(x, y))

    -- Check if inside barrier
    local insideBarrier = checkInsideBarrier()

    -- Get the faction that controls this sector, or nearest faction if none
    local controllingFaction = Galaxy():getNearestFaction(Sector():getCoordinates())

    local faction = Galaxy():getNearestFaction(x, y)    
    sendMessage("Ally faction: %s", tostring(controllingFaction.name))
    
    --TODO: Generate ally ships like in enitydbg.
    --Before barrier amount of ships will be larger.
    --For extreme danger levels, ships will be huge and powerful, but they can't defend sector without player help. 
    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local right = normalize(cross(dir, up))
    local pos = dir * 1500
     
    --generator:createCarrier(faction, MatrixLookUpPosition(-dir, up, pos))

    --ship = generator:createFlagShip(faction, MatrixLookUpPosition(-dir, up, pos))
    --ShipGenerator.createMilitaryShip(faction, position, volume)
    --ShipGenerator.createCarrier(faction, position, fighters)
    ship = ShipGenerator.createDefender(faction, MatrixLookUpPosition(-dir, up, pos))

    if not valid(ship) then  -- Nil check: If createDefender failed
        sendMessage("Debug: Failed to create defender ship!")
        return nil
    end
    
    --equipShip(ship, 10000, x, y, 5)        
    ship.shieldMaxDurability = getShipShields(x, y) * random():getFloat(0.8, 1.2)
    ship:healShield(ship.shieldMaxDurability)
end

function Spawner.spawnEnemyWave(dangerLevel, waveNum, totalWaves)
    if not onServer() then
        return
    end

    -- Create wave composition based on danger level and wave number
    local volumes = createWaveComposition(waveNum, totalWaves, dangerLevel)
    Spawner.createEnemies(volumes, dangerLevel)

    sync()
end

-- will be used later for shrter ships generation
function getShipName(size)
    local names = {
        [1] = "Xsotan Fighter" % _t,
        [3] = "Xsotan Corvette" % _t,
        [4] = "Xsotan Cruiser" % _t,
        [5] = "Xsotan Battlecruiser" % _t,
        [8] = "Xsotan Battleship" % _t,
        [10] = "Xsotan Group Flagship" % _t,
        [20] = "Sxotan Special Destoryer" % _t,
        [100] = "Xsotan World Destroyer" % _t
    }

    return names[size] or "Xsotan Ship" % _t
end

-- Create wave composition based on danger level
function createWaveComposition(waveNum, totalWaves, dangerLevel)
    local volumes = {}
    local volumes = {
        {size = 2, title = "Xsotan Fighter" % _t},
        {size = 8, title = "Xsotan Battleship" % _t},
        {size = random():getInt(10, 20), title = "Xsotan Group Flagship" % _t, summoner = true},
        {size = 5, title = "Xsotan Quantum Destroyer" % _t, quantum = true}
    }
    -- Add special ships in later waves or high danger
    if waveNum >= math.ceil(totalWaves / 2) and dangerLevel > 6 then
        table.insert(volumes, {size = 7, title = "Xsotan Summoner" % _t, summoner = true})
    end
    if waveNum == totalWaves and dangerLevel >= 8 then
        table.insert(volumes, {size = 10, title = "Xsotan Carrier" % _t, carrier = true})
    end
    -- Later it will be spawned closer to barrier and inside.
    if waveNum == totalWaves then
        table.insert(volumes, {size = 100, title = "Xsotan World Destroyer" % _t})
    end
    return volumes
end

-- Create Xsotan enemies with support for special ship types
function Spawner.createEnemies(volumes, dangerLevel)
    local sector = Sector()
    local xsotanFaction = Xsotan.getFaction()

    if not sector or not xsotanFaction then
        return
    end

    -- Get sector coordinates for scaling
    local x, y = sector:getCoordinates()
    local dist = length(vec2(x, y))
    
    -- Balancing tunung
    local centralFactor = math.max(0, 1.0 - dist / 500.0)    
    local sectorVolumeScale = 1.0 + centralFactor * 9.0    
    local dangerScale = 1.0 + (dangerLevel / 2.0)    
    local totalVolumeScale = sectorVolumeScale * dangerScale


    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local right = normalize(cross(dir, up))
    local pos = dir * random():getInt(2000, 3500)

    --generator:startBatch()

    for _, p in pairs(volumes) do
        local spawnPos = MatrixLookUpPosition(-dir, up, pos)
        
        -- Refined size calculation using our scaling algorithm
        -- p.size is the base class size, multiplied by our calculated scales
        --local size = p.size * totalVolumeScale * random():getFloat(0.9, dangerScale)
        local size = p.size
        size = math.max(1.0, size) -- Ensure ships aren't microscopic at the edge

        if p.summoner then          
            enemy = Xsotan.createSummoner(spawnPos, size)          
        elseif p.quantum then           
            enemy = Xsotan.createQuantum(spawnPos, size)        
        elseif p.carrier then        
            enemy = Xsotan.createCarrier(spawnPos, size)  
        else
            enemy = Xsotan.createShip(spawnPos, size)
        end

        local distance = enemy:getBoundingSphere().radius + 20
        pos = pos + right * distance        
        pos = pos + right * distance + 20

        enemy.title = p.title
        enemy:setValue("is_xsotan_mission", true)
        
        -- Set aggressive towards player
        -- Does not have effect
        local players = {sector:getPlayers()}
        for _, player in pairs(players) do
            if player and player.index then
                pcall(function()
                    ShipAI(enemy.id):registerEnemyFaction(player.index)
                end)
            end
        end     
        ----------------
        --ShipAI(enemy.id):setAggressive()



        shields = getShipShields(x, y) * random():getFloat(0.8, 1.2) * p.size
        enemy.shieldMaxDurability = shields
        enemy:healShield(enemy.shieldMaxDurability)

        -- Equip ship
        local expectedOmicron = getShipOmicron(x, y) * p.size
        equipShip(enemy, expectedOmicron, x, y, 5)  

        local shipOmicron = enemy.firePower  
        sendMessage("Debug: Spawned Xsotan ship '%s', Omicron: %d, Size: %f", enemy.title, shipOmicron, p.size)
    end

    --generator:endBatch()
end



return Spawner
