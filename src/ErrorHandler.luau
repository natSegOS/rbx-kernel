--!strict

local NoErrorSentinel = table.freeze({
	Kind = "ErrorHandler.NoError" :: "ErrorHandler.NoError",
})

local ErrorHandlerModuleSource = debug.info(1, "s") :: string
local MaximumStackLevelsToInspect = 64

local KernelRootPrefix: string = (function(): string
	local lastDotPosition = string.find(ErrorHandlerModuleSource, "%.([^%.]*)$")

	if lastDotPosition == nil then
		return ErrorHandlerModuleSource
	end

	return string.sub(ErrorHandlerModuleSource, 1, lastDotPosition)
end)()


export type NoErrorSentinel = typeof(NoErrorSentinel)
export type ReportedError = unknown

export type Policy = "Throw" | "Warn" | "Swallow" | "Collect"

export type PolicySet = {
	Throw: "Throw",
	Warn: "Warn",
	Swallow: "Swallow",
	Collect: "Collect",
}

export type ErrorInfo = {
	Module: string,
	Phase: string,
	Name: string?,
	Message: string?,
	Error: ReportedError,
}

export type Reporter = (errorInfo: ErrorInfo) -> ()

export type UsageErrorOptions = {
	StartingStackLevel: number?,
	IgnoredSourcePrefixes: { string }?,
}

export type ProtectedCallback<Result> = ((...any) -> Result) | ((...any) -> ())

export type ErrorHandlerModule = {
	Policy: PolicySet,
	NoError: NoErrorSentinel,

	SetPolicy: (policy: Policy) -> (),
	GetPolicy: () -> Policy,

	SetReporter: (reporter: Reporter?) -> (),
	GetReporter: () -> Reporter?,

	Report: (errorInfo: ErrorInfo, policy: Policy?) -> (),
	ReportWithPolicy: (errorInfo: ErrorInfo, policy: Policy) -> (),
	Protect: <Result>(
		callback: ProtectedCallback<Result>,
		moduleName: string,
		phaseName: string,
		errorName: string?,
		...any
	) -> (boolean, Result?, ReportedError?),

	RaiseUsageError: (message: string, options: UsageErrorOptions?) -> never,

	TakeCollected: () -> { ErrorInfo },
	ClearCollected: () -> (),
}

local ErrorHandler = {} :: ErrorHandlerModule


-- ── Enum table ────────────────────────────────────────────────────────────────

local throwPolicy: "Throw" = "Throw"
local warnPolicy: "Warn" = "Warn"
local swallowPolicy: "Swallow" = "Swallow"
local collectPolicy: "Collect" = "Collect"

local Policy: PolicySet = table.freeze({
	Throw = throwPolicy,
	Warn = warnPolicy,
	Swallow = swallowPolicy,
	Collect = collectPolicy,
})


-- ── Active state ──────────────────────────────────────────────────────────────

local activePolicy: Policy = Policy.Throw
local activeReporter: Reporter? = nil
local collectedErrorInfoList: { ErrorInfo } = {}
local reporterIsCurrentlyHandlingAnError = false


-- ── Public state ──────────────────────────────────────────────────────────────

ErrorHandler.Policy = Policy
ErrorHandler.NoError = NoErrorSentinel


-- ── Policy ────────────────────────────────────────────────────────────────────

function ErrorHandler.SetPolicy(policy: Policy): ()
	activePolicy = getValidatedPolicy(policy, "ErrorHandler.SetPolicy")
end

function ErrorHandler.GetPolicy(): Policy
	return activePolicy
end


-- ── Reporter ──────────────────────────────────────────────────────────────────

function ErrorHandler.SetReporter(reporter: Reporter?): ()
	activeReporter = getValidatedReporter(reporter)
end

function ErrorHandler.GetReporter(): Reporter?
	return activeReporter
end


-- ── Report and protect ────────────────────────────────────────────────────────

