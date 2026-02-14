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
local ShipUtility = include("shiputility")
local SectorTurretGenerator = include("sectorturretgenerator")
local UpgradeGenerator = include("upgradegenerator")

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
    rarity = rarity or Rarity(random():getInt(3, 5))
    if not ship then return end

    ship.crew = ship.idealCrew

    local neededSockets = ship:getNumArmedTurrets()
    for i = 2, neededSockets, 4 do
        local turretSubsystem = SystemUpgradeTemplate("data/scripts/systems/militarytcs.lua", rarity,
            UpgradeGenerator():getUpgradeSeed(x, y, "data/scripts/systems/militarytcs.lua", rarity))
        ShipSystem(ship.id):addUpgrade(turretSubsystem, true)
    end

    -- Початковий add: 2-10 random turret   
    local turret = SectorTurretGenerator():generateArmed(x, y, -20, Rarity(rarity))
    
    ShipUtility.addTurretsToCraft(ship, turret, random():getInt(2, 10), 20)

    -- Обчислення needed для досягнення Omicron (firePower = total DPS)
    local currentFP = ship.firePower
    if currentFP >= expectedOmicron then return end

    -- Використовуйте середній dps з pool для оцінки (або оберіть один)
    local avgDps = turret.dps  -- Припустимо від вибраного
    local neededTurrets = math.ceil((expectedOmicron - currentFP) / avgDps)

    -- Add одним викликом (обмеж max 20-30 для безпеки)
    neededTurrets = math.min(neededTurrets, 30)  -- Ліміт для уникнення лагу

    ShipUtility.addTurretsToCraft(ship, turret, neededTurrets, 20)
end

local function getShipOmicron(x, y)
    --local dist = length(vec2(x, y))
    -- damage scales from 50 to 125000
    --return math.floor(((501 - dist) / 10) ^ 3.0) + 50
    return Balancing_GetSectorShipHP(x, y) / 10
  end

local function getShipShields(x, y)
    return Balancing_GetSectorShipHP(x, y)
end

local function getShipVolume()
    return Balancing_GetSectorShipVolume(Sector():getCoordinates()) * Balancing_GetShipVolumeDeviation()
end

local function addLoot(ship)
 
    -- insert lot of loot
--[[     for i = 1, random():getInt(3, 12) do
        local rarity = Rarity(random():getInt(RarityType.Common, RarityType.Legendary))
        local x, y = Sector():getCoordinates()
        local upgrade = UpgradeGenerator.generate(x, y, rarity)
        ship:insert(upgrade)
    end

    for i = 1, random():getInt(5, 10) do
        local rarity = Rarity(random():getInt(RarityType.Common, RarityType.Legendary))
        local x, y = Sector():getCoordinates()
        local weaponType = randomEntry(WeaponTypes.getAllTypes())
        local turret = SectorTurretGenerator.generate(x, y, 0, rarity, weaponType)
        ship:insert(InventoryTurret(turret))
    end ]]
end
-----------------------------------------------------
--- END LOCAL FUNCTIONS
-----------------------------------------------------

