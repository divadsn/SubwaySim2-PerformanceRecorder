--
--
-- PerformanceRecorder
-- Module Settings.lua
--
-- Settings, edit before packaging.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

PerfRecorder = PerfRecorder or {}

PerfRecorder.config = {
	enabled                 = true,

	-- Summaries
	windowSeconds           = 10,    -- one summary per window (log.txt and the report CSV)
	logWindows              = true,
	logWindowDetails        = false, -- also print SCOPES / COUNTERS / WORLD lines per window (always in the report file)
	topScopes               = 8,     -- scopes listed per window summary (by ms per frame)
	warmupSeconds           = 60,    -- windows this soon after a scenario start are tagged "warmup"

	-- Hitches: a frame is a hitch if it is longer than both limits
	hitchMinMs              = 50,
	hitchFactor             = 2.5,   -- times the median frame time of the previous window
	maxHitchLogsPerMinute   = 12,    -- more are counted, not printed
	hitchTopScopes          = 6,

	-- What to measure
	traceScopes             = true,  -- time the game's own Debug.startTraceScope / endTraceScope sections
	trainUpdates            = true,  -- time TrainComposition.update (player / visible AI / virtual AI), count skipped updates
	nativeSetSegment        = true,  -- time the native Train.setSegment (virtual train movement)
	scenarioUpdate          = true,  -- time g_scenario:update as a whole
	modListeners            = true,  -- time all mods' update listeners (other mods' cost)
	jitEvents               = true,  -- LuaJIT trace start / stop / abort / flush via jit.attach
	jitAbortLocations       = true,  -- resolve abort sites to source:line (uses the built-in jit.util)

	-- Report file (Documents/My Games/SubwaySim 2/PerfRecorder_<date>_<time>.lua)
	reportOnSessionEnd      = true,  -- when a scenario ends and when the game closes
	autosaveMinutes         = 10,    -- also save during a session (0 = off), the save frame is not counted as a hitch
	maxWindowsKept          = 1080,  -- 3 hours at 10 s (CSV rows), older windows are dropped
	maxWindowsInText        = 120,   -- the readable report lists the last windows in full, the CSV has all
	maxHitchesKept          = 400,
	maxEventsKept           = 400,
	frameHistory            = 300,   -- frames kept for markers (F6)

	-- Hotkeys
	markerKey               = "F6",  -- mark "it stutters / gets slow here", logs the last seconds in detail
	modifierKey             = "LeftShift", -- Shift + F6 saves the report file now
	showMessages            = true,
}