function ErrorHandler.Report(errorInfo: ErrorInfo, policy: Policy?): ()
	local validatedErrorInfo = getValidatedErrorInfo(errorInfo)
	local policyForThisReport = if policy == nil then activePolicy else getValidatedPolicy(policy, "ErrorHandler.Report")

	callActiveReporterWithoutAllowingRecursiveReporterFailures(validatedErrorInfo)
	applyPolicyToErrorInfo(validatedErrorInfo, policyForThisReport)
end

function ErrorHandler.ReportWithPolicy(errorInfo: ErrorInfo, policy: Policy): ()
	ErrorHandler.Report(errorInfo, policy)
end

function ErrorHandler.Protect<Result>(
	callback: ProtectedCallback<Result>,
	moduleName: string,
	phaseName: string,
	errorName: string?,
	...: any
): (boolean, Result?, ReportedError?)
	local callbackArguments = table.pack(...)
	local callbackSucceeded, callbackResultOrError = pcall(function()
		return (callback :: (...any) -> Result)(table.unpack(callbackArguments, 1, callbackArguments.n))
	end)

	if callbackSucceeded then
		return true, callbackResultOrError :: Result, nil
	end

	ErrorHandler.Report({
		Module = moduleName,
		Phase = phaseName,
		Name = errorName,
		Error = callbackResultOrError,
	})

	return false, nil, callbackResultOrError
end


-- ── Usage error raiser ────────────────────────────────────────────────────────

function ErrorHandler.RaiseUsageError(message: string, options: UsageErrorOptions?): never
	local startingStackLevel = getValidatedStartingStackLevel(options)
	local ignoredSourcePrefixes = getValidatedIgnoredSourcePrefixes(options)
	local usageErrorStackLevel = getStackLevelForFirstCallerOutsideIgnoredSources(
		startingStackLevel,
		ignoredSourcePrefixes
	)

	error(message, usageErrorStackLevel)
end


-- ── Collected errors ──────────────────────────────────────────────────────────

function ErrorHandler.TakeCollected(): { ErrorInfo }
	local collectedErrorInfoSnapshotList = collectedErrorInfoList
	collectedErrorInfoList = {}

	return collectedErrorInfoSnapshotList
end

function ErrorHandler.ClearCollected(): ()
	collectedErrorInfoList = {}
end


-- ── Internal: usage error for ErrorHandler's own validation ──────────────────

function raiseErrorHandlerUsageError(message: string): never
	error(message, getErrorLevelForFirstCallerOutsideErrorHandlerModule())
end

function getErrorLevelForFirstCallerOutsideErrorHandlerModule(): number
	local firstStackLevelOutsideThisHelper = 2
	local firstStackLevelOutsideErrorHandlerModule = 3

	for inspectedStackLevel = firstStackLevelOutsideErrorHandlerModule, MaximumStackLevelsToInspect do
		local inspectedSource = debug.info(inspectedStackLevel, "s")

		if inspectedSource == nil then
			return firstStackLevelOutsideThisHelper
		end

		if inspectedSource ~= ErrorHandlerModuleSource then
			return inspectedStackLevel - 1
		end
	end

	return firstStackLevelOutsideThisHelper
end

function getValidatedStartingStackLevel(options: UsageErrorOptions?): number
	if options == nil or options.StartingStackLevel == nil then
		return 3
	end

	local startingStackLevel = options.StartingStackLevel

	if typeof(startingStackLevel) == "number"
		and startingStackLevel >= 1
		and startingStackLevel % 1 == 0
	then
		return startingStackLevel
	end

	return raiseErrorHandlerUsageError("ErrorHandler.RaiseUsageError: StartingStackLevel must be a positive integer or nil")
end

function getValidatedIgnoredSourcePrefixes(options: UsageErrorOptions?): { string }
	local ignoredSourcePrefixes = { KernelRootPrefix }

	if options == nil or options.IgnoredSourcePrefixes == nil then
		return ignoredSourcePrefixes
	end

	if typeof(options.IgnoredSourcePrefixes) ~= "table" then
		return raiseErrorHandlerUsageError("ErrorHandler.RaiseUsageError: IgnoredSourcePrefixes must be an array of strings or nil")
	end

	for _, ignoredSourcePrefix in options.IgnoredSourcePrefixes do
		if typeof(ignoredSourcePrefix) ~= "string" then
			return raiseErrorHandlerUsageError("ErrorHandler.RaiseUsageError: IgnoredSourcePrefixes must be an array of strings or nil")
		end

		table.insert(ignoredSourcePrefixes, ignoredSourcePrefix)
	end

	return ignoredSourcePrefixes
