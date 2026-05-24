--!strict

local Connection = require(script.Parent.Parent.Connection)
local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Parent.Scheduler)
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
export type RetryOptions = Types.RetryOptions
export type SettledResult = Types.SettledResult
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
	AllSettled: (tasks: { Types.Task<unknown> }) -> Types.Task<{ Types.SettledResult }>,
	Timeout: <Value>(inner: Types.Task<Value> | (() -> Types.Task<Value>), seconds: number, reason: string?) -> Types.Task<Value>,
	Retry: <Value>(makeAttempt: (Types.Token) -> Value | Types.Task<Value>, options: Types.RetryOptions) -> Types.Task<Value>,
	FromRoblox: (robloxSignal: RBXScriptSignal, untilSignal: RBXScriptSignal?) -> Types.Task<{ any }>,

	Group: (options: Types.GroupOptions?) -> Types.TaskGroup,

	IsTask: (value: unknown) -> boolean,
	IsToken: (value: unknown) -> boolean,
	IsGroup: (value: unknown) -> boolean,
	SetTracer: (tracer: ((Types.TraceEvent) -> ())?) -> (),
}

local Task = {} :: TaskModule

-- Instance method tables — populated inline below, bound via metatables
local TaskMethods = {}
local TokenMethods = {}
local GroupMethods = {}

-- Module-level metatables — one constant shared across all handles of each kind
local taskMeta = table.freeze({
	__index = TaskMethods,
	__newindex = function(_, key: string)
		ErrorHandler.RaiseUsageError(`Task: '{key}' is read-only`)
	end,
	__metatable = "Task",
})

local tokenMeta = table.freeze({
	__index = TokenMethods,
	__newindex = function(_, key: string)
		ErrorHandler.RaiseUsageError(`Task.Token: '{key}' is read-only`)
	end,
	__metatable = "Task.Token",
})

local groupMeta = table.freeze({
	__index = GroupMethods,
	__newindex = function(_, key: string)
		ErrorHandler.RaiseUsageError(`Task.Group: '{key}' is read-only`)
	end,
	__metatable = "Task.Group",
})

Task.Status = Records.Status
Task.Reason = Records.Reason
Task.Backoff = Records.Backoff


-- ── Task instance methods ─────────────────────────────────────────────────────

function TaskMethods:Token(): Types.Token
	return Records.GetTaskRecord(self :: any, "Task.Token: invalid task handle").Token
end

function TaskMethods:Cancel(reason: string?): ()
	Records.CancelTask(self :: any, reason)
end

function TaskMethods:Status(): Types.Status
	return Records.GetTaskRecord(self :: any, "Task.Status: invalid task handle").Status
end

function TaskMethods:IsPending(): boolean
	return Records.GetTaskRecord(self :: any, "Task.IsPending: invalid task handle").Status == Records.Status.Pending
end

function TaskMethods:IsFulfilled(): boolean
	return Records.GetTaskRecord(self :: any, "Task.IsFulfilled: invalid task handle").Status == Records.Status.Fulfilled
end

function TaskMethods:IsCancelled(): boolean
	return Records.GetTaskRecord(self :: any, "Task.IsCancelled: invalid task handle").Status == Records.Status.Cancelled
end

function TaskMethods:IsErrored(): boolean
	return Records.GetTaskRecord(self :: any, "Task.IsErrored: invalid task handle").Status == Records.Status.Errored
end

function TaskMethods:IsDone(): boolean
	return Records.GetTaskRecord(self :: any, "Task.IsDone: invalid task handle").Status ~= Records.Status.Pending
end

function TaskMethods:Finally(callback: (status: Types.Status, value: unknown?) -> ()): any
	Validation.ensureValueIsFunction(callback, "Task.Finally: fn must be a function")

	local taskRecord = Records.GetTaskRecord(self :: any, "Task.Finally: invalid task handle")

	if taskRecord.Status == Records.Status.Pending then
		Records.AppendToFinallyCallbacks(taskRecord, callback)
	else
		local status = taskRecord.Status
		local settledValue =
			if status == Records.Status.Fulfilled then taskRecord.Value
			elseif status == Records.Status.Errored then taskRecord.Error
			else taskRecord.Reason

		Scheduler.Defer(function()
			ErrorHandler.Protect(function()
				callback(status :: any, settledValue)
			end, "Task", "Finally", taskRecord.Name)
		end)
	end

	return self
end

