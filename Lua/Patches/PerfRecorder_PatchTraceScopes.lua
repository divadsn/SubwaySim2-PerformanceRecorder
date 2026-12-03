--
--
-- PerformanceRecorder
-- Module PerfRecorder_PatchTraceScopes.lua
--
-- The game marks its expensive sections with Debug.startTraceScope / Debug.endTraceScope
-- ("CC: Detect", "CC: Clearance", "CC: Dispatch", "CC: Train Compositions", "ControlCenter:update()",
-- "TrainComposition:update", "AudioManager:setAudioParams()", "WeatherComponent:updateWipers()",
-- "PassengerStationManager:createAgents()", "BaseCab:updateCharacterVisibility", ...).
-- With g_traceScopesEnabled = false (release builds) main.lua replaces both with empty functions.
-- The call sites look them up on every call, so the recorder installs its own timing functions and
-- every existing scope is measured, under the names the developers chose.
--
-- If a build has trace scopes enabled (Unreal Insights), the original functions still run.
--
-- The original functions are stored once on the table (`_perfOriginal...`), the replacements are
-- (re)defined on every load, so reloading the mod never wraps a wrapper.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

if Debug == nil then
	PerfRecorder.log("Debug not found, the game's trace scopes are not measured")
	return
end

if Debug._perfOriginalStartTraceScope == nil then
	Debug._perfOriginalStartTraceScope = Debug.startTraceScope
	Debug._perfOriginalEndTraceScope = Debug.endTraceScope
end

local originalStart = Debug._perfOriginalStartTraceScope
local originalEnd = Debug._perfOriginalEndTraceScope

if not PerfRecorder.config.traceScopes then
	Debug.startTraceScope = originalStart
	Debug.endTraceScope = originalEnd
	return
end

local beginScope = PerfRecorder.beginScope
local endScope = PerfRecorder.endScope

if g_traceScopesEnabled and type(originalStart) == "function" and type(originalEnd) == "function" then
	Debug.startTraceScope = function (name)
		originalStart(name)
		beginScope(name)
	end

	Debug.endTraceScope = function (name)
		endScope(name)
		originalEnd(name)
	end
else
	Debug.startTraceScope = beginScope
	Debug.endTraceScope = endScope
end

PerfRecorder.installedProbes = PerfRecorder.installedProbes or {}
table.insert(PerfRecorder.installedProbes, "game trace scopes")
