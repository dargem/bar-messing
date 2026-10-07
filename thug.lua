function gadget:GetInfo()
    return {
        name    = "Thugwalk Practice Bot",
        desc    = "A simple practice bot that builds Thugs and Rezbots and marches them.",
        author  = "TheFortex & Copilot",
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
local dodge_distance = 5
local maxSteps = 100

--[Caching]:
local spGetUnitDefID = Spring.GetUnitDefID
local spGetUnitPosition = Spring.GetUnitPosition
local spGetUnitVelocity = Spring.GetUnitVelocity
local spGetUnitCommands = Spring.GetUnitCommands
local spGetUnitsInSphere = Spring.GetUnitsInSphere
local spGetUnitAllyTeam = Spring.GetUnitAllyTeam
local spGiveOrderToUnit = Spring.GiveOrderToUnit
local spGetUnitHealth = Spring.GetUnitHealth
local spGetTeamUnits = Spring.GetTeamUnits
local spGetTeamStartPosition = Spring.GetTeamStartPosition
local spGetTeamInfo = Spring.GetTeamInfo
local spGetPlayerInfo = Spring.GetPlayerInfo
local spGetTeamList = Spring.GetTeamList
local spGetUnitTeam = Spring.GetUnitTeam

local corRezDefID = UnitDefNames["cornecro"] and UnitDefNames["cornecro"].id
local corThugDefID = UnitDefNames["corthud"] and UnitDefNames["corthud"].id
local corComDefID = UnitDefNames["corcom"] and UnitDefNames["corcom"].id

local corMexDefID = UnitDefNames["cormex"] and UnitDefNames["cormex"].id
local corSolarDefID = UnitDefNames["corsolar"] and UnitDefNames["corsolar"].id
local corWindDefID = UnitDefNames["corwin"] and UnitDefNames["corwin"].id
local corLabDefID = UnitDefNames["corlab"] and UnitDefNames["corlab"].id

local print = Spring.Echo

--[State Variables]:
local botTeamID = nil
local botAllyTeamID = nil
local enemyAllyTeamID = nil
local enemyBaseX, enemyBaseY, enemyBaseZ = nil, nil, nil
local baseSpawnX, baseSpawnY, baseSpawnZ = nil, nil, nil

-- Build order state tracking
local commanderID = nil
local commanderState = "init" -- "init", "building_mexes", "building_solar", "building_wind", "building_lab", "assisting_lab"
local builtMexes = 0
local builtWind = 0
local labID = nil
local labConfigured = false

-- Track units
local thugs = {} -- [unitID] = state ("march", "retreat")
local rezbots = {} -- [unitID] = state ("heal", "retreat")
local thugsInBatch = 0 -- Counts 0..4 towards next Rezbot

-- Find the bot team and enemy team
local function SetupTeams()
    local teams = spGetTeamList()
    local humanAllyTeam = nil
    
    -- Find human player's ally team
    for _, teamID in ipairs(teams) do
        local _, leaderID, isDead, isAI = spGetTeamInfo(teamID)
        if not isAI and not isDead and leaderID >= 0 then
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

    -- Find bot team (an AI team or team 1/2 that is enemy to human)
    for _, teamID in ipairs(teams) do
        local _, _, isDead, isAI, _, allyTeamID = spGetTeamInfo(teamID)
        if allyTeamID ~= humanAllyTeam and not isDead then
            botTeamID = teamID
            botAllyTeamID = allyTeamID
            enemyAllyTeamID = humanAllyTeam
            break
        end
    end

    -- Fallback if no enemy team found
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
    if teamID == botTeamID then
        -- Block everything that doesn't come from a Synced Lua gadget (like us)
        -- fromSynced is true if it comes from a gadget's Spring.GiveOrderToUnit
        if not fromSynced then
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

-- Helper to find a build site for a unit, avoiding previously reserved spots
local function FindBuildSite(unitDefID, cx, cz, searchRadius, reservedSpots)
    searchRadius = searchRadius or 600
    local uDef = UnitDefs[unitDefID]
    local fpX = uDef and uDef.footprintX or 4
    local fpZ = uDef and uDef.footprintZ or 4
    local myRadius = math.max(fpX, fpZ) * 8

    -- Grid search in expanding square rings around cx, cz
    local step = 16
    for ring = 32, searchRadius, step do
        for dx = -ring, ring, step do
            for dz = -ring, ring, step do
                if math.abs(dx) == ring or math.abs(dz) == ring then
                    local bx = math.floor((cx + dx + 8) / 16) * 16
                    local bz = math.floor((cz + dz + 8) / 16) * 16
                    local by = Spring.GetGroundHeight(bx, bz)

                    if by >= 0 then
                        local tooClose = false
                        if reservedSpots then
                            for _, spot in ipairs(reservedSpots) do
                                local sdx = bx - spot.x
                                local sdz = bz - spot.z
                                local dist = math.sqrt(sdx*sdx + sdz*sdz)
                                -- Ensure clearance between spot radius and my radius + small gap
                                local requiredDist = (spot.radius or 32) + myRadius + 8
                                if dist < requiredDist then
                                    tooClose = true
                                    break
                                end
                            end
                        end

                        if not tooClose then
                            local valid = Spring.TestBuildOrder(unitDefID, bx, by, bz, 0)
                            if valid and valid > 0 then
                                return bx, by, bz
                            end
                        end
                    end
                end
            end
        end
    end
    -- Fallback position
    return cx + 120, Spring.GetGroundHeight(cx + 120, cz + 120), cz + 120
end

-- Execute Commander Build Order
local function ExecuteCommanderBuildOrder(cmdID)
    if not cmdID then return end
    
    -- Clear any existing orders first
    spGiveOrderToUnit(cmdID, CMD.STOP, {}, {})

    local cx, cy, cz = spGetUnitPosition(cmdID)
    if not cx then return end

    print("Thugwalk Practice Bot: Commander queuing initial build order (3 mex -> 1 solar -> 5 wind -> bot lab)...")

    local reservedSpots = {}

    -- Reserve Commander's initial position so base buildings are not placed directly under Commander
    table.insert(reservedSpots, { x = cx, z = cz, radius = 64 })

    -- 1. Create 3 mexes
    local mexSpots = GetClosestMetalSpots(cx, cz, 3)
    for i, spot in ipairs(mexSpots) do
        table.insert(reservedSpots, { x = spot.x, z = spot.z, radius = 32 })
        spGiveOrderToUnit(cmdID, -corMexDefID, { spot.x, spot.y, spot.z, 0 }, { "shift" })
    end

    -- Base anchor ~100 elmos from commander start towards map center
    local mapCenterX = Game.mapSizeX / 2
    local mapCenterZ = Game.mapSizeZ / 2
    local dirX = mapCenterX - cx
    local dirZ = mapCenterZ - cz
    local dirLen = math.sqrt(dirX*dirX + dirZ*dirZ)
    if dirLen > 0 then
        dirX, dirZ = dirX / dirLen, dirZ / dirLen
    else
        dirX, dirZ = 0, 1
    end

    local anchorX = cx + dirX * 100
    local anchorZ = cz + dirZ * 100

    -- 2. 1 Solar (4x4 footprint, radius = 40)
    local sx, sy, sz = FindBuildSite(corSolarDefID, anchorX, anchorZ, 400, reservedSpots)
    table.insert(reservedSpots, { x = sx, z = sz, radius = 40 })
    spGiveOrderToUnit(cmdID, -corSolarDefID, { sx, sy, sz, 0 }, { "shift" })

    -- 3. 5 Wind generators (3x3 footprint, radius = 24) in a compact grid around Solar
    for i = 1, 5 do
        local wx, wy, wz = FindBuildSite(corWindDefID, sx, sz, 400, reservedSpots)
        table.insert(reservedSpots, { x = wx, z = wz, radius = 24 })
        spGiveOrderToUnit(cmdID, -corWindDefID, { wx, wy, wz, 0 }, { "shift" })
    end

    -- 4. Bot Lab (6x6 footprint, radius = 48) right next to the Solar/Wind cluster
    local lx, ly, lz = FindBuildSite(corLabDefID, sx, sz, 500, reservedSpots)
    table.insert(reservedSpots, { x = lx, z = lz, radius = 48 })
    spGiveOrderToUnit(cmdID, -corLabDefID, { lx, ly, lz, 0 }, { "shift" })

    commanderState = "building_queue"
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

-- Check if a unit is in danger (enemy units within weapon range + buffer)
local function IsUnitInDanger(unitID)
    local x, y, z = spGetUnitPosition(unitID)
    if not x then return false, nil, nil end
    local myAllyTeam = spGetUnitAllyTeam(unitID)
    
    local nearbyUnits = spGetUnitsInSphere(x, y, z, 650)
    for i = 1, #nearbyUnits do
        local enemyID = nearbyUnits[i]
        if spGetUnitAllyTeam(enemyID) ~= myAllyTeam then
            local enemyDefID = spGetUnitDefID(enemyID)
            local enemyDef = UnitDefs[enemyDefID]
            if enemyDef and enemyDef.maxWeaponRange and enemyDef.maxWeaponRange > 0 then
                local ex, ey, ez = spGetUnitPosition(enemyID)
                local dx, dz = x - ex, z - ez
                local distSq = dx*dx + dz*dz
                if distSq < (enemyDef.maxWeaponRange + 80)^2 then
                    return true, ex, ez
                end
            end
        end
    end
    return false, nil, nil
end

-- Calculate a step-back position away from the threat
local function GetStepBackPosition(ux, uz, threatX, threatZ, stepDistance)
    stepDistance = stepDistance or 250
    local dx, dz
    if threatX and threatZ then
        dx = ux - threatX
        dz = uz - threatZ
    else
        -- Fallback: step towards base
        dx = baseSpawnX - ux
        dz = baseSpawnZ - uz
    end

    local len = math.sqrt(dx*dx + dz*dz)
    if len > 0 then
        dx, dz = dx / len, dz / len
    else
        dx, dz = 0, 1
    end

    local targetX = math.max(64, math.min(Game.mapSizeX - 64, ux + dx * stepDistance))
    local targetZ = math.max(64, math.min(Game.mapSizeZ - 64, uz + dz * stepDistance))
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
    
    -- Clear whatever is currently queued
    spGiveOrderToUnit(factoryID, CMD.STOP, {}, {})
    
    -- Queue 4 Thugs followed by 1 Rezbot
    spGiveOrderToUnit(factoryID, -corThugDefID, {}, {})
    spGiveOrderToUnit(factoryID, -corThugDefID, {}, { "shift" })
    spGiveOrderToUnit(factoryID, -corThugDefID, {}, { "shift" })
    spGiveOrderToUnit(factoryID, -corThugDefID, {}, { "shift" })
    spGiveOrderToUnit(factoryID, -corRezDefID, {}, { "shift" })
    
    -- Set repeat so it loops strictly: 4 Thugs -> 1 Rezbot -> 4 Thugs -> 1 Rezbot...
    spGiveOrderToUnit(factoryID, CMD.REPEAT, { 1 }, {})
    
    labConfigured = true
    print("Thugwalk Practice Bot: Factory queue cleanly set to 4 Thugs -> 1 Rezbot with repeat.")
end

-- Main GameFrame loop
function gadget:GameFrame(frame)
    -- Initialize teams on frame 1
    if frame == 1 then
        SetupTeams()
    end

    if frame % 30 ~= 0 then return end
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
            if commanderState == "init" then
                ExecuteCommanderBuildOrder(commanderID)
            elseif commanderState == "building_queue" then
                -- Check if lab is built
                if not labID then
                    local teamUnits = spGetTeamUnits(botTeamID)
                    for _, uID in ipairs(teamUnits) do
                        local uDefID = spGetUnitDefID(uID)
                        if uDefID == corLabDefID then
                            labID = uID
                            break
                        end
                    end
                end

                -- If lab is built, commander assists it
                if labID then
                    spGiveOrderToUnit(commanderID, CMD.STOP, {}, {})
                    spGiveOrderToUnit(commanderID, CMD.GUARD, { labID }, {})
                    commanderState = "assisting_lab"
                    print("Thugwalk Practice Bot: Lab built! Commander is now assisting.")
                else
                    -- If commander is idle and lab is not built, restart build order
                    local cmdQueue = spGetUnitCommands(commanderID, 1)
                    if not cmdQueue or #cmdQueue == 0 then
                        print("Thugwalk Practice Bot: Commander became idle before lab was built. Restarting build order.")
                        ExecuteCommanderBuildOrder(commanderID)
                    end
                end
            elseif commanderState == "assisting_lab" then
                -- Ensure commander is guarding the lab
                local cmdQueue = spGetUnitCommands(commanderID, 1)
                local isGuarding = false
                if cmdQueue and #cmdQueue > 0 then
                    for _, cmd in ipairs(cmdQueue) do
                        if cmd.id == CMD.GUARD and cmd.params and cmd.params[1] == labID then
                            isGuarding = true
                            break
                        end
                    end
                end
                if not isGuarding and Spring.ValidUnitID(labID) then
                    spGiveOrderToUnit(commanderID, CMD.GUARD, { labID }, {})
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
        else
            local hp, maxHp = spGetUnitHealth(thugID)
            if hp and hp > 0 then
                local hpPercent = hp / maxHp
                local tx, ty, tz = spGetUnitPosition(thugID)

                if state == "march" then
                    -- Pull back slightly if under 50% HP
                    if hpPercent < 0.5 then
                        thugs[thugID] = "retreat"
                        local enemyUnit, ex, ez, dist = GetNearestEnemyThreat(thugID, 800)
                        local rx, ry, rz = GetStepBackPosition(tx, tz, ex, ez, 250)
                        spGiveOrderToUnit(thugID, CMD.MOVE, { rx, ry, rz }, {})
                        print("Thug " .. thugID .. " is under 50% HP (" .. math.floor(hpPercent*100) .. "%)! Pulling back slightly.")
                    else
                        -- Ensure it is marching towards enemy base
                        local cmdQueue = spGetUnitCommands(thugID, 1)
                        local isMarching = false
                        if cmdQueue and #cmdQueue > 0 then
                            for _, cmd in ipairs(cmdQueue) do
                                if cmd.id == CMD.FIGHT then
                                    isMarching = true
                                    break
                                end
                            end
                        end
                        if not isMarching then
                            spGiveOrderToUnit(thugID, CMD.FIGHT, { enemyBaseX, enemyBaseY, enemyBaseZ }, {})
                        end
                    end
                elseif state == "retreat" then
                    -- Go back to march if healed above 85% HP
                    if hpPercent >= 0.85 then
                        thugs[thugID] = "march"
                        spGiveOrderToUnit(thugID, CMD.FIGHT, { enemyBaseX, enemyBaseY, enemyBaseZ }, {})
                        print("Thug " .. thugID .. " is healed to " .. math.floor(hpPercent*100) .. "%! Resuming march.")
                    else
                        -- Periodically adjust step-back position to stay out of range of nearest threat
                        local enemyUnit, ex, ez, dist = GetNearestEnemyThreat(thugID, 650)
                        if enemyUnit and dist < 500 then
                            local rx, ry, rz = GetStepBackPosition(tx, tz, ex, ez, 200)
                            spGiveOrderToUnit(thugID, CMD.MOVE, { rx, ry, rz }, {})
                        else
                            -- If no threat close, hold position so rezbot can finish healing
                            local cmdQueue = spGetUnitCommands(thugID, 1)
                            if not cmdQueue or #cmdQueue == 0 then
                                -- Stand still / hold fire while healing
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
                        local stepX, stepY, stepZ = GetStepBackPosition(rx, rz, ex, ez, 250)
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
                        local stepX, stepY, stepZ = GetStepBackPosition(rx, rz, ex, ez, 200)
                        spGiveOrderToUnit(rezID, CMD.MOVE, { stepX, stepY, stepZ }, {})
                    end
                end
            end
        end
    end
end

-- Track unit creation
function gadget:UnitCreated(unitID, unitDefID, unitTeam)
    if unitTeam == botTeamID then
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
    if unitTeam == botTeamID and unitDefID == corLabDefID then
        labID = unitID
        ConfigureLabQueue(unitID)
    end
end

function gadget:UnitDestroyed(unitID, unitDefID, unitTeam)
    if unitTeam == botTeamID then
        thugs[unitID] = nil
        rezbots[unitID] = nil
        if unitID == commanderID then
            commanderID = nil
            commanderState = "init"
        elseif unitID == labID then
            labID = nil
            labConfigured = false
            if commanderState == "assisting_lab" then
                commanderState = "building_queue"
            end
        end
    end
end

function gadget:Initialize()
    print("Thugwalk Practice Bot gadget initialized!")
    SetupTeams()
    -- CRITICAL: Must register to receive AllowCommand calls from the engine
    gadgetHandler:RegisterAllowCommand(CMD.ANY)
end