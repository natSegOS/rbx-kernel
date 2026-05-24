--!strict

local Context = require(script.Parent.Context)
local ErrorHandler = require(script.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Scheduler)
local Signal = require(script.Parent.Signal)
local Store = require(script.Parent.Store)
local Task = require(script.Parent.Task)

local Metrics = require(script._Metrics)
local Policy = require(script._Policy)
local Records = require(script._Records)
local Types = require(script._Types)

export type Concurrency = Types.Concurrency
export type Overflow = Types.Overflow
export type Schedule = Types.Schedule
export type ConcurrencySet = Types.ConcurrencySet
export type OverflowSet = Types.OverflowSet
export type ScheduleSet = Types.ScheduleSet
export type RuleFrame = Types.RuleFrame
export type Guard<ContextValue, Payload> = Types.Guard<ContextValue, Payload>
export type Effect<ContextValue, Payload> = Types.Effect<ContextValue, Payload>
export type RetryOptions = Types.RetryOptions
export type Policy = Types.Policy
export type PartialPolicy = Types.PartialPolicy
export type Metrics = Types.Metrics
export type TraceEvent = Types.TraceEvent
export type Rule<ContextValue, Payload> = Types.Rule<ContextValue, Payload>
export type RuleModule = Types.RuleModule

type RuleRecord = Records.RuleRecord
type PayloadSlot = Records.PayloadSlot

local emptyRootContext: Context.Context<{}> | nil = nil

local Methods = {}
local Rule = {}

local ruleMeta = table.freeze({
	__index = Methods,
	__newindex = function(_, key: string)
		ErrorHandler.RaiseUsageError(`Rule: '{key}' is read-only`)
	end,
	__metatable = "Rule",
})


-- ── Helpers ───────────────────────────────────────────────────────────────────

local function getRequiredRuleRecord(ruleHandle: any, usageErrorMessage: string): RuleRecord
	local ruleRecord = Records.GetRuleRecord(ruleHandle)

	if ruleRecord == nil then
		ErrorHandler.RaiseUsageError(usageErrorMessage)
	end

	return ruleRecord :: RuleRecord
end

local function resolveCtx(ruleRecord: RuleRecord): any
	if ruleRecord.WithCtxHandle ~= nil then
		return ruleRecord.WithCtxHandle
	end

	if ruleRecord.EnableCtxHandle ~= nil then
		return ruleRecord.EnableCtxHandle
	end

	if emptyRootContext == nil then
		emptyRootContext = Context.Root({})
	end

	return emptyRootContext
end

local function createRuleFrame(ruleRecord: RuleRecord, token: Task.Token?): RuleFrame
	return {
		RuleName = ruleRecord.Policy.Tag or ruleRecord.RuleName,
		Now = Scheduler.Now,
		Token = token,
	}
end

local function createPayloadSlot(payload: any): PayloadSlot
	return {
		HasValue = true,
		Value = payload,
	}
end

local function evalGuard(ruleRecord: RuleRecord, payload: any, frame: RuleFrame): boolean
	local guardValue = ruleRecord.GuardValue

	if guardValue == nil then
		return true
	end

	if Store.IsStore(guardValue) then
		local guardSucceeded, guardResult = ErrorHandler.Protect(function()
			return (guardValue :: any):Get()
		end, "Rule", "Guard")

		if not guardSucceeded then
			ruleRecord.Errors += 1
			return false
		end

		return guardResult == true
	end

	local contextValue = resolveCtx(ruleRecord)
	local guardSucceeded, guardResult = ErrorHandler.Protect(function()
		return (guardValue :: any)(contextValue, payload, frame)
	end, "Rule", "Guard")

	if not guardSucceeded then
		ruleRecord.Errors += 1
		return false
	end

	return guardResult == true
end

local function payloadIsInsideCooldownWindow(ruleRecord: RuleRecord): boolean
	if ruleRecord.Policy.Cooldown == nil then
		return false
	end

	if ruleRecord.LastAdmitTime == nil then
		return false
	end

	return Scheduler.Now() - ruleRecord.LastAdmitTime < (ruleRecord.Policy.Cooldown :: number)
