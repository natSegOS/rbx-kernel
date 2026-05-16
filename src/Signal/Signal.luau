--!strict

local ErrorHandler = require(script.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Scheduler)

local Combinators = require(script._Combinators)
local Operators = require(script._Operators)
local Records = require(script._Records)
local Replay = require(script._Replay)
local Types = require(script._Types)
local Validation = require(script._Validation)


export type ReplayPolicy = Types.ReplayPolicy
export type ReplayPolicySet = Types.ReplayPolicySet
export type ThrottleOptions = Types.ThrottleOptions
export type SequenceOptions = Types.SequenceOptions
export type SequenceResult = Types.SequenceResult
export type BaseReadableSignal<Value> = Types.BaseReadableSignal<Value>
export type ReadableSignal<Value> = Types.ReadableSignal<Value>
export type Signal<Value> = Types.Signal<Value>
export type SignalModule = Types.SignalModule


type ListenerEntry = Types.ListenerEntry
type WaiterEntry = Types.WaiterEntry
type SignalRecord = Types.SignalRecord
type SignalMethods = Types.SignalMethods


-- ── Enum ──────────────────────────────────────────────────────────────────────

local countReplayPolicy: "Count" = "Count"
local timeReplayPolicy: "Time" = "Time"

local replayPolicyEnum: ReplayPolicySet = table.freeze({
	Count = countReplayPolicy,
	Time = timeReplayPolicy,
})


-- ── Module state ──────────────────────────────────────────────────────────────

local Signal = {} :: SignalModule
local signalMethods: SignalMethods = {}

Signal.ReplayPolicy = replayPolicyEnum


-- ── Core helpers ──────────────────────────────────────────────────────────────

function disconnectAllListeners(signalRecord: SignalRecord): ()
	for _, listenerEntry in signalRecord.Listeners do
		listenerEntry.Connected = false
	end

	if signalRecord.FireDepth == 0 then
		table.clear(signalRecord.Listeners)
	end
end

function resumeWaiterWithPayload(waiterThread: thread, payload: unknown): ()
	Scheduler.Defer(function()
		coroutine.resume(waiterThread, true, payload)
	end)
end

function resumeWaiterWithDestroyedError(waiterThread: thread): ()
	Scheduler.Defer(function()
		coroutine.resume(waiterThread, false, nil)
	end)
end

function runSignalCleanupCallbacks(signalRecord: SignalRecord): ()
	local cleanupCallbacks = table.clone(signalRecord.CleanupCallbacks)
	table.clear(signalRecord.CleanupCallbacks)

	for _, cleanupCallback in cleanupCallbacks do
		ErrorHandler.Protect(cleanupCallback, "Signal", "Cleanup")
	end
end


-- ── Timers ────────────────────────────────────────────────────────────────────

function createSignalThatFiresOnceAfterDelay(seconds: number): BaseReadableSignal<nil>
	local delaySeconds = Validation.ensureNonNegativeSeconds(seconds, "Signal.After: seconds must be non-negative")
	local signal = Signal.New()

	local timerHandle = Scheduler.Delay(delaySeconds, function()
		local signalRecord = Records.getSignalRecord(signal)

		if signalRecord == nil or signalRecord.Destroyed then
			return
		end

		signal:Fire(nil)
		signal:Destroy()
	end)

	Records.attachTimerHandle(signal, timerHandle)

	return signal
end

function createSignalThatFiresEveryInterval(seconds: number): BaseReadableSignal<nil>
	local intervalSeconds = Validation.ensurePositiveSeconds(seconds, "Signal.Every: seconds must be positive")
	local signal = Signal.New()
	local signalRecord = Records.getSignalRecord(signal)

	local function scheduleNextTick(): ()
		local timerHandle = Scheduler.Delay(intervalSeconds, function()
			local currentRecord = Records.getSignalRecord(signal)

			if currentRecord == nil or currentRecord.Destroyed then
				return
			end

			signal:Fire(nil)

			if not currentRecord.Destroyed then
				table.clear(currentRecord.TimerHandles)
				scheduleNextTick()
			end
		end)

		if signalRecord ~= nil then
			table.clear(signalRecord.TimerHandles)
			table.insert(signalRecord.TimerHandles, timerHandle)
		end
	end

	scheduleNextTick()

	return signal