end

function getStackLevelForFirstCallerOutsideIgnoredSources(
	startingStackLevel: number,
	ignoredSourcePrefixes: { string }
): number
	for inspectedStackLevel = startingStackLevel, MaximumStackLevelsToInspect do
		local inspectedSource = debug.info(inspectedStackLevel, "s")

		if inspectedSource == nil then
			break
		end

		if inspectedSource ~= "=[C]" and not sourceMatchesAnyIgnoredPrefix(inspectedSource, ignoredSourcePrefixes) then
			return inspectedStackLevel
		end
	end

	return 2
end

function sourceMatchesAnyIgnoredPrefix(source: string, ignoredSourcePrefixes: { string }): boolean
	for _, ignoredSourcePrefix in ignoredSourcePrefixes do
		if string.sub(source, 1, #ignoredSourcePrefix) == ignoredSourcePrefix then
			return true
		end
	end

	return false
end


-- ── Argument validation ───────────────────────────────────────────────────────

function getValidatedPolicy(untrustedPolicy: unknown, usageErrorPrefix: string): Policy
	if untrustedPolicy == Policy.Throw then
		return Policy.Throw
	end

	if untrustedPolicy == Policy.Warn then
		return Policy.Warn
	end

	if untrustedPolicy == Policy.Swallow then
		return Policy.Swallow
	end

	if untrustedPolicy == Policy.Collect then
		return Policy.Collect
	end

	return raiseErrorHandlerUsageError(`{usageErrorPrefix}: invalid policy '{tostring(untrustedPolicy)}'`)
end

function getValidatedReporter(untrustedReporter: unknown?): Reporter?
	if untrustedReporter == nil then
		return nil
	end

	if typeof(untrustedReporter) ~= "function" then
		raiseErrorHandlerUsageError("ErrorHandler.SetReporter: reporter must be a function or nil")
	end

	return untrustedReporter :: Reporter
end

function getValidatedErrorInfo(untrustedErrorInfo: unknown): ErrorInfo
	if typeof(untrustedErrorInfo) ~= "table" then
		raiseErrorHandlerUsageError("ErrorHandler.Report: errorInfo must be a table")
	end

	local errorInfoTable = untrustedErrorInfo :: { [string]: unknown }

	return {
		Module = getValidatedModuleName(errorInfoTable),
		Phase = getValidatedPhaseName(errorInfoTable),
		Name = getValidatedOptionalErrorName(errorInfoTable),
		Message = getValidatedOptionalMessage(errorInfoTable),
		Error = getValidatedReportedError(errorInfoTable),
	}
end

function getRequiredStringFieldFromErrorInfoTable(
	errorInfoTable: { [string]: unknown },
	fieldName: string,
	usageErrorMessage: string
): string
	local untrustedFieldValue = errorInfoTable[fieldName]

	if typeof(untrustedFieldValue) == "string" then
		return untrustedFieldValue
	end

	return raiseErrorHandlerUsageError(usageErrorMessage)
end

function getOptionalStringFieldFromErrorInfoTable(
	errorInfoTable: { [string]: unknown },
	fieldName: string,
	usageErrorMessage: string
): string?
	local untrustedFieldValue = errorInfoTable[fieldName]

	if untrustedFieldValue == nil then
		return nil
	end

	if typeof(untrustedFieldValue) == "string" then
		return untrustedFieldValue
	end

	return raiseErrorHandlerUsageError(usageErrorMessage)
end

function getValidatedModuleName(errorInfoTable: { [string]: unknown }): string
	return getRequiredStringFieldFromErrorInfoTable(
		errorInfoTable,
		"Module",
		"ErrorHandler.Report: Module must be a string"
	)
end

function getValidatedPhaseName(errorInfoTable: { [string]: unknown }): string
	return getRequiredStringFieldFromErrorInfoTable(
		errorInfoTable,
		"Phase",
		"ErrorHandler.Report: Phase must be a string"
	)
end

function getValidatedOptionalErrorName(errorInfoTable: { [string]: unknown }): string?
	return getOptionalStringFieldFromErrorInfoTable(
		errorInfoTable,
		"Name",
		"ErrorHandler.Report: Name must be a string or nil"
	)
end

function getValidatedOptionalMessage(errorInfoTable: { [string]: unknown }): string?
	return getOptionalStringFieldFromErrorInfoTable(
		errorInfoTable,
		"Message",
		"ErrorHandler.Report: Message must be a string or nil"
	)
end

function getValidatedReportedError(errorInfoTable: { [string]: unknown }): ReportedError
	local reportedError = errorInfoTable.Error

	if reportedError == nil then
		raiseErrorHandlerUsageError("ErrorHandler.Report: Error must be a captured error value or ErrorHandler.NoError")
	end

	return reportedError
end


-- ── Error formatting ──────────────────────────────────────────────────────────

function createErrorInfoSnapshot(errorInfo: ErrorInfo): ErrorInfo
	return {
		Module = errorInfo.Module,
		Phase = errorInfo.Phase,
		Name = errorInfo.Name,
		Message = errorInfo.Message,
		Error = errorInfo.Error,
	}
end

function createReadableErrorLocation(errorInfo: ErrorInfo): string
	if errorInfo.Name == nil then
		return `{errorInfo.Module}.{errorInfo.Phase}`
	end

	return `{errorInfo.Module}.{errorInfo.Phase}[{errorInfo.Name}]`
end

function createReadableErrorReason(errorInfo: ErrorInfo): string
	if errorInfo.Message ~= nil then
		return errorInfo.Message
	end

	if errorInfo.Error == NoErrorSentinel then
		return "No captured error value"
	end

	return tostring(errorInfo.Error)
end

function createReadableErrorMessage(errorInfo: ErrorInfo): string
	return `{createReadableErrorLocation(errorInfo)}: {createReadableErrorReason(errorInfo)}`
end


-- ── Reporter invocation ───────────────────────────────────────────────────────

function reporterCallSucceeded(reporter: Reporter, errorInfo: ErrorInfo): (boolean, unknown?)
	local reporterSucceeded, reporterError = pcall(function()
		reporter(errorInfo)
	end)

	return reporterSucceeded, reporterError
end

function callActiveReporterWithoutAllowingRecursiveReporterFailures(errorInfo: ErrorInfo): ()
	local reporter = activeReporter

	if reporter == nil then
		return
	end

	if reporterIsCurrentlyHandlingAnError then
		return
	end

	reporterIsCurrentlyHandlingAnError = true

	local reporterSucceeded, reporterError =
		reporterCallSucceeded(reporter, createErrorInfoSnapshot(errorInfo))

	reporterIsCurrentlyHandlingAnError = false

	if not reporterSucceeded then
		warn(`ErrorHandler: reporter failed: {tostring(reporterError)}`)
	end
end

function applyPolicyToErrorInfo(errorInfo: ErrorInfo, policy: Policy): ()
	if policy == Policy.Throw then
		raiseReportedErrorUsingBestAvailableCallerLocation(errorInfo)
	end

	if policy == Policy.Warn then
		warn(createReadableErrorMessage(errorInfo))
		return
	end

	if policy == Policy.Collect then
		table.insert(collectedErrorInfoList, createErrorInfoSnapshot(errorInfo))
		return
	end

	if policy == Policy.Swallow then
		return
	end
end

function raiseReportedErrorUsingBestAvailableCallerLocation(errorInfo: ErrorInfo): never
	error(createReadableErrorMessage(errorInfo), getErrorLevelForFirstCallerOutsideErrorHandlerModule())
end


return table.freeze(ErrorHandler)