end

local function admitPayloadIntoConcatQueue(ruleRecord: RuleRecord, payload: any): boolean
	if not ruleRecord.ConcatRunning then
		ruleRecord.ConcatRunning = true
		return true
	end

	local queueLength = #ruleRecord.ConcatQueue

	if queueLength < ruleRecord.Policy.Capacity then
		table.insert(ruleRecord.ConcatQueue, createPayloadSlot(payload))
		return false
	end

	local overflow = ruleRecord.Policy.Overflow

	if overflow == "Drop" then
		Metrics.SkipPayload(ruleRecord)
		return false
	end

	if overflow == "Latest" then
		ruleRecord.ConcatQueue[queueLength] = createPayloadSlot(payload)
		return false
	end

	-- Fifo: evict oldest, append newest
	table.remove(ruleRecord.ConcatQueue, 1)
	table.insert(ruleRecord.ConcatQueue, createPayloadSlot(payload))
	return false
end

local function cancelAllInFlightTasks(ruleRecord: RuleRecord, reason: string): ()
	local tasksToCancel = {}

	for taskHandle in ruleRecord.InFlight do
		table.insert(tasksToCancel, taskHandle)
	end

	for _, taskHandle in tasksToCancel do
		(taskHandle :: any):Cancel(reason)
	end
end

local function clearScheduledTimingState(ruleRecord: RuleRecord): ()
	Scheduler.Cancel(ruleRecord.DebounceTimerHandle)
	ruleRecord.DebounceTimerHandle = nil
	ruleRecord.DebouncePending = nil

	Scheduler.Cancel(ruleRecord.ThrottleTimerHandle)
	ruleRecord.ThrottleTimerHandle = nil
	ruleRecord.ThrottleWindowActive = false
	ruleRecord.ThrottlePending = nil

	table.clear(ruleRecord.ConcatQueue)
	ruleRecord.ConcatRunning = false
end

local function disconnectRuleFromConfiguredSignal(ruleRecord: RuleRecord): ()
	if ruleRecord.SignalConn ~= nil then
		ruleRecord.SignalConn:Disconnect()
		ruleRecord.SignalConn = nil
	end
end

local function disconnectRuleFromStoreGuard(ruleRecord: RuleRecord): ()
	if ruleRecord.GuardWatchConn ~= nil then
		ruleRecord.GuardWatchConn:Disconnect()
		ruleRecord.GuardWatchConn = nil
	end
end

local function runDisposer(ruleRecord: RuleRecord): ()
	local disposer = ruleRecord.Disposer
	ruleRecord.Disposer = nil

	if disposer == nil then
		return
	end

	local disposerSucceeded = ErrorHandler.Protect(disposer, "Rule", "Disposer")

	if not disposerSucceeded then
		ruleRecord.Errors += 1
	end
end


-- ── Signal pipeline: signal → debounce/throttle → admission → effect ──────────

-- Forward-declare because runEffect and concatDrain are mutually recursive.
local runEffect: (ruleRecord: RuleRecord, ruleHandle: any, payload: any) -> ()

local function concatDrain(ruleRecord: RuleRecord, ruleHandle: any): ()
	if #ruleRecord.ConcatQueue == 0 then
		ruleRecord.ConcatRunning = false
		return
	end

	local slot = table.remove(ruleRecord.ConcatQueue, 1) :: PayloadSlot
	runEffect(ruleRecord, ruleHandle, slot.Value)
end

