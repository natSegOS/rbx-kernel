--!strict

local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Parent.Scheduler)
local Types = require(script.Parent._Types)
local Validation = require(script.Parent._Validation)

type Status = Types.Status
type Token = Types.Token
type Task<T> = Types.Task<T>
type TaskGroup = Types.TaskGroup
type TaskOptions = Types.TaskOptions
type GroupOptions = Types.GroupOptions
type TraceEvent = Types.TraceEvent
type StatusSet = Types.StatusSet
type ReasonSet = Types.ReasonSet
type BackoffSet = Types.BackoffSet

type FinallyCallback = (status: Status, value: unknown?) -> ()
type CancellationCallback = (reason: string?) -> ()

export type TokenRecord = {
	Cancelled: boolean,
	Reason: string?,
	CancellationCallbacks: { CancellationCallback }?,
}

export type TaskRecord = {
	Status: Status,
	Value: unknown?,
	Error: unknown?,
	Reason: string?,
	Name: string?,
	Token: Token,
	TokenRecord: TokenRecord,
	FinallyCallbacks: { FinallyCallback }?,
}

export type GroupRecord = {
	Name: string?,
	Destroyed: boolean,
	PendingTasks: { [Task<any>]: boolean },
}


local taskRecords: { [Task<any>]: TaskRecord } = setmetatable({}, { __mode = "k" }) :: any
local tokenRecords: { [Token]: TokenRecord } = setmetatable({}, { __mode = "k" }) :: any
local groupRecords: { [TaskGroup]: GroupRecord } = setmetatable({}, { __mode = "k" }) :: any

local activeTracer: ((TraceEvent) -> ())? = nil

local Records = {}


-- ── Enum ──────────────────────────────────────────────────────────────────────

local pendingStatus: "Pending" = "Pending"
local fulfilledStatus: "Fulfilled" = "Fulfilled"
local cancelledStatus: "Cancelled" = "Cancelled"
local erroredStatus: "Errored" = "Errored"

local statusEnum: StatusSet = table.freeze({
	Pending = pendingStatus,
	Fulfilled = fulfilledStatus,
	Cancelled = cancelledStatus,
	Errored = erroredStatus,
})

Records.Status = statusEnum

Records.Reason = table.freeze({
	ModeExit = "ModeExit",
	GuardFalse = "GuardFalse",
	Superseded = "Superseded",
	Timeout = "Timeout",
	User = "User",
	Shutdown = "Shutdown",
	Capacity = "Capacity",
}) :: ReasonSet

local fixedBackoff: "Fixed" = "Fixed"
local expoBackoff: "Expo" = "Expo"

local backoffEnum: BackoffSet = table.freeze({
	Fixed = fixedBackoff,
	Expo = expoBackoff,
})

Records.Backoff = backoffEnum


-- ── Tracer ────────────────────────────────────────────────────────────────────

function Records.SetTracer(tracer: ((TraceEvent) -> ())?): ()
	if tracer ~= nil and typeof(tracer) ~= "function" then
		Validation.raiseUsageError("Task.SetTracer: tracer must be a function or nil")
	end

	activeTracer = tracer
end

function Records.EmitTrace(eventName: "Start" | "Done" | "Cancel" | "Error", taskRecord: TaskRecord): ()
	local tracer = activeTracer

	if tracer == nil then
		return
	end

	ErrorHandler.Protect(function()
		tracer({
			Event = eventName,
			Name = taskRecord.Name,
			Status = taskRecord.Status,
		})
	end, "Task", "Tracer", taskRecord.Name)
end


-- ── Lazy-append helpers ───────────────────────────────────────────────────────

function Records.AppendToFinallyCallbacks(taskRecord: TaskRecord, callback: FinallyCallback): ()
	if taskRecord.FinallyCallbacks == nil then
		taskRecord.FinallyCallbacks = {}
	end
	table.insert(taskRecord.FinallyCallbacks :: { FinallyCallback }, callback)
end

function Records.AppendToCancellationCallbacks(tokenRecord: TokenRecord, callback: CancellationCallback): ()
	if tokenRecord.CancellationCallbacks == nil then
		tokenRecord.CancellationCallbacks = {}
	end
	table.insert(tokenRecord.CancellationCallbacks :: { CancellationCallback }, callback)
end


-- ── Record creation ───────────────────────────────────────────────────────────

function Records.CreateTokenRecord(tokenMeta: { [string]: any }): (Token, TokenRecord)
	local token = setmetatable({}, tokenMeta) :: any
	local tokenRecord: TokenRecord = {
		Cancelled = false,
		Reason = nil,
		CancellationCallbacks = nil,
	}

	tokenRecords[token] = tokenRecord

	return token, tokenRecord
end

function Records.CreatePendingTaskRecord(
	taskMeta: { [string]: any },
	tokenMeta: { [string]: any },
	name: string?
): (Task<any>, TaskRecord)
	local token, tokenRecord = Records.CreateTokenRecord(tokenMeta)
	local task = setmetatable({}, taskMeta) :: any
	local taskRecord: TaskRecord = {
		Status = Records.Status.Pending,
		Value = nil,
		Error = nil,
		Reason = nil,
		Name = name,
		Token = token,
		TokenRecord = tokenRecord,
		FinallyCallbacks = nil,
	}

	taskRecords[task] = taskRecord
	Records.EmitTrace("Start", taskRecord)

	return task, taskRecord
