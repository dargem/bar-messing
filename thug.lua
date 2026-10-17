function gadget:GetInfo()
    return {
        name    = "Thugwalk Practice Bot",
        desc    = "A simple practice bot that builds thugs and rezbots and marches them.",
        author  = "dargem AKA XXMACGAMERXX AKA the best thugwalker like ever",
        date    = "2026",
        license = "GNU GPL, v2 or later",
        layer   = 0,
        enabled = true
    }
end

if not gadgetHandler:IsSyncedCode() then
    return
end

--[Configs]:
-- Distances before adding targets range to "kite" / "run" at
local thugRunDistance = 100
local rezRunDistance = 150
local thugRetreatHealthPercent = 0.6 -- under 60% health we enter retreat
local thugMarchHealthPercent = 0.8 -- If we are above 80% health enter a march

--[Caching]:
local spGetUnitDefID = Spring.GetUnitDefID
local spGetUnitPosition = Spring.GetUnitPosition
local spGetUnitVelocity = Spring.GetUnitVelocity
local spGetUnitCommands = Spring.GetUnitCommands
local spGetUnitsInSphere = Spring.GetUnitsInSphere
local spGetUnitAllyTeam = Spring.GetUnitAllyTeam
local _rawGiveOrderToUnit = Spring.GiveOrderToUnit
local isInternalOrder = false
local function spGiveOrderToUnit(unitID, cmdID, cmdParams, cmdOptions)
    isInternalOrder = true
    _rawGiveOrderToUnit(unitID, cmdID, cmdParams or {}, cmdOptions or {})
    isInternalOrder = false
end

local spGetUnitHealth = Spring.GetUnitHealth
local spGetTeamUnits = Spring.GetTeamUnits
local spGetTeamUnitsByDefs = Spring.GetTeamUnitsByDefs
local spGetTeamStartPosition = Spring.GetTeamStartPosition
local spGetTeamInfo = Spring.GetTeamInfo
local spGetPlayerInfo = Spring.GetPlayerInfo
local spGetTeamList = Spring.GetTeamList
local spGetUnitTeam = Spring.GetUnitTeam
local spPos2BuildPos = Spring.Pos2BuildPos
local spTestBuildOrder = Spring.TestBuildOrder
local spGetGroundHeight = Spring.GetGroundHeight
local spGetUnitIsBeingBuilt = Spring.GetUnitIsBeingBuilt
local spGetAIInfo = Spring.GetAIInfo
local spGetFullBuildQueue = Spring.GetFullBuildQueue
local spIsUnitInLos = Spring.IsUnitInLos

local CMD_SET_TARGET = GameCMD.UNIT_SET_TARGET
local CMD_CANCEL_TARGET = GameCMD.UNIT_CANCEL_TARGET

-- Identify all rezbot unit definitions (excluding commanders)
local rezbotDefs = {}
for uDefID, uDef in pairs(UnitDefs) do
    if uDef.canResurrect and not uDef.isCommander then
        rezbotDefs[uDefID] = true
    end
end

local corRezDefID = UnitDefNames["cornecro"] and UnitDefNames["cornecro"].id
local corThugDefID = UnitDefNames["corthud"] and UnitDefNames["corthud"].id
local corComDefID = UnitDefNames["corcom"] and UnitDefNames["corcom"].id

local corMexDefID = UnitDefNames["cormex"] and UnitDefNames["cormex"].id
local corSolarDefID = UnitDefNames["corsolar"] and UnitDefNames["corsolar"].id
local corWindDefID = UnitDefNames["corwin"] and UnitDefNames["corwin"].id
local corLabDefID = UnitDefNames["corlab"] and UnitDefNames["corlab"].id

local corThugRange = UnitDefs[corThugDefID].maxWeaponRange

local print = Spring.Echo

--[State Variables]:
local botTeamID = nil
local botAllyTeamID = nil
local enemyAllyTeamID = nil
local enemyBaseX, enemyBaseY, enemyBaseZ = nil, nil, nil
local baseSpawnX, baseSpawnY, baseSpawnZ = nil, nil, nil

-- Step-by-step build order state tracking: "mexes" -> "solar" -> "winds" -> "lab" -> "assisting_lab"
local commanderID = nil
local commanderState = "mexes"
local labID = nil
local labConfigured = false

-- Track units
local thugs = {} -- [unitID] = state ("march", "retreat")
local thugRezTargets = {} -- [unitID] = { rezbotID1, rezbotID2, ... }
local rezbots = {} -- [unitID] = state ("heal", "retreat")

-- Helper to check if a team is the practice bot team
local function IsBotTeam(teamID)
    if not teamID then return false end
    if botTeamID and teamID == botTeamID then return true end
    if spGetAIInfo and spGetAIInfo(teamID) then return true end
    local _, _, isDead, isAI = spGetTeamInfo(teamID)
    if isAI and not isDead then return true end
    return false
end

