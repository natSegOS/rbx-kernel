--!strict

local ErrorHandler = require(script.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Scheduler)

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

local countReplayPolicy: "Count" = "Count"
local timeReplayPolicy: "Time" = "Time"

local replayPolicyEnum: ReplayPolicySet = table.freeze({
	Count = countReplayPolicy,
	Time = timeReplayPolicy,
})

-- Public module table — constructors + module-level functions
local Signal = {} :: SignalModule

-- Instance methods table — every method callable on a signal handle
local Methods = {}

-- Module-level metatable shared by all signal handles
local signalMeta = table.freeze({
	__index = Methods,
	__newindex = function(_: any, key: string): ()
		ErrorHandler.RaiseUsageError(`Signal: '{tostring(key)}' is read-only`)
	end,
	__metatable = "Signal",
})

Signal.ReplayPolicy = replayPolicyEnum


-- ── Local utility functions ───────────────────────────────────────────────────

local function createPackedArrayFromBuffer(buffer: { { Value: any } }, count: number): { any }
	local packedArray = table.create(count)

	for index = 1, count do
		packedArray[index] = buffer[index].Value
	end

	(packedArray :: any).n = count

	return packedArray
end

local function validateLiveSignal(signalValue: any, usageErrorMessage: string): ()
	if not Signal.IsSignal(signalValue) then
		ErrorHandler.RaiseUsageError(usageErrorMessage)
	end

	local signalRecord = Records.getSignalRecord(signalValue)

	if signalRecord == nil or signalRecord.Destroyed then
		ErrorHandler.RaiseUsageError(usageErrorMessage)
	end
end

local function getThrottleOptions(options: any): (boolean, boolean)
	local leading = true
	local trailing = true

	if options == nil then
		return leading, trailing
	end

	if type(options) ~= "table" then
		ErrorHandler.RaiseUsageError("Signal.Throttle: opts must be a table or nil")
	end

	if options.Leading ~= nil then
		if type(options.Leading) ~= "boolean" then
			ErrorHandler.RaiseUsageError("Signal.Throttle: Leading must be a boolean or nil")
		end

		leading = options.Leading
	end

	if options.Trailing ~= nil then
		if type(options.Trailing) ~= "boolean" then
			ErrorHandler.RaiseUsageError("Signal.Throttle: Trailing must be a boolean or nil")
		end

		trailing = options.Trailing
	end

	return leading, trailing
end

local function ensureDenseArrayOfLiveSignals(signals: any, usageErrorMessage: string): ()
	if type(signals) ~= "table" or #signals == 0 then
		ErrorHandler.RaiseUsageError(usageErrorMessage)
	end

	for signalIndex = 1, #signals do
		local signal = signals[signalIndex]

		if not Signal.IsSignal(signal) then
			ErrorHandler.RaiseUsageError(usageErrorMessage)
		end

		local signalRecord = Records.getSignalRecord(signal)

		if signalRecord == nil or signalRecord.Destroyed then
			ErrorHandler.RaiseUsageError(usageErrorMessage)
		end
	end
end