end

function Records.CreateGroupRecord(groupMeta: { [string]: any }, name: string?): (TaskGroup, GroupRecord)
	local group = setmetatable({}, groupMeta) :: any
	local groupRecord: GroupRecord = {
		Name = name,
		Destroyed = false,
		PendingTasks = {},
	}

	groupRecords[group] = groupRecord

	return group, groupRecord
end


-- ── Record lookup ─────────────────────────────────────────────────────────────

function Records.ValueIsLiveTask(value: unknown): boolean
	return taskRecords[value :: any] ~= nil
end

function Records.ValueIsLiveToken(value: unknown): boolean
	return tokenRecords[value :: any] ~= nil
end

function Records.ValueIsLiveGroup(value: unknown): boolean
	return groupRecords[value :: any] ~= nil
end

function Records.GetTaskRecord(task: Task<any>, usageErrorMessage: string): TaskRecord
	local taskRecord = taskRecords[task]

	if taskRecord == nil then
		Validation.raiseUsageError(usageErrorMessage)
	end

	return taskRecord
end

function Records.GetTokenRecord(token: Token, usageErrorMessage: string): TokenRecord
	local tokenRecord = tokenRecords[token]

	if tokenRecord == nil then
		Validation.raiseUsageError(usageErrorMessage)
	end

	return tokenRecord
end

function Records.GetGroupRecord(group: TaskGroup, usageErrorMessage: string): GroupRecord
	local groupRecord = groupRecords[group]

	if groupRecord == nil then
		Validation.raiseUsageError(usageErrorMessage)
	end

	return groupRecord
end


-- ── Task settlement ───────────────────────────────────────────────────────────

function Records.CancelToken(tokenRecord: TokenRecord, reason: string?): ()
	if tokenRecord.Cancelled then
		return
	end

	tokenRecord.Cancelled = true
	tokenRecord.Reason = reason

	local callbacks = tokenRecord.CancellationCallbacks
	tokenRecord.CancellationCallbacks = nil

	if callbacks ~= nil then
		for _, callback in callbacks do
			Scheduler.Defer(function()
				ErrorHandler.Protect(function()
					callback(reason)
				end, "Task", "TokenCancel")
			end)
		end
	end
end

function Records.SettlePendingTask(taskRecord: TaskRecord, status: Status, value: unknown?): ()
	if taskRecord.Status ~= Records.Status.Pending then
		return
	end

	taskRecord.Status = status

	if status == Records.Status.Fulfilled then
		taskRecord.Value = value
	elseif status == Records.Status.Cancelled then
		taskRecord.Reason = value :: string?
		Records.CancelToken(taskRecord.TokenRecord, taskRecord.Reason)
	elseif status == Records.Status.Errored then
		taskRecord.Error = value
	end

	Records.EmitTrace(
		if status == Records.Status.Errored then "Error"
			elseif status == Records.Status.Cancelled then "Cancel"
			else "Done",
		taskRecord
	)
	Records.ScheduleFinallyCallbacks(taskRecord)
end

function Records.CancelTask(task: Task<any>, reason: string?): ()
	local taskRecord = Records.GetTaskRecord(task, "Task.Cancel: invalid task handle")
	Records.SettlePendingTask(taskRecord, Records.Status.Cancelled, reason or Records.Reason.User)
end

function Records.ScheduleFinallyCallbacks(taskRecord: TaskRecord): ()
	local callbacks = taskRecord.FinallyCallbacks
	taskRecord.FinallyCallbacks = nil

	if callbacks == nil then
		return
	end

	local status = taskRecord.Status
	local settledValue =
		if status == Records.Status.Fulfilled then taskRecord.Value
		elseif status == Records.Status.Errored then taskRecord.Error
		else taskRecord.Reason

	for _, callback in callbacks do
		Scheduler.Defer(function()
			ErrorHandler.Protect(function()
				callback(status :: any, settledValue)
			end, "Task", "Finally", taskRecord.Name)
		end)
	end
end

function Records.ReadSettledTaskResult(taskRecord: TaskRecord): (boolean, any)
	if taskRecord.Status == Records.Status.Fulfilled then
		return true, taskRecord.Value
	end

	if taskRecord.Status == Records.Status.Errored then
		return false, taskRecord.Error
	end

	return false, taskRecord.Reason
end


-- ── Option validation ─────────────────────────────────────────────────────────

function Records.ValidateTaskOptions(options: TaskOptions?, usagePrefix: string): string?
	Validation.ensureValueIsTableOrNil(options, `{usagePrefix}: opts must be a table or nil`)

	if options == nil then
		return nil
	end

	Validation.ensureValueIsStringOrNil(options.Name, `{usagePrefix}: Name must be a string or nil`)

	return options.Name
end

function Records.ValidateGroupOptions(options: GroupOptions?, usagePrefix: string): string?
	Validation.ensureValueIsTableOrNil(options, `{usagePrefix}: opts must be a table or nil`)

	if options == nil then
		return nil
	end

	Validation.ensureValueIsStringOrNil(options.Name, `{usagePrefix}: Name must be a string or nil`)

	return options.Name
end


return table.freeze(Records)

