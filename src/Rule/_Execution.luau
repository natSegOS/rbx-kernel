--!strict

local Context = require(script.Parent.Parent.Context)
local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Parent.Scheduler)
local Signal = require(script.Parent.Parent.Signal)
local Store = require(script.Parent.Parent.Store)
local Task = require(script.Parent.Parent.Task)

local Policy = require(script.Parent._Policy)
local Records = require(script.Parent._Records)
local Types = require(script.Parent._Types)

export type Concurrency = Types.Concurrency
export type Overflow = Types.Overflow
export type Schedule = Types.Schedule
export type ConcurrencySet = Types.ConcurrencySet
export type OverflowSet = Types.OverflowSet
export type ScheduleSet = Types.ScheduleSet
export type RuleFrame = Types.RuleFrame
export type Guard<Ctx, Payload> = Types.Guard<Ctx, Payload>
export type Effect<Ctx, Payload> = Types.Effect<Ctx, Payload>
export type RetryOptions = Types.RetryOptions
export type Policy = Types.Policy
export type PartialPolicy = Types.PartialPolicy
export type Metrics = Types.Metrics
export type TraceEvent = Types.TraceEvent
export type Rule<Ctx, Payload> = Types.Rule<Ctx, Payload>
export type RuleModule = Types.RuleModule

type RuleRecord = Records.RuleRecord
type PayloadSlot = Records.PayloadSlot

local activeTracer: ((TraceEvent) -> ())? = nil
local emptyRootContext: any = nil

local ruleMethods = {}
local Rule = {} :: any

function Rule.New<Ctx, Payload>(name: string): Rule<Ctx, Payload>
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("Rule.New: name must be a non-empty string")
	end

	local ruleHandle = Records.CreateRuleHandle(name, ruleMethods)

	return ruleHandle :: any
end

function Rule.IsRule(value: unknown): boolean
	return Records.ValueIsRuleHandle(value)
end

function Rule.DefaultPolicy(): Policy
	return (Policy.createDefaultPolicy() :: any) :: Policy
end

function Rule.ValidatePolicy(policy: PartialPolicy): (boolean, string?)
	return Policy.validatePolicy(policy :: any)
end

function Rule.SetTracer(fn: ((TraceEvent) -> ())?): ()
	if fn ~= nil and type(fn) ~= "function" then
		ErrorHandler.RaiseUsageError("Rule.SetTracer: fn must be a function or nil")
	end

	activeTracer = fn
end

function ruleMethods:On(signal: Signal.BaseReadableSignal<any>): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.On: rule is destroyed")

	if ruleRecord.Destroyed then
		ErrorHandler.RaiseUsageError("Rule.On: rule is destroyed")
	end

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.On: cannot configure while enabled")
	end

	if not Signal.IsLiveSignal(signal :: any) then
		ErrorHandler.RaiseUsageError("Rule.On: signal must be a live Signal")
	end

	ruleRecord.SignalHandle = signal

	return self
end