local function trackTask(ruleRecord: RuleRecord, ruleHandle: any, taskHandle: any, startMs: number): ()
	ruleRecord.InFlight[taskHandle] = true
	ruleRecord.InFlightCount += 1

	taskHandle:Finally(function(status: Task.Status, _value: unknown?)
		ruleRecord.InFlight[taskHandle] = nil
		ruleRecord.InFlightCount -= 1

		Metrics.RecordElapsedRunTime(ruleRecord, startMs)

		if status == "Errored" or status == "Cancelled" then
			ruleRecord.Errors += 1
			Metrics.EmitTrace("Rule.Error", ruleRecord)
		else
			Metrics.EmitTrace("Rule.Done", ruleRecord)
		end

		if ruleRecord.Policy.Concurrency == "Concat" then
			concatDrain(ruleRecord, ruleHandle)
		end
	end)
end

local function doOnce(ruleRecord: RuleRecord, ruleHandle: any): ()
	if ruleRecord.EnableCount == 0 then
		return
	end

	Metrics.EmitTrace("Rule.Once", ruleRecord)
	ruleRecord.EnableCount = 0
	disconnectRuleFromConfiguredSignal(ruleRecord)
	disconnectRuleFromStoreGuard(ruleRecord)
	clearScheduledTimingState(ruleRecord)
	Metrics.EmitTrace("Rule.Disable", ruleRecord)
end

