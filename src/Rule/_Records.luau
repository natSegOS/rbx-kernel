--!strict

local Connection = require(script.Parent.Parent.Connection)
local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Task = require(script.Parent.Parent.Task)

local Policy = require(script.Parent._Policy)
local Types = require(script.Parent._Types)

type Concurrency = Types.Concurrency
type Overflow = Types.Overflow
type Schedule = Types.Schedule
type RuleFrame = Types.RuleFrame

export type PolicyRecord = {
	Concurrency: Concurrency,
	Capacity: number,
	Overflow: Overflow,
	Cooldown: number?,
	Debounce: number?,
	Throttle: number?,
	Leading: boolean,
	Trailing: boolean,
	Schedule: Schedule,
	RecheckGuardBeforeRun: boolean,
	CancelTasksWhenGuardFalse: boolean,
	Once: boolean,
	ErrorPolicy: ErrorHandler.Policy?,
	Retry: Task.RetryOptions?,
	Trace: boolean,
	Tag: string?,
}

export type PayloadSlot = {
	HasValue: boolean,
	Value: any,
}

export type RuleRecord = {
	Destroyed: boolean,
	EnableCount: number,
	RuleName: string,

	SignalHandle: any?,
	GuardValue: any?,
	EffectFn: ((any, any, RuleFrame) -> any)?,
	WithCtxHandle: any?,
	EnableCtxHandle: any?,

	Policy: PolicyRecord,

	SignalConn: Connection.Connection?,
	GuardWatchConn: Connection.Connection?,

	DebounceTimerHandle: any?,
	DebouncePending: PayloadSlot?,

	ThrottleWindowActive: boolean,
	ThrottleTimerHandle: any?,
	ThrottlePending: PayloadSlot?,

	LastAdmitTime: number?,

	InFlight: { [any]: boolean },
	InFlightCount: number,
	ConcatQueue: { PayloadSlot },
	ConcatRunning: boolean,
	Disposer: (() -> ())?,

	Runs: number,
	Skipped: number,
	Errors: number,
	TotalMs: number,
	CollectedErrors: { unknown },
}

local Records = {}

local ruleRecordByHandle: { [any]: RuleRecord } = setmetatable({}, {
	__mode = "k",
}) :: any

function Records.CreateRuleHandle(ruleName: string, ruleMethods: { [any]: any }): (any, RuleRecord)
	local ruleRecord = createRuleRecord(ruleName)
	local ruleHandle = setmetatable({}, createRuleMetatable(ruleMethods))

	ruleRecordByHandle[ruleHandle] = ruleRecord

	return ruleHandle, ruleRecord
end

function Records.GetRuleRecord(ruleHandle: any): RuleRecord?
	return ruleRecordByHandle[ruleHandle]
end

function Records.ValueIsRuleHandle(value: unknown): boolean
	return type(value) == "table"
		and getmetatable(value :: any) == "Rule"
		and ruleRecordByHandle[value :: any] ~= nil
end

function createRuleRecord(ruleName: string): RuleRecord
	return {
		Destroyed = false,
		EnableCount = 0,
		RuleName = ruleName,
		SignalHandle = nil,
		GuardValue = nil,
		EffectFn = nil,
		WithCtxHandle = nil,
		EnableCtxHandle = nil,
		Policy = Policy.createDefaultPolicy(),
		SignalConn = nil,
		GuardWatchConn = nil,
		DebounceTimerHandle = nil,
		DebouncePending = nil,
		ThrottleWindowActive = false,
		ThrottleTimerHandle = nil,
		ThrottlePending = nil,
		LastAdmitTime = nil,
		InFlight = {},
		InFlightCount = 0,
		ConcatQueue = {},
		ConcatRunning = false,
		Disposer = nil,
		Runs = 0,
		Skipped = 0,
		Errors = 0,
		TotalMs = 0,
		CollectedErrors = {},
	} :: any
end

function createRuleMetatable(ruleMethods: { [any]: any }): { [any]: any }
	return {
		__metatable = "Rule",
		__index = ruleMethods,
		__newindex = function(_, key: string)
			ErrorHandler.RaiseUsageError(`Rule: '{key}' is read-only`)
		end,
	}
end

return table.freeze(Records)