local function getValidatedSequenceOptions(options: any): (number, number, number, number, boolean, boolean)
	local minimumTimeBetweenSteps = 0
	local maximumTimeBetweenSteps = math.huge
	local minimumTotalTime = 0
	local maximumTotalTime = math.huge
	local resetOnMismatch = true
	local fireOnMismatch = false

	if options == nil then
		return minimumTimeBetweenSteps, maximumTimeBetweenSteps, minimumTotalTime, maximumTotalTime, resetOnMismatch, fireOnMismatch
	end

	if type(options) ~= "table" then
		ErrorHandler.RaiseUsageError("Signal.Sequence: opts must be a table or nil")
	end

	if options.MinTimeBetween ~= nil then
		minimumTimeBetweenSteps = Validation.ensureNonNegativeSeconds(options.MinTimeBetween, "Signal.Sequence: timing options must be non-negative")
	end

	if options.MaxTimeBetween ~= nil then
		maximumTimeBetweenSteps = Validation.ensureNonNegativeSeconds(options.MaxTimeBetween, "Signal.Sequence: timing options must be non-negative")
	end

	if options.MinTotalTime ~= nil then
		minimumTotalTime = Validation.ensureNonNegativeSeconds(options.MinTotalTime, "Signal.Sequence: timing options must be non-negative")
	end

	if options.MaxTotalTime ~= nil then
		maximumTotalTime = Validation.ensureNonNegativeSeconds(options.MaxTotalTime, "Signal.Sequence: timing options must be non-negative")
	end

	if options.ResetOnMismatch ~= nil then
		if type(options.ResetOnMismatch) ~= "boolean" then
			ErrorHandler.RaiseUsageError("Signal.Sequence: ResetOnMismatch must be a boolean or nil")
		end

		resetOnMismatch = options.ResetOnMismatch
	end

	if options.FireOnMismatch ~= nil then
		if type(options.FireOnMismatch) ~= "boolean" then
			ErrorHandler.RaiseUsageError("Signal.Sequence: FireOnMismatch must be a boolean or nil")
		end

		fireOnMismatch = options.FireOnMismatch
	end

	if maximumTimeBetweenSteps < minimumTimeBetweenSteps then
		ErrorHandler.RaiseUsageError("Signal.Sequence: MaxTimeBetween must be >= MinTimeBetween")
	end

	if maximumTotalTime < minimumTotalTime then
		ErrorHandler.RaiseUsageError("Signal.Sequence: MaxTotalTime must be >= MinTotalTime")
	end

	return minimumTimeBetweenSteps, maximumTimeBetweenSteps, minimumTotalTime, maximumTotalTime, resetOnMismatch, fireOnMismatch
end


-- ── Signal lifecycle helpers ──────────────────────────────────────────────────

local function disconnectAllListeners(signalRecord: SignalRecord): ()
	local listeners = signalRecord.Listeners

	if listeners == nil then
		return
	end

	for _, listenerEntry in listeners do
		listenerEntry.Connected = false
	end

	if signalRecord.FireDepth == 0 then
		signalRecord.Listeners = nil
	end
end

local function runSignalCleanupCallbacks(signalRecord: SignalRecord): ()
	local cleanupCallbacks = signalRecord.CleanupCallbacks

	if cleanupCallbacks == nil then
		return
	end

	signalRecord.CleanupCallbacks = nil

	for _, cleanupCallback in cleanupCallbacks do
		ErrorHandler.Protect(cleanupCallback, "Signal", "Cleanup")
	end
end

local function resumeWaiterWithPayload(waiterThread: thread, payload: unknown): ()
	Scheduler.Defer(function()
		coroutine.resume(waiterThread, true, payload)
	end)
end

local function resumeWaiterWithDestroyedError(waiterThread: thread): ()
	Scheduler.Defer(function()
		coroutine.resume(waiterThread, false, nil)
	end)
end


-- ── Constructors ──────────────────────────────────────────────────────────────

function Signal.New<Value>(): Signal<Value>
	return Records.createSignalHandle(signalMeta, false) :: Signal<Value>
end

function Signal.Never<Value>(): BaseReadableSignal<Value>
	return Records.createSignalHandle(signalMeta, true) :: BaseReadableSignal<Value>
end

function Signal.After(seconds: number): BaseReadableSignal<nil>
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

function Signal.Every(seconds: number): BaseReadableSignal<nil>
	local intervalSeconds = Validation.ensurePositiveSeconds(seconds, "Signal.Every: seconds must be positive")
	local signal = Signal.New()

	local function scheduleNextTick(): ()
		local timerHandle = Scheduler.Delay(intervalSeconds, function()
			local currentRecord = Records.getSignalRecord(signal)

			if currentRecord == nil or currentRecord.Destroyed then
				return
			end

			signal:Fire(nil)

			if not currentRecord.Destroyed then
				Records.clearTimerHandles(currentRecord)
				scheduleNextTick()
			end
		end)

		Records.attachTimerHandle(signal, timerHandle)
	end

	scheduleNextTick()

	return signal
end