end


-- ── Roblox bridge ─────────────────────────────────────────────────────────────

function createSignalFromRobloxSignal<Value>(
	robloxSignal: RBXScriptSignal,
	mapper: ((...any) -> Value)?
): BaseReadableSignal<Value | { any }>
	if typeof(robloxSignal) ~= "RBXScriptSignal" then
		ErrorHandler.RaiseUsageError("Signal.FromRoblox: expected RBXScriptSignal")
	end

	if mapper ~= nil and typeof(mapper) ~= "function" then
		ErrorHandler.RaiseUsageError("Signal.FromRoblox: mapper must be a function or nil")
	end

	local signal = Signal.New()

	local robloxConnection = (robloxSignal :: any):Connect(function(...)
		local signalRecord = Records.getSignalRecord(signal)

		if signalRecord == nil or signalRecord.Destroyed then
			return
		end

		local payload: Value | { any } = table.pack(...)

		if mapper ~= nil then
			local packedArguments = table.pack(...)
			local mapperSucceeded, mappedPayload = ErrorHandler.Protect(
				mapper,
				"Signal",
				"FromRoblox",
				nil,
				table.unpack(packedArguments, 1, packedArguments.n)
			)

			if not mapperSucceeded then
				return
			end

			payload = mappedPayload :: Value
		end

		signal:Fire(payload)
	end)

	Records.attachCleanupCallback(signal, function()
		robloxConnection:Disconnect()
	end)

	return signal
end


-- ── Factory ───────────────────────────────────────────────────────────────────

function Signal.New<Value>(): Signal<Value>
	return Records.createSignalHandle(signalMethods, false) :: Signal<Value>
end

function Signal.Never<Value>(): BaseReadableSignal<Value>
	return Records.createSignalHandle(signalMethods, true) :: BaseReadableSignal<Value>
end

function Signal.After(seconds: number): BaseReadableSignal<nil>
	return createSignalThatFiresOnceAfterDelay(seconds)
end

function Signal.Every(seconds: number): BaseReadableSignal<nil>
	return createSignalThatFiresEveryInterval(seconds)
end

function Signal.FromRoblox<Value>(
	robloxSignal: RBXScriptSignal,
	mapper: ((...any) -> Value)?
): BaseReadableSignal<Value | { any }>
	return createSignalFromRobloxSignal(robloxSignal, mapper)
end

function Signal.IsSignal(value: unknown): boolean
	return Records.valueIsSignalHandle(value)
end

function Signal.IsLiveSignal(value: unknown): boolean
	return Records.valueIsLiveSignalHandle(value)
end

function Signal.Merge<Value>(signals: { BaseReadableSignal<Value> }): BaseReadableSignal<Value>
	return Combinators.mergeSignals(Signal, signals) :: BaseReadableSignal<Value>
end

function Signal.Zip<Value>(signals: { BaseReadableSignal<Value> }): BaseReadableSignal<{ Value }>
	return Combinators.zipSignals(Signal, signals) :: BaseReadableSignal<{ Value }>
end

function Signal.Race<Value>(signals: { BaseReadableSignal<Value> }): BaseReadableSignal<Value>
	return Combinators.raceSignals(Signal, signals) :: BaseReadableSignal<Value>
end

function Signal.Sequence<Value>(
	signals: { BaseReadableSignal<Value> },
	options: SequenceOptions?
): BaseReadableSignal<SequenceResult>
	return Combinators.sequenceSignals(Signal, signals, options) :: BaseReadableSignal<SequenceResult>
end


-- ── Instance methods ──────────────────────────────────────────────────────────