function TaskMethods:Await(token: Types.Token?): (boolean, any)
	local taskRecord = Records.GetTaskRecord(self :: any, "Task.Await: invalid task handle")

	if token ~= nil and not Records.ValueIsLiveToken(token) then
		Validation.raiseUsageError("Task.Await: invalid token")
	end

	if taskRecord.Status ~= Records.Status.Pending then
		return Records.ReadSettledTaskResult(taskRecord)
	end

	local runningCoroutine = coroutine.running()

	if runningCoroutine == nil or not coroutine.isyieldable() then
		Validation.raiseUsageError("Task.Await: must be called from a yieldable coroutine")
	end

	local resumed = false
	local cancellationConnection: Connection.Connection? = nil

	local function resumeAwait(success: boolean, value: unknown?): ()
		if resumed then
			return
		end

		resumed = true

		if cancellationConnection ~= nil then
			cancellationConnection:Disconnect()
		end

		coroutine.resume(runningCoroutine, success, value)
	end

	if token ~= nil then
		local awaitTokenRecord = Records.GetTokenRecord(token, "Task.Await: invalid token")

		if awaitTokenRecord.Cancelled then
			return false, awaitTokenRecord.Reason
		end

		cancellationConnection = token:OnCancel(function(reason)
			resumeAwait(false, reason)
		end)
	end

	self:Finally(function(status, value)
		if status == Records.Status.Fulfilled then
			resumeAwait(true, value)
		else
			resumeAwait(false, value)
		end
	end)

	return coroutine.yield()
end

function TaskMethods:Unwrap(token: Types.Token?): any
	local success, value = self:Await(token)

	if success then
		return value
	end

	error(value, 2)
end

function TaskMethods:Result(): (boolean, any)
	local taskRecord = Records.GetTaskRecord(self :: any, "Task.Result: invalid task handle")

	if taskRecord.Status == Records.Status.Fulfilled then
		return true, taskRecord.Value
	end

	return false, nil
end

function TaskMethods:Error(): (boolean, any)
	local taskRecord = Records.GetTaskRecord(self :: any, "Task.Error: invalid task handle")

	if taskRecord.Status == Records.Status.Errored then
		return true, taskRecord.Error
	end

	return false, nil
end

function TaskMethods:Name(): string?
	return Records.GetTaskRecord(self :: any, "Task.Name: invalid task handle").Name
end


-- ── Token instance methods ────────────────────────────────────────────────────

function TokenMethods:Cancelled(): boolean
	return Records.GetTokenRecord(self :: any, "Token.Cancelled: invalid token handle").Cancelled
end

function TokenMethods:Reason(): string?
	return Records.GetTokenRecord(self :: any, "Token.Reason: invalid token handle").Reason
end

function TokenMethods:OnCancel(callback: (reason: string?) -> ()): Connection.Connection
	Validation.ensureValueIsFunction(callback, "Token.OnCancel: fn must be a function")

	local tokenRecord = Records.GetTokenRecord(self :: any, "Token.OnCancel: invalid token handle")

	if tokenRecord.Cancelled then
		Scheduler.Defer(function()
			ErrorHandler.Protect(function()
				callback(tokenRecord.Reason)
			end, "Task", "TokenCancel")
		end)

		local alreadyDisconnectedConnection = Connection.New(nil)
		alreadyDisconnectedConnection:Disconnect()
		return alreadyDisconnectedConnection
	end

	local callbackIsConnected = true
	Records.AppendToCancellationCallbacks(tokenRecord, callback)

	return Connection.New(function()
		if not callbackIsConnected then
			return
		end

		callbackIsConnected = false

		local callbacks = tokenRecord.CancellationCallbacks
		if callbacks ~= nil then
			local callbackIndex = table.find(callbacks, callback)
			if callbackIndex ~= nil then
				table.remove(callbacks, callbackIndex)
			end
		end
	end)
end


-- ── Group instance methods ────────────────────────────────────────────────────

function GroupMethods:Add(task: Types.Task<any>): any
	local groupRecord = Records.GetGroupRecord(self :: any, "Group.Add: invalid group handle")

	if groupRecord.Destroyed then
		Validation.raiseUsageError("Group.Add: group is destroyed")
	end

	if not Records.ValueIsLiveTask(task) then
		Validation.raiseUsageError("Group.Add: invalid task handle")
	end

	if not task:IsDone() then
		groupRecord.PendingTasks[task] = true
		task:Finally(function()
			groupRecord.PendingTasks[task] = nil
		end)
	end

	return self
end

function GroupMethods:CancelAll(reason: string?): ()
	local groupRecord = Records.GetGroupRecord(self :: any, "Group.CancelAll: invalid group handle")
	local cancellationReason = reason or Records.Reason.ModeExit

	for task in groupRecord.PendingTasks do
		task:Cancel(cancellationReason)
	end
