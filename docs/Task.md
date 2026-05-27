# Task

## Purpose

Task is a single-value async primitive. It represents work that will eventually succeed, fail, or be cancelled. Tasks support chaining, cancellation, retry, timeout, grouping, and tracing. Rule and FSM use Task to manage lifecycle-bound async work.

## Import

```luau
local Task = require(path.to.Task)
```

## Types

### `Task<Value>`
```luau
export type Task<Value> = {
    Token: (self: Task<Value>) -> Token,
    Cancel: (self: Task<Value>, reason: string?) -> (),
    Status: (self: Task<Value>) -> Status,
    IsPending: ..., IsFulfilled: ..., IsCancelled: ..., IsErrored: ..., IsDone: ...,
    Finally: (self: Task<Value>, callback: (status: Status, value: unknown?) -> ()) -> Task<Value>,
    Await: (self: Task<Value>, token: Token?) -> (boolean, Value | unknown),
    Unwrap: (self: Task<Value>, token: Token?) -> Value,
    Result: (self: Task<Value>) -> (boolean, Value?),
    Error: (self: Task<Value>) -> (boolean, unknown?),
    Name: (self: Task<Value>) -> string?,
}
```
An opaque task handle. All methods are available on both pending and settled tasks.

### `Token`
```luau
export type Token = {
    Cancelled: (self: Token) -> boolean,
    Reason: (self: Token) -> string?,
    OnCancel: (self: Token, callback: (reason: string?) -> ()) -> Connection.Connection,
}
```
A cancellation token passed to the task body and available via `task:Token()`. Tokens are cancelled when the associated task is cancelled.

### `TaskGroup`
```luau
export type TaskGroup = {
    Add: <Value>(self: TaskGroup, task: Task<Value>) -> TaskGroup,
    CancelAll: (self: TaskGroup, reason: string?) -> (),
    Destroy: (self: TaskGroup, reason: string?) -> (),
    Size: (self: TaskGroup) -> number,
    Name: (self: TaskGroup) -> string?,
}
```
A collection of pending tasks that can be cancelled together.

### `Status`
```luau
export type Status = "Pending" | "Fulfilled" | "Cancelled" | "Errored"
```

### `Backoff`
```luau
export type Backoff = "Fixed" | "Expo"
```

### `RetryOptions`
```luau
export type RetryOptions = {
    Count: number,
    Backoff: Backoff,
    Base: number,
    Jitter: number?,
}
```

### `SettledResult`
```luau
export type SettledResult = {
    Status: Status,
    Value: unknown?,
    Error: unknown?,
    Reason: string?,
}
```

### `TaskOptions`
```luau
export type TaskOptions = {
    Name: string?,
}
```

### `GroupOptions`
```luau
export type GroupOptions = {
    Name: string?,
}
```

### `TraceEvent`
```luau
export type TraceEvent = {
    Event: "Start" | "Done" | "Cancel" | "Error",
    Name: string?,
    Status: Status?,
}
```

## Public API — Enum Tables

### `Task.Status`
```luau
Task.Status = { Pending = "Pending", Fulfilled = "Fulfilled", Cancelled = "Cancelled", Errored = "Errored" }
```

### `Task.Reason`
```luau
Task.Reason = {
    ModeExit = "ModeExit",
    GuardFalse = "GuardFalse",
    Superseded = "Superseded",
    Timeout = "Timeout",
    User = "User",
    Shutdown = "Shutdown",
    Capacity = "Capacity",
}
```
Canonical reason strings for cancellation. `Cancel` accepts any string — these are provided for consistency across Rule, FSM, and Task.

### `Task.Backoff`
```luau
Task.Backoff = { Fixed = "Fixed", Expo = "Expo" }
```

## Public API — Constructors

### `Task.Start<Value>(taskBody: (Token) -> Value, options: TaskOptions?): Task<Value>`

Creates a pending task and runs `taskBody(token)` asynchronously via `Scheduler.Defer`. If the body returns normally, the task fulfills with that value. If the body raises, the task errors with the raised value. If the task is cancelled before the body runs or before the body returns, the result is discarded.

`pcall` is used to settle the task from the body — the only place in the kernel where pcall is used for task body execution.

**Usage errors:** `taskBody` must be a function. `options` must be a table or nil.

### `Task.Delay<Value>(seconds: number, delayedCallback?: () -> Value): Task<Value?>`

Creates a task that fulfills after `seconds` seconds. If `delayedCallback` is provided, the task fulfills with its return value (or errors if it raises). Cancelling the task before the delay fires is a no-op (the timer continues but the result is discarded after settling).

**Usage errors:** `seconds` must be non-negative. `delayedCallback` must be a function or nil.

### `Task.Sleep(seconds: number, token?: Token): (boolean, string?)`