function Signal.FromRoblox<Value>(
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

function Signal.IsSignal(value: unknown): boolean
	return Records.valueIsSignalHandle(value)
end

function Signal.IsLiveSignal(value: unknown): boolean
	return Records.valueIsLiveSignalHandle(value)
end

function Signal.Merge<Value>(signals: { BaseReadableSignal<Value> }): BaseReadableSignal<Value>
	ensureDenseArrayOfLiveSignals(signals, "Signal.Merge: signals must be a non-empty dense array of Signals")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	for _, sourceSignal in signals do
		Records.connectDerivedSignal(sourceSignal, derivedSignal, function(payload: any): ()
			if not derivedRecord.Destroyed then
				derivedSignal:Fire(payload)
			end
		end)
	end

	return derivedSignal :: BaseReadableSignal<Value>
end

function Signal.Zip<Value>(signals: { BaseReadableSignal<Value> }): BaseReadableSignal<{ Value }>
	ensureDenseArrayOfLiveSignals(signals, "Signal.Zip: signals must be a non-empty dense array of Signals")

	local signalCount = #signals
	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	local filledSlots: { boolean } = table.create(signalCount, false)
	local payloadSlots: { any } = table.create(signalCount)

	for sourceIndex, sourceSignal in signals do
		local slotIndex = sourceIndex

		Records.connectDerivedSignal(sourceSignal, derivedSignal, function(payload: any): ()
			if derivedRecord.Destroyed or filledSlots[slotIndex] then
				return
			end

			filledSlots[slotIndex] = true
			payloadSlots[slotIndex] = payload

			for requiredIndex = 1, signalCount do
				if not filledSlots[requiredIndex] then
					return
				end
			end

			local packedArray = table.create(signalCount)

			for payloadIndex = 1, signalCount do
				packedArray[payloadIndex] = payloadSlots[payloadIndex]
				filledSlots[payloadIndex] = false
				payloadSlots[payloadIndex] = nil
			end

			(packedArray :: any).n = signalCount

			derivedSignal:Fire(packedArray)
		end)
	end

	return derivedSignal :: BaseReadableSignal<{ Value }>
end

function Signal.Race<Value>(signals: { BaseReadableSignal<Value> }): BaseReadableSignal<Value>
	ensureDenseArrayOfLiveSignals(signals, "Signal.Race: signals must be a non-empty dense array of Signals")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	local winningSignal: any = nil
	local listenerPairs: { { Listener: ListenerEntry, Source: any } } = {}

	for _, sourceSignal in signals do
		local currentSourceSignal = sourceSignal
		local listenerEntry: ListenerEntry

		listenerEntry = {
			Connected = true,

			Fn = function(payload: any): ()
				if derivedRecord.Destroyed then
					return
				end

				if winningSignal == nil then
					winningSignal = currentSourceSignal

					for _, listenerPair in listenerPairs do
						if listenerPair.Source ~= currentSourceSignal then
							listenerPair.Listener.Connected = false
						end
					end
				end

				if winningSignal == currentSourceSignal then
					derivedSignal:Fire(payload)
				end
			end,
		}

		local sourceRecord = Records.getSignalRecord(currentSourceSignal) :: SignalRecord

		Records.appendToListeners(sourceRecord, listenerEntry)
		table.insert(listenerPairs, { Listener = listenerEntry, Source = currentSourceSignal })

		Records.appendToCleanupCallbacks(sourceRecord, function()
			if not derivedRecord.Destroyed and (winningSignal == nil or winningSignal == currentSourceSignal) then
				derivedSignal:Destroy()
			end
		end)
	end

	Records.attachCleanupCallback(derivedSignal, function()
		for _, listenerPair in listenerPairs do
			listenerPair.Listener.Connected = false
		end

		table.clear(listenerPairs)
	end)

	return derivedSignal :: BaseReadableSignal<Value>
end

function Signal.Sequence<Value>(
	signals: { BaseReadableSignal<Value> },
	options: SequenceOptions?
): BaseReadableSignal<SequenceResult>
	ensureDenseArrayOfLiveSignals(signals, "Signal.Sequence: signals must be a non-empty dense array of Signals")

	local minimumTimeBetweenSteps, maximumTimeBetweenSteps, minimumTotalTime, maximumTotalTime, resetOnMismatch, fireOnMismatch =
		getValidatedSequenceOptions(options)

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	local completedStepCount = 0
	local sequenceStartedAt = 0
	local previousStepCompletedAt = 0
	local sequenceLength = #signals

	local function resetSequenceProgress(): ()
		completedStepCount = 0
		sequenceStartedAt = 0
		previousStepCompletedAt = 0
	end

	local function fireMismatchIfRequested(elapsedTime: number): ()
		if fireOnMismatch then
			derivedSignal:Fire({
				Time = elapsedTime,
				Completed = false,
			})
		end
	end

	local uniqueSources: { [any]: boolean } = {}

	for _, sourceSignal in signals do
		if uniqueSources[sourceSignal] then
			continue
		end

		uniqueSources[sourceSignal] = true

		Records.connectDerivedSignal(sourceSignal, derivedSignal, function(_payload: any): ()
			if derivedRecord.Destroyed then
				return
			end

			local currentTime = Scheduler.Now()
			local expectedSignal = signals[completedStepCount + 1]

			if sourceSignal ~= expectedSignal then
				local elapsedTime = if completedStepCount > 0 then currentTime - sequenceStartedAt else 0

				fireMismatchIfRequested(elapsedTime)

				if resetOnMismatch then
					resetSequenceProgress()
				end

				return
			end

			if completedStepCount > 0 then
				local timeSincePreviousStep = currentTime - previousStepCompletedAt

				if timeSincePreviousStep < minimumTimeBetweenSteps or timeSincePreviousStep > maximumTimeBetweenSteps then
					local elapsedTime = currentTime - sequenceStartedAt

					fireMismatchIfRequested(elapsedTime)

					if resetOnMismatch then
						resetSequenceProgress()
					end

					return
				end
			end

			if completedStepCount == 0 then
				sequenceStartedAt = currentTime
			end

			previousStepCompletedAt = currentTime
			completedStepCount += 1

			local timeElapsed = currentTime - sequenceStartedAt

			if timeElapsed > maximumTotalTime then
				fireMismatchIfRequested(timeElapsed)

				if resetOnMismatch then
					resetSequenceProgress()
				end

				return
			end

			if completedStepCount < sequenceLength then
				return
			end

			if timeElapsed >= minimumTotalTime then
				derivedSignal:Fire({
					Time = timeElapsed,
					Completed = true,
				})

				resetSequenceProgress()
			else
				fireMismatchIfRequested(timeElapsed)

				if resetOnMismatch then
					resetSequenceProgress()
				end
			end
		end)
	end

	return derivedSignal :: BaseReadableSignal<SequenceResult>
end


-- ── Core instance methods ─────────────────────────────────────────────────────

function Methods:Connect(listener: (unknown) -> ()): unknown
	Validation.ensureCallback(listener, "Signal.Connect: listener must be a function")

	local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.Connect: signal is destroyed")

	local listenerEntry: ListenerEntry = {
		Connected = true,
		Fn = listener,
	}

	Records.appendToListeners(signalRecord, listenerEntry)

	local connection = Records.createConnectionForListener(signalRecord, listenerEntry)

	Replay.scheduleReplayForNewListener(signalRecord, listenerEntry)

	return connection
end

function Methods:Once(listener: (unknown) -> ()): unknown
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

	Records.appendToListeners(signalRecord, listenerEntry)

	local connection = Records.createConnectionForListener(signalRecord, listenerEntry)

	Replay.scheduleReplayForNewListener(signalRecord, listenerEntry)

	return connection
end

function Methods:Fire(payload: unknown): ()
	local signalRecord = Records.getSignalRecord(self)

	if signalRecord == nil or signalRecord.Destroyed then
		return
	end

	if signalRecord.IsNever then
		ErrorHandler.RaiseUsageError("Signal.Fire: cannot fire a never signal")
	end

	Replay.storePayloadForActiveReplayPolicy(signalRecord, payload)

	local listeners = signalRecord.Listeners

	if listeners == nil then
		return
	end

	signalRecord.FireDepth += 1

	for listenerIndex = 1, #listeners do
		local listenerEntry = listeners[listenerIndex]

		if listenerEntry.Connected then
			ErrorHandler.Protect(listenerEntry.Fn, "Signal", "Listener", nil, payload)
		end
	end

	signalRecord.FireDepth -= 1

	if signalRecord.FireDepth == 0 then
		Records.compactDisconnectedListenersWhenSafe(signalRecord)
	end
end

function Methods:Wait(): unknown
	local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.Wait: signal is destroyed")

	if not coroutine.isyieldable() then
		ErrorHandler.RaiseUsageError("Signal.Wait: must be called from a yieldable coroutine")
	end

	local waiterThread = coroutine.running() :: thread

	local waiterEntry: WaiterEntry = {
		Thread = waiterThread,
	}

	Records.appendToWaiters(signalRecord, waiterEntry)

	local listenerEntry: ListenerEntry

	listenerEntry = {
		Connected = true,

		Fn = function(payload: unknown): ()
			if not listenerEntry.Connected then
				return
			end

			listenerEntry.Connected = false

			local waiters = signalRecord.Waiters

			if waiters ~= nil then
				for waiterIndex = 1, #waiters do
					if waiters[waiterIndex] == waiterEntry then
						table.remove(waiters, waiterIndex)
						break
					end
				end
			end

			resumeWaiterWithPayload(waiterThread, payload)
		end,
	}

	Records.appendToListeners(signalRecord, listenerEntry)

	local waitSucceeded, waitedPayload = coroutine.yield()

	if not waitSucceeded then
		ErrorHandler.RaiseUsageError("Signal.Wait: signal destroyed")
	end

	return waitedPayload
end

function Methods:DisconnectAll(): ()
	local signalRecord = Records.getSignalRecord(self)

	if signalRecord == nil then
		return
	end

	disconnectAllListeners(signalRecord)
end

function Methods:Destroy(): ()
	local signalRecord = Records.getSignalRecord(self)

	if signalRecord == nil or signalRecord.Destroyed then
		return
	end

	signalRecord.Destroyed = true

	disconnectAllListeners(signalRecord)

	local waiters = signalRecord.Waiters

	if waiters ~= nil then
		signalRecord.Waiters = nil

		for _, waiterEntry in waiters do
			resumeWaiterWithDestroyedError(waiterEntry.Thread)
		end
	end

	signalRecord.ReplayBuffer = nil
	signalRecord.ReplayPolicy = nil

	Records.clearTimerHandles(signalRecord)
	runSignalCleanupCallbacks(signalRecord)
end

function Methods:IsDestroyed(): boolean
	local signalRecord = Records.getSignalRecord(self)

	return signalRecord == nil or signalRecord.Destroyed
end


-- ── Replay methods ────────────────────────────────────────────────────────────

function Methods:ReplayCount(count: number): unknown
	local replayCount = Validation.ensurePositiveInteger(count, "Signal.ReplayCount: count must be a positive integer")
	local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.ReplayCount: signal is destroyed")

	if signalRecord.ReplayPolicy ~= nil then
		ErrorHandler.RaiseUsageError("Signal: only one replay policy may be applied")
	end

	signalRecord.ReplayPolicy = "Count"
	signalRecord.ReplayCountLimit = replayCount

	return self
end

function Methods:ReplayTime(seconds: number): unknown
	local replaySeconds = Validation.ensurePositiveSeconds(seconds, "Signal.ReplayTime: seconds must be positive")
	local signalRecord = Records.getLiveSignalRecordOrError(self, "Signal.ReplayTime: signal is destroyed")

	if signalRecord.ReplayPolicy ~= nil then
		ErrorHandler.RaiseUsageError("Signal: only one replay policy may be applied")
	end

	signalRecord.ReplayPolicy = "Time"
	signalRecord.ReplayTimeWindow = replaySeconds

	return self
end

function Methods:ClearReplay(): unknown
	local signalRecord = Records.getSignalRecord(self)

	if signalRecord == nil or signalRecord.Destroyed then
		return self
	end

	signalRecord.ReplayPolicy = nil
	signalRecord.ReplayCountLimit = 0
	signalRecord.ReplayTimeWindow = 0
	signalRecord.ReplayBuffer = nil

	return self
end


-- ── Reactive operator methods ─────────────────────────────────────────────────

function Methods:Map(mapper: (any) -> any): unknown
	Validation.ensureCallback(mapper, "Signal.Map: mapper must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local mapperSucceeded, mappedPayload = ErrorHandler.Protect(function()
			return mapper(payload)
		end, "Signal", "Map")

		if mapperSucceeded then
			derivedSignal:Fire(mappedPayload)
		end
	end)

	return derivedSignal
