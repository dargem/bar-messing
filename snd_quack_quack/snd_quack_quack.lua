local widget = widget ---@type Widget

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

local spPlaySoundFile = Spring.PlaySoundFile
local spGetUnitPosition = Spring.GetUnitPosition
local spGetCameraPosition = Spring.GetCameraPosition
local spGetAllUnits = Spring.GetAllUnits
local spGetUnitDefID = Spring.GetUnitDefID
local spGetUnitWeaponState = Spring.GetUnitWeaponState
local duckDefID = UnitDefNames.coramph and UnitDefNames.coramph.id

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

local ducks = {} -- all duck unitID's

local function addIfDuck(unitID)
	if spGetUnitDefID(unitID) == duckDefID then
		ducks[unitID] = true
	end
end

local function rebuild()
	ducks = {}
	for _, unitID in ipairs(spGetAllUnits()) do
		addIfDuck(unitID)
	end
end

function widget:Initialize()    rebuild() end
function widget:PlayerChanged() rebuild() end -- e.g. resign -> spectator

function widget:UnitCreated(unitID)    addIfDuck(unitID) end
function widget:UnitGiven(unitID)      addIfDuck(unitID) end
function widget:UnitEnteredLos(unitID) addIfDuck(unitID) end

function widget:UnitDestroyed(unitID) ducks[unitID] = nil end
function widget:UnitLeftLos(unitID)   ducks[unitID] = nil end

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
	if unitDefID == duckDefID then
		makeQuack(unitID, baseNoise)
	end
end

function widget:GameFrame(frame)
	if frame % 5 ~= 0 then return end

	for unitID in pairs(ducks) do
		local isReloading = false
		for weaponNum = 1, 2 do -- both laser and torp

			-- this only works for friendly ducks, can't see the reload frame of enemy unit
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
