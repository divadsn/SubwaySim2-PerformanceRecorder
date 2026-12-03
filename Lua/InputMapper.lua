--
--
-- PerformanceRecorder
-- Module InputMapper.lua
--
-- Hotkeys, polled at the start of every frame (PerfRecorder/PerfRecorder_Frames.lua):
--   F6          marker: "it stutters / gets slow here" (logs the last seconds in detail)
--   Shift + F6  save the report file now
--
-- F6 is not bound by the game (F7 hides the UI, F8 is the driver's view settings, F10 a screenshot).
--
--
-- Author:	David Sn
-- Date:	03/12/2026
--
--

local keyDown = PerfRecorder.keyDown
local keyHeld = PerfRecorder.keyHeld

function PerfRecorder:_handleHotkeys()
	if not keyDown(self.config.markerKey) then
		return
	end

	-- The marker / save work happens in this frame; do not count it as a hitch.
	self.selfInducedFrame = self.frameNo

	if keyHeld(self.config.modifierKey) then
		self:closeWindow()

		if self:saveReport("manual") then
			self:showMessage("Performance report saved: " .. self.reportName .. ".lua")
		else
			self:showMessage("Performance report could not be saved, see log.txt")
		end

		return
	end

	self:addMarker()
end