Yields the calling coroutine for `seconds` seconds. Returns `(true, nil)` on completion, or `(false, reason)` if the token is cancelled. Must be called from a yieldable coroutine. If `token` is already cancelled before `Sleep` is called, returns immediately without sleeping.

**Gotcha:** `Sleep` cannot be called from a parallel-phase coroutine (`task.desynchronize()`). Roblox does not permit yielding inside a parallel worker, so the call raises immediately in that context. It also cannot be called from a non-yieldable context such as a synchronous `Signal:Connect` listener. Call `Sleep` only from coroutines started by `Task.Start`, `coroutine.wrap`, or equivalent yieldable contexts.

**Usage errors:** `seconds` must be non-negative. `token` must be a live token or nil. Must be called from a yieldable coroutine.

### `Task.Resolved<Value>(value: Value): Task<Value>`

Creates an already-fulfilled task with `value`.

### `Task.Rejected(errorValue: unknown): Task<never>`

Creates an already-errored task with `errorValue`.

### `Task.Cancelled(reason?: string): Task<never>`

Creates an already-cancelled task. Uses `Task.Reason.User` if `reason` is nil.

## Public API — Combinators

### `Task.All<Value>(tasks: { Task<Value> }): Task<{ Value }>`

Fulfills with an array of values when all tasks fulfill, in the original order. If any task fails or is cancelled, the combined task takes the same outcome and cancels siblings with `Task.Reason.Superseded`.

**Usage errors:** `tasks` must be a non-empty dense array of valid task handles.

### `Task.Race<Value>(tasks: { Task<Value> }): Task<Value>`

Settles with the outcome of whichever task settles first. All other tasks are left running — they are not cancelled.

**Gotcha:** `Task.Race` does **not** cancel the losing tasks. If the losers represent long-lived work (timers, network requests, retry loops), they continue running until they settle or you cancel them manually. Always cancel losers explicitly if their continued execution is undesirable.

**Usage errors:** same as `All`.

### `Task.Any<Value>(tasks: { Task<Value> }): Task<Value>`

Fulfills with the value of the first task to fulfill. If all tasks fail or are cancelled, errors with `{ Failures = { ... } }`. On success, siblings are cancelled with `Task.Reason.Superseded`.

**Usage errors:** same as `All`.

### `Task.AllSettled(tasks: { Task<unknown> }): Task<{ SettledResult }>`

Waits for all tasks to settle (regardless of outcome) and fulfills with an array of `SettledResult` records. Never fails.

**Usage errors:** same as `All`.

### `Task.Timeout<Value>(inner: Task<Value> | () -> Task<Value>, seconds: number, reason?: string): Task<Value>`

Wraps `inner` with a deadline. If `inner` does not settle within `seconds` seconds, cancels `inner` with `reason` (default `Task.Reason.Timeout`) and cancels the timeout task with the same reason. If `inner` settles before the deadline, the timeout is cancelled. If `inner` is a thunk, it is called immediately; if the thunk errors, the timeout task errors.

**Usage errors:** `seconds` must be positive. `inner` must be a live task or a function returning a live task.

### `Task.Retry<Value>(makeAttempt: (Token) -> Value | Task<Value>, options: RetryOptions): Task<Value>`

Runs `makeAttempt` up to `options.Count` times. Between attempts, sleeps for a delay computed from `options.Backoff` and `options.Base` (optionally jittered by `options.Jitter`). If `makeAttempt` returns a `Task`, awaits it. Succeeds on the first successful attempt. Errors with the last failure after all attempts are exhausted. Respects the token — stops retrying if the token is cancelled.

**`RetryOptions`:**
- `Count`: number of attempts (positive integer).
- `Backoff`: `"Fixed"` (constant delay) or `"Expo"` (exponential backoff: `Base * 2^(attempt - 1)`).
- `Base`: base delay in seconds (non-negative).
- `Jitter`: fractional jitter applied to each delay (non-negative, or nil). Applied as `delay *= 1 + ((random * 2 - 1) * jitter)`.

**Gotcha:** `"Expo"` backoff doubles on every attempt. With `Base = 1` and `Count = 5`, the inter-attempt delays are `1 s, 2 s, 4 s, 8 s` — the fifth attempt does not start until 15 seconds after the first. Large `Base` values compound this rapidly; for short retry loops prefer `"Fixed"` or a small `Base`.

**Usage errors:** `makeAttempt` must be a function. `options` must be a table with valid fields.

### `Task.FromRoblox(robloxSignal: RBXScriptSignal, untilSignal?: RBXScriptSignal): Task<{ any }>`

Creates a task that fulfills with the packed arguments of the first `robloxSignal` fire. If `untilSignal` is provided and fires first, the task fulfills with `nil`. Both Roblox connections are cleaned up when the task settles.

