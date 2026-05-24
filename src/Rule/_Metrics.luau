--!strict

local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Parent.Scheduler)
local Records = require(script.Parent._Records)
local Types = require(script.Parent._Types)

type RuleRecord = Records.RuleRecord
type TraceEvent = Types.TraceEvent

local Metrics = {}

local activeTracer: ((TraceEvent) -> ())? = nil


function Metrics.SetTracer(fn: ((TraceEvent) -> ())?): ()
	if fn ~= nil and type(fn) ~= "function" then
		ErrorHandler.RaiseUsageError("Rule.SetTracer: fn must be a function or nil")
	end

	activeTracer = fn
end

function Metrics.EmitTrace(event: string, ruleRecord: RuleRecord): ()
	local tracer = activeTracer

	if tracer == nil then
		return
	end

	ErrorHandler.Protect(function()
		tracer({
			Event = event,
			RuleName = ruleRecord.RuleName,
			Tag = ruleRecord.Policy.Tag,
		})
	end, "Rule", "Trace")
end

function Metrics.HandleEffectError(ruleRecord: RuleRecord, errorValue: unknown): ()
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

function Metrics.SkipPayload(ruleRecord: RuleRecord): ()
	ruleRecord.Skipped += 1
	Metrics.EmitTrace("Rule.Skip", ruleRecord)
end

function Metrics.RecordElapsedRunTime(ruleRecord: RuleRecord, startMs: number): ()
	ruleRecord.TotalMs += Scheduler.Now() * 1000 - startMs
end


return table.freeze(Metrics)