end

function GroupMethods:Destroy(reason: string?): ()
	local groupRecord = Records.GetGroupRecord(self :: any, "Group.Destroy: invalid group handle")

	if groupRecord.Destroyed then
		return
	end

	groupRecord.Destroyed = true
	;(self :: any):CancelAll(reason or Records.Reason.ModeExit)
	table.clear(groupRecord.PendingTasks)
end

function GroupMethods:Size(): number
	local groupRecord = Records.GetGroupRecord(self :: any, "Group.Size: invalid group handle")
	local size = 0

	for _ in groupRecord.PendingTasks do
		size += 1
	end

	return size
end

function GroupMethods:Name(): string?
	return Records.GetGroupRecord(self :: any, "Group.Name: invalid group handle").Name
end


-- ── Combinator helpers ────────────────────────────────────────────────────────

local function validateTaskArray<Value>(tasks: { Types.Task<Value> }, usageErrorPrefix: string): { Types.Task<Value> }
	local taskArray = Validation.ensureArrayIsNonEmptyDense(tasks, `{usageErrorPrefix}: tasks must be a non-empty dense array`)

	for index, task in taskArray do
		if not Records.ValueIsLiveTask(task) then
			Validation.raiseUsageError(`{usageErrorPrefix}: task at index {index} is not a valid Task`)
		end
	end

	return taskArray :: { Types.Task<Value> }
end

local function cancelSiblingTasks(taskArray: { Types.Task<any> }, settledTask: Types.Task<any>, reason: string): ()
	for _, siblingTask in taskArray do
		if siblingTask ~= settledTask then
			siblingTask:Cancel(reason)
		end
	end
end

local function settleTaskFromChildStatus(taskRecord: Records.TaskRecord, status: Types.Status, value: unknown?): ()
	if status == Records.Status.Fulfilled then
		Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, value)
	elseif status == Records.Status.Cancelled then
		Records.SettlePendingTask(taskRecord, Records.Status.Cancelled, value)
	else
		Records.SettlePendingTask(taskRecord, Records.Status.Errored, value)
	end
end


-- ── Settlement constructors ───────────────────────────────────────────────────

function Task.Start<Value>(taskBody: (Types.Token) -> Value, options: Types.TaskOptions?): Types.Task<Value>
	Validation.ensureValueIsFunction(taskBody, "Task.Start: fn must be a function")

	local taskName = Records.ValidateTaskOptions(options, "Task.Start")
	local task, taskRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, taskName)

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
	Validation.ensureValueIsNonNegativeNumber(seconds, "Task.Delay: seconds must be non-negative")

	if delayedCallback ~= nil then
		Validation.ensureValueIsFunction(delayedCallback, "Task.Delay: fn must be a function or nil")
	end

	local task, taskRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)

	local delayHandle = Scheduler.Delay(seconds, function()
		if taskRecord.Status ~= Records.Status.Pending then
			return
		end

		if delayedCallback == nil then
			Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, nil)
			return
		end

		local callbackSucceeded, callbackResult = pcall(delayedCallback)

		if callbackSucceeded then
			Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, callbackResult)
		else
			Records.SettlePendingTask(taskRecord, Records.Status.Errored, callbackResult)
		end
	end)

	task:Finally(function()
		Scheduler.Cancel(delayHandle)
	end)

	return task :: Types.Task<Value?>
end

function Task.Sleep(seconds: number, token: Types.Token?): (boolean, string?)
	Validation.ensureValueIsNonNegativeNumber(seconds, "Task.Sleep: seconds must be non-negative")

	if token ~= nil and not Records.ValueIsLiveToken(token) then
		Validation.raiseUsageError("Task.Sleep: invalid token")
	end

	if not coroutine.isyieldable() then
		Validation.raiseUsageError("Task.Sleep: must be called from a yieldable coroutine")
	end

	if token ~= nil and token:Cancelled() then
		return false, token:Reason()
	end

	local runningCoroutine = coroutine.running()
	local completed = false
	local cancellationConnection = nil :: any

	local function resumeSleep(success: boolean, reason: string?): ()
		if completed then
			return
		end

		completed = true

		if cancellationConnection ~= nil then
			cancellationConnection:Disconnect()
		end

		coroutine.resume(runningCoroutine, success, reason)
	end

	local delayHandle = Scheduler.Delay(seconds, function()
		resumeSleep(true, nil)
	end)

	if token ~= nil then
		cancellationConnection = token:OnCancel(function(reason)
			Scheduler.Cancel(delayHandle)
			resumeSleep(false, reason)
		end)
	end

	return coroutine.yield()
end