**Usage errors:** `robloxSignal` must be an `RBXScriptSignal`. `untilSignal` must be an `RBXScriptSignal` or nil.

## Public API — Groups

### `Task.Group(options?: GroupOptions): TaskGroup`

Creates a new task group. Options: `Name` (string, optional).

### `group:Add(task): TaskGroup`

Adds `task` to the group. Only pending tasks are tracked; already-settled tasks are ignored. Returns `self` for chaining.

**Usage errors:** group must not be destroyed. `task` must be a valid task handle.

### `group:CancelAll(reason?: string): ()`

Cancels all currently pending tasks in the group. Uses `Task.Reason.ModeExit` if `reason` is nil.

### `group:Destroy(reason?: string): ()`

Cancels all pending tasks and marks the group as destroyed. Further `Add` calls raise. Safe to call multiple times.

### `group:Size(): number`

Returns the number of pending tasks currently tracked.

### `group:Name(): string?`

Returns the group's name or nil.

## Public API — Utilities

### `Task.IsTask(value: unknown): boolean`

Returns `true` if `value` is any task handle created by this module (pending or settled).

### `Task.IsToken(value: unknown): boolean`

Returns `true` if `value` is a valid token handle.

### `Task.IsGroup(value: unknown): boolean`

Returns `true` if `value` is a valid group handle (live or destroyed).

### `Task.SetTracer(tracer: ((TraceEvent) -> ())?): ()`

Registers a global tracer for task lifecycle events. Pass `nil` to remove. Tracer errors route through `ErrorHandler.Protect({ Module = "Task", Phase = "Tracer" })`. Only one tracer is active at a time.

## Task Instance API

### `task:Token(): Token`

Returns the cancellation token for this task.

### `task:Cancel(reason?: string): ()`

Cancels the task with `reason` (default `Task.Reason.User`). No-op if already settled. Idempotent.

### `task:Status(): Status`

Returns the current status string.

### `task:IsPending() / IsFulfilled() / IsCancelled() / IsErrored() / IsDone(): boolean`

Status predicates. `IsDone` is `true` for any non-pending status.

### `task:Finally(callback: (status: Status, value: unknown?) -> ()): Task<Value>`

Registers a callback to run when the task settles. If already settled, defers via `Scheduler.Defer`. `value` is the fulfilled value, error value, or cancellation reason string depending on `status`. Callback errors route through `ErrorHandler.Protect({ Module = "Task", Phase = "Finally" })`. Returns `self` for chaining.

**Gotcha:** If the task is **already settled** when `Finally` is called, the callback is delivered asynchronously on the next frame via `Scheduler.Defer` — not synchronously. Code that calls `Finally` on an already-settled task and expects the callback to have run by the next line will see stale state. Use `task:Result()` or `task:Error()` for immediate, non-blocking status reads.

### `task:Await(token?: Token): (boolean, Value | unknown)`

Yields the calling coroutine until the task settles. Returns `(true, value)` on fulfillment or `(false, errorOrReason)` on failure/cancellation. If `token` is provided and is already cancelled, returns immediately. If `token` is cancelled while awaiting, resumes with `(false, reason)`.

**Usage errors:** must be called from a yieldable coroutine. `token` must be a live token or nil.

### `task:Unwrap(token?: Token): Value`

Like `Await` but raises on failure/cancellation instead of returning `false`. Equivalent to asserting success.

### `task:Result(): (boolean, Value?)`

Returns `(true, value)` if fulfilled, `(false, nil)` otherwise. Non-blocking — always returns immediately.

### `task:Error(): (boolean, unknown?)`

Returns `(true, errorValue)` if errored, `(false, nil)` otherwise. Non-blocking.

### `task:Name(): string?`

Returns the task's name or nil.

## Token Instance API

### `token:Cancelled(): boolean`

Returns `true` if the token has been cancelled.

### `token:Reason(): string?`

Returns the cancellation reason string, or nil if not cancelled.

### `token:OnCancel(callback: (reason: string?) -> ()): Connection.Connection`

Registers `callback` to be called when the token is cancelled. If the token is already cancelled, defers the call via `Scheduler.Defer` and returns an already-disconnected connection. Callback errors route through `ErrorHandler.Protect({ Module = "Task", Phase = "TokenCancel" })`.

**Gotcha:** If the token is **already cancelled** when `OnCancel` is called, the callback is deferred and the returned connection is immediately disconnected. You cannot prevent the callback from running by disconnecting the returned connection — once deferred, it will fire on the next frame regardless. Check `token:Cancelled()` before calling `OnCancel` if you want conditional registration.

**Usage errors:** `callback` must be a function.

## Lifecycle behavior

