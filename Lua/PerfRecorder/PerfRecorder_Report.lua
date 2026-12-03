--
--
-- PerformanceRecorder
-- Module PerfRecorder_Report.lua
--
-- Output:
--   * log.txt lines, prefixed "[PerfRecorder]":
--       SESSION / SETTINGS  once per scenario start
--       WINDOW              one summary per window (default 10 s), followed by SCOPES and WORLD
--       HITCH               a long frame with what happened in it
--       MARKER              the player pressed F6
--       EVENT               scenario start/end, saves, ...
--   * the report file Documents/My Games/SubwaySim 2/PerfRecorder_<date>_<time>.lua, written with the
--     game's File.saveSettings. It is a Lua file that returns { format, text, csv }: `text` is the
--     readable report, `csv` has one row per window for spreadsheets/plots.
--
-- log.txt is overwritten when the game starts, the report file is kept.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

local fmt = PerfRecorder.fmt
local log = PerfRecorder.log

---------------------------------------------------------------------------
-- Lines
---------------------------------------------------------------------------
function PerfRecorder:formatWindow(s)
	local lines = {}

	lines[#lines + 1] = string.format(
		"WINDOW %d %s t=%ss %s | fps=%s frame ms p50=%s p95=%s p99=%s max=%s 1%%low=%sfps | lua=%s out=%s scenario=%s probe=%s ms/frame | hitches=%d | heap=%sMB (%s-%s) alloc>=%sMB/s gc=%d | jit start=%d stop=%d abort=%d flush=%d rec=%sms | trains +%d -%d camJumps=%d",
		s.index, s.phase, fmt(s.startSession, 0), s.startWall,
		fmt(s.fps), fmt(s.p50), fmt(s.p95), fmt(s.p99), fmt(s.max), fmt(s.low1),
		fmt(s.luaMs, 2), fmt(s.outMs, 2), fmt(s.scenarioMs, 2), fmt(s.probeMs, 2),
		s.hitches,
		fmt(s.heapMB), fmt(s.heapMinMB), fmt(s.heapMaxMB), fmt(s.allocMBs, 2), s.gcCycles,
		s.jitStart, s.jitStop, s.jitAbort, s.jitFlush, fmt(s.jitRecordMs),
		s.trainsSpawned, s.trainsRemoved, s.cameraJumps)

	if #s.scopes > 0 then
		local parts = {}

		for _, scope in ipairs(s.scopes) do
			-- name=ms/frame (calls/frame, max ms of one call)
			parts[#parts + 1] = string.format("%s=%s (%sx, max %s)", scope[1], fmt(scope[2], 2), fmt(scope[3], 1), fmt(scope[4], 1))
		end

		lines[#lines + 1] = string.format("SCOPES %d ms/frame: %s", s.index, table.concat(parts, ", "))
	end

	if #s.counters > 0 then
		local parts = {}

		for _, counter in ipairs(s.counters) do
			parts[#parts + 1] = string.format("%s=%s", counter[1], fmt(counter[2], 2))
		end

		lines[#lines + 1] = string.format("COUNTERS %d per frame: %s", s.index, table.concat(parts, ", "))
	end

	lines[#lines + 1] = string.format("WORLD %d %s", s.index, PerfRecorder.formatWorld(s.world))

	return lines
end

function PerfRecorder:formatHitch(h)
	local scopes = {}

	for _, entry in ipairs(h.scopes or {}) do
		scopes[#scopes + 1] = string.format("%s=%s", entry[1], fmt(entry[2], 1))
	end

	return {
		string.format("HITCH %d frame=%d t=%ss %s: %s ms (median %s) lua=%s out=%s scenario=%s | %s",
			h.index, h.frame, fmt(h.session, 1), h.wallClock, fmt(h.frameMs), fmt(h.baselineMs),
			fmt(h.luaMs), fmt(h.outMs), fmt(h.scenarioMs), h.verdict),
		string.format("HITCH %d detail: scopes(ms) %s | heap %+dKB gcCycle=%s | jit start=%d stop=%d abort=%d flush=%d rec=%sms | trains %+d camJump=%sm streamingDone=%s",
			h.index, #scopes > 0 and table.concat(scopes, ", ") or "-",
			math.floor(h.heapDeltaKB + 0.5), tostring(h.gcCycle),
			h.jitStart, h.jitStop, h.jitAbort, h.jitFlush, fmt(h.jitRecordMs),
			h.trainDelta, fmt(h.cameraJump, 0), tostring(h.streamingDone)),
		string.format("HITCH %d world %s", h.index, PerfRecorder.formatWorld(h.world or {})),
	}
end

---------------------------------------------------------------------------
-- CSV (one row per window)
---------------------------------------------------------------------------
local CSV_COLUMNS = {
	{ "window", "index" }, { "phase", "phase" }, { "t_s", "startSession" }, { "wall", "startWall" }, { "seconds", "seconds" },
	{ "frames", "frames" }, { "fps", "fps" }, { "p50_ms", "p50" }, { "p95_ms", "p95" }, { "p99_ms", "p99" }, { "max_ms", "max" },
	{ "low1_fps", "low1" }, { "lua_ms", "luaMs" }, { "out_ms", "outMs" }, { "scenario_ms", "scenarioMs" }, { "probe_ms", "probeMs" },
	{ "hitches", "hitches" }, { "heap_mb", "heapMB" }, { "alloc_mb_s", "allocMBs" }, { "gc_cycles", "gcCycles" },
	{ "jit_start", "jitStart" }, { "jit_stop", "jitStop" }, { "jit_abort", "jitAbort" }, { "jit_flush", "jitFlush" }, { "jit_rec_ms", "jitRecordMs" },
	{ "trains_spawned", "trainsSpawned" }, { "trains_removed", "trainsRemoved" }, { "camera_jumps", "cameraJumps" },
}

local CSV_WORLD = { "map", "daytime", "timescale", "weather", "trains", "trainsVisible", "trainsVirtual", "vehicles", "passengersStation", "passengersVehicle", "playerKmh", "camera" }

local function csvValue(value)
	if type(value) == "number" then
		if math.floor(value) == value then
			return tostring(value)
		end

		return string.format("%.3f", value)
	end

	if value == nil then
		return ""
	end

	return "\"" .. tostring(value):gsub("\"", "'") .. "\""
end

function PerfRecorder:buildCsv()
	local header = {}

	for _, column in ipairs(CSV_COLUMNS) do
		header[#header + 1] = column[1]
	end

	for _, key in ipairs(CSV_WORLD) do
		header[#header + 1] = key
	end

	header[#header + 1] = "top_scopes"

	local rows = { table.concat(header, ",") }

	for _, s in ipairs(self.windows) do
		local row = {}

		for _, column in ipairs(CSV_COLUMNS) do
			row[#row + 1] = csvValue(s[column[2]])
		end

		for _, key in ipairs(CSV_WORLD) do
			row[#row + 1] = csvValue(s.world[key])
		end

		local scopes = {}

		for _, scope in ipairs(s.scopes) do
			scopes[#scopes + 1] = scope[1] .. "=" .. fmt(scope[2], 2)
		end

		row[#row + 1] = csvValue(table.concat(scopes, "; "))
		rows[#rows + 1] = table.concat(row, ",")
	end

	return table.concat(rows, "\n")
end

---------------------------------------------------------------------------
-- Readable report
---------------------------------------------------------------------------
function PerfRecorder:buildText(reason)
	local lines = {}
	local function add(fmtString, ...)
		lines[#lines + 1] = string.format(fmtString, ...)
	end

	add("SubwaySim 2 performance report (PerformanceRecorder %s)", self.VERSION)
	add("written %s (%s), session time %ss, frames %d", os.date("%Y-%m-%d %H:%M:%S"), reason, fmt(self.sessionSeconds, 0), self.frameNo)
	add("")
	add("== Session ==")

	for _, line in ipairs(self:describeSession()) do
		add("%s", line)
	end

	add("")
	add("== Settings ==")

	for _, line in ipairs(self:describeSettings()) do
		add("%s", line)
	end

	-- Totals over the whole session (self.windows keeps only the last maxWindowsKept windows)
	local plays = self.playWindowCount or 0

	add("")
	add("== Overview ==")
	add("windows: %d (%d play), mean of play window fps: %s, worst 1%% low: %s fps, hitches: %d, markers: %d, recorder errors: %d",
		self.windowIndex, plays, fmt(plays > 0 and self.playFpsSum / plays or nil), fmt(self.playWorstLow), self.hitchCount, self.markerCount, self.errorCount or 0)

	if #self.windows < self.windowIndex or #self.hitches < self.hitchCount then
		add("kept in this file: last %d of %d windows, last %d of %d hitches (older ones were dropped)", #self.windows, self.windowIndex, #self.hitches, self.hitchCount)
	end

	local jit = self.jitSession

	add("jit totals: start=%d stop=%d abort=%d flush=%d side=%d recording=%sms", jit.start, jit.stop, jit.abort, jit.flush, jit.side, fmt(jit.recordMs))

	-- Session scope totals (the current window is not rolled in yet, add it)
	local totals = {}

	for name, s in pairs(self.scopeSession) do
		totals[name] = { s[1], s[2], s[3] }
	end

	for name, w in pairs(self.scopeWindow) do
		local t = totals[name] or { 0, 0, 0 }

		t[1], t[2], t[3] = t[1] + w[1], t[2] + w[2], math.max(t[3], w[3])
		totals[name] = t
	end

	add("")
	add("== Scopes, whole recording (inclusive; total ms, calls, max ms of one call, ms per frame) ==")

	for _, entry in ipairs(self.topN(totals, 60, 0)) do
		local t = totals[entry[1]]

		add("%-60s %12s ms %10d calls  max %8s ms  %8s ms/frame", entry[1], fmt(t[2], 0), t[1], fmt(t[3], 1), fmt(t[2] / math.max(self.frameNo, 1), 3))
	end

	add("")
	add("== Counters, whole recording ==")

	for name, value in pairs(self.counterSession) do
		add("%s: %d", name, value + (self.counterWindow[name] or 0))
	end

	for name, value in pairs(self.counterWindow) do
		if self.counterSession[name] == nil then
			add("%s: %d", name, value)
		end
	end

	add("")
	add("== LuaJIT aborts by error code (codes as in lj_traceerr.h of the shipped LuaJIT) ==")

	local codes = {}

	for code, count in pairs(self.jitAbortCodesSession) do
		codes[code] = count
	end

	for code, count in pairs(self.jitAbortCodesWindow) do
		codes[code] = (codes[code] or 0) + count
	end

	for _, entry in ipairs(self.topN(codes, 40, 0)) do
		add("code %s: %d", tostring(entry[1]), entry[2])
	end

	add("")
	add("== LuaJIT top abort sites (location, count, code, info) ==")

	for _, site in ipairs(self:getTopAbortSites(40)) do
		add("%s  x%d  code %s  %s", site[1], site[2], tostring(site[3]), site[4])
	end

	add("")
	local maxTraces = PerfRecorder.getGameJitLimits()

	add("== LuaJIT flushes (session s, frame, peak trace number before the flush, traces compiled since the previous flush) ==")
	add("peak close to maxtrace (%s requested by the game) hints at trace slots running out, far below at the machine-code budget", tostring(maxTraces or 1000))

	for _, modName in ipairs({ "Sws2JitCacheStandalone", "Sws2JitCacheExperiment" }) do
		if self:isModLoaded(modName) then
			add("note: mod %s overrides the JIT limits, so the effective maxtrace is the peak below, not the game's value", modName)
		end
	end

	for _, flush in ipairs(self.jitFlushes) do
		add("t=%ss frame=%d peakTrace=%s compiled=%s", fmt(flush.session, 1), flush.frame, tostring(flush.peakTrace), tostring(flush.compiledSinceFlush))
	end

	if #self.jitFlushes == 0 then
		add("none")
	end

	add("")
	add("== Events ==")

	for _, event in ipairs(self.events) do
		add("%s t=%ss frame=%d %s: %s", event.wallClock, fmt(event.session, 1), event.frame, event.kind, tostring(event.text))
	end

	add("")
	add("== Hitches ==")

	for _, h in ipairs(self.hitches) do
		for _, line in ipairs(self:formatHitch(h)) do
			add("%s", line)
		end
	end

	add("")
	local windows = self.windows
	local first = math.max(1, #windows - self.config.maxWindowsInText + 1)

	add("== Windows (last %d of %d, all windows are in the CSV) ==", #windows - first + 1, #windows)

	for i = first, #windows do
		local s = windows[i]

		for _, line in ipairs(self:formatWindow(s)) do
			add("%s", line)
		end
	end

	return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Save
---------------------------------------------------------------------------
-- A long bracket that does not occur in the text.
local function longString(text)
	local level = 1

	while text:find("]" .. string.rep("=", level) .. "]", 1, true) do
		level = level + 1
	end

	local eq = string.rep("=", level)

	return "[" .. eq .. "[\n" .. text .. "]" .. eq .. "]"
end

function PerfRecorder:saveReport(reason)
	if #self.windows == 0 and #self.hitches == 0 then
		return false
	end

	-- Writing takes time; the frame it happens in is not counted (and not reported as a hitch).
	self.selfInducedFrame = self.frameNo

	local ok, result = pcall(function ()
		local data = "return {\n"
			.. "\tformat = \"" .. self.REPORT_FORMAT .. "\",\n"
			.. "\ttext = " .. longString(self:buildText(reason)) .. ",\n"
			.. "\tcsv = " .. longString(self:buildCsv()) .. ",\n"
			.. "};\n"

		return File.saveSettings(self.reportName, data)
	end)

	if ok and result ~= false then
		self:addEvent("save", string.format("report %s.lua written (%s)", self.reportName, reason))

		return true
	end

	self:addEvent("save", string.format("report %s could not be written (%s): %s", self.reportName, reason, tostring(result)))

	return false
end
