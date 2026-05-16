--!strict

local Connection = require(script.Parent.Parent.Connection)

export type ReplayPolicy = "Count" | "Time"

export type ReplayPolicySet = {
	Count: "Count",
	Time: "Time",
}

export type ListenerEntry = {
	Connected: boolean,
	Fn: (unknown) -> (),
}

export type WaiterEntry = {
	Thread: thread,
}

export type ReplayEntry = {
	Value: unknown,
	Timestamp: number,
}

export type SignalRecord = {
	Destroyed: boolean,
	IsNever: boolean,

	Listeners: { ListenerEntry },
	FireDepth: number,
	Waiters: { WaiterEntry },

	ReplayPolicy: ReplayPolicy?,
	ReplayCountLimit: number,
	ReplayTimeWindow: number,
	ReplayBuffer: { ReplayEntry },

	CleanupCallbacks: { () -> () },
	TimerHandles: { unknown },
}

export type ThrottleOptions = {
	Leading: boolean?,
	Trailing: boolean?,
}

export type SequenceOptions = {
	MinTimeBetween: number?,
	MaxTimeBetween: number?,
	MinTotalTime: number?,
	MaxTotalTime: number?,
	ResetOnMismatch: boolean?,
	FireOnMismatch: boolean?,
}

export type SequenceResult = {
	Time: number,
	Completed: boolean,
}

export type BaseReadableSignal<Value> = {
	Connect: (self: BaseReadableSignal<Value>, listener: (Value) -> ()) -> Connection.Connection,
	Once: (self: BaseReadableSignal<Value>, listener: (Value) -> ()) -> Connection.Connection,

	Wait: (self: BaseReadableSignal<Value>) -> Value,

	DisconnectAll: (self: BaseReadableSignal<Value>) -> (),
	Destroy: (self: BaseReadableSignal<Value>) -> (),
	IsDestroyed: (self: BaseReadableSignal<Value>) -> boolean,

	ReplayCount: (self: BaseReadableSignal<Value>, count: number) -> BaseReadableSignal<Value>,
	ReplayTime: (self: BaseReadableSignal<Value>, seconds: number) -> BaseReadableSignal<Value>,
	ClearReplay: (self: BaseReadableSignal<Value>) -> BaseReadableSignal<Value>,

	Filter: (self: BaseReadableSignal<Value>, predicate: (Value) -> boolean) -> BaseReadableSignal<Value>,
	Take: (self: BaseReadableSignal<Value>, count: number) -> BaseReadableSignal<Value>,
	Skip: (self: BaseReadableSignal<Value>, count: number) -> BaseReadableSignal<Value>,
	TakeWhile: (self: BaseReadableSignal<Value>, predicate: (Value) -> boolean) -> BaseReadableSignal<Value>,
	SkipWhile: (self: BaseReadableSignal<Value>, predicate: (Value) -> boolean) -> BaseReadableSignal<Value>,
	Debounce: (self: BaseReadableSignal<Value>, seconds: number) -> BaseReadableSignal<Value>,
	Throttle: (self: BaseReadableSignal<Value>, seconds: number, options: ThrottleOptions?) -> BaseReadableSignal<Value>,
	Delay: (self: BaseReadableSignal<Value>, seconds: number) -> BaseReadableSignal<Value>,
}

export type ReadableSignal<Value> = BaseReadableSignal<Value> & {
	Map: <MappedValue>(
		self: ReadableSignal<Value>,
		mapper: (Value) -> MappedValue
	) -> BaseReadableSignal<MappedValue>,

	Scan: <Accumulator>(
		self: ReadableSignal<Value>,
		reducer: (Accumulator, Value) -> Accumulator,
		seed: Accumulator
	) -> BaseReadableSignal<Accumulator>,

	MergeMap: <InnerValue>(
		self: ReadableSignal<Value>,
		selector: (Value) -> BaseReadableSignal<InnerValue>
	) -> BaseReadableSignal<InnerValue>,

	SwitchMap: <InnerValue>(
		self: ReadableSignal<Value>,
		selector: (Value) -> BaseReadableSignal<InnerValue>
	) -> BaseReadableSignal<InnerValue>,

	TakeUntil: <StopperValue>(
		self: ReadableSignal<Value>,
		stopper: BaseReadableSignal<StopperValue>
	) -> ReadableSignal<Value>,

	SkipUntil: <StarterValue>(
		self: ReadableSignal<Value>,
		starter: BaseReadableSignal<StarterValue>
	) -> ReadableSignal<Value>,

	SampleBy: <SamplerValue>(
		self: ReadableSignal<Value>,
		sampler: BaseReadableSignal<SamplerValue>
	) -> ReadableSignal<Value>,

	BufferCount: (self: ReadableSignal<Value>, count: number, step: number?) -> BaseReadableSignal<{ Value } & { n: number }>,
	BufferTime: (self: ReadableSignal<Value>, seconds: number) -> BaseReadableSignal<{ Value } & { n: number }>,
}

export type Signal<Value> = ReadableSignal<Value> & {
	Fire: (self: Signal<Value>, payload: Value) -> (),
}

export type SignalModule = {
	ReplayPolicy: ReplayPolicySet,

	New: <Value>() -> Signal<Value>,
	Never: <Value>() -> BaseReadableSignal<Value>,
	After: (seconds: number) -> BaseReadableSignal<nil>,
	Every: (seconds: number) -> BaseReadableSignal<nil>,
	FromRoblox: <Value>(robloxSignal: RBXScriptSignal, mapper: ((...any) -> Value)?) -> BaseReadableSignal<Value | { any }>,

	IsSignal: (value: unknown) -> boolean,
	IsLiveSignal: (value: unknown) -> boolean,

	Merge: <Value>(signals: { BaseReadableSignal<Value> }) -> BaseReadableSignal<Value>,
	Zip: <Value>(signals: { BaseReadableSignal<Value> }) -> BaseReadableSignal<{ Value }>,
	Race: <Value>(signals: { BaseReadableSignal<Value> }) -> BaseReadableSignal<Value>,
	Sequence: <Value>(signals: { BaseReadableSignal<Value> }, options: SequenceOptions?) -> BaseReadableSignal<SequenceResult>,
}

export type SignalMethods = { [string]: unknown }

return table.freeze({})