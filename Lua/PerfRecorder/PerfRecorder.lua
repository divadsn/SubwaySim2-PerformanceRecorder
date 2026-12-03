--
--
-- PerformanceRecorder
-- Module PerfRecorder.lua
--
-- Records where frame time goes in SubwaySim 2, so slowdowns and stutters can be reported to the
-- developers with enough context to reproduce and track them down:
--   * frame time, split into the Lua game update and everything outside it (engine, rendering,
--     streaming, the game's garbage collector step),
--   * the game's own trace scopes (Debug.startTraceScope, e.g. "CC: Dispatch"), which are stubbed
--     out in release builds, plus probes on known hot paths (train updates, Train.setSegment),
--   * LuaJIT trace events (compiles, aborts with source line, cache flushes),
--   * Lua heap growth and garbage collection,
--   * what the world looked like (map, camera, trains, passengers, weather, time scale, settings).
--
-- Output: a summary line per window and every hitch in log.txt ("[PerfRecorder] ..."), and a report
-- file in Documents/My Games/SubwaySim 2 when a scenario ends, the game closes or on Shift + F6.
--
-- Hotkeys:
--   F6          marker: "it stutters / gets slow here"
--   Shift + F6  save the report file now
--
-- Other mods reach the table as `PerformanceRecorder.PerfRecorder`.
--
-- The functionality is split into several files that all extend PerfRecorder (load order see mod.lua):
--   Settings.lua                              settings
--   PerfRecorder/PerfRecorder.lua             core: state, clock, helpers, mod listener, session events
--   PerfRecorder/PerfRecorder_Scopes.lua      timing of named sections (game trace scopes and probes)
--   PerfRecorder/PerfRecorder_Jit.lua         LuaJIT trace events
--   PerfRecorder/PerfRecorder_World.lua       world, session and settings snapshots
--   PerfRecorder/PerfRecorder_Frames.lua      per frame recording, hitches, windows
--   PerfRecorder/PerfRecorder_Report.lua      log lines and the report file
--   InputMapper.lua                           hotkeys
--   Patches/                                  probes on base game functions
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

PerfRecorder = PerfRecorder or {}

PerfRecorder.VERSION = "1.0"
PerfRecorder.REPORT_FORMAT = "PerfRecorder/1"

local LOG_PREFIX = "[PerfRecorder] "

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
function PerfRecorder.log(fmt, ...)
	local ok, text = pcall(string.format, fmt, ...)

	pcall(print, LOG_PREFIX .. (ok and text or tostring(fmt)))
end

function PerfRecorder.safeCall(func, ...)
	local ok, result1, result2 = pcall(func, ...)

	if not ok then
		PerfRecorder.lastError = tostring(result1)

		return nil
	end

	return result1, result2
end

function PerfRecorder.keyDown(key)
	local ok, result = pcall(Input.getKeyDown, key)

	return ok and result == true
end

function PerfRecorder.keyHeld(key)
	local ok, result = pcall(Input.getKey, key)

	return ok and result == true
end

-- Unpaused session time of the game (main.lua), seconds.
function PerfRecorder.now()
	local ok, t = pcall(getTimeNoPause)

	return ok and t or 0
end

function PerfRecorder.fmt(value, decimals)
	if type(value) ~= "number" then
		return "-"
	end

	return string.format("%." .. (decimals or 1) .. "f", value)
end

function PerfRecorder:showMessage(text)
	PerfRecorder.log("%s", text)

	if not self.config.showMessages or g_scenario == nil then
		return
	end

	PerfRecorder.safeCall(function ()
		g_scenario:playMessage({
			{
				transcript = text
			}
		})
	end)
end

---------------------------------------------------------------------------
-- Clock (milliseconds, wall time)
---------------------------------------------------------------------------
-- The game's own GC budget uses GameplayStatics.getTimeMillis (main.lua), so it is the reference.
-- os.clock is the fallback (wall time since process start on Windows). The resolution is measured,
-- because it decides how much a single short section can be trusted (sums stay meaningful).
local function measureResolution(clock)
	local best = math.huge

	for attempt = 1, 3 do
		local t0 = clock()
		local t1 = t0
		local spins = 0

		while t1 == t0 and spins < 200000 do
			t1 = clock()
			spins = spins + 1
		end

		if t1 > t0 and t1 - t0 < best then
			best = t1 - t0
		end
	end

	return best < math.huge and best or nil
end

function PerfRecorder:_pickClock()
	local getMillis = GameplayStatics ~= nil and GameplayStatics.getTimeMillis or nil

	if type(getMillis) == "function" then
		local ok, value = pcall(getMillis)

		if ok and type(value) == "number" then
			self.clock = getMillis
			self.clockName = "GameplayStatics.getTimeMillis"
			self.clockResolutionMs = measureResolution(getMillis)

			return
		end
	end

	local osClock = os.clock

	self.clock = function ()
		return osClock() * 1000
	end
	self.clockName = "os.clock"
	self.clockResolutionMs = measureResolution(self.clock)
end

---------------------------------------------------------------------------
-- Session events (timeline in the report: scenario start/end, markers, hitches, saves, ...)
---------------------------------------------------------------------------
function PerfRecorder:addEvent(kind, text, silent)
	local events = self.events
	local entry = {
		wallClock = os.date("%H:%M:%S"),
		session = self.sessionSeconds or 0,
		frame = self.frameNo or 0,
		kind = kind,
		text = text,
	}

	events[#events + 1] = entry

	if #events > self.config.maxEventsKept then
		table.remove(events, 1)
	end

	if not silent then
		PerfRecorder.log("EVENT %s %s", kind, text or "")
	end
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------
function PerfRecorder:_resetRecording()
	self.events = {}
	self.windows = {}
	self.hitches = {}
	self.sessionSeconds = 0
	self.windowIndex = 0
	self.hitchCount = 0
	self.playWindowCount = 0
	self.playFpsSum = 0
	self.playWorstLow = nil
	self.hitchLogsThisMinute = 0
	self.hitchMinuteStart = 0
	self.hitchesSuppressed = 0
	self.markerCount = 0
	self.lastAutosave = 0
	self.startedAt = os.date("%Y-%m-%d %H:%M:%S")
	self.reportName = "PerfRecorder_" .. os.date("%Y%m%d_%H%M%S")
end

PerfRecorder.frameNo = PerfRecorder.frameNo or 0

---------------------------------------------------------------------------
-- Mod listener callbacks (EventManager.callModListeners)
---------------------------------------------------------------------------
-- An error in a mod listener aborts the game's whole update() for that frame, so every callback
-- is protected. Errors are counted and logged at most every 10 s.
function PerfRecorder:_reportError(where, err)
	self.errorCount = (self.errorCount or 0) + 1

	local t = os.clock()

	if self.lastErrorLog == nil or t - self.lastErrorLog > 10 then
		self.lastErrorLog = t
		PerfRecorder.log("Error in %s (%d so far): %s", where, self.errorCount, tostring(err))
	end
end

function PerfRecorder:updateNoPause(dt)
	if not self.config.enabled then
		return
	end

	local ok, err = pcall(self._onFrameStart, self, dt)

	if not ok then
		self:_reportError("updateNoPause", err)
	end
end

function PerfRecorder:update(dt)
	if not self.config.enabled then
		return
	end

	local ok, err = pcall(self._onLuaUpdateEnd, self, dt)

	if not ok then
		self:_reportError("update", err)
	end
end

function PerfRecorder:onScenarioStarted(scenario, map)
	pcall(self._onScenarioStarted, self, "started")
end

function PerfRecorder:onScenarioResumed(scenario, map)
	pcall(self._onScenarioStarted, self, "resumed")
end

function PerfRecorder:onControlCenterInitialized()
	pcall(self.addEvent, self, "controlCenter", "control center initialized")
end

function PerfRecorder:onEndPlay()
	pcall(self._onScenarioEnded, self, "endPlay")
end

function PerfRecorder:onScenarioDestroyed()
	pcall(self._onScenarioEnded, self, "destroyed")
end

function PerfRecorder:closeGame()
	pcall(self._onScenarioEnded, self, "closeGame")
end

function PerfRecorder:_onScenarioStarted(how)
	self.scenarioStartSession = self.sessionSeconds
	self.scenarioActive = true

	local world = self:snapshotWorld(false)

	self:addEvent("scenario", string.format("%s: map=%s scenario=%s daytime=%s", how, tostring(world.map), tostring(world.scenario), tostring(world.daytime)))
	self:logSettingsOnce()
end

function PerfRecorder:_onScenarioEnded(how)
	if not self.scenarioActive and how ~= "closeGame" then
		return
	end

	self.scenarioActive = false
	self:addEvent("scenario", "ended (" .. how .. ")")

	if self.config.reportOnSessionEnd then
		self:closeWindow()
		self:saveReport(how)
	end
end

---------------------------------------------------------------------------
-- Load
---------------------------------------------------------------------------
PerfRecorder:_pickClock()

if PerfRecorder.events == nil then
	PerfRecorder:_resetRecording()
end

-- The callbacks are looked up when called, so the parts loaded after this file are in place.
if not PerfRecorder.isListenerAdded then
	PerfRecorder.isListenerAdded = true
	EventManager.addModListener(PerfRecorder)
end
