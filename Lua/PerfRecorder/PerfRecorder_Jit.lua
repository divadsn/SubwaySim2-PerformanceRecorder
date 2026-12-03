--
--
-- PerformanceRecorder
-- Module PerfRecorder_Jit.lua
--
-- LuaJIT trace events through the documented jit.attach(handler, "trace"):
--   start   a trace starts recording (root or side trace)
--   stop    a trace was compiled
--   abort   recording was aborted (error code + info, function and bytecode position)
--   flush   the whole trace cache was flushed; every hot path has to be recorded again
--
-- Background (subwaysim2-performance study): with the default limits (512 KiB machine code,
-- 1000 traces) sampled trace counts repeatedly collapsed, consistent with whole-cache flushes.
-- The December 2026 beta raised the limits in main.lua (8000 traces, 16 MiB). Flushes are counted
-- directly here, so it shows whether they still happen. The highest trace number seen before a flush is recorded:
-- close to maxtrace hints at trace-slot exhaustion, far below it at the machine-code budget.
-- That is a hint, LuaJIT does not report the flush reason.
--
-- "Recording" time is start -> stop/abort. Recording runs the traced code in the interpreter
-- with the recorder on, so it is an upper bound for compile cost, not pure compiler time.
--
-- The handler runs inside the VM and must stay small: counters only, abort sites are kept as
-- (function, bytecode position) and resolved to source:line only when a report is written.
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

local clock = PerfRecorder.clock

-- Per frame / per window / per session counters: start, stop, abort, flush, side traces, recording ms
local function newCounters()
	return { start = 0, stop = 0, abort = 0, flush = 0, side = 0, recordMs = 0 }
end

PerfRecorder.jitFrame = newCounters()
PerfRecorder.jitWindow = newCounters()
PerfRecorder.jitSession = newCounters()
PerfRecorder.jitAbortCodesWindow = {}  -- code -> count
PerfRecorder.jitAbortCodesSession = {} -- code -> count
PerfRecorder.jitAbortSites = setmetatable({}, { __mode = "k" }) -- func -> { [pc] = { count, code, info } }
PerfRecorder.jitFlushes = {}           -- { frame, session, peakTrace, compiledSinceFlush }
PerfRecorder.jitPeakTrace = 0
PerfRecorder.jitCompiledSinceFlush = 0

local jitFrame = PerfRecorder.jitFrame
local jitWindow = PerfRecorder.jitWindow
local abortCodesWindow = PerfRecorder.jitAbortCodesWindow
local abortSites = PerfRecorder.jitAbortSites
local recordStart = nil

local function onTrace(what, tr, func, pc, otr, oex)
	if what == "start" then
		recordStart = clock()
		jitFrame.start = jitFrame.start + 1

		if otr ~= nil and otr ~= 0 then
			jitFrame.side = jitFrame.side + 1
		end

		if type(tr) == "number" and tr > PerfRecorder.jitPeakTrace then
			PerfRecorder.jitPeakTrace = tr
		end
	elseif what == "stop" then
		jitFrame.stop = jitFrame.stop + 1
		PerfRecorder.jitCompiledSinceFlush = PerfRecorder.jitCompiledSinceFlush + 1

		if recordStart ~= nil then
			jitFrame.recordMs = jitFrame.recordMs + (clock() - recordStart)
			recordStart = nil
		end
	elseif what == "abort" then
		jitFrame.abort = jitFrame.abort + 1

		if recordStart ~= nil then
			jitFrame.recordMs = jitFrame.recordMs + (clock() - recordStart)
			recordStart = nil
		end

		local code = type(otr) == "number" and otr or -1

		abortCodesWindow[code] = (abortCodesWindow[code] or 0) + 1

		if func ~= nil and type(pc) == "number" then
			local sites = abortSites[func]

			if sites == nil then
				sites = {}
				abortSites[func] = sites
			end

			local site = sites[pc]

			if site == nil then
				sites[pc] = { 1, code, oex }
			else
				site[1] = site[1] + 1
			end
		end
	elseif what == "flush" then
		jitFrame.flush = jitFrame.flush + 1
		recordStart = nil

		local flushes = PerfRecorder.jitFlushes

		if #flushes < 2000 then
			flushes[#flushes + 1] = {
				frame = PerfRecorder.frameNo,
				session = PerfRecorder.sessionSeconds,
				peakTrace = PerfRecorder.jitPeakTrace,
				compiledSinceFlush = PerfRecorder.jitCompiledSinceFlush,
			}
		end

		PerfRecorder.jitPeakTrace = 0
		PerfRecorder.jitCompiledSinceFlush = 0
	end
end

---------------------------------------------------------------------------
-- Frame / window bookkeeping
---------------------------------------------------------------------------
function PerfRecorder:_rollJitFrame()
	for key, value in pairs(jitFrame) do
		jitWindow[key] = jitWindow[key] + value
		jitFrame[key] = 0
	end
end

