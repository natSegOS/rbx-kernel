--!strict

local Scheduler = require(script.Parent.Scheduler)

local Combinators = require(script._Combinators)
local Constructors = require(script._Constructors)
local Records = require(script._Records)
local Types = require(script._Types)
local Validation = require(script._Validation)

export type Status = Types.Status
export type CancellationReason = Types.CancellationReason
export type Backoff = Types.Backoff
export type Token = Types.Token
export type Task<T> = Types.Task<T>
export type TaskGroup = Types.TaskGroup
export type TaskOptions = Types.TaskOptions
export type GroupOptions = Types.GroupOptions
export type RetryOptions = Combinators.RetryOptions
export type SettledResult = Combinators.SettledResult
export type TraceEvent = Types.TraceEvent

export type TaskModule = {
	Status: Types.StatusSet,
	Reason: Types.ReasonSet,
	Backoff: Types.BackoffSet,

	Start: <Value>(taskBody: (Types.Token) -> Value, options: Types.TaskOptions?) -> Types.Task<Value>,
	Delay: <Value>(seconds: number, delayedCallback: (() -> Value)?) -> Types.Task<Value?>,
	Sleep: (seconds: number, token: Types.Token?) -> (boolean, string?),
	Resolved: <Value>(value: Value) -> Types.Task<Value>,
	Rejected: (errorValue: unknown) -> Types.Task<never>,
	Cancelled: (reason: string?) -> Types.Task<never>,

	All: <Value>(tasks: { Types.Task<Value> }) -> Types.Task<{ Value }>,
	Race: <Value>(tasks: { Types.Task<Value> }) -> Types.Task<Value>,
	Any: <Value>(tasks: { Types.Task<Value> }) -> Types.Task<Value>,
	AllSettled: (tasks: { Types.Task<unknown> }) -> Types.Task<{ Combinators.SettledResult }>,
	Timeout: <Value>(inner: Types.Task<Value> | (() -> Types.Task<Value>), seconds: number, reason: string?) -> Types.Task<Value>,
	Retry: <Value>(makeAttempt: (Types.Token) -> Value | Types.Task<Value>, options: Combinators.RetryOptions) -> Types.Task<Value>,
	FromRoblox: (robloxSignal: RBXScriptSignal, untilSignal: RBXScriptSignal?) -> Types.Task<{ any }>,

	Group: (options: Types.GroupOptions?) -> Types.TaskGroup,

	IsTask: (value: unknown) -> boolean,
	IsToken: (value: unknown) -> boolean,
	IsGroup: (value: unknown) -> boolean,
	SetTracer: (tracer: ((Types.TraceEvent) -> ())?) -> (),
}

local Task = {} :: TaskModule

Task.Status = Records.Status
Task.Reason = Records.Reason
Task.Backoff = Records.Backoff

function Task.Start<Value>(taskBody: (Types.Token) -> Value, options: Types.TaskOptions?): Types.Task<Value>
	Validation.ensureValueIsFunction(taskBody, "Task.Start: fn must be a function")

	local taskName = Records.ValidateTaskOptions(options, "Task.Start")
	local task, taskRecord = Records.CreatePendingTaskRecord(taskName)

	Scheduler.Defer(function()
		if taskRecord.Status ~= Records.Status.Pending then
			return
		end

		local bodySucceeded, bodyResult = pcall(function()
			return taskBody(taskRecord.Token)
		end)

		if taskRecord.Status ~= Records.Status.Pending then
			return
		end

		if bodySucceeded then
			Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, bodyResult)
		else
			Records.SettlePendingTask(taskRecord, Records.Status.Errored, bodyResult)
		end
	end)

	return task :: Types.Task<Value>
end

function Task.Delay<Value>(seconds: number, delayedCallback: (() -> Value)?): Types.Task<Value?>
	return Constructors.Delay(seconds, delayedCallback) :: Types.Task<Value?>
end

function Task.Sleep(seconds: number, token: Types.Token?): (boolean, string?)
	return Constructors.Sleep(seconds, token)
end

function Task.Resolved<Value>(value: Value): Types.Task<Value>
	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, value)
	return task :: Types.Task<Value>
end

function Task.Rejected(errorValue: unknown): Types.Task<never>
	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Errored, errorValue)
	return task :: Types.Task<never>
end

function Task.Cancelled(reason: string?): Types.Task<never>
	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Cancelled, reason or Records.Reason.User)
	return task :: Types.Task<never>
end

function Task.All<Value>(tasks: { Types.Task<Value> }): Types.Task<{ Value }>
	return Combinators.All(tasks)
end

function Task.Race<Value>(tasks: { Types.Task<Value> }): Types.Task<Value>
	return Combinators.Race(tasks)
end

function Task.Any<Value>(tasks: { Types.Task<Value> }): Types.Task<Value>
	return Combinators.Any(tasks)
end

function Task.AllSettled(tasks: { Types.Task<unknown> }): Types.Task<{ Combinators.SettledResult }>
	return Combinators.AllSettled(tasks)
end

function Task.Timeout<Value>(inner: Types.Task<Value> | (() -> Types.Task<Value>), seconds: number, reason: string?): Types.Task<Value>
	return Combinators.Timeout(inner, seconds, reason)
end

function Task.Retry<Value>(
	makeAttempt: (Types.Token) -> Value | Types.Task<Value>,
	options: Combinators.RetryOptions
): Types.Task<Value>
	return Combinators.Retry(makeAttempt, options)
end

function Task.FromRoblox(robloxSignal: RBXScriptSignal, untilSignal: RBXScriptSignal?): Types.Task<{ any }>
	return Combinators.FromRoblox(robloxSignal, untilSignal)
end

function Task.Group(options: Types.GroupOptions?): Types.TaskGroup
	local groupName = Records.ValidateGroupOptions(options, "Task.Group")
	local group = Records.CreateGroupRecord(groupName)
	return group
end

function Task.IsTask(value: unknown): boolean
	return Records.ValueIsLiveTask(value)
end

function Task.IsToken(value: unknown): boolean
	return Records.ValueIsLiveToken(value)
end

function Task.IsGroup(value: unknown): boolean
	return Records.ValueIsLiveGroup(value)
end

function Task.SetTracer(tracer: ((Types.TraceEvent) -> ())?): ()
	Records.SetTracer(tracer)
end

return table.freeze(Task)
