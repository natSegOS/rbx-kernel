--!strict

local Connection = require(script.Parent.Parent.Connection)
local Scheduler = require(script.Parent.Parent.Scheduler)
local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Types = require(script.Parent._Types)

local Records = {}

type ListenerEntry = Types.ListenerEntry
type WaiterEntry = Types.WaiterEntry
type ReplayEntry = Types.ReplayEntry
type SignalRecord = Types.SignalRecord


local signalRecordsByHandle: { [any]: SignalRecord } =
	setmetatable({}, { __mode = "k" }) :: any


function Records.getSignalRecord(signalHandle: any): SignalRecord?
	return signalRecordsByHandle[signalHandle]
end

function Records.getLiveSignalRecordOrError(signalHandle: any, usageErrorMessage: string): SignalRecord
	local signalRecord = signalRecordsByHandle[signalHandle]

	if signalRecord == nil or signalRecord.Destroyed then
		return ErrorHandler.RaiseUsageError(usageErrorMessage)
	end

	return signalRecord
end

function Records.valueIsSignalHandle(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end

	return signalRecordsByHandle[value :: any] ~= nil
end

function Records.valueIsLiveSignalHandle(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end

	local signalRecord = signalRecordsByHandle[value :: any]

	return signalRecord ~= nil and not signalRecord.Destroyed
end

function Records.createSignalHandle(meta: { [string]: any }, isNeverSignal: boolean): any
	local signalHandle = setmetatable({}, meta)

	signalRecordsByHandle[signalHandle] = {
		Destroyed = false,
		IsNever = isNeverSignal,

		Listeners = nil,
		FireDepth = 0,
		Waiters = nil,

		ReplayPolicy = nil,
		ReplayCountLimit = 0,
		ReplayTimeWindow = 0,
		ReplayBuffer = nil,

		CleanupCallbacks = nil,
		TimerHandles = nil,
	}

	return signalHandle
end


-- ── Lazy-append helpers ───────────────────────────────────────────────────────

function Records.appendToListeners(signalRecord: SignalRecord, entry: ListenerEntry): ()
	local listeners = signalRecord.Listeners :: {ListenerEntry}

	if listeners == nil then
		listeners = {}
		signalRecord.Listeners = listeners
	end

	table.insert(listeners, entry)
end

function Records.appendToWaiters(signalRecord: SignalRecord, entry: WaiterEntry): ()
	local waiters = signalRecord.Waiters :: {WaiterEntry}

	if waiters == nil then
		waiters = {}
		signalRecord.Waiters = waiters
	end

	table.insert(waiters, entry)
end

function Records.appendToReplayBuffer(signalRecord: SignalRecord, entry: ReplayEntry): ()
	local replayBuffer = signalRecord.ReplayBuffer :: {ReplayEntry}

	if replayBuffer == nil then
		replayBuffer = {}
		signalRecord.ReplayBuffer = replayBuffer
	end

	table.insert(replayBuffer, entry)
end

function Records.appendToCleanupCallbacks(signalRecord: SignalRecord, callback: () -> ()): ()
	local callbacks = signalRecord.CleanupCallbacks :: {() -> ()}

	if callbacks == nil then
		callbacks = {}
		signalRecord.CleanupCallbacks = callbacks
	end

	table.insert(callbacks, callback)
end

function Records.appendToTimerHandles(signalRecord: SignalRecord, handle: unknown): ()
	local handles = signalRecord.TimerHandles :: {unknown}

	if handles == nil then
		handles = {}
		signalRecord.TimerHandles = handles
	end

	table.insert(handles, handle)
end


-- ── Core operations ───────────────────────────────────────────────────────────

function Records.compactDisconnectedListenersWhenSafe(signalRecord: SignalRecord): ()
	if signalRecord.FireDepth > 0 then
		return
	end

	local listeners = signalRecord.Listeners

	if listeners == nil then
		return
	end

	local connectedListeners: { ListenerEntry } = {}

	for _, listenerEntry in listeners do
		if listenerEntry.Connected then
			table.insert(connectedListeners, listenerEntry)
		end
	end

	signalRecord.Listeners = if #connectedListeners > 0 then connectedListeners else nil
end

function Records.createConnectionForListener(signalRecord: SignalRecord, listenerEntry: ListenerEntry): Connection.Connection
	return Connection.New(function()
		listenerEntry.Connected = false
		Records.compactDisconnectedListenersWhenSafe(signalRecord)
	end)
end

function Records.attachCleanupCallback(signalHandle: any, cleanupCallback: () -> ()): ()
	local signalRecord = signalRecordsByHandle[signalHandle]

	if signalRecord == nil or signalRecord.Destroyed then
		ErrorHandler.Protect(cleanupCallback, "Signal", "Cleanup")
		return
	end

	Records.appendToCleanupCallbacks(signalRecord, cleanupCallback)
end

function Records.attachTimerHandle(signalHandle: any, timerHandle: unknown): ()
	local signalRecord = signalRecordsByHandle[signalHandle]

	if signalRecord == nil or signalRecord.Destroyed then
		Scheduler.Cancel(timerHandle)
		return
	end

	Records.appendToTimerHandles(signalRecord, timerHandle)
end

function Records.clearTimerHandles(signalRecord: SignalRecord): ()
	local handles = signalRecord.TimerHandles

	if handles == nil then
		return
	end

	for _, timerHandle in handles do
		Scheduler.Cancel(timerHandle)
	end

	signalRecord.TimerHandles = nil
end


function Records.connectDerivedSignal(sourceSignal: any, derivedSignal: any, listener: (unknown) -> ()): ListenerEntry
	local sourceRecord = Records.getLiveSignalRecordOrError(sourceSignal, "Signal: source signal is destroyed")
	local derivedRecord = Records.getLiveSignalRecordOrError(derivedSignal, "Signal: derived signal is destroyed")

	local listenerEntry: ListenerEntry = {
		Connected = true,
		Fn = listener,
	}

	Records.appendToListeners(sourceRecord, listenerEntry)

	Records.appendToCleanupCallbacks(sourceRecord, function()
		if not derivedRecord.Destroyed then
			derivedSignal:Destroy()
		end
	end)

	Records.appendToCleanupCallbacks(derivedRecord, function()
		listenerEntry.Connected = false
		Records.compactDisconnectedListenersWhenSafe(sourceRecord)
	end)

	return listenerEntry
end


return table.freeze(Records)