-- Spawn an ally ship from the sector's controlling faction
function Spawner.spawnAlly(dangerLevel)
    local sector = Sector()
    if not sector then return nil end

    local x, y = sector:getCoordinates()
    local dist = length(vec2(x, y))
    local insideBarrier = checkInsideBarrier()  -- Припускаємо функцію визначено
    local faction = Galaxy():getNearestFaction(x, y)  -- Спростив, як controllingFaction
    sendMessage("Ally faction: %s", tostring(faction.name))

    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local right = normalize(cross(dir, up))
    local basePos = dir * 1500

    local volumes = {
        {size = 5, title = "Special Forces Corvette" % _t},
        {size = 12, title = "Special Forces Cruiser" % _t},
        {size = 24, title = "Special Forces Battleship" % _t},
        {size = random():getInt(20, 50), title = "Special Forces Carrier" % _t, carrier = true}
    }    
    local shipsCount = 1 + math.min(4 - math.floor(dangerLevel / 4), 1)

    -- Async generator з callback
    local function onShipGenerated(ships)
        for _, ship in pairs(ships) do
            if not valid(ship) then
                sendMessage("Debug: Failed to create ally ship!, %s", ship)
                return
            end
        
            local p = volumes[random():getInt(1, #volumes)]  -- p per ship? Або передай data
            ship.title = p.title

            ship.shieldMaxDurability = getShipShields(x, y) * random():getFloat(0.8, 1.2)
            ship:healShield(ship.shieldMaxDurability)

            local expectedOmicron = getShipOmicron(x, y) * p.size
            equipShip(ship, expectedOmicron, x, y, Rarity(RarityType.Legendary)) 
            
            ShipAI(ship.id):setAggressive()
        end   
    end

    local generator = AsyncShipGenerator(nil, onShipGenerated)  -- nil для global callback
    local default_volume = Balancing_GetSectorShipVolume(Sector():getCoordinates()) * Balancing_GetShipVolumeDeviation()

    generator:startBatch()

    local pos = basePos
    for i = 1, shipsCount do
        local p = volumes[random():getInt(1, #volumes)]
        local spawnPos = MatrixLookUpPosition(-dir, up, pos)

        if p.carrier then
            generator:createCarrier(faction, spawnPos, 10)
        else
            generator:createMilitaryShip(faction, spawnPos, p.size * default_volume)
        end

        local distance = 100 + 20  -- Приблизна radius + buffer (обчислюй динамічно якщо потрібно)
        pos = pos + right * distance
    end

    generator:endBatch()

    -- Функція повертається миттєво, кораблі спавняться асинхронно
end

function Spawner.spawnEnemyWave(dangerLevel, waveNum, totalWaves)
    if not onServer() then
        return
    end

    -- Create wave composition based on danger level and wave number
    local volumes = createWaveComposition(waveNum, totalWaves, dangerLevel)
    Spawner.createEnemies(volumes, dangerLevel)
    Xsotan.aggroAll()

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
    local shipClasses = {
        {size = random():getInt(1, 3), title = "Xsotan Fighter" % _t}, 
        {size = random():getInt(2, 5), title = "Xsotan Frigate" % _t}, 
        {size = random():getInt(3, 6), title = "Xsotan Cruiser" % _t}, 
        {size = random():getInt(4, 9), title = "Xsotan Battleship" % _t}, 
        {size = random():getInt(4, 20), title = "Xsotan Quantum Destroyer" % _t, quantum = true}
    }
    if dangerLevel >= 7 then
        table.insert(shipClasses, {size = random():getInt(5, 20), title = "Xsotan Carrier" % _t, carrier = true})
    end
    if dangerLevel >= 10 then
        table.insert(shipClasses, {size = random():getInt(10, 80), title = "Xsotan Mothership" % _t, carrier = true})
        table.insert(shipClasses, {size = random():getInt(10, 60), title = "Xsotan Elite Escort" % _t})
    end

    local numShips = random():getInt(3, 5 + math.floor(dangerLevel / 5))-- + 10

    for i = 1, numShips do
        local idx = random():getInt(1, #shipClasses)
        volumes[i] = shipClasses[idx] -- Random pick (allows duplicates)
    end

    table.insert(volumes, {size = random():getInt(3, 6 * dangerLevel), title = "Xsotan Group Flagship" % _t, summoner = true, boss = true})

    -- Add special ships in later waves or high danger
    if waveNum >= math.ceil(totalWaves / 2) and dangerLevel > 6 then
        table.insert(volumes, {size = 12, title = "Xsotan Summoner Battleship" % _t, summoner = true})
    end
    if waveNum == totalWaves and dangerLevel >= 8 then
        table.insert(volumes, {size = 10, title = "Xsotan Carrier" % _t, carrier = true})
    end
    -- Invasion boss
    if waveNum == totalWaves then --and dangerLevel >= 8 then
        table.insert(volumes, {size = random():getInt(250, 300), title = "Xsotan Worlds Destroyer" % _t, boss = true})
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

    local centralFactor = math.max(0, 1.0 - dist / 500.0)
    local sectorVolumeScale = 1.0 + centralFactor * 9.0
    local dangerScale = 1.0 + (dangerLevel / 2.0)
    local totalVolumeScale = sectorVolumeScale * dangerScale
    local shipHp = getShipShields(x, y)

    local dir = normalize(vec3(getFloat(-1, 1), getFloat(-1, 1), getFloat(-1, 1)))
    local up = vec3(0, 1, 0)
    local right = normalize(cross(dir, up))
    local pos = dir * random():getInt(5000, 6500)

    -- generator:startBatch()

    for _, p in pairs(volumes) do
        local spawnPos = MatrixLookUpPosition(-dir, up, pos)
        local enemy = nil

        -- Refined size calculation using our scaling algorithm
        -- p.size is the base class size, multiplied by our calculated scales
        -- local size = p.size * totalVolumeScale * random():getFloat(0.9, dangerScale)
        local size = p.size
        size = math.max(1.0, size) -- Ensure ships aren't microscopic at the edge

        if p.summoner then
            enemy = Xsotan.createSummoner(spawnPos, size)
        elseif p.quantum then
            enemy = Xsotan.createQuantum(spawnPos, size)
        elseif p.carrier then
            enemy = Xsotan.createCarrier(spawnPos, size)
        elseif p.boss then
            enemy = Xsotan.createDreadnought(spawnPos, dangerLevel, false)
        else
            --enemy = Xsotan.createShip(spawnPos, size)
            enemy = Xsotan.createGenericShip(spawnPos, size)
        end

        local distance = enemy:getBoundingSphere().radius + 20
        pos = pos + right * distance
        pos = pos + right * distance + 20

        enemy.title = p.title
        enemy:setValue("is_xsotan_mission", true)
       
        -- Equip ship
        local expectedOmicron = getShipOmicron(x, y) * p.size
        local rarity = Rarity(random():getInt(2, 4)) -- For Exceptional (3); use RarityType.Legendary for 5
            --Loot(ship):insert(InventoryTurret(SectorTurretGenerator():generate(x, y, 0, Rarity(RarityType.Exotic))))
            --Loot(ship):insert(InventoryTurret(SectorTurretGenerator():generate(x, y, 0, Rarity(RarityType.Exotic))))
        if p.boss then
            expectedOmicron = expectedOmicron * 50
            rarity = Rarity(RarityType.Legendary)
        end

       -- equipShip(enemy, expectedOmicron, x, y, rarity)
        
 --[[        if dist < 350 then
            enemy.shieldMaxDurability = getShipShields(x, y) * random():getFloat(0.8, 1.2) * size
            enemy:healShield(enemy.shieldMaxDurability)
        end     ]]    
    end

    -- generator:endBatch()
end

return Spawner