function Task.Resolved<Value>(value: Value): Types.Task<Value>
	local task, taskRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, value)
	return task :: Types.Task<Value>
end

function Task.Rejected(errorValue: unknown): Types.Task<never>
	local task, taskRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Errored, errorValue)
	return task :: Types.Task<never>
end

function Task.Cancelled(reason: string?): Types.Task<never>
	local task, taskRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Cancelled, reason or Records.Reason.User)
	return task :: Types.Task<never>
end


-- ── Combinator constructors ───────────────────────────────────────────────────

function Task.All<Value>(tasks: { Types.Task<Value> }): Types.Task<{ Value }>
	local taskArray = validateTaskArray(tasks, "Task.All")
	local combinedTask, combinedRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	local remaining = #taskArray
	local values = table.create(#taskArray)

	for index, task in taskArray do
		task:Finally(function(status, value)
			if combinedRecord.Status ~= Records.Status.Pending then
				return
			end

			if status == Records.Status.Fulfilled then
				values[index] = value
				remaining -= 1

				if remaining == 0 then
					Records.SettlePendingTask(combinedRecord, Records.Status.Fulfilled, values)
				end

				return
			end

			cancelSiblingTasks(taskArray :: { Types.Task<any> }, task :: Types.Task<any>, Records.Reason.Superseded)
			settleTaskFromChildStatus(combinedRecord, status, value)
		end)
	end

	return combinedTask :: Types.Task<{ Value }>
end

function Task.Race<Value>(tasks: { Types.Task<Value> }): Types.Task<Value>
	local taskArray = validateTaskArray(tasks, "Task.Race")
	local racedTask, racedRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)

	for _, task in taskArray do
		task:Finally(function(status, value)
			settleTaskFromChildStatus(racedRecord, status, value)
		end)
	end

	return racedTask :: Types.Task<Value>
end