end

function Methods:Filter(predicate: (any) -> boolean): unknown
	Validation.ensureCallback(predicate, "Signal.Filter: predicate must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local predicateSucceeded, shouldForward = ErrorHandler.Protect(function()
			return predicate(payload)
		end, "Signal", "Filter")

		if predicateSucceeded and shouldForward == true then
			derivedSignal:Fire(payload)
		end
	end)

	return derivedSignal
end

function Methods:Scan(reducer: (any, any) -> any, seed: any): unknown
	Validation.ensureCallback(reducer, "Signal.Scan: reducer must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local accumulator = seed

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local reducerSucceeded, nextAccumulator = ErrorHandler.Protect(function()
			return reducer(accumulator, payload)
		end, "Signal", "Scan")

		if reducerSucceeded then
			accumulator = nextAccumulator
			derivedSignal:Fire(accumulator)
		end
	end)

	return derivedSignal
end

function Methods:MergeMap(selector: (any) -> any): unknown
	Validation.ensureCallback(selector, "Signal.MergeMap: selector must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local innerListenerEntries: { ListenerEntry } = {}

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local selectorSucceeded, innerSignal = ErrorHandler.Protect(function()
			return selector(payload)
		end, "Signal", "MergeMap")

		if not selectorSucceeded then
			return
		end

		validateLiveSignal(innerSignal, "Signal.MergeMap: selector must return a Signal")

		local innerRecord = Records.getSignalRecord(innerSignal) :: SignalRecord

		local innerListenerEntry: ListenerEntry = {
			Connected = true,

			Fn = function(innerPayload: any): ()
				if not derivedRecord.Destroyed then
					derivedSignal:Fire(innerPayload)
				end
			end,
		}

		Records.appendToListeners(innerRecord, innerListenerEntry)
		table.insert(innerListenerEntries, innerListenerEntry)

		Records.appendToCleanupCallbacks(innerRecord, function()
			innerListenerEntry.Connected = false
		end)
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		for _, innerListenerEntry in innerListenerEntries do
			innerListenerEntry.Connected = false
		end

		table.clear(innerListenerEntries)
	end)

	return derivedSignal