runEffect = function(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
	if ruleRecord.Destroyed or ruleRecord.EnableCount == 0 then
		if ruleRecord.Policy.Concurrency == "Concat" then
			concatDrain(ruleRecord, ruleHandle)
		end

		return
	end

	local contextValue = resolveCtx(ruleRecord)
	local frame = createRuleFrame(ruleRecord, nil)

	if ruleRecord.Policy.RecheckGuardBeforeRun and not evalGuard(ruleRecord, payload, frame) then
		Metrics.SkipPayload(ruleRecord)

		if ruleRecord.Policy.Concurrency == "Concat" then
			concatDrain(ruleRecord, ruleHandle)
		end

		return
	end

	local startMs = Scheduler.Now() * 1000
	ruleRecord.Runs += 1
	Metrics.EmitTrace("Rule.Start", ruleRecord)

	if ruleRecord.Policy.Retry ~= nil then
		local retryTask = Task.Retry(function(token: Task.Token)
			return (ruleRecord.EffectFn :: any)(contextValue, payload, createRuleFrame(ruleRecord, token))
		end, ruleRecord.Policy.Retry :: Task.RetryOptions)

		trackTask(ruleRecord, ruleHandle, retryTask, startMs)

		if ruleRecord.Policy.Once then
			doOnce(ruleRecord, ruleHandle)
		end

		return
	end

	local effectSucceeded, effectResult = pcall(ruleRecord.EffectFn :: any, contextValue, payload, frame)

	if not effectSucceeded then
		Metrics.HandleEffectError(ruleRecord, effectResult)
		Metrics.EmitTrace("Rule.Error", ruleRecord)
		Metrics.RecordElapsedRunTime(ruleRecord, startMs)

		if ruleRecord.Policy.Concurrency == "Concat" then
			concatDrain(ruleRecord, ruleHandle)
		end

		return
	end

	if Task.IsTask(effectResult) then
		trackTask(ruleRecord, ruleHandle, effectResult, startMs)

		if ruleRecord.Policy.Once then
			doOnce(ruleRecord, ruleHandle)
		end

		return
	end

	Metrics.RecordElapsedRunTime(ruleRecord, startMs)

	if type(effectResult) == "function" then
		runDisposer(ruleRecord)
		ruleRecord.Disposer = effectResult :: () -> ()
	end

	Metrics.EmitTrace("Rule.Done", ruleRecord)

	if ruleRecord.Policy.Concurrency == "Concat" then
		concatDrain(ruleRecord, ruleHandle)
	end

	if ruleRecord.Policy.Once then
		doOnce(ruleRecord, ruleHandle)
	end
end

local function processPayload(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
	if ruleRecord.Destroyed or ruleRecord.EnableCount == 0 then
		return
	end

	local frame = createRuleFrame(ruleRecord, nil)

	if payloadIsInsideCooldownWindow(ruleRecord) then
		Metrics.SkipPayload(ruleRecord)
		return
	end

	if not evalGuard(ruleRecord, payload, frame) then
		Metrics.SkipPayload(ruleRecord)
		return
	end

	local concurrency = ruleRecord.Policy.Concurrency

	if concurrency == "Exhaust" and ruleRecord.InFlightCount > 0 then
		Metrics.SkipPayload(ruleRecord)
		return
	end

	if concurrency == "Merge" and ruleRecord.InFlightCount >= ruleRecord.Policy.Capacity then
		Metrics.SkipPayload(ruleRecord)
		return
	end

	if concurrency == "Concat" and not admitPayloadIntoConcatQueue(ruleRecord, payload) then
		return
	end

	if concurrency == "Switch" then
		cancelAllInFlightTasks(ruleRecord, Task.Reason.Superseded)
		Metrics.EmitTrace("Rule.Cancel", ruleRecord)
	end

	ruleRecord.LastAdmitTime = Scheduler.Now()
	Metrics.EmitTrace("Rule.Admit", ruleRecord)

	if ruleRecord.Policy.Schedule == "Immediate" then
		runEffect(ruleRecord, ruleHandle, payload)
		return
	end

	Scheduler.Defer(function()
		runEffect(ruleRecord, ruleHandle, payload)
	end)
end

local function applyThrottle(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
	local throttle = ruleRecord.Policy.Throttle :: number
	local leading = ruleRecord.Policy.Leading
	local trailing = ruleRecord.Policy.Trailing

	if ruleRecord.ThrottleWindowActive then
		if trailing then
			ruleRecord.ThrottlePending = createPayloadSlot(payload)
		end

		return
	end

	ruleRecord.ThrottleWindowActive = true

	if trailing then
		ruleRecord.ThrottlePending = createPayloadSlot(payload)
	end

	ruleRecord.ThrottleTimerHandle = Scheduler.Delay(throttle, function()
		ruleRecord.ThrottleWindowActive = false
		ruleRecord.ThrottleTimerHandle = nil

		local pending = ruleRecord.ThrottlePending
		ruleRecord.ThrottlePending = nil

		if trailing and pending ~= nil then
			processPayload(ruleRecord, ruleHandle, pending.Value)
		end
	end)

	if leading then
		processPayload(ruleRecord, ruleHandle, payload)
	end
end

local function onSignalFire(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
	if ruleRecord.Destroyed or ruleRecord.EnableCount == 0 then
		return
	end

	if ruleRecord.Policy.Debounce ~= nil then
		Scheduler.Cancel(ruleRecord.DebounceTimerHandle)
		ruleRecord.DebouncePending = createPayloadSlot(payload)
		ruleRecord.DebounceTimerHandle = Scheduler.Delay(ruleRecord.Policy.Debounce :: number, function()
			ruleRecord.DebounceTimerHandle = nil

			local pending = ruleRecord.DebouncePending
			ruleRecord.DebouncePending = nil

			if pending == nil then
				return
			end

			if ruleRecord.Policy.Throttle ~= nil then
				applyThrottle(ruleRecord, ruleHandle, pending.Value)
			else
				processPayload(ruleRecord, ruleHandle, pending.Value)
			end
		end)

		return
	end

	if ruleRecord.Policy.Throttle ~= nil then
		applyThrottle(ruleRecord, ruleHandle, payload)
		return
	end

	processPayload(ruleRecord, ruleHandle, payload)
end

local function connectRuleToConfiguredSignal(ruleHandle: any, ruleRecord: RuleRecord): ()
	ruleRecord.SignalConn = (ruleRecord.SignalHandle :: any):Connect(function(payload: any)
		onSignalFire(ruleRecord, ruleHandle, payload)
	end)
end

local function connectRuleToStoreGuardIfConfigured(ruleRecord: RuleRecord): ()
	if not ruleRecord.Policy.CancelTasksWhenGuardFalse then
		return
	end

	if not Store.IsStore(ruleRecord.GuardValue) then
		return
	end

	ruleRecord.GuardWatchConn = (ruleRecord.GuardValue :: any):Subscribe(function(value: any)
		if value ~= true then
			cancelAllInFlightTasks(ruleRecord, Task.Reason.GuardFalse)
		end
	end, { Immediate = false })
end


-- ── Instance methods ───────────────────────────────────────────────────────────

function Methods:On(signal: Signal.BaseReadableSignal<any>): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.On: rule is destroyed")

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.On: cannot configure while enabled")
	end

	if not Signal.IsLiveSignal(signal :: any) then
		ErrorHandler.RaiseUsageError("Rule.On: signal must be a live Signal")
	end

	ruleRecord.SignalHandle = signal

	return self
end

function Methods:When(guard: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.When: rule is destroyed")

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.When: cannot configure while enabled")
	end

	if not Store.IsStore(guard) and type(guard) ~= "function" then
		ErrorHandler.RaiseUsageError("Rule.When: guard must be a Store or function")
	end

	ruleRecord.GuardValue = guard

	return self
end

function Methods:Run(effect: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Run: rule is destroyed")

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.Run: cannot configure while enabled")
	end

	if type(effect) ~= "function" then
		ErrorHandler.RaiseUsageError("Rule.Run: effect must be a function")
	end

	ruleRecord.EffectFn = effect

	return self
end

function Methods:Policy(policy: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Policy: rule is destroyed")

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.Policy: cannot configure while enabled")
	end

	local policyIsValid, policyErrorMessage = Policy.validatePolicy(policy)

	if not policyIsValid then
		ErrorHandler.RaiseUsageError("Rule.Policy: " .. (policyErrorMessage :: string))
	end

	local resolvedPolicy = Policy.createDefaultPolicy()

	for policyKey, policyValue in policy do
		(resolvedPolicy :: any)[policyKey] = policyValue
	end

	ruleRecord.Policy = resolvedPolicy :: any

	return self
end

function Methods:WithContext(ctx: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.WithContext: rule is destroyed")

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.WithContext: cannot configure while enabled")
	end

	if not Context.IsContext(ctx) then
		ErrorHandler.RaiseUsageError("Rule.WithContext: ctx must be a Context")
	end

	ruleRecord.WithCtxHandle = ctx

	return self
end

function Methods:Enable(ctx: any?): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Enable: rule is destroyed")

	if ruleRecord.SignalHandle == nil then
		ErrorHandler.RaiseUsageError("Rule.Enable: signal is not configured")
	end

	if ruleRecord.EffectFn == nil then
		ErrorHandler.RaiseUsageError("Rule.Enable: effect is not configured")
	end

	if ctx ~= nil and not Context.IsContext(ctx) then
		ErrorHandler.RaiseUsageError("Rule.Enable: ctx must be a Context")
	end

	if ctx ~= nil then
		ruleRecord.EnableCtxHandle = ctx
	end

	ruleRecord.EnableCount += 1

	if ruleRecord.EnableCount == 1 then
		connectRuleToConfiguredSignal(self, ruleRecord)
		connectRuleToStoreGuardIfConfigured(ruleRecord)
		Metrics.EmitTrace("Rule.Enable", ruleRecord)
	end

	return self
end

function Methods:Disable(): ()
	local ruleRecord = Records.GetRuleRecord(self)

	if ruleRecord == nil or ruleRecord.EnableCount == 0 then
		return
	end

	ruleRecord.EnableCount -= 1

	if ruleRecord.EnableCount > 0 then
		return
	end

	disconnectRuleFromConfiguredSignal(ruleRecord)
	disconnectRuleFromStoreGuard(ruleRecord)
	cancelAllInFlightTasks(ruleRecord, Task.Reason.ModeExit)
	runDisposer(ruleRecord)
	clearScheduledTimingState(ruleRecord)
	Metrics.EmitTrace("Rule.Disable", ruleRecord)
end

function Methods:Destroy(): ()
	local ruleRecord = Records.GetRuleRecord(self)

	if ruleRecord == nil or ruleRecord.Destroyed then
		return
	end

	if ruleRecord.EnableCount > 0 then
		ruleRecord.EnableCount = 1
		Methods.Disable(self)
	end

	ruleRecord.Destroyed = true
	ruleRecord.EnableCount = 0
	ruleRecord.SignalHandle = nil
	ruleRecord.GuardValue = nil
	ruleRecord.EffectFn = nil
	ruleRecord.WithCtxHandle = nil
	ruleRecord.EnableCtxHandle = nil

	Metrics.EmitTrace("Rule.Destroy", ruleRecord)
end

function Methods:IsEnabled(): boolean
	local ruleRecord = Records.GetRuleRecord(self)
	return ruleRecord ~= nil and ruleRecord.EnableCount > 0
end

function Methods:IsDestroyed(): boolean
	local ruleRecord = Records.GetRuleRecord(self)
	return ruleRecord == nil or ruleRecord.Destroyed
end

function Methods:Name(): string
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Name: invalid rule")
	return if ruleRecord.Policy.Tag ~= nil then ruleRecord.Policy.Tag :: string else ruleRecord.RuleName
end

function Methods:Metrics(): Metrics
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Metrics: invalid rule")

	return {
		Runs = ruleRecord.Runs,
		Skipped = ruleRecord.Skipped,
		Errors = ruleRecord.Errors,
		AvgMs = if ruleRecord.Runs > 0 then ruleRecord.TotalMs / ruleRecord.Runs else 0,
		CollectedErrors = table.clone(ruleRecord.CollectedErrors),
	}
end

function Methods:ResetMetrics(): ()
	local ruleRecord = getRequiredRuleRecord(self, "Rule.ResetMetrics: invalid rule")

	ruleRecord.Runs = 0
	ruleRecord.Skipped = 0
	ruleRecord.Errors = 0
	ruleRecord.TotalMs = 0
	table.clear(ruleRecord.CollectedErrors)
end


-- ── Public API ─────────────────────────────────────────────────────────────────

local exhaustConcurrency: "Exhaust" = "Exhaust"
local mergeConcurrency: "Merge" = "Merge"
local concatConcurrency: "Concat" = "Concat"
local switchConcurrency: "Switch" = "Switch"

local dropOverflow: "Drop" = "Drop"
local latestOverflow: "Latest" = "Latest"
local fifoOverflow: "Fifo" = "Fifo"

local immediateSchedule: "Immediate" = "Immediate"
local deferredSchedule: "Deferred" = "Deferred"

Rule.Concurrency = table.freeze({
	Exhaust = exhaustConcurrency,
	Merge = mergeConcurrency,
	Concat = concatConcurrency,
	Switch = switchConcurrency,
}) :: ConcurrencySet

Rule.Overflow = table.freeze({
	Drop = dropOverflow,
	Latest = latestOverflow,
	Fifo = fifoOverflow,
}) :: OverflowSet

Rule.Schedule = table.freeze({
	Immediate = immediateSchedule,
	Deferred = deferredSchedule,
}) :: ScheduleSet

function Rule.New<ContextValue, Payload>(name: string): Rule<ContextValue, Payload>
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("Rule.New: name must be a non-empty string")
	end

	-- Opaque handle: setmetatable gives the handle its methods at runtime.
	local ruleHandle = Records.CreateRuleHandle(name, ruleMeta)

	return ruleHandle :: Rule<ContextValue, Payload>
end

function Rule.IsRule(value: unknown): boolean
	return Records.ValueIsRuleHandle(value)
end

function Rule.DefaultPolicy(): Policy
	return Policy.createDefaultPolicy() :: Policy
end

function Rule.ValidatePolicy(policy: PartialPolicy): (boolean, string?)
	return Policy.validatePolicy(policy :: any)
end

function Rule.SetTracer(tracer: ((TraceEvent) -> ())?): ()
	Metrics.SetTracer(tracer)
end

return table.freeze(Rule) :: RuleModule