function Task.Any<Value>(tasks: { Types.Task<Value> }): Types.Task<Value>
	local taskArray = validateTaskArray(tasks, "Task.Any")
	local anyTask, anyRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	local remaining = #taskArray
	local failures = table.create(#taskArray)

	for index, task in taskArray do
		task:Finally(function(status, value)
			if anyRecord.Status ~= Records.Status.Pending then
				return
			end

			if status == Records.Status.Fulfilled then
				cancelSiblingTasks(taskArray :: { Types.Task<any> }, task :: Types.Task<any>, Records.Reason.Superseded)
				Records.SettlePendingTask(anyRecord, Records.Status.Fulfilled, value)
				return
			end

			failures[index] = {
				Status = status,
				Error = if status == Records.Status.Errored then value else nil,
				Reason = if status == Records.Status.Cancelled then value else nil,
			}

			remaining -= 1

			if remaining == 0 then
				Records.SettlePendingTask(anyRecord, Records.Status.Errored, { Failures = failures })
			end
		end)
	end

	return anyTask :: Types.Task<Value>
end

function Task.AllSettled(tasks: { Types.Task<unknown> }): Types.Task<{ Types.SettledResult }>
	local taskArray = validateTaskArray(tasks, "Task.AllSettled")
	local resultTask, resultRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	local remaining = #taskArray
	local results: { Types.SettledResult } = table.create(#taskArray)

	for index, task in taskArray do
		task:Finally(function(status, value)
			results[index] = {
				Status = status,
				Value = if status == Records.Status.Fulfilled then value else nil,
				Error = if status == Records.Status.Errored then value else nil,
				Reason = if status == Records.Status.Cancelled then value else nil,
			}

			remaining -= 1

			if remaining == 0 then
				Records.SettlePendingTask(resultRecord, Records.Status.Fulfilled, results)
			end
		end)
	end

	return resultTask :: Types.Task<{ Types.SettledResult }>
end

function Task.Timeout<Value>(
	inner: Types.Task<Value> | (() -> Types.Task<Value>),
	seconds: number,
	reason: string?
): Types.Task<Value>
	Validation.ensureValueIsPositiveNumber(seconds, "Task.Timeout: seconds must be positive")

	local innerTask: Types.Task<Value>

	if typeof(inner) == "function" then
		local thunkSucceeded, thunkResult = pcall(inner :: () -> Types.Task<Value>)

		if not thunkSucceeded then
			return Task.Rejected(`Task.Timeout: thunk errored: {tostring(thunkResult)}`) :: Types.Task<Value>
		end

		if not Records.ValueIsLiveTask(thunkResult) then
			Validation.raiseUsageError("Task.Timeout: thunk must return a Task")
		end

		innerTask = thunkResult :: Types.Task<Value>
	elseif Records.ValueIsLiveTask(inner) then
		innerTask = inner :: Types.Task<Value>
	else
		Validation.raiseUsageError("Task.Timeout: inner must be a Task or function returning a Task")
	end

	local timeoutTask, timeoutRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	local timeoutReason = reason or Records.Reason.Timeout

	local timeoutHandle = Scheduler.Delay(seconds, function()
		innerTask:Cancel(timeoutReason)
		Records.SettlePendingTask(timeoutRecord, Records.Status.Cancelled, timeoutReason)
	end)

	innerTask:Finally(function(status, value)
		Scheduler.Cancel(timeoutHandle)
		settleTaskFromChildStatus(timeoutRecord, status, value)
	end)

	return timeoutTask :: Types.Task<Value>
end

function Task.Retry<Value>(
	makeAttempt: (Types.Token) -> Value | Types.Task<Value>,
	options: Types.RetryOptions
): Types.Task<Value>
	Validation.ensureValueIsFunction(makeAttempt, "Task.Retry: makeTask must be a function")
	Validation.ensureValueIsTableOrNil(options, "Task.Retry: opts must be a table")

	if options == nil then
		Validation.raiseUsageError("Task.Retry: opts must be a table")
	end

	Validation.ensureValueIsPositiveInteger(options.Count, "Task.Retry: Count must be a positive integer")
	Validation.ensureValueIsNonNegativeNumber(options.Base, "Task.Retry: Base must be >= 0")
	Validation.ensureValueIsNonNegativeNumberOrNil(options.Jitter, "Task.Retry: Jitter must be >= 0 or nil")

	if options.Backoff ~= Records.Backoff.Fixed and options.Backoff ~= Records.Backoff.Expo then
		Validation.raiseUsageError("Task.Retry: Backoff must be 'Fixed' or 'Expo'")
	end

	return Task.Start(function(token)
		local lastFailure: unknown = nil

		for attemptIndex = 1, options.Count do
			if token:Cancelled() then
				return nil :: any
			end

			local attemptSucceeded, attemptResult = pcall(function()
				return makeAttempt(token)
			end)

			if not attemptSucceeded then
				lastFailure = attemptResult
			elseif Records.ValueIsLiveTask(attemptResult) then
				local taskSucceeded, taskResult = (attemptResult :: Types.Task<Value>):Await(token)

				if taskSucceeded then
					return taskResult :: Value
				end

				lastFailure = taskResult
			else
				return attemptResult :: Value
			end

			if attemptIndex < options.Count then
				local multiplier = if options.Backoff == Records.Backoff.Expo then 2 ^ (attemptIndex - 1) else 1
				local delaySeconds = options.Base * multiplier
				local jitter = options.Jitter or 0

				if jitter > 0 and delaySeconds > 0 then
					delaySeconds *= 1 + ((math.random() * 2 - 1) * jitter)
					delaySeconds = math.max(0, delaySeconds)
				end

				Task.Sleep(delaySeconds, token)
			end
		end

		error(lastFailure)
	end)
end

function Task.FromRoblox(robloxSignal: RBXScriptSignal, untilSignal: RBXScriptSignal?): Types.Task<{ any }>
	if typeof(robloxSignal) ~= "RBXScriptSignal" then
		Validation.raiseUsageError("Task.FromRoblox: rbxSignal must be an RBXScriptSignal")
	end

	if untilSignal ~= nil and typeof(untilSignal) ~= "RBXScriptSignal" then
		Validation.raiseUsageError("Task.FromRoblox: untilSignal must be an RBXScriptSignal")
	end

	local task, taskRecord = Records.CreatePendingTaskRecord(taskMeta, tokenMeta, nil)
	local mainConnection: RBXScriptConnection? = nil
	local untilConnection: RBXScriptConnection? = nil

	local function disconnectRobloxConnections(): ()
		if mainConnection ~= nil then
			mainConnection:Disconnect()
		end

		if untilConnection ~= nil then
			untilConnection:Disconnect()
		end
	end

	mainConnection = robloxSignal:Connect(function(...)
		disconnectRobloxConnections()
		Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, table.pack(...))
	end)

	if untilSignal ~= nil then
		untilConnection = untilSignal:Connect(function()
			disconnectRobloxConnections()
			Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, nil)
		end)
	end

	task:Finally(disconnectRobloxConnections)

	return task :: Types.Task<{ any }>
end


-- ── Module utilities ──────────────────────────────────────────────────────────

function Task.Group(options: Types.GroupOptions?): Types.TaskGroup
	local groupName = Records.ValidateGroupOptions(options, "Task.Group")
	local group = Records.CreateGroupRecord(groupMeta, groupName)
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