-- Find the bot team and enemy team
local function SetupTeams()
    local teams = spGetTeamList()
    local humanAllyTeam = nil
    
    -- Find human player's ally team
    for _, teamID in ipairs(teams) do
        local hasAI = spGetAIInfo and spGetAIInfo(teamID)
        local _, leaderID, isDead, isAI = spGetTeamInfo(teamID)
        if not hasAI and not isAI and not isDead and leaderID >= 0 then
            local _, _, isSpec = spGetPlayerInfo(leaderID)
            if not isSpec then
                humanAllyTeam = select(6, spGetTeamInfo(teamID))
                break
            end
        end
    end
    
    -- If no human found (e.g. spectating), default humanAllyTeam to 0
    if not humanAllyTeam then
        humanAllyTeam = 0
    end

    -- Find bot team: check for Skirmish AI (BARbarian) or engine AI
    for _, teamID in ipairs(teams) do
        local hasAI = spGetAIInfo and spGetAIInfo(teamID)
        local _, _, isDead, isAI, _, allyTeamID = spGetTeamInfo(teamID)
        if (hasAI or isAI) and not isDead then
            botTeamID = teamID
            botAllyTeamID = allyTeamID
            enemyAllyTeamID = humanAllyTeam
            break
        end
    end

    -- Fallback: any team not allied with human
    if not botTeamID then
        for _, teamID in ipairs(teams) do
            local _, _, isDead, _, _, allyTeamID = spGetTeamInfo(teamID)
            if allyTeamID ~= humanAllyTeam and not isDead then
                botTeamID = teamID
                botAllyTeamID = allyTeamID
                enemyAllyTeamID = humanAllyTeam
                break
            end
        end
    end

    -- Ultimate fallback
    if not botTeamID then
        botTeamID = 1
        botAllyTeamID = select(6, spGetTeamInfo(botTeamID))
        enemyAllyTeamID = humanAllyTeam
    end

    -- Get start positions
    local sx, sy, sz = spGetTeamStartPosition(botTeamID)
    if sx and sx > 0 then
        baseSpawnX, baseSpawnY, baseSpawnZ = sx, sy, sz
    end

    -- Find enemy start position
    for _, teamID in ipairs(teams) do
        local _, _, isDead, _, _, allyTeamID = spGetTeamInfo(teamID)
        if allyTeamID == enemyAllyTeamID and not isDead then
            local ex, ey, ez = spGetTeamStartPosition(teamID)
            if ex and ex > 0 then
                enemyBaseX, enemyBaseY, enemyBaseZ = ex, ey, ez
                break
            end
        end
    end

    -- Fallbacks for positions
    if not baseSpawnX then
        baseSpawnX, baseSpawnY, baseSpawnZ = Game.mapSizeX / 4, 0, Game.mapSizeZ / 4
    end
    if not enemyBaseX then
        enemyBaseX, enemyBaseY, enemyBaseZ = Game.mapSizeX * 3 / 4, 0, Game.mapSizeZ * 3 / 4
    end

    print("Thugwalk Practice Bot: Bot Team = " .. tostring(botTeamID) .. ", Enemy Ally Team = " .. tostring(enemyAllyTeamID))
    print("Bot Base: " .. tostring(baseSpawnX) .. ", " .. tostring(baseSpawnZ))
    print("Enemy Base: " .. tostring(enemyBaseX) .. ", " .. tostring(enemyBaseZ))
end

-- Intercept and block commands from the original AI to the bot team's units
function gadget:AllowCommand(unitID, unitDefID, teamID, cmdID, cmdParams, cmdOptions, cmdTag, playerID, fromSynced, fromLua, fromInsert)
    local uTeam = teamID or (unitID and spGetUnitTeam(unitID))
    if IsBotTeam(uTeam) then
        if not isInternalOrder then
            return false
        end
    end
    return true
end

