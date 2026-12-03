--
--
-- PerformanceRecorder
-- Module PerfRecorder_Frames.lua
--
-- Per frame recording. The game's update() (main.lua) runs per frame:
--   GC step (budget 1-4 ms) -> managers -> mod "updateNoPause" -> g_scenario:update
--   -> (if not paused) listeners, EventManager -> mod "update"
--
-- This mod takes the time in its "updateNoPause" (frame start) and its "update" (end of the Lua
-- game update). Per frame that gives:
--   lua   = from updateNoPause to update: scenario update (control center, trains, environment,
--           HUD, ...), listener manager, EventManager and the mod listeners in between
--   out   = from update to the next frame's updateNoPause: everything outside the Lua game update
--           (engine tick, physics, animation, rendering / GPU wait, level streaming, Unreal's
--           garbage collector) and the game's Lua GC step at the start of update()
-- The frame time itself is the dt the engine passes to the mods.
--
-- A frame is a hitch when it is longer than hitchMinMs and hitchFactor x the previous window's median.
-- Hitches are logged with what happened in that frame, so it is visible whether the time went into
-- Lua or not, which scopes were expensive, and whether the JIT flushed, the GC finished a cycle,
-- trains spawned, the camera jumped (streaming) or loading was going on.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

local clock = PerfRecorder.clock
local log = PerfRecorder.log
local fmt = PerfRecorder.fmt

---------------------------------------------------------------------------
-- Frame history ring (for markers): parallel arrays, no allocation per frame
---------------------------------------------------------------------------
local history = {
	size = 0,
	head = 0,
	frame = {}, ms = {}, lua = {}, out = {}, heap = {}, jit = {}, flush = {}, trains = {},
}

local function pushHistory(frameNo, ms, lua, out, heapKB, jitEvents, flushes, trains)
	local capacity = PerfRecorder.config.frameHistory
	local i = history.head % capacity + 1

	history.head = i
	history.size = math.min(history.size + 1, capacity)
	history.frame[i] = frameNo
	history.ms[i] = ms
	history.lua[i] = lua or -1
	history.out[i] = out or -1
	history.heap[i] = heapKB
	history.jit[i] = jitEvents
	history.flush[i] = flushes
	history.trains[i] = trains
end

-- Calls func(frame, ms, lua, out, heapKB, jitEvents, flushes, trains) for the last `count` frames, oldest first.
function PerfRecorder:forEachHistory(count, func)
	local capacity = self.config.frameHistory
	local n = math.min(count, history.size)

	for k = n - 1, 0, -1 do
		local i = (history.head - 1 - k) % capacity + 1
		local lua = history.lua[i]
		local out = history.out[i]

		func(history.frame[i], history.ms[i], lua >= 0 and lua or nil, out >= 0 and out or nil, history.heap[i], history.jit[i], history.flush[i], history.trains[i])
	end
end

---------------------------------------------------------------------------
-- Window state
---------------------------------------------------------------------------
function PerfRecorder:_newWindow()
	self.win = {
		startSession = self.sessionSeconds,
		startWall = os.date("%H:%M:%S"),
		frameMs = {},          -- frame times of counted frames (not paused, not loading)
		frames = 0,            -- all frames incl. paused/loading/menu
		pausedFrames = 0,
		loadingFrames = 0,
		menuFrames = 0,
		luaMs = 0, luaFrames = 0,
		outMs = 0, outFrames = 0,
		scenarioMs = 0,
		probeMs = 0,
		timedSections = 0,
		hitches = 0,
		heapStartKB = collectgarbage("count"),
		heapMinKB = math.huge,
		heapMaxKB = 0,
		allocKB = 0,           -- sum of per frame heap increases (lower bound of allocation)
		freedKB = 0,           -- sum of per frame heap decreases
		gcCycles = 0,          -- large heap drops (end of a GC cycle)
		trainsSpawned = 0,
		trainsRemoved = 0,
		cameraJumps = 0,
		selfInducedFrames = 0,
	}
end