end

function Methods:SwitchMap(selector: (any) -> any): unknown
	Validation.ensureCallback(selector, "Signal.SwitchMap: selector must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local currentInnerListenerEntry: ListenerEntry? = nil

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local selectorSucceeded, innerSignal = ErrorHandler.Protect(function()
			return selector(payload)
		end, "Signal", "SwitchMap")

		if not selectorSucceeded then
			return
		end

		validateLiveSignal(innerSignal, "Signal.SwitchMap: selector must return a Signal")

		if currentInnerListenerEntry ~= nil then
			currentInnerListenerEntry.Connected = false
		end

		local innerRecord = Records.getSignalRecord(innerSignal) :: SignalRecord

		local innerListenerEntry: ListenerEntry = {
			Connected = true,

			Fn = function(innerPayload: any): ()
				if not derivedRecord.Destroyed then
					derivedSignal:Fire(innerPayload)
				end
			end,
		}

		currentInnerListenerEntry = innerListenerEntry

		Records.appendToListeners(innerRecord, innerListenerEntry)

		Records.appendToCleanupCallbacks(innerRecord, function()
			if currentInnerListenerEntry == innerListenerEntry then
				currentInnerListenerEntry = nil
			end

			innerListenerEntry.Connected = false
		end)
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		if currentInnerListenerEntry ~= nil then
			currentInnerListenerEntry.Connected = false
			currentInnerListenerEntry = nil
		end
	end)

	return derivedSignal
