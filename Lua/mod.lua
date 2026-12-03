---@type ContentManager_Mod
return {
	title			= "PerformanceRecorder",
	version			= "1.0",
	description		= "Records where frame time goes (Lua vs engine, the game's trace scopes, train updates, LuaJIT flushes/aborts, GC) and logs hitches with the world state, for performance reports to the developers. F6 = marker, Shift + F6 = save report.",
	author			= "David Sn",
	targetGame		= "SubwaySim2",

	scripts			= {
		-- Settings (loads first, the core reads them while loading)
		"Settings.lua",

		-- Recorder (PerfRecorder.lua is the core, the other files extend it)
		"PerfRecorder/PerfRecorder.lua",
		"PerfRecorder/PerfRecorder_Scopes.lua",
		"PerfRecorder/PerfRecorder_Jit.lua",
		"PerfRecorder/PerfRecorder_World.lua",
		"PerfRecorder/PerfRecorder_Frames.lua",
		"PerfRecorder/PerfRecorder_Report.lua",

		"InputMapper.lua",

		-- Probes on base game functions
		"Patches/PerfRecorder_PatchTraceScopes.lua",
		"Patches/PerfRecorder_PatchTrainComposition.lua",
		"Patches/PerfRecorder_PatchScenario.lua",
	},
};