---------------------------------------------------------------------------
-- Frame start (mod "updateNoPause")
---------------------------------------------------------------------------
function PerfRecorder:_onFrameStart(dt)
	local frameStart = clock()

	if self.win == nil then
		self:_newWindow()
	end

	if self.frameStartMs ~= nil then
		self:_finishFrame(dt, frameStart)
	end

	-- Begin the next frame
	self.frameNo = self.frameNo + 1
	self.sessionSeconds = self.sessionSeconds + (dt or 0)
	self.scenarioMsFrame = 0
	self:_resetScopeFrame()

	PerfRecorder.playerComposition = PerfRecorder.safeCall(PerfRecorder.getPlayerComposition)

	self:_handleHotkeys()
	self:_wrapScenario()

	if self.sessionSeconds - self.win.startSession >= self.config.windowSeconds then
		self:closeWindow()
	end

	local autosave = self.config.autosaveMinutes

	if autosave > 0 and self.scenarioActive and self.sessionSeconds - self.lastAutosave >= autosave * 60 then
		self.lastAutosave = self.sessionSeconds
		self:saveReport("autosave")
	end

	-- The Lua part of this frame starts after the recorder's own work.
	local luaStart = clock()

	self.frameStartMs = frameStart
	self.luaStartMs = luaStart
	self.probeMsFrame = luaStart - frameStart
	self.luaEndMs = nil
end

---------------------------------------------------------------------------
-- End of the Lua game update (mod "update", not called while paused)
---------------------------------------------------------------------------
function PerfRecorder:_onLuaUpdateEnd(dt)
	if self.luaStartMs ~= nil and self.luaEndMs == nil then
		self.luaEndMs = clock()
	end
end