function ruleMethods:When(guard: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.When: rule is destroyed")

	if ruleRecord.Destroyed then
		ErrorHandler.RaiseUsageError("Rule.When: rule is destroyed")
	end

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.When: cannot configure while enabled")
	end

	if not Store.IsStore(guard) and type(guard) ~= "function" then
		ErrorHandler.RaiseUsageError("Rule.When: guard must be a Store or function")
	end

	ruleRecord.GuardValue = guard

	return self
end

function ruleMethods:Run(effect: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Run: rule is destroyed")

	if ruleRecord.Destroyed then
		ErrorHandler.RaiseUsageError("Rule.Run: rule is destroyed")
	end

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.Run: cannot configure while enabled")
	end

	if type(effect) ~= "function" then
		ErrorHandler.RaiseUsageError("Rule.Run: effect must be a function")
	end

	ruleRecord.EffectFn = effect

	return self
end

function ruleMethods:Policy(policy: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Policy: rule is destroyed")

	if ruleRecord.Destroyed then
		ErrorHandler.RaiseUsageError("Rule.Policy: rule is destroyed")
	end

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

function ruleMethods:WithContext(ctx: any): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.WithContext: rule is destroyed")

	if ruleRecord.Destroyed then
		ErrorHandler.RaiseUsageError("Rule.WithContext: rule is destroyed")
	end

	if ruleRecord.EnableCount > 0 then
		ErrorHandler.RaiseUsageError("Rule.WithContext: cannot configure while enabled")
	end

	if not Context.IsContext(ctx) then
		ErrorHandler.RaiseUsageError("Rule.WithContext: ctx must be a Context")
	end

	ruleRecord.WithCtxHandle = ctx

	return self
end

function ruleMethods:Enable(ctx: any?): any
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Enable: rule is destroyed")

	if ruleRecord.Destroyed then
		ErrorHandler.RaiseUsageError("Rule.Enable: rule is destroyed")
	end

	if ruleRecord.SignalHandle == nil then
		ErrorHandler.RaiseUsageError("Rule.Enable: signal is not configured")
	end

	if ruleRecord.EffectFn == nil then
		ErrorHandler.RaiseUsageError("Rule.Enable: effect is not configured")
	end

	if ctx ~= nil and not Context.IsContext(ctx) then
		ErrorHandler.RaiseUsageError("Rule.Enable: ctx must be Context")
	end

	if ctx ~= nil then
		ruleRecord.EnableCtxHandle = ctx
	end

	ruleRecord.EnableCount += 1

	if ruleRecord.EnableCount == 1 then
		connectRuleToConfiguredSignal(self, ruleRecord)
		connectRuleToStoreGuardIfConfigured(ruleRecord)
		emitTrace("Rule.Enable", ruleRecord)
	end

	return self
end

function ruleMethods:Disable(): ()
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
	emitTrace("Rule.Disable", ruleRecord)
end

function ruleMethods:Destroy(): ()
	local ruleRecord = Records.GetRuleRecord(self)

	if ruleRecord == nil or ruleRecord.Destroyed then
		return
	end

	if ruleRecord.EnableCount > 0 then
		ruleRecord.EnableCount = 1
		ruleMethods.Disable(self)
	end

	ruleRecord.Destroyed = true
	ruleRecord.EnableCount = 0
	ruleRecord.SignalHandle = nil
	ruleRecord.GuardValue = nil
	ruleRecord.EffectFn = nil
	ruleRecord.WithCtxHandle = nil
	ruleRecord.EnableCtxHandle = nil

	emitTrace("Rule.Destroy", ruleRecord)
end

function ruleMethods:IsEnabled(): boolean
	local ruleRecord = Records.GetRuleRecord(self)

	return ruleRecord ~= nil and ruleRecord.EnableCount > 0
end

function ruleMethods:IsDestroyed(): boolean
	local ruleRecord = Records.GetRuleRecord(self)

	return ruleRecord == nil or ruleRecord.Destroyed
end

function ruleMethods:Name(): string
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Name: invalid rule")

	return if ruleRecord.Policy.Tag ~= nil then ruleRecord.Policy.Tag :: string else ruleRecord.RuleName
end

function ruleMethods:Metrics(): Metrics
	local ruleRecord = getRequiredRuleRecord(self, "Rule.Metrics: invalid rule")

	return {
		Runs = ruleRecord.Runs,
		Skipped = ruleRecord.Skipped,
		Errors = ruleRecord.Errors,
		AvgMs = if ruleRecord.Runs > 0 then ruleRecord.TotalMs / ruleRecord.Runs else 0,
		CollectedErrors = table.clone(ruleRecord.CollectedErrors),
	}
end

function ruleMethods:ResetMetrics(): ()
	local ruleRecord = getRequiredRuleRecord(self, "Rule.ResetMetrics: invalid rule")

	ruleRecord.Runs = 0
	ruleRecord.Skipped = 0
	ruleRecord.Errors = 0
	ruleRecord.TotalMs = 0
	table.clear(ruleRecord.CollectedErrors)
end

function getRequiredRuleRecord(ruleHandle: any, usageErrorMessage: string): RuleRecord
	local ruleRecord = Records.GetRuleRecord(ruleHandle)

	if ruleRecord == nil then
		ErrorHandler.RaiseUsageError(usageErrorMessage)
	end

	return ruleRecord
end

function emitTrace(event: string, ruleRecord: RuleRecord): ()
	if activeTracer == nil then
		return
	end

	local tracer = activeTracer :: (TraceEvent) -> ()

	ErrorHandler.Protect(function()
		tracer({
			Event = event,
			RuleName = ruleRecord.RuleName,
			Tag = ruleRecord.Policy.Tag,
		})
	end, "Rule", "Trace")
end

function handleEffectError(ruleRecord: RuleRecord, errorValue: unknown): ()
	ruleRecord.Errors += 1

	local errorPolicy = ruleRecord.Policy.ErrorPolicy

	ErrorHandler.Report({
		Module = "Rule",
		Phase = "Effect",
		Name = ruleRecord.RuleName,
		Error = errorValue,
	}, errorPolicy)

	if errorPolicy == ErrorHandler.Policy.Collect then
		table.insert(ruleRecord.CollectedErrors, errorValue)
	end
end

function resolveCtx(ruleRecord: RuleRecord): any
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

function evalGuard(ruleRecord: RuleRecord, payload: any, frame: RuleFrame): boolean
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

local runEffect: (ruleRecord: RuleRecord, ruleHandle: any, payload: any) -> ()

function concatDrain(ruleRecord: RuleRecord, ruleHandle: any): ()
	if #ruleRecord.ConcatQueue == 0 then
		ruleRecord.ConcatRunning = false
		return
	end

	local slot = table.remove(ruleRecord.ConcatQueue, 1) :: PayloadSlot

	runEffect(ruleRecord, ruleHandle, slot.Value)
end

function trackTask(ruleRecord: RuleRecord, ruleHandle: any, taskHandle: any, startMs: number): ()
	ruleRecord.InFlight[taskHandle] = true
	ruleRecord.InFlightCount += 1

	taskHandle:Finally(function(status: Task.Status, _value: unknown?)
		ruleRecord.InFlight[taskHandle] = nil
		ruleRecord.InFlightCount -= 1

		local endMs = Scheduler.Now() * 1000
		ruleRecord.TotalMs += endMs - startMs

		if status == "Errored" or status == "Cancelled" then
			ruleRecord.Errors += 1
			emitTrace("Rule.Error", ruleRecord)
		else
			emitTrace("Rule.Done", ruleRecord)
		end

		if ruleRecord.Policy.Concurrency == "Concat" then
			concatDrain(ruleRecord, ruleHandle)
		end
	end)
end

function runDisposer(ruleRecord: RuleRecord): ()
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

function doOnce(ruleRecord: RuleRecord, ruleHandle: any): ()
	if ruleRecord.EnableCount == 0 then
		return
	end

	emitTrace("Rule.Once", ruleRecord)
	ruleRecord.EnableCount = 0
	disconnectRuleFromConfiguredSignal(ruleRecord)
	disconnectRuleFromStoreGuard(ruleRecord)
	clearScheduledTimingState(ruleRecord)
	emitTrace("Rule.Disable", ruleRecord)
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
		skipPayload(ruleRecord)

		if ruleRecord.Policy.Concurrency == "Concat" then
			concatDrain(ruleRecord, ruleHandle)
		end

		return
	end

	local startMs = Scheduler.Now() * 1000
	ruleRecord.Runs += 1
	emitTrace("Rule.Start", ruleRecord)

	if ruleRecord.Policy.Retry ~= nil then
		local retryTask = Task.Retry(function(token: Task.Token)
			return (ruleRecord.EffectFn :: any)(contextValue, payload, createRuleFrame(ruleRecord, token))
		end, ruleRecord.Policy.Retry :: Task.RetryOptions)

		trackTask(ruleRecord, ruleHandle, retryTask, startMs)
		disableRuleAfterRunIfConfigured(ruleRecord, ruleHandle)

		return
	end

	local effectSucceeded, effectResult = pcall(ruleRecord.EffectFn :: any, contextValue, payload, frame)

	if not effectSucceeded then
		handleEffectError(ruleRecord, effectResult)
		emitTrace("Rule.Error", ruleRecord)
		recordElapsedRunTime(ruleRecord, startMs)
		drainConcatQueueAfterRunIfNeeded(ruleRecord, ruleHandle)

		return
	end

	if Task.IsTask(effectResult) then
		trackTask(ruleRecord, ruleHandle, effectResult, startMs)
		disableRuleAfterRunIfConfigured(ruleRecord, ruleHandle)

		return
	end

	recordElapsedRunTime(ruleRecord, startMs)

	if type(effectResult) == "function" then
		runDisposer(ruleRecord)
		ruleRecord.Disposer = effectResult :: () -> ()
	end

	emitTrace("Rule.Done", ruleRecord)
	drainConcatQueueAfterRunIfNeeded(ruleRecord, ruleHandle)
	disableRuleAfterRunIfConfigured(ruleRecord, ruleHandle)
end

function processPayload(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
	if ruleRecord.Destroyed or ruleRecord.EnableCount == 0 then
		return
	end

	local frame = createRuleFrame(ruleRecord, nil)

	if payloadIsInsideCooldownWindow(ruleRecord) then
		skipPayload(ruleRecord)
		return
	end

	if not evalGuard(ruleRecord, payload, frame) then
		skipPayload(ruleRecord)
		return
	end

	local concurrency = ruleRecord.Policy.Concurrency

	if concurrency == "Exhaust" and ruleRecord.InFlightCount > 0 then
		skipPayload(ruleRecord)
		return
	end

	if concurrency == "Merge" and ruleRecord.InFlightCount >= ruleRecord.Policy.Capacity then
		skipPayload(ruleRecord)
		return
	end

	if concurrency == "Concat" and not admitPayloadIntoConcatQueue(ruleRecord, payload) then
		return
	end

	if concurrency == "Switch" then
		cancelAllInFlightTasks(ruleRecord, Task.Reason.Superseded)
		emitTrace("Rule.Cancel", ruleRecord)
	end

	ruleRecord.LastAdmitTime = Scheduler.Now()
	emitTrace("Rule.Admit", ruleRecord)

	if ruleRecord.Policy.Schedule == "Immediate" then
		runEffect(ruleRecord, ruleHandle, payload)
		return
	end

	Scheduler.Defer(function()
		runEffect(ruleRecord, ruleHandle, payload)
	end)
end

function applyThrottle(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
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

function onSignalFire(ruleRecord: RuleRecord, ruleHandle: any, payload: any): ()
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

function createRuleFrame(ruleRecord: RuleRecord, token: Task.Token?): RuleFrame
	return {
		RuleName = ruleRecord.Policy.Tag or ruleRecord.RuleName,
		Now = Scheduler.Now,
		Token = token,
	}
end

function createPayloadSlot(payload: any): PayloadSlot
	return {
		HasValue = true,
		Value = payload,
	}
end

function skipPayload(ruleRecord: RuleRecord): ()
	ruleRecord.Skipped += 1
	emitTrace("Rule.Skip", ruleRecord)
end

function payloadIsInsideCooldownWindow(ruleRecord: RuleRecord): boolean
	if ruleRecord.Policy.Cooldown == nil then
		return false
	end

	if ruleRecord.LastAdmitTime == nil then
		return false
	end

	return Scheduler.Now() - ruleRecord.LastAdmitTime < (ruleRecord.Policy.Cooldown :: number)
end

function admitPayloadIntoConcatQueue(ruleRecord: RuleRecord, payload: any): boolean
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
		skipPayload(ruleRecord)
		return false
	end

	if overflow == "Latest" then
		ruleRecord.ConcatQueue[queueLength] = createPayloadSlot(payload)
		return false
	end

	if overflow == "Fifo" then
		table.remove(ruleRecord.ConcatQueue, 1)
		table.insert(ruleRecord.ConcatQueue, createPayloadSlot(payload))
		return false
	end

	return false
end

function drainConcatQueueAfterRunIfNeeded(ruleRecord: RuleRecord, ruleHandle: any): ()
	if ruleRecord.Policy.Concurrency == "Concat" then
		concatDrain(ruleRecord, ruleHandle)
	end
end

function disableRuleAfterRunIfConfigured(ruleRecord: RuleRecord, ruleHandle: any): ()
	if ruleRecord.Policy.Once then
		doOnce(ruleRecord, ruleHandle)
	end
end

function recordElapsedRunTime(ruleRecord: RuleRecord, startMs: number): ()
	local endMs = Scheduler.Now() * 1000
	ruleRecord.TotalMs += endMs - startMs
end

function connectRuleToConfiguredSignal(ruleHandle: any, ruleRecord: RuleRecord): ()
	ruleRecord.SignalConn = (ruleRecord.SignalHandle :: any):Connect(function(payload: any)
		onSignalFire(ruleRecord, ruleHandle, payload)
	end)
end

function connectRuleToStoreGuardIfConfigured(ruleRecord: RuleRecord): ()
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

function disconnectRuleFromConfiguredSignal(ruleRecord: RuleRecord): ()
	if ruleRecord.SignalConn ~= nil then
		ruleRecord.SignalConn:Disconnect()
		ruleRecord.SignalConn = nil
	end
end

function disconnectRuleFromStoreGuard(ruleRecord: RuleRecord): ()
	if ruleRecord.GuardWatchConn ~= nil then
		ruleRecord.GuardWatchConn:Disconnect()
		ruleRecord.GuardWatchConn = nil
	end
end

function cancelAllInFlightTasks(ruleRecord: RuleRecord, reason: string): ()
	local tasksToCancel = {}

	for taskHandle in ruleRecord.InFlight do
		table.insert(tasksToCancel, taskHandle)
	end

	for _, taskHandle in tasksToCancel do
		(taskHandle :: any):Cancel(reason)
	end
end

function clearScheduledTimingState(ruleRecord: RuleRecord): ()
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

return Rule :: Types.RuleModule
