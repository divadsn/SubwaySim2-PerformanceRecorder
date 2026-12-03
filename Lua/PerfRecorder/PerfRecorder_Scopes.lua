--
--
-- PerformanceRecorder
-- Module PerfRecorder_Scopes.lua
--
-- Timing of named sections:
--   * the game's own trace scopes (Debug.startTraceScope / endTraceScope, see Patches/), named by the
--     developers, e.g. "CC: Dispatch" or "TrainComposition:update",
--   * probes of this mod, named "(probe) ...".
--
-- Times are inclusive: a scope contains the scopes nested in it (e.g. "CC: Train Compositions"
-- contains every "TrainComposition:update"). Each section costs two clock reads; the number of
-- timed sections per frame is reported, so the overhead can be judged.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

-- name -> { calls, totalMs, maxMs }, zeroed (not replaced) at the end of a window
PerfRecorder.scopeWindow = PerfRecorder.scopeWindow or {}
-- name -> { calls, totalMs, maxMs } over the whole recording
PerfRecorder.scopeSession = PerfRecorder.scopeSession or {}
-- name -> ms in the current frame, zeroed every frame; scopeNames lists all names ever seen
PerfRecorder.scopeFrame = PerfRecorder.scopeFrame or {}
PerfRecorder.scopeNames = PerfRecorder.scopeNames or {}
-- name -> number, counters without time (e.g. skipped train updates)
PerfRecorder.counterWindow = PerfRecorder.counterWindow or {}
PerfRecorder.counterSession = PerfRecorder.counterSession or {}

PerfRecorder.timedSectionsFrame = 0

local scopeWindow = PerfRecorder.scopeWindow
local scopeFrame = PerfRecorder.scopeFrame
local scopeNames = PerfRecorder.scopeNames
local counterWindow = PerfRecorder.counterWindow
local clock = PerfRecorder.clock

function PerfRecorder.addScopeTime(name, ms)
	local w = scopeWindow[name]

	if w == nil then
		w = { 0, 0, 0 }
		scopeWindow[name] = w
		scopeFrame[name] = 0
		scopeNames[#scopeNames + 1] = name
	end

	w[1] = w[1] + 1
	w[2] = w[2] + ms

	if ms > w[3] then
		w[3] = ms
	end

	scopeFrame[name] = scopeFrame[name] + ms
	PerfRecorder.timedSectionsFrame = PerfRecorder.timedSectionsFrame + 1
end

local addScopeTime = PerfRecorder.addScopeTime

function PerfRecorder.count(name, amount)
	counterWindow[name] = (counterWindow[name] or 0) + (amount or 1)
end

---------------------------------------------------------------------------
-- Scope stack for begin/end pairs (the game's trace scopes)
---------------------------------------------------------------------------
-- An end pops up to the matching begin, so a missing end does not break the scopes around it.
-- The stack is cleared every frame; leftovers are counted as "unbalanced".
local stackName = {}
local stackStart = {}
local depth = 0

function PerfRecorder.beginScope(name)
	depth = depth + 1
	stackName[depth] = name
	stackStart[depth] = clock()
end

function PerfRecorder.endScope(name)
	local t = clock()
	local d = depth

	while d > 0 and stackName[d] ~= name do
		d = d - 1
	end

	if d == 0 then
		return
	end

	addScopeTime(name, t - stackStart[d])
	depth = d - 1
end

function PerfRecorder:_resetScopeFrame()
	if depth > 0 then
		PerfRecorder.count("(probe) unbalanced trace scopes", depth)
		depth = 0
	end

	for i = 1, #scopeNames do
		scopeFrame[scopeNames[i]] = 0
	end

	self.timedSectionsFrame = 0
end

---------------------------------------------------------------------------
-- Wrapping functions with a timed section
---------------------------------------------------------------------------
-- Arguments are evaluated left to right, so the start time is taken before the original runs.
-- An error in the original propagates unchanged (its time is not recorded).
local function finish(name, t0, ...)
	addScopeTime(name, clock() - t0)

	return ...
end

function PerfRecorder.wrapTimed(name, original)
	return function (...)
		return finish(name, clock(), original(...))
	end
end

---------------------------------------------------------------------------
-- Top-N
---------------------------------------------------------------------------
-- Returns { {name, value}, ... } sorted by value, largest first.
function PerfRecorder.topN(values, n, minValue)
	local list = {}

	for name, value in pairs(values) do
		local v = type(value) == "table" and value[2] or value

		if v > (minValue or 0) then
			list[#list + 1] = { name, v }
		end
	end

	table.sort(list, function (a, b)
		return a[2] > b[2]
	end)

	while #list > n do
		list[#list] = nil
	end

	return list
end

-- Moves the window totals into the session totals and zeroes the window.
function PerfRecorder:_rollScopeWindow()
	local session = self.scopeSession

	for name, w in pairs(scopeWindow) do
		local s = session[name]

		if s == nil then
			s = { 0, 0, 0 }
			session[name] = s
		end

		s[1] = s[1] + w[1]
		s[2] = s[2] + w[2]

		if w[3] > s[3] then
			s[3] = w[3]
		end

		w[1], w[2], w[3] = 0, 0, 0
	end

	for name, value in pairs(counterWindow) do
		self.counterSession[name] = (self.counterSession[name] or 0) + value
		counterWindow[name] = 0
	end
end
