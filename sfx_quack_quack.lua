
function widget:GetInfo()
	return {
		name = "Quack Quack",
		desc = "Adds quack noises to ducks. Bullying beach sea has never been more fun",
		author = "XXMACGAMERXX",
		date = "December 2026",
		license = "GNU GPL, v2 or later",
		layer = 19000,
		enabled = true
	}
end

local widget = widget ---@type Widget
local spPlaySoundFile = Spring.PlaySoundFile
local spGetUnitPosition = Spring.GetUnitPosition
local spGetCameraPosition = Spring.GetCameraPosition
local spGetAllUnits = Spring.GetAllUnits
local spGetUnitDefID = Spring.GetUnitDefID
local spGetUnitWeaponState = Spring.GetUnitWeaponState

local halflifeNoiseDistance = 1500
local baseNoise = 100
local combatNoise = 200

-- X * 100% chance for a duck to make noise every 5 game frames (30 game frames a second)
local makeNoiseChance = 0.02
local makeNoiseCombatChance = 0.2

local duckCalls = {
    "duckcall1",
    "duckcall2",
    "duckcall3",
    "duckcry1",
    "duckcry2"
}

local function makeQuack(unitID, noiseLevel)
    local ux, uy, uz = spGetUnitPosition(unitID)
    local cx, cy, cz = spGetCameraPosition()
    local dx, dy, dz = ux - cx, uy - cy, uz - cz
    local distance = math.sqrt(dx*dx + dy*dy + dz*dz)
    local volume = noiseLevel * (1/2)^(distance / halflifeNoiseDistance) * (0.75 +  math.random() / 2)

    local soundfile = duckCalls[math.random(1, #duckCalls)]
    spPlaySoundFile(soundfile, volume, ux, uy, uz, "sfx")
end


function widget:UnitCommand(unitID, unitDefID, unitTeam, cmdID, cmdParams, cmdOpts)
    if unitDefID == UnitDefNames.coramph.id then
        makeQuack(unitID, baseNoise)
    end
end

function widget:GameFrame(frame)
    if frame % 5 ~= 0 then return end

    for _, unitID in ipairs(spGetAllUnits()) do 
        if spGetUnitDefID(unitID) == UnitDefNames.coramph.id then
            local isReloading = false
            for weaponNum = 1, 2 do -- both laser and torp
                local reloadFrame = spGetUnitWeaponState(unitID, weaponNum, "reloadFrame")

                if reloadFrame and reloadFrame > frame then
                    isReloading = true
                    break
                end
            end

            local roll = math.random()
            if roll < makeNoiseChance then
                makeQuack(unitID, baseNoise)
            elseif (isReloading and roll < makeNoiseCombatChance) then
                makeQuack(unitID, combatNoise)
            end
            
        end
    end
end