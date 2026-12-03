--
--
-- PerformanceRecorder
-- Module PerfRecorder_PatchTrainComposition.lua
--
-- Probes on the train simulation, the largest serial Lua/native cost found in the
-- subwaysim2-performance study (Train.setSegment alone was ~7.7 % of the busy game thread's samples):
--   (probe) TrainComposition:update [player]    the player's train
--   (probe) TrainComposition:update [visible]   other trains that are not virtual
--   (probe) TrainComposition:update [virtual]   virtual (far away) AI trains
--   (probe) Train.setSegment                    native: place a virtual train on its segment
--   (probe) Train.addDeltaWay                   native: move a visible vehicle along the track
--   counter "skipped virtual train updates"     ControlCenter updates virtual AI trains round robin
--                                               (one per frame) and records the others as skipped
--
-- The original functions are stored once on the class (`_perfOriginal...`), the wrappers are
-- (re)defined on every load, so reloading the mod never wraps a wrapper.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

if not PerfRecorder.config.trainUpdates and not PerfRecorder.config.nativeSetSegment then
	return
end

local clock = PerfRecorder.clock
local addScopeTime = PerfRecorder.addScopeTime
local count = PerfRecorder.count
local getCategory = PerfRecorder.getCompositionCategory

PerfRecorder.installedProbes = PerfRecorder.installedProbes or {}

---------------------------------------------------------------------------
-- TrainComposition.update / recordSkippedUpdate
---------------------------------------------------------------------------
if TrainComposition == nil then
	PerfRecorder.log("TrainComposition not found, train updates are not measured")
elseif PerfRecorder.config.trainUpdates then
	if TrainComposition._perfOriginalUpdate == nil then
		TrainComposition._perfOriginalUpdate = TrainComposition.update
		TrainComposition._perfOriginalRecordSkippedUpdate = TrainComposition.recordSkippedUpdate
	end

	local originalUpdate = TrainComposition._perfOriginalUpdate
	local originalRecordSkipped = TrainComposition._perfOriginalRecordSkippedUpdate
	local names = {
		player = "(probe) TrainComposition:update [player]",
		visible = "(probe) TrainComposition:update [visible]",
		virtual = "(probe) TrainComposition:update [virtual]",
	}

	local function finish(name, t0, ...)
		addScopeTime(name, clock() - t0)

		return ...
	end

	function TrainComposition:update(dt, ...)
		return finish(names[getCategory(self)], clock(), originalUpdate(self, dt, ...))
	end

	if type(originalRecordSkipped) == "function" then
		function TrainComposition:recordSkippedUpdate(dt, ...)
			count("skipped virtual train updates")

			return originalRecordSkipped(self, dt, ...)
		end
	end

	table.insert(PerfRecorder.installedProbes, "TrainComposition.update")
end

---------------------------------------------------------------------------
-- Native movement (Train.setSegment / Train.addDeltaWay)
---------------------------------------------------------------------------
if Train == nil then
	PerfRecorder.log("Train not found, native train movement is not measured")
elseif PerfRecorder.config.nativeSetSegment then
	for _, functionName in ipairs({ "setSegment", "addDeltaWay" }) do
		local key = "_perfOriginal_" .. functionName

		if rawget(Train, key) == nil and type(Train[functionName]) == "function" then
			Train[key] = Train[functionName]
		end

		local original = rawget(Train, key)

		if type(original) == "function" then
			local ok = pcall(function ()
				Train[functionName] = PerfRecorder.wrapTimed("(probe) Train." .. functionName, original)
			end)

			if ok then
				table.insert(PerfRecorder.installedProbes, "Train." .. functionName)
			else
				PerfRecorder.log("Train.%s cannot be wrapped, not measured", functionName)
			end
		end
	end
end
