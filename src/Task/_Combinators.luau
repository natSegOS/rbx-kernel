--!strict

local Scheduler = require(script.Parent.Parent.Scheduler)
local Records = require(script.Parent._Records)
local Constructors = require(script.Parent._Constructors)
local Validation = require(script.Parent._Validation)

export type SettledResult = {
	Status: Records.Status,
	Value: unknown?,
	Error: unknown?,
	Reason: string?,
}

export type RetryOptions = {
	Count: number,
	Backoff: Records.Backoff,
	Base: number,
	Jitter: number?,
}

local Combinators = {}

function validateTaskArray<Value>(tasks: { Records.Task<Value> }, usageErrorPrefix: string): { Records.Task<Value> }
	local taskArray = Validation.ensureArrayIsNonEmptyDense(tasks, `{usageErrorPrefix}: tasks must be a non-empty dense array`)

	for index, task in taskArray do
		if not Records.ValueIsLiveTask(task) then
			Validation.raiseUsageError(`{usageErrorPrefix}: task at index {index} is not a valid Task`)
		end
	end

	return taskArray
end

function cancelSiblingTasks(taskArray: { Records.Task<any> }, settledTask: Records.Task<any>, reason: string): ()
	for _, siblingTask in taskArray do
		if siblingTask ~= settledTask then
			siblingTask:Cancel(reason)
		end
	end
end

function settleTaskFromChildStatus(
	taskRecord: Records.TaskRecord,
	status: Records.Status,
	value: unknown?
): ()
	if status == Records.Status.Fulfilled then
		Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, value)
	elseif status == Records.Status.Cancelled then
		Records.SettlePendingTask(taskRecord, Records.Status.Cancelled, value)
	else
		Records.SettlePendingTask(taskRecord, Records.Status.Errored, value)
	end
end

function Combinators.All<Value>(tasks: { Records.Task<Value> }): Records.Task<{ Value }>
	local taskArray = validateTaskArray(tasks, "Task.All")
	local combinedTask, combinedRecord = Records.CreatePendingTaskRecord(nil)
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

			cancelSiblingTasks(taskArray :: { Records.Task<any> }, task :: Records.Task<any>, Records.Reason.Superseded)
			settleTaskFromChildStatus(combinedRecord, status, value)
		end)
	end

	return combinedTask :: Records.Task<{ Value }>
end

function Combinators.Race<Value>(tasks: { Records.Task<Value> }): Records.Task<Value>
	local taskArray = validateTaskArray(tasks, "Task.Race")
	local racedTask, racedRecord = Records.CreatePendingTaskRecord(nil)

	for _, task in taskArray do
		task:Finally(function(status, value)
			settleTaskFromChildStatus(racedRecord, status, value)
		end)
	end

	return racedTask :: Records.Task<Value>
end

function Combinators.Any<Value>(tasks: { Records.Task<Value> }): Records.Task<Value>
	local taskArray = validateTaskArray(tasks, "Task.Any")
	local anyTask, anyRecord = Records.CreatePendingTaskRecord(nil)
	local remaining = #taskArray
	local failures = table.create(#taskArray)

	for index, task in taskArray do
		task:Finally(function(status, value)
			if anyRecord.Status ~= Records.Status.Pending then
				return
			end

			if status == Records.Status.Fulfilled then
				cancelSiblingTasks(taskArray :: { Records.Task<any> }, task :: Records.Task<any>, Records.Reason.Superseded)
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

	return anyTask :: Records.Task<Value>
end

function Combinators.AllSettled(tasks: { Records.Task<any> }): Records.Task<{ SettledResult }>
	local taskArray = validateTaskArray(tasks, "Task.AllSettled")
	local resultTask, resultRecord = Records.CreatePendingTaskRecord(nil)
	local remaining = #taskArray
	local results = table.create(#taskArray)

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

	return resultTask :: Records.Task<{ SettledResult }>
end

function Combinators.Timeout<Value>(
	inner: Records.Task<Value> | (() -> Records.Task<Value>),
	seconds: number,
	reason: string?
): Records.Task<Value>
	Validation.ensureValueIsPositiveNumber(seconds, "Task.Timeout: seconds must be positive")

	local innerTask: Records.Task<Value>

	if typeof(inner) == "function" then
		local thunkSucceeded, thunkResult = pcall(inner)

		if not thunkSucceeded then
			return Constructors.Rejected(`Task.Timeout: thunk errored: {tostring(thunkResult)}`) :: Records.Task<Value>
		end

		if not Records.ValueIsLiveTask(thunkResult) then
			Validation.raiseUsageError("Task.Timeout: thunk must return a Task")
		end

		innerTask = thunkResult :: Records.Task<Value>
	elseif Records.ValueIsLiveTask(inner) then
		innerTask = inner :: Records.Task<Value>
	else
		Validation.raiseUsageError("Task.Timeout: inner must be a Task or function returning a Task")
	end

	local timeoutTask, timeoutRecord = Records.CreatePendingTaskRecord(nil)
	local timeoutReason = reason or Records.Reason.Timeout

	local timeoutHandle = Scheduler.Delay(seconds, function()
		innerTask:Cancel(timeoutReason)
		Records.SettlePendingTask(timeoutRecord, Records.Status.Cancelled, timeoutReason)
	end)

	innerTask:Finally(function(status, value)
		Scheduler.Cancel(timeoutHandle)
		settleTaskFromChildStatus(timeoutRecord, status, value)
	end)

	return timeoutTask :: Records.Task<Value>
end

function Combinators.Retry<Value>(
	makeAttempt: (Records.Token) -> Value | Records.Task<Value>,
	options: RetryOptions
): Records.Task<Value>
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

	return Constructors.Start(function(token)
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
				local taskSucceeded, taskResult = (attemptResult :: Records.Task<Value>):Await(token)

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

				Constructors.Sleep(delaySeconds, token)
			end
		end

		error(lastFailure)
	end)
end

function Combinators.FromRoblox(robloxSignal: RBXScriptSignal, untilSignal: RBXScriptSignal?): Records.Task<{ any }>
	if typeof(robloxSignal) ~= "RBXScriptSignal" then
		Validation.raiseUsageError("Task.FromRoblox: rbxSignal must be an RBXScriptSignal")
	end

	if untilSignal ~= nil and typeof(untilSignal) ~= "RBXScriptSignal" then
		Validation.raiseUsageError("Task.FromRoblox: untilSignal must be an RBXScriptSignal")
	end

	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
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

	return task :: Records.Task<{ any }>
end

return table.freeze(Combinators)