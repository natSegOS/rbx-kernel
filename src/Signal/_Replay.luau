--!strict

local Scheduler = require(script.Parent.Parent.Scheduler)
local ErrorHandler = require(script.Parent.Parent.ErrorHandler)

local Records = require(script.Parent._Records)
local Types = require(script.Parent._Types)

local Replay = {}

type ListenerEntry = Types.ListenerEntry
type ReplayEntry = Types.ReplayEntry
type SignalRecord = Types.SignalRecord


function Replay.removeExpiredTimeReplayEntries(signalRecord: SignalRecord): ()
	local replayBuffer = signalRecord.ReplayBuffer

	if replayBuffer == nil then
		return
	end

	local currentTime = Scheduler.Now()
	local replayWindow = signalRecord.ReplayTimeWindow
	local replayIndex = 1

	while replayIndex <= #replayBuffer do
		if currentTime - replayBuffer[replayIndex].Timestamp > replayWindow then
			table.remove(replayBuffer, replayIndex)
		else
			replayIndex += 1
		end
	end
end

function Replay.storePayloadForActiveReplayPolicy(signalRecord: SignalRecord, payload: any): ()
	local replayPolicy = signalRecord.ReplayPolicy

	if replayPolicy == nil then
		return
	end

	local replayEntry: ReplayEntry = {
		Value = payload,
		Timestamp = Scheduler.Now(),
	}

	Records.appendToReplayBuffer(signalRecord, replayEntry)

	local replayBuffer = signalRecord.ReplayBuffer :: { ReplayEntry }

	if replayPolicy == "Count" then
		while #replayBuffer > signalRecord.ReplayCountLimit do
			table.remove(replayBuffer, 1)
		end
	else
		Replay.removeExpiredTimeReplayEntries(signalRecord)
	end
end

function Replay.scheduleReplayForNewListener(signalRecord: SignalRecord, listenerEntry: ListenerEntry): ()
	if signalRecord.ReplayPolicy == nil then
		return
	end

	if signalRecord.ReplayPolicy == "Time" then
		Replay.removeExpiredTimeReplayEntries(signalRecord)
	end

	local replayBuffer = signalRecord.ReplayBuffer

	if replayBuffer == nil or #replayBuffer == 0 then
		return
	end

	for _, replayEntry in replayBuffer do
		local replayedPayload = replayEntry.Value

		Scheduler.Defer(function()
			if listenerEntry.Connected then
				ErrorHandler.Protect(function()
					listenerEntry.Fn(replayedPayload)
				end, "Signal", "Replay")
			end
		end)
	end
end


return table.freeze(Replay)