function PerfRecorder:_rollJitWindow()
	local session = self.jitSession

	for key, value in pairs(jitWindow) do
		session[key] = session[key] + value
		jitWindow[key] = 0
	end

	for code, count in pairs(abortCodesWindow) do
		self.jitAbortCodesSession[code] = (self.jitAbortCodesSession[code] or 0) + count
		abortCodesWindow[code] = nil
	end
end

---------------------------------------------------------------------------
-- Runtime description and abort sites
---------------------------------------------------------------------------
-- The limits main.lua passes to jit.opt.start (globals, nil in builds before December 2026).
-- LuaJIT offers no way to read the live values back; a mod may have changed them afterwards.
function PerfRecorder.getGameJitLimits()
	local maxTraces = type(JIT_MAX_TRACES) == "number" and JIT_MAX_TRACES or nil
	local maxMcode = type(JIT_MAX_MCODE_KB) == "number" and JIT_MAX_MCODE_KB or nil

	return maxTraces, maxMcode
end

-- jit.util is a built-in LuaJIT module (read-only introspection). Mods cannot require() it,
-- so it is taken from package.loaded or its built-in preload function, if present.
function PerfRecorder:_getJitUtil()
	if self.jitUtil ~= nil or not self.config.jitAbortLocations then
		return self.jitUtil or nil
	end

	self.jitUtil = false

	local pkg = package

	if type(pkg) ~= "table" then
		return nil
	end

	local loaded = type(pkg.loaded) == "table" and pkg.loaded["jit.util"] or nil

	if type(loaded) == "table" then
		self.jitUtil = loaded
	else
		local loader = type(pkg.preload) == "table" and pkg.preload["jit.util"] or nil

		if type(loader) == "function" then
			local ok, module = pcall(loader, "jit.util")

			if ok and type(module) == "table" then
				self.jitUtil = module
			end
		end
	end

	return self.jitUtil or nil
end

function PerfRecorder:describeJit()
	if type(jit) ~= "table" then
		return "jit table not available"
	end

	local parts = { tostring(jit.version), tostring(jit.os) .. "/" .. tostring(jit.arch) }

	if type(jit.status) == "function" then
		local status = { pcall(jit.status) }

		if status[1] then
			parts[#parts + 1] = status[2] and "JIT on" or "JIT OFF"
			parts[#parts + 1] = "flags: " .. table.concat(status, " ", 3)
		end
	end

	-- Since the December 2026 beta, main.lua requests its own limits (JIT_MAX_TRACES / JIT_MAX_MCODE_KB).
	local maxTraces, maxMcode = PerfRecorder.getGameJitLimits()

	if maxTraces ~= nil or maxMcode ~= nil then
		parts[#parts + 1] = string.format("game requests maxtrace=%s maxmcode=%s KiB", tostring(maxTraces), tostring(maxMcode))
	else
		parts[#parts + 1] = "game requests no JIT limits (LuaJIT defaults maxtrace=1000 maxmcode=512 KiB unless a mod changes them)"
	end

	-- The JIT cache experiment mods change maxmcode/maxtrace after the game, which changes the results
	-- (with the game's own 8000 traces, the experiment's 4000 is a reduction).
	for _, modName in ipairs({ "Sws2JitCacheStandalone", "Sws2JitCacheExperiment" }) do
		if self:isModLoaded(modName) then
			parts[#parts + 1] = "JIT LIMITS OVERRIDDEN BY MOD " .. modName .. " (see its log line for the values)"
		end
	end

	parts[#parts + 1] = "trace events: " .. (self.jitAttached and "on" or ("off (" .. tostring(self.jitAttachError or "disabled") .. ")"))

	return table.concat(parts, ", ")
end

-- Returns { { location, count, code, info }, ... } sorted by count.
function PerfRecorder:getTopAbortSites(n)
	local util = self:_getJitUtil()
	local list = {}

	for func, sites in pairs(abortSites) do
		for pc, site in pairs(sites) do
			local location = "?"

			if util ~= nil and type(util.funcinfo) == "function" then
				local ok, info = pcall(util.funcinfo, func, pc)

				if ok and type(info) == "table" then
					location = tostring(info.source or info.loc or "?") .. ":" .. tostring(info.currentline or info.linedefined or "?")
				end
			end

			list[#list + 1] = { location, site[1], site[2], tostring(site[3]) }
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

---------------------------------------------------------------------------
-- Attach
---------------------------------------------------------------------------
function PerfRecorder:_attachJit()
	if self.jitAttached or not self.config.jitEvents then
		return
	end

	if type(jit) ~= "table" or type(jit.attach) ~= "function" then
		self.jitAttachError = "jit.attach not available"

		return
	end

	-- Detach a handler of an earlier load of this file first (jit.attach(handler) without event).
	if PerfRecorder._jitHandler ~= nil then
		pcall(jit.attach, PerfRecorder._jitHandler)
	end

	local ok, err = pcall(jit.attach, onTrace, "trace")

	if ok then
		PerfRecorder._jitHandler = onTrace
		self.jitAttached = true
	else
		self.jitAttachError = tostring(err)
	end
end

PerfRecorder:_attachJit()
