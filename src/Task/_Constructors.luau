--!strict

local Scheduler = require(script.Parent.Parent.Scheduler)
local Records = require(script.Parent._Records)
local Validation = require(script.Parent._Validation)

local Constructors = {}

function Constructors.Start<Value>(taskBody: (Records.Token) -> Value, options: Records.TaskOptions?): Records.Task<Value>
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

	return task :: Records.Task<Value>
end

function Constructors.Delay(seconds: number, delayedCallback: (() -> unknown)?): Records.Task<unknown>
	Validation.ensureValueIsNonNegativeNumber(seconds, "Task.Delay: seconds must be non-negative")

	if delayedCallback ~= nil then
		Validation.ensureValueIsFunction(delayedCallback, "Task.Delay: fn must be a function or nil")
	end

	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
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

	return task
end

function Constructors.Sleep(seconds: number, token: Records.Token?): (boolean, string?)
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

function Constructors.Resolved<Value>(value: Value): Records.Task<Value>
	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Fulfilled, value)
	return task :: Records.Task<Value>
end

function Constructors.Rejected(errorValue: unknown): Records.Task<never>
	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Errored, errorValue)
	return task :: Records.Task<never>
end

function Constructors.Cancelled(reason: string?): Records.Task<never>
	local task, taskRecord = Records.CreatePendingTaskRecord(nil)
	Records.SettlePendingTask(taskRecord, Records.Status.Cancelled, reason or Records.Reason.User)
	return task :: Records.Task<never>
end

return table.freeze(Constructors)