end

function Methods:Take(count: number): unknown
	local eventLimit = Validation.ensurePositiveInteger(count, "Signal.Take: count must be a positive integer")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local seenEventCount = 0

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		seenEventCount += 1
		derivedSignal:Fire(payload)

		if seenEventCount >= eventLimit then
			derivedSignal:Destroy()
		end
	end)

	return derivedSignal
end

function Methods:Skip(count: number): unknown
	local eventsToSkip = Validation.ensureNonNegativeInteger(count, "Signal.Skip: count must be a non-negative integer")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local skippedEventCount = 0

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		if skippedEventCount < eventsToSkip then
			skippedEventCount += 1
			return
		end

		derivedSignal:Fire(payload)
	end)

	return derivedSignal
end

function Methods:TakeWhile(predicate: (any) -> boolean): unknown
	Validation.ensureCallback(predicate, "Signal.TakeWhile: predicate must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local predicateSucceeded, shouldContinue = ErrorHandler.Protect(function()
			return predicate(payload)
		end, "Signal", "TakeWhile")

		if not predicateSucceeded or shouldContinue ~= true then
			derivedSignal:Destroy()
			return
		end

		derivedSignal:Fire(payload)
	end)

	return derivedSignal
end

function Methods:SkipWhile(predicate: (any) -> boolean): unknown
	Validation.ensureCallback(predicate, "Signal.SkipWhile: predicate must be a function")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local isStillSkipping = true

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		if not isStillSkipping then
			derivedSignal:Fire(payload)
			return
		end

		local predicateSucceeded, shouldContinueSkipping = ErrorHandler.Protect(function()
			return predicate(payload)
		end, "Signal", "SkipWhile")

		if not predicateSucceeded or shouldContinueSkipping ~= true then
			isStillSkipping = false
			derivedSignal:Fire(payload)
		end
	end)

	return derivedSignal
