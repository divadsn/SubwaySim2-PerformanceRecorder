--
--
-- PerformanceRecorder
-- Module PerfRecorder_World.lua
--
-- Snapshots of what the game was doing, so a slowdown can be reproduced:
--   * world: map, scenario, daytime, time scale, weather, camera (in the same Vector3 form the
--     game's Modding_PrintLocation key prints), player train, train and passenger counts,
--   * session: game version/branch, LuaJIT, clock, viewport, loaded mods,
--   * settings: the game's own settings values (video, gameplay, ...), CPU/GPU score.
--
-- Everything is read only and guarded; a value the current game build does not have shows as "-".
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

local safeCall = PerfRecorder.safeCall

---------------------------------------------------------------------------
-- Trains
---------------------------------------------------------------------------
local function getControlCenter()
	if g_controlCenter ~= nil then
		return g_controlCenter
	end

	return g_scenario ~= nil and g_scenario.controlCenter or nil
end

PerfRecorder.getControlCenter = getControlCenter

-- Number of train compositions, O(1) (used every frame to spot spawns/despawns).
function PerfRecorder.getCompositionCount()
	local cc = getControlCenter()

	if cc == nil or type(cc._trainCompositionsOrdered) ~= "table" then
		return 0
	end

	return #cc._trainCompositionsOrdered
end

function PerfRecorder.getPlayerComposition()
	if g_scenario == nil or g_scenario.getLocalPlayerCab == nil then
		return nil
	end

	local cab = g_scenario:getLocalPlayerCab()

	if cab == nil or cab.railVehicle == nil then
		return nil
	end

	return cab.railVehicle:getTrainComposition()
end

-- Category of a composition for the train update probe: "player", "visible" or "virtual".
function PerfRecorder.getCompositionCategory(composition)
	if composition.isVirtual then
		return "virtual"
	end

	if composition == PerfRecorder.playerComposition then
		return "player"
	end

	return "visible"
end

local function countTrains(world)
	local cc = getControlCenter()

	if cc == nil then
		return
	end

	local list = cc._trainCompositionsOrdered
	local total, virtual, ai, vehicles = 0, 0, 0, 0

	if type(list) == "table" then
		for _, composition in ipairs(list) do
			total = total + 1

			if composition.isVirtual then
				virtual = virtual + 1
			end

			if composition.isAIControlled then
				ai = ai + 1
			end

			if type(composition.composition) == "table" then
				vehicles = vehicles + #composition.composition
			end
		end
	end

	world.trains = total
	world.trainsVirtual = virtual
	world.trainsVisible = total - virtual
	world.trainsAI = ai
	world.vehicles = vehicles
end

local function countPassengers(world)
	local manager = g_passengerStationManager

	if manager == nil then
		return
	end

	local station, vehicle = 0, 0

	for _, inUse in pairs(manager.stationPassengerAgents or {}) do
		if inUse then
			station = station + 1
		end
	end

	for _, inUse in pairs(manager.vehiclePassengerAgents or {}) do
		if inUse then
			vehicle = vehicle + 1
		end
	end

	local stations = 0

	for _ in pairs(manager.passengerStation or {}) do
		stations = stations + 1
	end

	world.passengersStation = station
	world.passengersVehicle = vehicle
	world.passengerPool = (manager.maxStationPoolSize or 0) + (manager.maxVehiclePoolSize or 0)
	world.passengerStations = stations
end

---------------------------------------------------------------------------
-- World snapshot
---------------------------------------------------------------------------
function PerfRecorder.getCameraLocation()
	local location = g_cameraLocation

	if location == nil or type(location.x) ~= "number" then
		return nil
	end

	return location.x, location.y, location.z
end

-- full = also count trains and passengers (iterates the lists, still cheap).
function PerfRecorder:snapshotWorld(full)
	local world = {}

	world.map = safeCall(GameplayStatics.getLevelName)
	world.loading = g_isLoading == true
	world.paused = safeCall(GameplayStatics.getIsPaused) == true
	world.menu = g_scenario == nil
	world.streamingDone = safeCall(GameplayStatics.isStreamingCompleted)

	local scenario = g_scenario

	if scenario ~= nil then
		world.scenario = scenario.scenarioName or safeCall(scenario.className, scenario)

		local environment = scenario.environment

		if environment ~= nil then
			world.daytime = safeCall(environment.getDaytimeString, environment, true)
			world.timescale = safeCall(environment.getTimescale, environment)
			world.weather = safeCall(environment.getWeatherPreset, environment)
			world.rain = safeCall(environment.getWeatherRainIntensity, environment)

			if type(world.weather) == "table" then
				world.weather = world.weather.name or world.weather.id or "table"
			end
		end
	end

	local x, y, z = PerfRecorder.getCameraLocation()

	if x ~= nil then
		world.camera = string.format("Vector3:new(%.2f, %.2f, %.2f)", x, y, z)
	end

	local player = safeCall(PerfRecorder.getPlayerComposition)

	if player ~= nil then
		world.playerCourse = safeCall(player.getCourseNumber, player)
		world.playerKmh = (safeCall(player.getCurrentSpeed, player, true) or 0) * 3.6
		world.playerVehicles = type(player.composition) == "table" and #player.composition or nil
		world.playerAI = player.isAIControlled == true
	end

	if full then
		safeCall(countTrains, world)
		safeCall(countPassengers, world)
	else
		world.trains = PerfRecorder.getCompositionCount()
	end

	return world
end

local WORLD_FIELDS = {
	"map", "scenario", "daytime", "timescale", "weather", "rain", "camera",
	"playerCourse", "playerKmh", "playerVehicles", "playerAI",
	"trains", "trainsVisible", "trainsVirtual", "trainsAI", "vehicles",
	"passengersStation", "passengersVehicle", "passengerPool", "passengerStations",
	"streamingDone", "loading", "paused", "menu",
}

function PerfRecorder.formatWorld(world)
	local parts = {}

	for _, key in ipairs(WORLD_FIELDS) do
		local value = world[key]

		if value ~= nil then
			if type(value) == "number" and math.floor(value) ~= value then
				value = string.format("%.2f", value)
			end

			parts[#parts + 1] = key .. "=" .. tostring(value)
		end
	end

	return table.concat(parts, " ")
end

---------------------------------------------------------------------------
-- Mods
---------------------------------------------------------------------------
-- Every mod's sandbox is registered as a global under the mod's name (main.lua), so a mod is loaded
-- when that global is a sandbox table (its _G field points to itself).
function PerfRecorder:isModLoaded(modName)
	local ok, env = pcall(function ()
		return _G[modName]
	end)

	return ok and type(env) == "table" and rawget(env, "_G") == env
end

function PerfRecorder:listMods()
	local mods = {}
	local meta = getmetatable(_G)
	local globals = meta ~= nil and type(meta.__index) == "table" and meta.__index or nil

	if globals ~= nil then
		for name, value in pairs(globals) do
			if type(name) == "string" and name ~= "_G" and type(value) == "table" and rawget(value, "_G") == value then
				mods[#mods + 1] = name
			end
		end
	end

	table.sort(mods)

	return mods
end

---------------------------------------------------------------------------
-- Session and settings
---------------------------------------------------------------------------
function PerfRecorder:describeSession()
	local lines = {}
	local viewport = safeCall(GameplayStatics.getViewportSize)

	lines[#lines + 1] = string.format("recorder: PerformanceRecorder %s, format %s, started %s", self.VERSION, self.REPORT_FORMAT, tostring(self.startedAt))
	lines[#lines + 1] = string.format("game: luaVersion=%s branch=%s beta=%s development=%s editor=%s console=%s (the build id, e.g. df2981, is at the top of log.txt)",
		tostring(g_versionNumber), tostring(g_branchName), tostring(g_isBeta), tostring(g_isDevelopment), tostring(g_isEditor), tostring(g_isConsole))
	lines[#lines + 1] = "luajit: " .. self:describeJit()
	-- main.lua constants; GC_MAX_BUDGET_MS (adaptive budget) existed only in late November 2026 builds
	lines[#lines + 1] = string.format("gc: game step budget %s ms%s, step %s KB",
		tostring(GC_BUDGET_MS), GC_MAX_BUDGET_MS ~= nil and (" (adaptive up to " .. tostring(GC_MAX_BUDGET_MS) .. " ms)") or " (fixed)", tostring(GC_STEP_KB))
	lines[#lines + 1] = string.format("clock: %s, resolution ~%s ms%s", tostring(self.clockName), (self.clockResolutionMs ~= nil and self.clockResolutionMs < 0.001) and "<0.001" or PerfRecorder.fmt(self.clockResolutionMs, 3),
		(self.clockResolutionMs or 0) > 1.5 and " (coarse: single short sections are quantized, sums stay usable)" or "")

	if viewport ~= nil and type(viewport.x) == "number" then
		lines[#lines + 1] = string.format("viewport: %sx%s", PerfRecorder.fmt(viewport.x, 0), PerfRecorder.fmt(viewport.y, 0))
	end

	lines[#lines + 1] = "mods: " .. table.concat(self:listMods(), ", ")
	lines[#lines + 1] = "probes: " .. table.concat(self.installedProbes or {}, ", ")

	return lines
end

-- The game's settings, one line per category: "video: name=value ...". Select settings are value indices.
function PerfRecorder:describeSettings()
	local manager = g_settingsManager

	if manager == nil or manager.getAllValues == nil then
		return { "settings: not available" }
	end

	local values = safeCall(manager.getAllValues, manager)

	if type(values) ~= "table" then
		return { "settings: not available" }
	end

	local lines = {
		string.format("scores: cpu=%s gpu=%s", tostring(manager.cpuScore), tostring(manager.gpuScore)),
		-- Seen in the December 2026 beta (SubwaySim2_Core SettingsManager): the values below are the menu
		-- values; shadowQuality, globalIllumination, reflections, postProcessing, textures, effects and
		-- shading are applied to the engine at most at level 2, so higher menu values render like 2.
		"note: values are menu values; in the December 2026 beta the engine level of shadowQuality, globalIllumination, reflections, postProcessing, textures, effects, shading is capped at 2",
	}
	local categories = {}

	for category in pairs(values) do
		if category ~= "input" then
			categories[#categories + 1] = category
		end
	end

	table.sort(categories)

	for _, category in ipairs(categories) do
		local list = values[category]

		if type(list) == "table" then
			local names = {}

			for name in pairs(list) do
				names[#names + 1] = name
			end

			table.sort(names)

			local parts = {}

			for _, name in ipairs(names) do
				parts[#parts + 1] = name .. "=" .. tostring(list[name])
			end

			lines[#lines + 1] = tostring(category) .. ": " .. table.concat(parts, " ")
		end
	end

	return lines
end

-- Session and settings go to log.txt once per scenario start (settings can change in between).
function PerfRecorder:logSettingsOnce()
	for _, line in ipairs(self:describeSession()) do
		PerfRecorder.log("SESSION %s", line)
	end

	for _, line in ipairs(self:describeSettings()) do
		PerfRecorder.log("SETTINGS %s", line)
	end
end