---------------------------------------------------------------------------
-- Finish the previous frame
---------------------------------------------------------------------------
function PerfRecorder:_finishFrame(dt, now)
	local win = self.win
	local frameMs = (dt or 0) * 1000
	local wallMs = now - self.frameStartMs
	local luaMs, outMs = nil, nil

	-- With a fine clock the wall time is the more precise frame time; the engine may clamp dt.
	if (self.clockResolutionMs or 99) <= 1 and wallMs > frameMs then
		frameMs = wallMs
	end

	if self.luaEndMs ~= nil then
		luaMs = self.luaEndMs - self.luaStartMs
		outMs = now - self.luaEndMs
	end

	local paused = PerfRecorder.safeCall(GameplayStatics.getIsPaused) == true
	local loading = g_isLoading == true
	local menu = g_scenario == nil
	local selfInduced = self.selfInducedFrame == self.frameNo

	-- Heap
	local heapKB = collectgarbage("count")
	local lastHeap = self.lastHeapKB or heapKB
	local heapDelta = heapKB - lastHeap

	self.lastHeapKB = heapKB

	if heapDelta > 0 then
		win.allocKB = win.allocKB + heapDelta
	else
		win.freedKB = win.freedKB - heapDelta
	end

	-- A cycle ends with the sweep; count drops of more than 10 % of the heap as a finished cycle.
	local gcCycle = heapDelta < -0.1 * lastHeap

	if gcCycle then
		win.gcCycles = win.gcCycles + 1
	end

	win.heapMinKB = math.min(win.heapMinKB, heapKB)
	win.heapMaxKB = math.max(win.heapMaxKB, heapKB)

	-- World changes in this frame
	local trains = PerfRecorder.getCompositionCount()
	local trainDelta = trains - (self.lastTrainCount or trains)

	self.lastTrainCount = trains

	if trainDelta > 0 then
		win.trainsSpawned = win.trainsSpawned + trainDelta
	elseif trainDelta < 0 then
		win.trainsRemoved = win.trainsRemoved - trainDelta
	end

	local cameraJump = 0
	local x, y, z = PerfRecorder.getCameraLocation()

	if x ~= nil then
		if self.lastCameraX ~= nil then
			local dx, dy, dz = x - self.lastCameraX, y - self.lastCameraY, z - self.lastCameraZ

			cameraJump = math.sqrt(dx * dx + dy * dy + dz * dz)
		end

		self.lastCameraX, self.lastCameraY, self.lastCameraZ = x, y, z
	end

	-- A teleport / cab change / train hop: more than 50 m in one frame (~180 km/h at 1 fps)
	if cameraJump > 50 then
		win.cameraJumps = win.cameraJumps + 1
	end

	-- JIT
	local jitFrame = self.jitFrame
	local jitEvents = jitFrame.start + jitFrame.stop + jitFrame.abort
	local flushes = jitFrame.flush

	-- Window totals
	win.frames = win.frames + 1
	win.probeMs = win.probeMs + (self.probeMsFrame or 0)
	win.timedSections = win.timedSections + self.timedSectionsFrame

	if selfInduced then
		win.selfInducedFrames = win.selfInducedFrames + 1
	elseif menu then
		win.menuFrames = win.menuFrames + 1
	elseif loading then
		win.loadingFrames = win.loadingFrames + 1
	elseif paused then
		win.pausedFrames = win.pausedFrames + 1
	end

	-- Frame times of the menu count when there was no scenario in the whole window (see closeWindow).
	local counted = not selfInduced and not loading and not paused

	if counted then
		win.frameMs[#win.frameMs + 1] = frameMs

		if luaMs ~= nil then
			win.luaMs = win.luaMs + luaMs
			win.luaFrames = win.luaFrames + 1
			win.outMs = win.outMs + outMs
			win.outFrames = win.outFrames + 1
		end

		win.scenarioMs = win.scenarioMs + (self.scenarioMsFrame or 0)
	end

	pushHistory(self.frameNo, frameMs, luaMs, outMs, heapKB, jitEvents, flushes, trains)

	if flushes > 0 then
		self:addEvent("jitFlush", string.format("%d flush(es), peak trace before flush %s, compiled since previous flush %s",
			flushes, tostring(self.jitFlushes[#self.jitFlushes] and self.jitFlushes[#self.jitFlushes].peakTrace),
			tostring(self.jitFlushes[#self.jitFlushes] and self.jitFlushes[#self.jitFlushes].compiledSinceFlush)), true)
	end

	-- Hitch?
	local baseline = self.medianFrameMs or 16.7
	local threshold = math.max(self.config.hitchMinMs, self.config.hitchFactor * baseline)

	if counted and not menu and frameMs > threshold then
		win.hitches = win.hitches + 1
		self:_recordHitch({
			frameMs = frameMs,
			baselineMs = baseline,
			luaMs = luaMs,
			outMs = outMs,
			scenarioMs = self.scenarioMsFrame,
			probeMs = self.probeMsFrame,
			heapDeltaKB = heapDelta,
			gcCycle = gcCycle,
			jitStart = jitFrame.start,
			jitStop = jitFrame.stop,
			jitAbort = jitFrame.abort,
			jitFlush = flushes,
			jitRecordMs = jitFrame.recordMs,
			trainDelta = trainDelta,
			cameraJump = cameraJump,
		})
	end

	self:_rollJitFrame()
end

---------------------------------------------------------------------------
-- Hitches
---------------------------------------------------------------------------
-- Where the time went, as a short verdict for people scanning the log.
local function classifyHitch(h)
	local reasons = {}

	if h.jitFlush > 0 then
		reasons[#reasons + 1] = "JIT cache flush"
	end

	if h.jitRecordMs > 0.25 * h.frameMs then
		reasons[#reasons + 1] = "JIT recording/compiling"
	end

	if h.gcCycle then
		reasons[#reasons + 1] = "Lua GC cycle finished"
	end

	if h.trainDelta ~= 0 then
		reasons[#reasons + 1] = "trains spawned/removed"
	end

	if h.cameraJump > 50 then
		reasons[#reasons + 1] = "camera jump (streaming)"
	end

	if h.streamingDone == false then
		reasons[#reasons + 1] = "level streaming busy"
	end

	if h.luaMs ~= nil then
		if h.luaMs >= 0.6 * h.frameMs and (h.scenarioMs or 0) < 0.5 * h.luaMs then
			table.insert(reasons, 1, "mostly Lua outside g_scenario:update (listeners, EventManager, mods)")
		elseif h.luaMs >= 0.6 * h.frameMs then
			table.insert(reasons, 1, "mostly Lua game update")
		elseif h.outMs >= 0.6 * h.frameMs then
			table.insert(reasons, 1, "mostly outside the Lua game update (engine/render/streaming/GC step)")
		else
			table.insert(reasons, 1, "Lua and engine")
		end
	end

	return table.concat(reasons, ", ")
end

function PerfRecorder:_recordHitch(h)
	self.hitchCount = self.hitchCount + 1

	h.index = self.hitchCount
	h.frame = self.frameNo
	h.session = self.sessionSeconds
	h.wallClock = os.date("%H:%M:%S")
	h.streamingDone = PerfRecorder.safeCall(GameplayStatics.isStreamingCompleted)
	h.verdict = classifyHitch(h)
	h.scopes = self.topN(self.scopeFrame, self.config.hitchTopScopes, 0.05)
	h.world = self:snapshotWorld(false)

	local hitches = self.hitches

	hitches[#hitches + 1] = h

	if #hitches > self.config.maxHitchesKept then
		table.remove(hitches, 1)
	end

	-- Rate limit for log.txt (the report file keeps them all, up to maxHitchesKept)
	if self.sessionSeconds - self.hitchMinuteStart >= 60 then
		if self.hitchesSuppressed > 0 then
			log("HITCH %d more hitch(es) in the last minute not printed (see the report file)", self.hitchesSuppressed)
		end

		self.hitchMinuteStart = self.sessionSeconds
		self.hitchLogsThisMinute = 0
		self.hitchesSuppressed = 0
	end

	if self.hitchLogsThisMinute >= self.config.maxHitchLogsPerMinute then
		self.hitchesSuppressed = self.hitchesSuppressed + 1

		return
	end

	self.hitchLogsThisMinute = self.hitchLogsThisMinute + 1

	for _, line in ipairs(self:formatHitch(h)) do
		log("%s", line)
	end
end

---------------------------------------------------------------------------
-- Windows
---------------------------------------------------------------------------
local function percentile(sorted, p)
	if #sorted == 0 then
		return nil
	end

	local index = math.max(1, math.min(#sorted, math.ceil(p * #sorted)))

	return sorted[index]
end

function PerfRecorder:closeWindow()
	local win = self.win

	if win == nil or win.frames == 0 then
		return
	end

	local sorted = {}

	for i, ms in ipairs(win.frameMs) do
		sorted[i] = ms
	end

	table.sort(sorted)

	local seconds = math.max(self.sessionSeconds - win.startSession, 0.001)
	local n = #sorted
	local sum = 0

	for i = 1, n do
		sum = sum + sorted[i]
	end

	-- 1 % low: average frame time of the slowest 1 % (at least one frame), as FPS
	local worst = math.max(1, math.floor(n * 0.01))
	local worstSum = 0

	for i = n - worst + 1, n do
		worstSum = worstSum + (sorted[i] or 0)
	end

	local phase = "play"

	if win.menuFrames >= 0.5 * win.frames then
		phase = "menu"
	elseif win.loadingFrames >= 0.5 * win.frames then
		phase = "loading"
	elseif win.pausedFrames >= 0.5 * win.frames then
		phase = "paused"
	elseif self.scenarioStartSession ~= nil and win.startSession - self.scenarioStartSession < self.config.warmupSeconds then
		phase = "warmup"
	end

	local summary = {
		index = self.windowIndex + 1,
		phase = phase,
		startSession = win.startSession,
		startWall = win.startWall,
		seconds = seconds,
		frames = win.frames,
		counted = n,
		fps = n > 0 and 1000 * n / sum or nil,
		p50 = percentile(sorted, 0.50),
		p95 = percentile(sorted, 0.95),
		p99 = percentile(sorted, 0.99),
		max = sorted[n],
		low1 = n > 0 and 1000 * worst / worstSum or nil,
		luaMs = win.luaFrames > 0 and win.luaMs / win.luaFrames or nil,
		outMs = win.outFrames > 0 and win.outMs / win.outFrames or nil,
		scenarioMs = n > 0 and win.scenarioMs / n or nil,
		probeMs = win.probeMs / win.frames,
		timedSections = win.timedSections / win.frames,
		hitches = win.hitches,
		heapMB = collectgarbage("count") / 1024,
		heapMinMB = win.heapMinKB / 1024,
		heapMaxMB = win.heapMaxKB / 1024,
		allocMBs = win.allocKB / 1024 / seconds,
		gcCycles = win.gcCycles,
		jitStart = self.jitWindow.start,
		jitStop = self.jitWindow.stop,
		jitAbort = self.jitWindow.abort,
		jitFlush = self.jitWindow.flush,
		jitRecordMs = self.jitWindow.recordMs,
		trainsSpawned = win.trainsSpawned,
		trainsRemoved = win.trainsRemoved,
		cameraJumps = win.cameraJumps,
		world = self:snapshotWorld(true),
	}

	-- ms per counted frame for each scope, and counters
	local frames = math.max(n, 1)
	local scopes = {}

	for _, entry in ipairs(self.topN(self.scopeWindow, self.config.topScopes, 0)) do
		local stats = self.scopeWindow[entry[1]]

		scopes[#scopes + 1] = { entry[1], entry[2] / frames, stats[1] / frames, stats[3] }
	end

	summary.scopes = scopes

	local counters = {}

	for name, value in pairs(self.counterWindow) do
		if value > 0 then
			counters[#counters + 1] = { name, value / frames }
		end
	end

	table.sort(counters, function (a, b)
		return a[1] < b[1]
	end)

	summary.counters = counters

	if phase ~= "menu" and phase ~= "loading" and summary.p50 ~= nil and n >= 10 then
		self.medianFrameMs = summary.p50
	end

	self.windowIndex = summary.index

	-- Whole-session totals; self.windows only keeps the last maxWindowsKept windows
	if phase == "play" and summary.fps ~= nil then
		self.playWindowCount = self.playWindowCount + 1
		self.playFpsSum = self.playFpsSum + summary.fps

		if summary.low1 ~= nil and (self.playWorstLow == nil or summary.low1 < self.playWorstLow) then
			self.playWorstLow = summary.low1
		end
	end

	local windows = self.windows

	windows[#windows + 1] = summary

	if #windows > self.config.maxWindowsKept then
		table.remove(windows, 1)
	end

	-- Summarizing and printing happens in this frame; keep it out of the frame statistics.
	self.selfInducedFrame = self.frameNo

	if self.config.logWindows then
		for i, line in ipairs(self:formatWindow(summary)) do
			if i == 1 or self.config.logWindowDetails then
				log("%s", line)
			end
		end
	end

	self:_rollScopeWindow()
	self:_rollJitWindow()
	self:_newWindow()
end

---------------------------------------------------------------------------
-- Markers (F6)
---------------------------------------------------------------------------
function PerfRecorder:addMarker()
	self.markerCount = self.markerCount + 1

	local world = self:snapshotWorld(true)
	local recent = {}

	self:forEachHistory(self.config.frameHistory, function (frame, ms, lua, out)
		recent[#recent + 1] = { ms, lua, out }
	end)

	-- The last 5 seconds, newest first: histogram and the slowest frames (seconds before the marker)
	local buckets = { 0, 0, 0, 0, 0 }
	local slow = {}
	local count, sum, slowest, before = 0, 0, 0, 0

	for i = #recent, 1, -1 do
		if before >= 5000 then
			break
		end

		local r = recent[i]
		local ms = r[1]
		local bucket = ms < 20 and 1 or ms < 33.4 and 2 or ms < 50 and 3 or ms < 100 and 4 or 5

		buckets[bucket] = buckets[bucket] + 1
		count = count + 1
		sum = sum + ms
		slowest = math.max(slowest, ms)
		slow[#slow + 1] = { ms, before / 1000, r[2] }
		before = before + ms
	end

	table.sort(slow, function (a, b)
		return a[1] > b[1]
	end)

	local slowList = {}

	for i = 1, math.min(8, #slow) do
		slowList[#slowList + 1] = string.format("%sms@-%ss(lua %s)", fmt(slow[i][1], 0), fmt(slow[i][2], 1), fmt(slow[i][3], 0))
	end

	local scopes = {}

	for _, entry in ipairs(self.topN(self.scopeWindow, self.config.topScopes, 0)) do
		scopes[#scopes + 1] = string.format("%s=%s", entry[1], fmt(entry[2] / math.max(#self.win.frameMs, 1), 2))
	end

	local lines = {
		string.format("MARKER %d at %s session=%ss: last %d frames avg %s ms (%s fps), slowest %s ms",
			self.markerCount, os.date("%H:%M:%S"), fmt(self.sessionSeconds, 0), count, fmt(count > 0 and sum / count or nil), fmt(sum > 0 and 1000 * count / sum or nil), fmt(slowest)),
		string.format("MARKER %d frames <20ms:%d 20-33:%d 33-50:%d 50-100:%d >100:%d | slowest: %s",
			self.markerCount, buckets[1], buckets[2], buckets[3], buckets[4], buckets[5], table.concat(slowList, " ")),
		string.format("MARKER %d scopes this window (ms/frame): %s", self.markerCount, table.concat(scopes, ", ")),
		string.format("MARKER %d world %s", self.markerCount, PerfRecorder.formatWorld(world)),
	}

	for _, line in ipairs(lines) do
		log("%s", line)
	end

	self:addEvent("marker", table.concat(lines, " | "), true)
	self:showMessage(string.format("Performance marker %d recorded", self.markerCount))
end