end

function Methods:TakeUntil(stopper: any): unknown
	validateLiveSignal(stopper, "Signal.TakeUntil: stopper must be a live Signal")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local stopperRecord = Records.getSignalRecord(stopper) :: SignalRecord

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if not derivedRecord.Destroyed then
			derivedSignal:Fire(payload)
		end
	end)

	local stopperListenerEntry: ListenerEntry = {
		Connected = true,

		Fn = function(_payload: any): ()
			if not derivedRecord.Destroyed then
				derivedSignal:Destroy()
			end
		end,
	}

	Records.appendToListeners(stopperRecord, stopperListenerEntry)

	Records.appendToCleanupCallbacks(stopperRecord, function()
		if not derivedRecord.Destroyed then
			derivedSignal:Destroy()
		end
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		stopperListenerEntry.Connected = false
		Records.compactDisconnectedListenersWhenSafe(stopperRecord)
	end)

	return derivedSignal
end

function Methods:SkipUntil(starter: any): unknown
	validateLiveSignal(starter, "Signal.SkipUntil: starter must be a live Signal")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local starterRecord = Records.getSignalRecord(starter) :: SignalRecord
	local hasStartedForwarding = false

	local starterListenerEntry: ListenerEntry

	starterListenerEntry = {
		Connected = true,

		Fn = function(_payload: any): ()
			if not hasStartedForwarding then
				hasStartedForwarding = true
				starterListenerEntry.Connected = false
			end
		end,
	}

	Records.appendToListeners(starterRecord, starterListenerEntry)

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if not derivedRecord.Destroyed and hasStartedForwarding then
			derivedSignal:Fire(payload)
		end
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		starterListenerEntry.Connected = false
	end)

	return derivedSignal
end

function Methods:Debounce(seconds: number): unknown
	local debounceSeconds = Validation.ensureNonNegativeSeconds(seconds, "Signal.Debounce: seconds must be non-negative")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local pendingHandle: any = nil
	local pendingPayload: any = nil
	local hasPendingPayload = false

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		if pendingHandle ~= nil then
			Scheduler.Cancel(pendingHandle)
		end

		hasPendingPayload = true
		pendingPayload = payload

		pendingHandle = Scheduler.Delay(debounceSeconds, function()
			pendingHandle = nil

			if not derivedRecord.Destroyed and hasPendingPayload then
				local payloadToFire = pendingPayload

				hasPendingPayload = false
				pendingPayload = nil

				derivedSignal:Fire(payloadToFire)
			end
		end)
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		if pendingHandle ~= nil then
			Scheduler.Cancel(pendingHandle)
			pendingHandle = nil
		end
	end)

	return derivedSignal
end

function Methods:Throttle(seconds: number, options: any): unknown
	local throttleSeconds = Validation.ensurePositiveSeconds(seconds, "Signal.Throttle: seconds must be positive")
	local leading, trailing = getThrottleOptions(options)

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord

	local isWindowOpen = false
	local hasPendingTrailingPayload = false
	local pendingTrailingPayload: any = nil
	local windowTimerHandle: any = nil

	local function openThrottleWindow(): ()
		isWindowOpen = true

		windowTimerHandle = Scheduler.Delay(throttleSeconds, function()
			windowTimerHandle = nil
			isWindowOpen = false

			if hasPendingTrailingPayload then
				local payloadToFire = pendingTrailingPayload

				hasPendingTrailingPayload = false
				pendingTrailingPayload = nil

				if not derivedRecord.Destroyed then
					derivedSignal:Fire(payloadToFire)
				end
			end
		end)
	end

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		if not isWindowOpen then
			if leading then
				derivedSignal:Fire(payload)
			elseif trailing then
				hasPendingTrailingPayload = true
				pendingTrailingPayload = payload
			end

			openThrottleWindow()
			return
		end

		if trailing then
			hasPendingTrailingPayload = true
			pendingTrailingPayload = payload
		end
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		if windowTimerHandle ~= nil then
			Scheduler.Cancel(windowTimerHandle)
			windowTimerHandle = nil
		end
	end)

	return derivedSignal
