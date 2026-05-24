--!strict

local Connection = require(script.Parent.Parent.Connection)
local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Types = require(script.Parent._Types)

type SwitchOptions = Types.SwitchOptions

export type PolicyRecord = {
	SingleSwitchPerFrame: boolean,
	CancelTasksOnExit: boolean,
	ExitOrdering: "LeafFirst" | "ParentFirst",
	Deferral: "Queue" | "Drop",
	ErrorPolicy: ErrorHandler.Policy?,
	Trace: boolean,
	Tag: string?,
}

export type GuardEntry = {
	To: string,
	GuardValue: any,
	Priority: number,
	InsertIdx: number,
	Reason: string?,
	Defer: boolean,
	Data: unknown?,
}

export type ModeRecord = {
	Destroyed: boolean,
	FSMHandle: any,
	RegistryName: string,
	Label: string?,
	ParentHandle: any?,

	OnEnterFns: { (any, any) -> any },
	OnExitFns: { (any, any) -> any },
	OnUpdateFns: { (any, number, any) -> () },
	Providers: { any },
	Guards: { GuardEntry },
	GuardInsertCount: number,

	AttachedRules: { any },
	AttachedRuleSet: { [any]: boolean },
	AddedFactories: { (any, any) -> any },
	TaskGroupHandle: any?,

	ActiveCtx: any?,
	ActiveDisposers: { () -> () },
	UpdateConns: { Connection.Connection },
	GuardConns: { Connection.Connection },
	ActiveStartedAt: number?,
}

export type FSMRecord = {
	Destroyed: boolean,
	Disposing: boolean,
	Started: boolean,
	Transitioning: boolean,
	CtxHandle: any,
	Modes: { [string]: any },
	ActivePath: { string },
	HistoryMap: { [string]: string },
	Policy: PolicyRecord,
	_activeStoreWritable: any,
	ActiveStore: any,
	_isActiveStores: { [string]: { writable: any, readonly: any } },
	TransitionSignal: any,
	PendingSwitch: { name: string, opts: SwitchOptions? }?,
	DeferScheduled: boolean,
	SwitchQueue: { { name: string, opts: SwitchOptions? } },
}

local fsmRecords: { [any]: FSMRecord } = setmetatable({}, { __mode = "k" }) :: any
local modeRecords: { [any]: ModeRecord } = setmetatable({}, { __mode = "k" }) :: any

local Records = {}

function Records.CreateFSMHandle(record: FSMRecord, meta: { [any]: any }): any
	local fsmHandle = setmetatable({}, meta)
	fsmRecords[fsmHandle] = record
	return fsmHandle
end

function Records.CreateModeHandle(record: ModeRecord, meta: { [any]: any }): any
	local modeHandle = setmetatable({}, meta)
	modeRecords[modeHandle] = record
	return modeHandle
end

function Records.GetFSMRecord(fsmHandle: any): FSMRecord?
	return fsmRecords[fsmHandle]
end

function Records.GetModeRecord(modeHandle: any): ModeRecord?
	return modeRecords[modeHandle]
end

function Records.ValueIsFSMHandle(value: unknown): boolean
	return type(value) == "table"
		and getmetatable(value :: any) == "FSM"
		and fsmRecords[value :: any] ~= nil
end

function Records.ValueIsModeHandle(value: unknown): boolean
	return type(value) == "table"
		and getmetatable(value :: any) == "FSMMode"
		and modeRecords[value :: any] ~= nil
end

return table.freeze(Records)