function defineCoreInstanceMethods(methods: SignalMethods): ()
	function methods:Connect(listener: (unknown) -> ()): unknown
		Validation.ensureCallback(listener, "Signal.Connect: listener must be a function")

		local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.Connect: signal is destroyed")

		local listenerEntry: ListenerEntry = {
			Connected = true,
			Fn = listener,
		}

		table.insert(signalRecord.Listeners, listenerEntry)

		local connection = Records.createConnectionForListener(signalRecord, listenerEntry)

		Replay.scheduleReplayForNewListener(signalRecord, listenerEntry)

		return connection
	end

	function methods:Once(listener: (unknown) -> ()): unknown
		Validation.ensureCallback(listener, "Signal.Once: listener must be a function")

		local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.Once: signal is destroyed")

		local listenerEntry: ListenerEntry

		listenerEntry = {
			Connected = true,

			Fn = function(payload: unknown): ()
				if not listenerEntry.Connected then
					return
				end

				listenerEntry.Connected = false
				Records.compactDisconnectedListenersWhenSafe(signalRecord)

				(listener :: (unknown) -> ())(payload)
			end,
		}

		table.insert(signalRecord.Listeners, listenerEntry)

		local connection = Records.createConnectionForListener(signalRecord, listenerEntry)

		Replay.scheduleReplayForNewListener(signalRecord, listenerEntry)

		return connection
	end

	function methods:Fire(payload: unknown): ()
		local signalRecord = Records.getSignalRecord(self)

		if signalRecord == nil or signalRecord.Destroyed then
			return
		end

		if signalRecord.IsNever then
			ErrorHandler.RaiseUsageError("Signal.Fire: cannot fire a never signal")
		end

		Replay.storePayloadForActiveReplayPolicy(signalRecord, payload)

		signalRecord.FireDepth += 1

		local listenerSnapshot = signalRecord.Listeners
		local listenerCount = #listenerSnapshot

		for listenerIndex = 1, listenerCount do
			local listenerEntry = listenerSnapshot[listenerIndex]

			if listenerEntry.Connected then
				ErrorHandler.Protect(listenerEntry.Fn, "Signal", "Listener", nil, payload)
			end
		end

		signalRecord.FireDepth -= 1

		if signalRecord.FireDepth == 0 then
			Records.compactDisconnectedListenersWhenSafe(signalRecord)
		end
	end

	function methods:Wait(): unknown
		local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.Wait: signal is destroyed")

		if not coroutine.isyieldable() then
			ErrorHandler.RaiseUsageError("Signal.Wait: must be called from a yieldable coroutine")
		end

		local waiterThread = coroutine.running() :: thread

		local waiterEntry: WaiterEntry = {
			Thread = waiterThread,
		}

		table.insert(signalRecord.Waiters, waiterEntry)

		local listenerEntry: ListenerEntry

		listenerEntry = {
			Connected = true,

			Fn = function(payload: unknown): ()
				if not listenerEntry.Connected then
					return
				end

				listenerEntry.Connected = false

				for waiterIndex = 1, #signalRecord.Waiters do
					if signalRecord.Waiters[waiterIndex] == waiterEntry then
						table.remove(signalRecord.Waiters, waiterIndex)
						break
					end
				end

				resumeWaiterWithPayload(waiterThread, payload)
			end,
		}

		table.insert(signalRecord.Listeners, listenerEntry)

		local waitSucceeded, waitedPayload = coroutine.yield()

		if not waitSucceeded then
			ErrorHandler.RaiseUsageError("Signal.Wait: signal destroyed")
		end

		return waitedPayload
	end

	function methods:DisconnectAll(): ()
		local signalRecord = Records.getSignalRecord(self)

		if signalRecord == nil then
			return
		end

		disconnectAllListeners(signalRecord)
	end

	function methods:Destroy(): ()
		local signalRecord = Records.getSignalRecord(self)

		if signalRecord == nil or signalRecord.Destroyed then
			return
		end

		signalRecord.Destroyed = true

		disconnectAllListeners(signalRecord)

		local waiters = table.clone(signalRecord.Waiters)
		table.clear(signalRecord.Waiters)

		for _, waiterEntry in waiters do
			resumeWaiterWithDestroyedError(waiterEntry.Thread)
		end

		table.clear(signalRecord.ReplayBuffer)
		signalRecord.ReplayPolicy = nil

		Records.clearTimerHandles(signalRecord)
		runSignalCleanupCallbacks(signalRecord)
	end

	function methods:IsDestroyed(): boolean
		local signalRecord = Records.getSignalRecord(self)

		return signalRecord == nil or signalRecord.Destroyed
	end
end


-- ── Method registration ───────────────────────────────────────────────────────

defineCoreInstanceMethods(signalMethods)
Replay.defineReplayPolicyMethods(signalMethods)
Operators.defineReactiveOperatorMethods(Signal :: any, signalMethods)


return table.freeze(Signal)