end

function Methods:Delay(seconds: number): unknown
	local delaySeconds = Validation.ensureNonNegativeSeconds(seconds, "Signal.Delay: seconds must be non-negative")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local pendingTimerHandles: { any } = {}

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		local timerHandle: any

		timerHandle = Scheduler.Delay(delaySeconds, function()
			for timerIndex = 1, #pendingTimerHandles do
				if pendingTimerHandles[timerIndex] == timerHandle then
					table.remove(pendingTimerHandles, timerIndex)
					break
				end
			end

			if not derivedRecord.Destroyed then
				derivedSignal:Fire(payload)
			end
		end)

		table.insert(pendingTimerHandles, timerHandle)
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		for _, timerHandle in pendingTimerHandles do
			Scheduler.Cancel(timerHandle)
		end

		table.clear(pendingTimerHandles)
	end)

	return derivedSignal
end

function Methods:BufferCount(count: number, step: number?): unknown
	local bufferSize = Validation.ensurePositiveInteger(count, "Signal.BufferCount: count must be a positive integer")
	local slideStep = bufferSize

	if step ~= nil then
		slideStep = Validation.ensurePositiveInteger(step, "Signal.BufferCount: step must be a positive integer")
	end

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local bufferedEntries: { { Value: any } } = {}

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		table.insert(bufferedEntries, { Value = payload })

		if #bufferedEntries < bufferSize then
			return
		end

		derivedSignal:Fire(createPackedArrayFromBuffer(bufferedEntries, bufferSize))

		for _ = 1, slideStep do
			if #bufferedEntries > 0 then
				table.remove(bufferedEntries, 1)
			end
		end
	end)

	return derivedSignal
end

function Methods:BufferTime(seconds: number): unknown
	local bufferSeconds = Validation.ensurePositiveSeconds(seconds, "Signal.BufferTime: seconds must be positive")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local bufferedEntries: { { Value: any } } = {}
	local flushTimerHandle: any = nil

	local function flushBufferedEntries(): ()
		flushTimerHandle = nil

		if #bufferedEntries == 0 then
			return
		end

		local bufferedCount = #bufferedEntries
		local packedArray = createPackedArrayFromBuffer(bufferedEntries, bufferedCount)

		table.clear(bufferedEntries)

		if not derivedRecord.Destroyed then
			derivedSignal:Fire(packedArray)
		end
	end

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		if derivedRecord.Destroyed then
			return
		end

		table.insert(bufferedEntries, { Value = payload })

		if flushTimerHandle == nil then
			flushTimerHandle = Scheduler.Delay(bufferSeconds, flushBufferedEntries)
		end
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		if flushTimerHandle ~= nil then
			Scheduler.Cancel(flushTimerHandle)
			flushTimerHandle = nil
		end
	end)

	return derivedSignal
end

function Methods:SampleBy(sampler: any): unknown
	validateLiveSignal(sampler, "Signal.SampleBy: sampler must be a live Signal")

	local derivedSignal = Signal.New()
	local derivedRecord = Records.getSignalRecord(derivedSignal) :: SignalRecord
	local samplerRecord = Records.getSignalRecord(sampler) :: SignalRecord

	local hasLatestPayload = false
	local latestPayload: any = nil

	Records.connectDerivedSignal(self, derivedSignal, function(payload: any): ()
		hasLatestPayload = true
		latestPayload = payload
	end)

	local samplerListenerEntry: ListenerEntry = {
		Connected = true,

		Fn = function(_payload: any): ()
			if not derivedRecord.Destroyed and hasLatestPayload then
				local payloadToFire = latestPayload

				hasLatestPayload = false
				latestPayload = nil

				derivedSignal:Fire(payloadToFire)
			end
		end,
	}

	Records.appendToListeners(samplerRecord, samplerListenerEntry)

	Records.appendToCleanupCallbacks(samplerRecord, function()
		if not derivedRecord.Destroyed then
			derivedSignal:Destroy()
		end
	end)

	Records.attachCleanupCallback(derivedSignal, function()
		samplerListenerEntry.Connected = false
		Records.compactDisconnectedListenersWhenSafe(samplerRecord)
	end)

	return derivedSignal
end


return table.freeze(Signal)
