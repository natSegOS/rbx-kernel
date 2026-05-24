--!strict

local Connection = require(script.Parent.Parent.Connection)

export type Status = "Pending" | "Fulfilled" | "Cancelled" | "Errored"
export type CancellationReason = string
export type Backoff = "Fixed" | "Expo"

export type Token = {
	Cancelled: (self: Token) -> boolean,
	Reason: (self: Token) -> string?,
	OnCancel: (self: Token, callback: (reason: string?) -> ()) -> Connection.Connection,
}

export type Task<Value> = {
	Token: (self: Task<Value>) -> Token,
	Cancel: (self: Task<Value>, reason: string?) -> (),
	Status: (self: Task<Value>) -> Status,
	IsPending: (self: Task<Value>) -> boolean,
	IsFulfilled: (self: Task<Value>) -> boolean,
	IsCancelled: (self: Task<Value>) -> boolean,
	IsErrored: (self: Task<Value>) -> boolean,
	IsDone: (self: Task<Value>) -> boolean,
	Finally: (self: Task<Value>, callback: (status: Status, value: unknown?) -> ()) -> Task<Value>,
	Await: (self: Task<Value>, token: Token?) -> (boolean, Value | unknown),
	Unwrap: (self: Task<Value>, token: Token?) -> Value,
	Result: (self: Task<Value>) -> (boolean, Value?),
	Error: (self: Task<Value>) -> (boolean, unknown?),
	Name: (self: Task<Value>) -> string?,
}

export type TaskGroup = {
	Add: <Value>(self: TaskGroup, task: Task<Value>) -> TaskGroup,
	CancelAll: (self: TaskGroup, reason: string?) -> (),
	Destroy: (self: TaskGroup, reason: string?) -> (),
	Size: (self: TaskGroup) -> number,
	Name: (self: TaskGroup) -> string?,
}

export type TaskOptions = {
	Name: string?,
}

export type GroupOptions = {
	Name: string?,
}

export type TraceEvent = {
	Event: "Start" | "Done" | "Cancel" | "Error",
	Name: string?,
	Status: Status?,
}

export type StatusSet = {
	Pending: "Pending",
	Fulfilled: "Fulfilled",
	Cancelled: "Cancelled",
	Errored: "Errored",
}

export type ReasonSet = {
	ModeExit: string,
	GuardFalse: string,
	Superseded: string,
	Timeout: string,
	User: string,
	Shutdown: string,
	Capacity: string,
}

export type BackoffSet = {
	Fixed: "Fixed",
	Expo: "Expo",
}

export type SettledResult = {
	Status: Status,
	Value: unknown?,
	Error: unknown?,
	Reason: string?,
}

export type RetryOptions = {
	Count: number,
	Backoff: Backoff,
	Base: number,
	Jitter: number?,
}

return table.freeze({})