A task handle is live from creation until GC. Task records are stored in a weak-keyed map, so they are eligible for collection when no references remain. Cancellation is final — once cancelled, a task cannot be revived.

Task bodies (in `Start`) are run asynchronously via `Scheduler.Defer`. They do not run synchronously inside `Start`.

## Cancellation behavior

Cancelling a task that is already settled is a no-op. Cancelling a pending task:
1. Marks the task as `Cancelled` with the given reason.
2. Cancels the associated token (fires `OnCancel` callbacks via `Scheduler.Defer`).
3. Schedules all `Finally` callbacks via `Scheduler.Defer`.

If the task body is still running when the task is cancelled (e.g., it is awaiting another task), the body's eventual return value is discarded because `SettlePendingTask` checks that status is still `Pending`.

## Error behavior

- Calling methods on an invalid task handle (not created by this module) raises immediately.
- `Await`/`Sleep` on a non-yieldable coroutine raises immediately.
- Body errors in `Start` settle the task as `Errored` — they do not propagate to the caller of `Start`.
- `Finally` callback errors are routed through `ErrorHandler.Protect` and do not affect other callbacks.
- Tracer errors are routed through `ErrorHandler.Protect`.

## Scheduler behavior

- `Task.Start` defers the body via `Scheduler.Defer`.
- `Task.Delay` uses `Scheduler.Delay`; the handle is cancelled when the task settles.
- `Task.Sleep` uses `Scheduler.Delay`; the handle is cancelled via the token's `OnCancel`.
- `Finally` callbacks are delivered via `Scheduler.Defer`.
- `Token.OnCancel` callbacks are deferred via `Scheduler.Defer`.
- `task:Await` and `token:OnCancel` on already-settled/cancelled handles defer the callback.

## Parallel Luau

Task's private state — the task record map, token record map, group record map, and the active tracer — is stored in module-level tables. **All Task API calls must be made from the serial (main-thread) phase.**

`Task.Sleep` and `task:Await` yield the calling coroutine. Roblox does not permit yielding inside a parallel-phase coroutine (`task.desynchronize()`), so these calls raise immediately if invoked from a parallel worker. Call them only from coroutines running on the main thread.

`Task.SetTracer` mutates module-level state and must be called from the serial phase only.

**Gotcha — each Actor has its own Task module instance:** In a Roblox game using Parallel Luau with Actors, each Actor has its own require cache. Tasks created in one Actor cannot be `Await`ed, cancelled, grouped, or chained with tasks from a different Actor. Cross-actor coordination must use Roblox's native signal-passing primitives (e.g., `Actor:SendMessage`), not Task handles.

**Gotcha — `Task.Start` is asynchronous even when called from parallel:** `Task.Start` calls `Scheduler.Defer`, which is permitted from a parallel phase. However, the task body always runs on the main thread — not in the parallel worker. There is no mechanism to run a task body inside a parallel-phase coroutine using this module.

## Nil behavior

`nil` is a valid fulfilled value. `Task.Resolved(nil)` creates a fulfilled task with `nil`. `task:Result()` returns `(true, nil)` for a fulfilled task whose value is `nil`.

## Not implemented / intentionally omitted

- `Task.Defer`: use `Scheduler.Defer` directly.
- Task priorities or scheduling order guarantees.
- Promise-style `Then`/`Catch` chaining: use `Finally` or `Await`.
- Structured concurrency beyond groups.

## Example

```luau
local Task = require(path.to.Task)

-- Basic start
local t: Task.Task<number> = Task.Start(function(token: Task.Token): number
    local ok, reason = Task.Sleep(1, token)
    if not ok then
        error(reason)
    end
    return 42
end)

local success, value = t:Await()
-- success = true, value = 42

-- Retry with exponential backoff
local attempt: Task.Task<string> = Task.Retry(function(token: Task.Token): string
    local ok, result = riskyOperation():Await(token)
    if not ok then
        error(result)
    end
    return result :: string
end, {
    Count = 5,
    Backoff = Task.Backoff.Expo,
    Base = 0.5,
    Jitter = 0.2,
})

-- Timeout
local withDeadline = Task.Timeout(attempt, 10, Task.Reason.Timeout)

-- Group
local group: Task.TaskGroup = Task.Group({ Name = "combat" })
group:Add(Task.Start(function(token) ... end))
group:Add(Task.Start(function(token) ... end))

group:CancelAll(Task.Reason.ModeExit)
group:Destroy()

-- Cancellation token
local t2 = Task.Start(function(token: Task.Token)
    local connection = token:OnCancel(function(reason)
        print("cancelled:", reason)
    end)

    Task.Sleep(5, token)
    connection:Disconnect()
end)

t2:Cancel(Task.Reason.User)

-- AllSettled
local results = Task.AllSettled({ t, t2 }):Await()
```
