--
--
-- PerformanceRecorder
-- Module PerfRecorder_PatchScenario.lua
--
-- Probes on the frame's main Lua work:
--   (probe) g_scenario:update            the whole scenario update (control center, trains,
--                                        environment, HUD, tasks, messages)
--   (probe) mod listeners: update        all mods' "update" / "updateNoPause" listeners together,
--   (probe) mod listeners: updateNoPause minus the recorder's own share
--   (probe) EventManager.update          delayed calls and periodic updates
--   (probe) EventManager.cleanupBoundEvents  removal of events bound to destroyed objects (new in the
--                                        December 2026 beta, runs inside EventManager.update)
--
-- The scenario's update is wrapped in the class that defines it (e.g. SSB_BaseScenario or
-- BaseScenario), found through the class chain when a scenario appears.
-- EventManager.callModListeners is looked up on every call (main.lua), so wrapping it is enough.
--
-- The original functions are stored once on the table/class (`_perfOriginal...`), so reloading
-- the mod never wraps a wrapper.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

local clock = PerfRecorder.clock
local addScopeTime = PerfRecorder.addScopeTime

PerfRecorder.installedProbes = PerfRecorder.installedProbes or {}

---------------------------------------------------------------------------
-- g_scenario:update
---------------------------------------------------------------------------
-- The table in the class chain that defines `key` (instance -> class -> parent class ...).
local function findDefiningTable(object, key)
	local current = object

	for _ = 1, 20 do
		if current == nil then
			return nil
		end

		if rawget(current, key) ~= nil then
			return current
		end

		local mt = getmetatable(current)

		current = mt ~= nil and type(mt.__index) == "table" and mt.__index or nil
	end

	return nil
end

function PerfRecorder:_wrapScenario()
	local scenario = g_scenario

	if not self.config.scenarioUpdate or scenario == nil or scenario == self.wrappedScenario then
		return
	end

	self.wrappedScenario = scenario

	-- Wrap the class that defines update (not the instance, which may be saved), once per class.
	local owner = findDefiningTable(scenario, "update")

	if owner == nil or owner == scenario or rawget(owner, "_perfOriginalUpdate") ~= nil then
		return
	end

	local original = rawget(owner, "update")

	if type(original) ~= "function" then
		return
	end

	owner._perfOriginalUpdate = original
	owner.update = function (instance, dt, ...)
		local t0 = clock()

		original(instance, dt, ...)

		local ms = clock() - t0

		PerfRecorder.scenarioMsFrame = (PerfRecorder.scenarioMsFrame or 0) + ms
		addScopeTime("(probe) g_scenario:update", ms)
	end
end

table.insert(PerfRecorder.installedProbes, "g_scenario:update")

---------------------------------------------------------------------------
-- EventManager.update / EventManager.cleanupBoundEvents
---------------------------------------------------------------------------
-- main.lua calls EventManager.update(dt) every unpaused frame (periodic updates, delayed calls).
-- The December 2026 beta added cleanupBoundEvents to it: 64 Object.isValid checks per frame.
if EventManager ~= nil then
	for _, functionName in ipairs({ "update", "cleanupBoundEvents" }) do
		local key = "_perfOriginal_" .. functionName

		if rawget(EventManager, key) == nil and type(EventManager[functionName]) == "function" then
			EventManager[key] = EventManager[functionName]
		end

		local original = rawget(EventManager, key)

		if type(original) == "function" then
			EventManager[functionName] = PerfRecorder.wrapTimed("(probe) EventManager." .. functionName, original)
			table.insert(PerfRecorder.installedProbes, "EventManager." .. functionName)
		end
	end
end

---------------------------------------------------------------------------
-- EventManager.callModListeners
---------------------------------------------------------------------------
if EventManager == nil or type(EventManager.callModListeners) ~= "function" then
	PerfRecorder.log("EventManager.callModListeners not found, mod listeners are not measured")
	return
end

if EventManager._perfOriginalCallModListeners == nil then
	EventManager._perfOriginalCallModListeners = EventManager.callModListeners
end

local originalCall = EventManager._perfOriginalCallModListeners

if not PerfRecorder.config.modListeners then
	EventManager.callModListeners = originalCall
	return
end

local names = {
	update = "(probe) mod listeners: update (other mods)",
	updateNoPause = "(probe) mod listeners: updateNoPause (other mods)",
}

EventManager.callModListeners = function (func, ...)
	local name = names[func]

	if name == nil then
		return originalCall(func, ...)
	end

	local t0 = clock()

	originalCall(func, ...)

	local ms = clock() - t0

	-- The recorder's own frame start work runs in updateNoPause and is reported as probe ms.
	if func == "updateNoPause" then
		ms = ms - (PerfRecorder.probeMsFrame or 0)
	end

	addScopeTime(name, math.max(ms, 0))
end

table.insert(PerfRecorder.installedProbes, "mod listeners")