-- Helper to find closest metal spots
local function GetClosestMetalSpots(cx, cz, count)
    local spots = {}
    if GG["resource_spot_finder"] and GG["resource_spot_finder"].metalSpotsList then
        local list = GG["resource_spot_finder"].metalSpotsList
        for _, spot in ipairs(list) do
            local dx = spot.x - cx
            local dz = spot.z - cz
            local distSq = dx*dx + dz*dz
            table.insert(spots, { x = spot.x, y = spot.y, z = spot.z, distSq = distSq })
        end
    else
        -- Fallback: generate some dummy spots around the center if spot finder is not available
        for i = 1, count do
            local angle = (i - 1) * (2 * math.pi / count)
            local rx = cx + math.cos(angle) * 150
            local rz = cz + math.sin(angle) * 150
            table.insert(spots, { x = rx, y = Spring.GetGroundHeight(rx, rz), z = rz, distSq = 150*150 })
        end
    end

    table.sort(spots, function(a, b) return a.distSq < b.distSq end)

    local result = {}
    for i = 1, math.min(count, #spots) do
        table.insert(result, spots[i])
    end
    return result
end

-- Helper to check finished units and find any unfinished blueprints
local function GetBuildingStatus(teamID, unitDefID)
    local allUnits = spGetTeamUnitsByDefs(teamID, unitDefID) or {}
    local finishedUnits = {}
    local unfinishedUnits = {}
    for i = 1, #allUnits do
        local uID = allUnits[i]
        if spGetUnitIsBeingBuilt(uID) then
            table.insert(unfinishedUnits, uID)
        else
            table.insert(finishedUnits, uID)
        end
    end
    return #finishedUnits, finishedUnits, unfinishedUnits
end

-- Helper to find a valid build site for a unit using engine build snapping & testing
local function FindBuildSite(unitDefID, startX, startZ, maxRadius, minRadius)
    maxRadius = maxRadius or 500
    minRadius = minRadius or 48
    local step = 16
    for r = minRadius, maxRadius, step do
        for dx = -r, r, step do
            for dz = -r, r, step do
                if math.abs(dx) == r or math.abs(dz) == r then
                    local testX = startX + dx
                    local testZ = startZ + dz
                    local testY = spGetGroundHeight(testX, testZ)
                    if testY and testY >= 0 then
                        local bx, by, bz = spPos2BuildPos(unitDefID, testX, testY, testZ)
                        if bx and spTestBuildOrder(unitDefID, bx, by, bz, 0) == 2 then
                            return bx, by, bz
                        end
                    end
                end
            end
        end
    end
    -- Fallback position
    local bx, by, bz = spPos2BuildPos(unitDefID, startX + 120, spGetGroundHeight(startX + 120, startZ + 120), startZ + 120)
    return bx or (startX + 120), by or 0, bz or (startZ + 120)
end

-- Find the nearest enemy unit with a weapon or threatening unit
local function GetNearestEnemyThreat(unitID, scanRange)
    local x, y, z = spGetUnitPosition(unitID)
    if not x then return nil, nil, nil, 0 end
    local myAllyTeam = spGetUnitAllyTeam(unitID)
    scanRange = scanRange or 700

    local nearbyUnits = spGetUnitsInSphere(x, y, z, scanRange)
    local nearestEnemy = nil
    local minDistSq = math.huge
    local enemyX, enemyZ = nil, nil

    for i = 1, #nearbyUnits do
        local eID = nearbyUnits[i]
        if spGetUnitAllyTeam(eID) ~= myAllyTeam then
            local ex, ey, ez = spGetUnitPosition(eID)
            if ex then
                local dx, dz = x - ex, z - ez
                local distSq = dx*dx + dz*dz
                if distSq < minDistSq then
                    minDistSq = distSq
                    nearestEnemy = eID
                    enemyX, enemyZ = ex, ez
                end
            end
        end
    end

    return nearestEnemy, enemyX, enemyZ, math.sqrt(minDistSq)
end

-- Check if two array lists of unit IDs are identical
local function ListsEqual(a, b)
    if not a or not b then return false end
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

-- Find all enemy rezbots in range that are in LOS of our ally team, sorted closest first
local function GetVisibleEnemyRezbots(unitID, scanRange)
    local x, y, z = spGetUnitPosition(unitID)
    if not x then return {} end
    local myAllyTeam = spGetUnitAllyTeam(unitID)
    scanRange = scanRange or 850

    local nearbyUnits = spGetUnitsInSphere(x, y, z, scanRange)
    local rezbotsFound = {}

    for i = 1, #nearbyUnits do
        local eID = nearbyUnits[i]
        if spGetUnitAllyTeam(eID) ~= myAllyTeam then
            local uDefID = spGetUnitDefID(eID)
            if rezbotDefs[uDefID] and spIsUnitInLos(eID, myAllyTeam) then
                local ex, ey, ez = spGetUnitPosition(eID)
                if ex then
                    local dx, dz = x - ex, z - ez
                    local distSq = dx*dx + dz*dz
                    table.insert(rezbotsFound, { id = eID, distSq = distSq })
                end
            end
        end
    end

    table.sort(rezbotsFound, function(a, b) return a.distSq < b.distSq end)

    local result = {}
    for i = 1, #rezbotsFound do
        result[i] = rezbotsFound[i].id
    end
    return result
end

-- Check if a unit is in danger (enemy units within weapon range and having vision)
local function IsUnitInDanger(unitID)
    local x, y, z = spGetUnitPosition(unitID)
    if not x then return false, nil, nil end
    local myAllyTeam = spGetUnitAllyTeam(unitID)
    
    local nearbyUnits = spGetUnitsInSphere(x, y, z, 650)
    for i = 1, #nearbyUnits do
        local enemyID = nearbyUnits[i]
        local enemyAllyTeam = spGetUnitAllyTeam(enemyID)
        if enemyAllyTeam ~= myAllyTeam then
            local enemyDefID = spGetUnitDefID(enemyID)
            local enemyDef = UnitDefs[enemyDefID]
            if enemyDef and enemyDef.maxWeaponRange and enemyDef.maxWeaponRange > 0 then
                local ex, ey, ez = spGetUnitPosition(enemyID)
                local dx, dz = x - ex, z - ez
                local distSq = dx*dx + dz*dz
                if distSq < (enemyDef.maxWeaponRange)^2 and spIsUnitInLos(unitID, enemyAllyTeam) then
                    return true, ex, ez
                end
            end
        end
    end
    return false, nil, nil
end

-- Calculate a position at desiredDist away from threat (threatX, threatZ) along the vector away from threat through unit (ux, uz)
local function GetStepPosition(ux, uz, threatX, threatZ, desiredDist)
    local dx = ux - threatX
    local dz = uz - threatZ

    local len = math.sqrt(dx*dx + dz*dz)
    if len > 0 then
        dx, dz = dx / len, dz / len
    else
        -- Unit is on top of threat; step towards base
        dx = baseSpawnX - threatX
        dz = baseSpawnZ - threatZ
        local blen = math.sqrt(dx*dx + dz*dz)
        if blen > 0 then
            dx, dz = dx / blen, dz / blen
        else
            dx, dz = 0, 1
        end
    end

    local targetX = math.max(64, math.min(Game.mapSizeX - 64, threatX + dx * desiredDist))
    local targetZ = math.max(64, math.min(Game.mapSizeZ - 64, threatZ + dz * desiredDist))
    local targetY = Spring.GetGroundHeight(targetX, targetZ)
    return targetX, targetY, targetZ
end

-- Compare local combat strength of friendly vs enemy units in scanRadius around (x, y, z)
local function GetForceComparison(x, y, z, scanRadius, myAllyTeam)
    local nearbyUnits = spGetUnitsInSphere(x, y, z, scanRadius)
    local friendlyStrength = 0
    local enemyStrength = 0

    for i = 1, #nearbyUnits do
        local uID = nearbyUnits[i]
        local uAllyTeam = spGetUnitAllyTeam(uID)
        local uDefID = spGetUnitDefID(uID)
        local uDef = uDefID and UnitDefs[uDefID]

        if uDef then
            local isCombatUnit = (uDef.maxWeaponRange and uDef.maxWeaponRange > 0) or (uDef.canResurrect)
            if isCombatUnit then
                local hp, maxHp = spGetUnitHealth(uID)
                if hp and hp > 0 then
                    local healthRatio = math.max(0.2, hp / maxHp)
                    local metalCost = uDef.metalCost or 100
                    local strength = metalCost * healthRatio
                    if uDef.isCommander then
                        -- Maybe finetune this later but commander is not really "scary"
                        -- Its metal cost is bloated for what it does in straight combat vs thugs at least
                        strength = strength * 0.25 
                    end

                    if uAllyTeam == myAllyTeam then
                        friendlyStrength = friendlyStrength + strength
                    else
                        enemyStrength = enemyStrength + strength
                    end
                end
            end
        end
    end

    return friendlyStrength, enemyStrength
end

-- Calculate a step-back position away from the threat
local function GetRunPosition(threatX, threatZ, stepDistance)
    -- step towards base
    local dx = baseSpawnX - threatX
    local dz = baseSpawnZ - threatZ

    -- Normalize so length is 1 distance
    local len = math.sqrt(dx*dx + dz*dz)
    if len > 0 then
        dx, dz = dx / len, dz / len
    else
        dx, dz = 0, 1
    end

    local targetX = math.max(64, math.min(Game.mapSizeX - 64, threatX + dx * stepDistance))
    local targetZ = math.max(64, math.min(Game.mapSizeZ - 64, threatZ + dz * stepDistance))
    local targetY = Spring.GetGroundHeight(targetX, targetZ)
    return targetX, targetY, targetZ
end

-- Find closest damaged thug
local function FindClosestDamagedThug(rx, rz, myAllyTeam)
    local closestThug = nil
    local minDistSq = math.huge

    for thugID, _ in pairs(thugs) do
        local tx, ty, tz = spGetUnitPosition(thugID)
        if tx then
            local hp, maxHp = spGetUnitHealth(thugID)
            if hp and hp < maxHp then
                local dx, dz = tx - rx, tz - rz
                local distSq = dx*dx + dz*dz
                if distSq < minDistSq then
                    minDistSq = distSq
                    closestThug = thugID
                end
            end
        end
    end
    return closestThug
end

-- Find closest healthy thug to follow/guard
local function FindClosestHealthyThug(rx, rz)
    local closestThug = nil
    local minDistSq = math.huge

    for thugID, state in pairs(thugs) do
        if state == "march" then
            local tx, ty, tz = spGetUnitPosition(thugID)
            if tx then
                local dx, dz = tx - rx, tz - rz
                local distSq = dx*dx + dz*dz
                if distSq < minDistSq then
                    minDistSq = distSq
                    closestThug = thugID
                end
            end
        end
    end
    return closestThug
end

-- Configure factory queue cleanly (4 Thugs -> 1 Rezbot on repeat)
local function ConfigureLabQueue(factoryID)
    if not factoryID or not Spring.ValidUnitID(factoryID) then return end
    if spGetUnitIsBeingBuilt(factoryID) then return end -- MUST be completed before configuring queue

    -- In Spring RTS, CMD.STOP does NOT clear the factory build queue!
    -- You must cancel queued units by issuing build commands with the {"right"} option (right-click cancel).
    local q = spGetFullBuildQueue(factoryID)
    if q and #q > 0 then
        for _, buildOrder in ipairs(q) do
            if type(buildOrder) == "table" then
                for uDID, count in pairs(buildOrder) do
                    local n = tonumber(count) or 1
                    local defIdNum = tonumber(uDID)
                    if defIdNum then
                        for c = 1, n do
                            spGiveOrderToUnit(factoryID, -defIdNum, {}, { "right" })
                        end
                    end
                end
            end
        end
    end
    -- Also turn repeat off to reset repeat state
    spGiveOrderToUnit(factoryID, CMD.REPEAT, { 0 }, {})

    -- Now queue strictly 4 Thugs followed by 1 Rezbot
    for i = 1, 4 do
        spGiveOrderToUnit(factoryID, -corThugDefID, {}, {})
    end
    spGiveOrderToUnit(factoryID, -corRezDefID, {}, {})

    -- Set repeat so it loops strictly: 4 Thugs -> 1 Rezbot -> 4 Thugs -> 1 Rezbot...
    spGiveOrderToUnit(factoryID, CMD.REPEAT, { 1 }, {})

    labConfigured = true
    print("Thugwalk Practice Bot: Factory queue cleanly purged and set to 4 Thugs -> 1 Rezbot with repeat.")
end

-- Main GameFrame loop
function gadget:GameFrame(frame)
    -- Initialize teams on frame 1
    if frame == 1 then
        SetupTeams()
        if botTeamID then
            local teamUnits = spGetTeamUnits(botTeamID)
            for _, uID in ipairs(teamUnits) do
                spGiveOrderToUnit(uID, CMD.STOP, {}, {})
            end
        end
    end

    if frame % 10 ~= 0 then return end
    if not botTeamID then return end

    -- 1. Manage Commander & Build Order
    if not commanderID then
        local teamUnits = spGetTeamUnits(botTeamID)
        for _, uID in ipairs(teamUnits) do
            local uDefID = spGetUnitDefID(uID)
            if uDefID == corComDefID then
                commanderID = uID
                break
            end
        end
    end

    if commanderID and Spring.ValidUnitID(commanderID) then
        local hp = spGetUnitHealth(commanderID)
        if hp and hp > 0 then
            local cmdQueue = spGetUnitCommands(commanderID, 1)
            local isIdle = (not cmdQueue) or (#cmdQueue == 0)
            local cx, cy, cz = spGetUnitPosition(commanderID)

            if commanderState == "mexes" then
                local finishedMexCount, finishedMexes, unfinishedMexes = GetBuildingStatus(botTeamID, corMexDefID)

                if #unfinishedMexes > 0 then
                    -- If a mex blueprint was placed but isn't finished, ensure commander finishes it
                    if isIdle then
                        spGiveOrderToUnit(commanderID, CMD.REPAIR, { unfinishedMexes[1] }, {})
                    end
                elseif finishedMexCount < 3 then
                    if isIdle then
                        local spots = GetClosestMetalSpots(cx, cz, 3)
                        for _, spot in ipairs(spots) do
                            local nearby = spGetUnitsInSphere(spot.x, spot.y, spot.z, 48)
                            local hasMex = false
                            for _, uID in ipairs(nearby) do
                                if spGetUnitDefID(uID) == corMexDefID then
                                    hasMex = true
                                    break
                                end
                            end
                            if not hasMex then
                                spGiveOrderToUnit(commanderID, -corMexDefID, { spot.x, spot.y, spot.z, 0 }, {})
                                break -- Build one at a time so commander builds it to 100% completion
                            end
                        end
                    end
                else
                    -- All 3 mexes are 100% finished!
                    print("Thugwalk Practice Bot: 3 Mexes 100% complete! Proceeding to Solar.")
                    commanderState = "solar"
                end

            elseif commanderState == "solar" then
                local finishedSolarCount, finishedSolars, unfinishedSolars = GetBuildingStatus(botTeamID, corSolarDefID)

                if #unfinishedSolars > 0 then
                    -- Solar blueprint is on the ground! Keep building it until 100%
                    if isIdle then
                        spGiveOrderToUnit(commanderID, CMD.REPAIR, { unfinishedSolars[1] }, {})
                    end
                elseif finishedSolarCount < 1 then
                    if isIdle then
                        local sx, sy, sz = FindBuildSite(corSolarDefID, cx, cz, 400, 80)
                        if sx then
                            spGiveOrderToUnit(commanderID, -corSolarDefID, { sx, sy, sz, 0 }, {})
                            print("Thugwalk Practice Bot: Placing Solar at " .. sx .. ", " .. sz)
                        end
                    end
                else
                    -- Solar is 100% finished!
                    print("Thugwalk Practice Bot: Solar 100% complete! Proceeding to Winds.")
                    commanderState = "winds"
                end

            elseif commanderState == "winds" then
                local finishedWindCount, finishedWinds, unfinishedWinds = GetBuildingStatus(botTeamID, corWindDefID)

                if #unfinishedWinds > 0 then
                    -- Wind blueprint is on the ground! Keep building it until 100%
                    if isIdle then
                        spGiveOrderToUnit(commanderID, CMD.REPAIR, { unfinishedWinds[1] }, {})
                    end
                elseif finishedWindCount < 5 then
                    if isIdle then
                        local _, finishedSolars = GetBuildingStatus(botTeamID, corSolarDefID)
                        local refX, refZ = cx, cz
                        if finishedSolars[1] then
                            refX, _, refZ = spGetUnitPosition(finishedSolars[1])
                        end
                        local wx, wy, wz = FindBuildSite(corWindDefID, refX, refZ, 350, 48)
                        if wx then
                            spGiveOrderToUnit(commanderID, -corWindDefID, { wx, wy, wz, 0 }, {})
                            print("Thugwalk Practice Bot: Placing Wind (" .. (finishedWindCount + 1) .. "/5) at " .. wx .. ", " .. wz)
                        end
                    end
                else
                    -- All 5 winds are 100% finished!
                    print("Thugwalk Practice Bot: 5 Winds 100% complete! Proceeding to Bot Lab.")
                    commanderState = "lab"
                end

            elseif commanderState == "lab" then
                local finishedLabCount, finishedLabs, unfinishedLabs = GetBuildingStatus(botTeamID, corLabDefID)

                if #unfinishedLabs > 0 then
                    -- Lab blueprint placed! Finish building it
                    labID = unfinishedLabs[1]
                    if isIdle then
                        spGiveOrderToUnit(commanderID, CMD.REPAIR, { labID }, {})
                    end
                elseif finishedLabCount < 1 then
                    if isIdle then
                        local _, finishedSolars = GetBuildingStatus(botTeamID, corSolarDefID)
                        local refX, refZ = cx, cz
                        if finishedSolars[1] then
                            refX, _, refZ = spGetUnitPosition(finishedSolars[1])
                        end
                        local lx, ly, lz = FindBuildSite(corLabDefID, refX, refZ, 500, 96)
                        if lx then
                            spGiveOrderToUnit(commanderID, -corLabDefID, { lx, ly, lz, 0 }, {})
                            print("Thugwalk Practice Bot: Placing Bot Lab at " .. lx .. ", " .. lz)
                        end
                    end
                else
                    -- Lab is 100% finished!
                    labID = finishedLabs[1]
                    if not labConfigured then
                        ConfigureLabQueue(labID)
                    end
                    spGiveOrderToUnit(commanderID, CMD.STOP, {}, {})
                    spGiveOrderToUnit(commanderID, CMD.GUARD, { labID }, {})
                    commanderState = "assisting_lab"
                    print("Thugwalk Practice Bot: Bot Lab 100% complete! Commander assisting.")
                end

            elseif commanderState == "assisting_lab" then
                if labID and Spring.ValidUnitID(labID) then
                    if isIdle then
                        spGiveOrderToUnit(commanderID, CMD.GUARD, { labID }, {})
                    end
                else
                    labID = nil
                    labConfigured = false
                    commanderState = "lab"
                end
            end
        end
    end

    -- 2. Configure Bot Lab Production
    if labID and Spring.ValidUnitID(labID) and not labConfigured then
        ConfigureLabQueue(labID)
    end

    -- 3. Manage Thugs
    for thugID, state in pairs(thugs) do
        if not Spring.ValidUnitID(thugID) then
            thugs[thugID] = nil
            thugRezTargets[thugID] = nil
        else
            local hp, maxHp = spGetUnitHealth(thugID)
            if hp and hp > 0 then
                local hpPercent = hp / maxHp
                local tx, ty, tz = spGetUnitPosition(thugID)

                -- Prioritize all visible enemy rezbots using Set Target (queued with shift)
                local visibleRezbots = GetVisibleEnemyRezbots(thugID, 850)
                if #visibleRezbots > 0 then
                    if not ListsEqual(thugRezTargets[thugID], visibleRezbots) then
                        -- Set first rezbot without shift to reset/replace any old targets
                        spGiveOrderToUnit(thugID, CMD_SET_TARGET, { visibleRezbots[1] }, {})
                        -- Queue all other visible rezbots with shift so all of them are prioritized targets
                        for i = 2, #visibleRezbots do
                            spGiveOrderToUnit(thugID, CMD_SET_TARGET, { visibleRezbots[i] }, { "shift" })
                        end
                        thugRezTargets[thugID] = visibleRezbots
                    end
                else
                    if thugRezTargets[thugID] and #thugRezTargets[thugID] > 0 then
                        spGiveOrderToUnit(thugID, CMD_CANCEL_TARGET, {}, {})
                        thugRezTargets[thugID] = nil
                    end
                end

                if state == "march" then
                    -- 1. Check if under retreat health threshold
                    if hpPercent < thugRetreatHealthPercent then
                        thugs[thugID] = "retreat"
                        local enemyUnit, ex, ez, dist = GetNearestEnemyThreat(thugID, 800)
                        if enemyUnit and ex and ez then
                            local enemyDefID = spGetUnitDefID(enemyUnit)
                            local enemyDef = enemyDefID and UnitDefs[enemyDefID]
                            local enemyRange = (enemyDef and enemyDef.maxWeaponRange and enemyDef.maxWeaponRange > 0) and enemyDef.maxWeaponRange or 250
                            local safeDist = enemyRange + 30
                            if dist < safeDist then
                                local rx, ry, rz = GetStepPosition(tx, tz, ex, ez, safeDist)
                                spGiveOrderToUnit(thugID, CMD.MOVE, { rx, ry, rz }, {})
                            else
                                spGiveOrderToUnit(thugID, CMD.MOVE, { tx, ty, tz }, {})
                            end
                            print("Thug " .. thugID .. " is low HP (" .. math.floor(hpPercent*100) .. "%), moving just outside enemy range to heal.")
                        else
                            spGiveOrderToUnit(thugID, CMD.MOVE, { tx, ty, tz }, {})
                        end
                    else
                        -- 2. Healthy Thug: Evaluate force strength and enemy distance
                        local friendlyStr, enemyStr = GetForceComparison(tx, ty, tz, 550, botAllyTeamID)
                        local isOutnumbered = (enemyStr > 0) and (friendlyStr < enemyStr * 1.1)

                        local enemyUnit, ex, ez, dist = GetNearestEnemyThreat(thugID, 750)

                        if isOutnumbered then
                            -- Enemy force is stronger: do not engage / hold back & maintain safe distance
                            if enemyUnit and ex and ez then
                                local enemyDefID = spGetUnitDefID(enemyUnit)
                                local enemyDef = enemyDefID and UnitDefs[enemyDefID]
                                local enemyRange = (enemyDef and enemyDef.maxWeaponRange and enemyDef.maxWeaponRange > 0) and enemyDef.maxWeaponRange or 250
                                local safeDist = math.max(corThugRange, enemyRange + 40)
                                if dist < safeDist then
                                    local kx, ky, kz = GetStepPosition(tx, tz, ex, ez, safeDist)
                                    spGiveOrderToUnit(thugID, CMD.MOVE, { kx, ky, kz }, {})
                                else
                                    local cmdQueue = spGetUnitCommands(thugID, 1)
                                    if not cmdQueue or #cmdQueue == 0 then
                                        spGiveOrderToUnit(thugID, CMD.MOVE, { tx, ty, tz }, {})
                                    end
                                end
                            else
                                local cmdQueue = spGetUnitCommands(thugID, 1)
                                if not cmdQueue or #cmdQueue == 0 then
                                    spGiveOrderToUnit(thugID, CMD.MOVE, { tx, ty, tz }, {})
                                end
                            end
                        else
                            -- Force is sufficient (equal or stronger)
                            -- Kiting: maintain weapon range if enemy approaches
                            local desiredKiteDist = corThugRange - 25 -- ~295 elmos (Thug weapon range is ~320)
                            if enemyUnit and ex and ez and dist < desiredKiteDist then
                                local kx, ky, kz = GetStepPosition(tx, tz, ex, ez, desiredKiteDist)
                                spGiveOrderToUnit(thugID, CMD.MOVE, { kx, ky, kz }, {})
                            else
                                -- March toward enemy base
                                local cmdQueue = spGetUnitCommands(thugID, 1)
                                local isMarching = false
                                if cmdQueue and #cmdQueue > 0 then
                                    for _, cmd in ipairs(cmdQueue) do
                                        if cmd.id == CMD.FIGHT and cmd.params and cmd.params[1] == enemyBaseX and cmd.params[3] == enemyBaseZ then
                                            isMarching = true
                                            break
                                        end
                                    end
                                end
                                if not isMarching then
                                    spGiveOrderToUnit(thugID, CMD.FIGHT, { enemyBaseX, enemyBaseY, enemyBaseZ }, {})
                                end
                            end
                        end
                    end
                elseif state == "retreat" then
                    -- Go back to march if healed above 85% HP
                    if hpPercent >= thugMarchHealthPercent then
                        thugs[thugID] = "march"
                        spGiveOrderToUnit(thugID, CMD.FIGHT, { enemyBaseX, enemyBaseY, enemyBaseZ }, {})
                        print("Thug " .. thugID .. " is healed to " .. math.floor(hpPercent*100) .. "%! Resuming march.")
                    else
                        -- Stay just outside the nearest enemy threat range while healing
                        local enemyUnit, ex, ez, dist = GetNearestEnemyThreat(thugID, 700)
                        if enemyUnit and ex and ez then
                            local enemyDefID = spGetUnitDefID(enemyUnit)
                            local enemyDef = enemyDefID and UnitDefs[enemyDefID]
                            local enemyRange = (enemyDef and enemyDef.maxWeaponRange and enemyDef.maxWeaponRange > 0) and enemyDef.maxWeaponRange or 250
                            local safeDist = enemyRange + 30
                            if dist < safeDist then
                                local rx, ry, rz = GetStepPosition(tx, tz, ex, ez, safeDist)
                                spGiveOrderToUnit(thugID, CMD.MOVE, { rx, ry, rz }, {})
                            else
                                -- Already outside enemy range, hold position so Rezbot can finish healing
                                local cmdQueue = spGetUnitCommands(thugID, 1)
                                if not cmdQueue or #cmdQueue == 0 then
                                    spGiveOrderToUnit(thugID, CMD.MOVE, { tx, ty, tz }, {})
                                end
                            end
                        else
                            -- If no threat close, hold position so rezbot can finish healing
                            local cmdQueue = spGetUnitCommands(thugID, 1)
                            if not cmdQueue or #cmdQueue == 0 then
                                spGiveOrderToUnit(thugID, CMD.MOVE, { tx, ty, tz }, {})
                            end
                        end
                    end
                end
            end
        end
    end

    -- 4. Manage Rezbots
    for rezID, state in pairs(rezbots) do
        if not Spring.ValidUnitID(rezID) then
            rezbots[rezID] = nil
        else
            local rx, ry, rz = spGetUnitPosition(rezID)
            if rx then
                local inDanger, ex, ez = IsUnitInDanger(rezID)

                if state == "heal" then
                    if inDanger then
                        rezbots[rezID] = "retreat"
                        local stepX, stepY, stepZ = GetRunPosition(ex, ez, rezRunDistance + corThugRange)
                        spGiveOrderToUnit(rezID, CMD.MOVE, { stepX, stepY, stepZ }, {})
                        print("Rezbot " .. rezID .. " is in danger! Stepping back slightly.")
                    else
                        -- Find closest damaged thug to heal
                        local targetThug = FindClosestDamagedThug(rx, rz, botAllyTeamID)
                        if targetThug then
                            local cmdQueue = spGetUnitCommands(rezID, 1)
                            local isHealing = false
                            if cmdQueue and #cmdQueue > 0 then
                                for _, cmd in ipairs(cmdQueue) do
                                    if cmd.id == CMD.REPAIR and cmd.params and cmd.params[1] == targetThug then
                                        isHealing = true
                                        break
                                    end
                                end
                            end
                            if not isHealing then
                                spGiveOrderToUnit(rezID, CMD.REPAIR, { targetThug }, {})
                            end
                        else
                            -- No damaged thugs, follow/guard closest healthy marching thug
                            local followThug = FindClosestHealthyThug(rx, rz)
                            if followThug then
                                local cmdQueue = spGetUnitCommands(rezID, 1)
                                local isGuarding = false
                                if cmdQueue and #cmdQueue > 0 then
                                    for _, cmd in ipairs(cmdQueue) do
                                        if cmd.id == CMD.GUARD and cmd.params and cmd.params[1] == followThug then
                                            isGuarding = true
                                            break
                                        end
                                    end
                                end
                                if not isGuarding then
                                    spGiveOrderToUnit(rezID, CMD.GUARD, { followThug }, {})
                                end
                            else
                                -- No thugs at all, move to base or wait
                                local cmdQueue = spGetUnitCommands(rezID, 1)
                                if not cmdQueue or #cmdQueue == 0 then
                                    spGiveOrderToUnit(rezID, CMD.MOVE, { baseSpawnX, baseSpawnY, baseSpawnZ }, {})
                                end
                            end
                        end
                    end
                elseif state == "retreat" then
                    if not inDanger then
                        rezbots[rezID] = "heal"
                        print("Rezbot " .. rezID .. " is safe again. Returning to heal thugs.")
                    else
                        -- Keep stepping back away from threat if enemy pushes
                        local stepX, stepY, stepZ = GetRunPosition(ex, ez, rezRunDistance + corThugRange)
                        spGiveOrderToUnit(rezID, CMD.MOVE, { stepX, stepY, stepZ }, {})
                    end
                end
            end
        end
    end
end

-- Track unit creation
function gadget:UnitCreated(unitID, unitDefID, unitTeam)
    if IsBotTeam(unitTeam) then
        -- Stop any default orders immediately
        spGiveOrderToUnit(unitID, CMD.STOP, {}, {})

        if unitDefID == corThugDefID then
            thugs[unitID] = "march"
            spGiveOrderToUnit(unitID, CMD.FIGHT, { enemyBaseX, enemyBaseY, enemyBaseZ }, {})
            print("Thug " .. unitID .. " spawned! Marching to enemy base.")
        elseif unitDefID == corRezDefID then
            rezbots[unitID] = "heal"
            print("Rezbot " .. unitID .. " spawned! Following thugs to heal.")
        end
    end
end

function gadget:UnitFinished(unitID, unitDefID, unitTeam)
    if IsBotTeam(unitTeam) and unitDefID == corLabDefID then
        labID = unitID
        ConfigureLabQueue(unitID)
    end
end

function gadget:UnitDestroyed(unitID, unitDefID, unitTeam)
    if IsBotTeam(unitTeam) then
        thugs[unitID] = nil
        thugRezTargets[unitID] = nil
        rezbots[unitID] = nil
        if unitID == commanderID then
            commanderID = nil
            commanderState = "mexes"
        elseif unitID == labID then
            labID = nil
            labConfigured = false
            if commanderState == "assisting_lab" then
                commanderState = "lab"
            end
        end
    else
        -- Clean up tracking if an enemy rezbot that was targeted got destroyed
        for tID, targets in pairs(thugRezTargets) do
            for _, rID in ipairs(targets) do
                if rID == unitID then
                    thugRezTargets[tID] = nil
                    break
                end
            end
        end
    end
end

function gadget:Initialize()
    print("Thugwalk Practice Bot gadget initialized!")
    SetupTeams()
    -- Register for all command types so AllowCommand intercepts every order from the original AI
    gadgetHandler:RegisterAllowCommand(CMD.ANY)
    gadgetHandler:RegisterAllowCommand(CMD.BUILD)
    gadgetHandler:RegisterAllowCommand(CMD.INSERT)
    gadgetHandler:RegisterAllowCommand(CMD.REMOVE)
end