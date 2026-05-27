# Rule

## Purpose

Rule is a reactive effect runner. It binds an effect function to a signal, applies admission gates (guard, debounce, throttle, cooldown, concurrency), and manages the effect's lifecycle (tasks, disposers, retry, once-mode). FSM uses Rule to attach mode-local behavior to signals.

## Import

```luau
local Rule = require(path.to.Rule)
```

## Types

### `Rule<ContextValue, Payload>`
```luau
export type Rule<ContextValue, Payload> = {
    On: ..., When: ..., Run: ..., Policy: ..., WithContext: ...,
    Enable: ..., Disable: ..., Destroy: ...,
    IsEnabled: ..., IsDestroyed: ..., Name: ...,
    Metrics: ..., ResetMetrics: ...,
}
```
An opaque rule handle. Configuration methods (`On`, `When`, `Run`, `Policy`, `WithContext`) are chainable and only valid before the rule is enabled for the first time.

### `Policy`
```luau
export type Policy = {
    Concurrency: Concurrency,    -- default "Exhaust"
    Capacity: number,            -- default math.huge
    Overflow: Overflow,          -- default "Drop"
    Cooldown: number?,           -- default nil
    Debounce: number?,           -- default nil
    Throttle: number?,           -- default nil
    Leading: boolean,            -- default true
    Trailing: boolean,           -- default true
    Schedule: Schedule,          -- default "Deferred"
    RecheckGuardBeforeRun: boolean,         -- default false
    CancelTasksWhenGuardFalse: boolean,     -- default false
    Once: boolean,               -- default false
    ErrorPolicy: ErrorHandler.Policy?,      -- default nil
    Retry: RetryOptions?,        -- default nil
    Trace: boolean,              -- default false
    Tag: string?,                -- default nil
}
```

### `PartialPolicy`
Same fields as `Policy` but all optional. `rule:Policy(partial)` merges `partial` on top of the defaults.

### `Concurrency`
```luau
export type Concurrency = "Exhaust" | "Merge" | "Concat" | "Switch"
```

### `Overflow`
```luau
export type Overflow = "Drop" | "Latest" | "Fifo"
```
Only applicable when `Concurrency = "Concat"`.

### `Schedule`
```luau
export type Schedule = "Immediate" | "Deferred"
```

### `Guard<ContextValue, Payload>`
```luau
export type Guard<ContextValue, Payload> =
    Store.ReadableStore<boolean>
    | ((context: ContextValue, payload: Payload, frame: RuleFrame) -> boolean)
```
Either a store (polled at fire time) or a function (called at fire time). Must return exactly `true` to admit the payload.

### `Effect<ContextValue, Payload>`
```luau
export type Effect<ContextValue, Payload> =
    (context: ContextValue, payload: Payload, frame: RuleFrame) -> EffectResult
```
The effect function. Return value:
- `nil` — synchronous effect, no cleanup.
- `() -> ()` — synchronous effect that returns a disposer; called on the next successful effect run or on `Disable`.
- `Task<unknown>` — async effect; the task is tracked until settlement.

### `RuleFrame`
```luau
export type RuleFrame = {
    RuleName: string,
    Now: () -> number,
    Token: Task.Token?,
}
```
Passed to both guards and effects. `Token` is non-nil only when the effect is run inside `Retry`.

### `RetryOptions`
Alias for `Task.RetryOptions`. See Task documentation.

### `Metrics`
```luau
export type Metrics = {
    Runs: number,
    Skipped: number,
    Errors: number,
    AvgMs: number,
    CollectedErrors: { unknown },
}
```

### `TraceEvent`
```luau
export type TraceEvent = {
    Event: string,
    RuleName: string,
    Tag: string?,
}
```

## Policy Field Reference

The fields in `Policy` / `PartialPolicy` that are not obvious from the type alone:

| Field | Default | Description |
|---|---|---|
| `Concurrency` | `"Exhaust"` | How concurrent effect runs are managed. See Concurrency Modes. |
| `Capacity` | `math.huge` | Maximum concurrent tasks (`"Merge"`) or queue depth (`"Concat"`). |
| `Overflow` | `"Drop"` | What happens when capacity is exceeded. Valid only for `"Concat"`. |
| `Cooldown` | `nil` | Minimum seconds between admitted payloads. |
| `Debounce` | `nil` | Hold the latest payload for this many seconds of silence before admitting. |
| `Throttle` | `nil` | Window in seconds. `Leading` controls first-fire, `Trailing` controls post-window fire. |
| `Leading` | `true` | Forward the first payload in a throttle window immediately. |
| `Trailing` | `true` | Forward the last seen payload after a throttle window closes. |
| `Schedule` | `"Deferred"` | `"Deferred"` runs the effect via `Scheduler.Defer`; `"Immediate"` runs it synchronously. |
| `RecheckGuardBeforeRun` | `false` | If `true`, the guard is evaluated a **second time** immediately before the effect runs (after passing concurrency and scheduling). If the guard returns non-`true` on the second check, the payload is discarded. |
| `CancelTasksWhenGuardFalse` | `false` | If `true`, any in-flight tasks are cancelled when the Store guard transitions from `true` to `false`. **Only works with Store guards** — function guards are evaluated once at fire time and do not trigger cancellation on subsequent state changes. |
| `Once` | `false` | Disable the rule after the first successful effect start. See Effect Lifecycle. |
| `ErrorPolicy` | `nil` | `ErrorHandler.Policy` override for effect errors. Falls back to the global policy when `nil`. |
| `Retry` | `nil` | Wrap the effect in `Task.Retry` with these options. |
| `Trace` | `false` | Emit trace events for this rule. |
| `Tag` | `nil` | Display label (overrides the constructor name in `rule:Name()` and traces). |

---

## Public API — Enum Tables

### `Rule.Concurrency`
```luau
Rule.Concurrency = { Exhaust = "Exhaust", Merge = "Merge", Concat = "Concat", Switch = "Switch" }
```

### `Rule.Overflow`
```luau
Rule.Overflow = { Drop = "Drop", Latest = "Latest", Fifo = "Fifo" }
```

### `Rule.Schedule`
```luau
Rule.Schedule = { Immediate = "Immediate", Deferred = "Deferred" }
```

## Public API — Constructors

### `Rule.New<ContextValue, Payload>(name: string): Rule<ContextValue, Payload>`

Creates a new rule with the given name and default policy. The rule is unconfigured until `On`, `Run`, etc. are called.

**Usage errors:** `name` must be a non-empty string.

### `Rule.IsRule(value: unknown): boolean`

Returns `true` if `value` is a rule handle created by this module.

### `Rule.DefaultPolicy(): Policy`

Returns a copy of the default policy table.

### `Rule.ValidatePolicy(policy: PartialPolicy): (boolean, string?)`

Validates a partial policy table. Returns `(true, nil)` on success or `(false, errorMessage)` on failure. Does not raise.

### `Rule.SetTracer(tracer: ((TraceEvent) -> ())?): ()`

Registers a global tracer for rule lifecycle events. Pass `nil` to remove. Only one tracer is active at a time. Tracer errors route through `ErrorHandler.Protect({ Module = "Rule", Phase = "Trace" })`.

**Usage errors:** `tracer` must be a function or nil.

## Configuration API (chainable, before first Enable)

**Gotcha:** All configuration methods (`On`, `When`, `Run`, `Policy`, `WithContext`) raise if the rule has ever been enabled — even if it is currently disabled. Once a rule has been enabled once, its configuration is locked. To change configuration, destroy the rule and create a new one.



### `rule:On(signal: Signal.BaseReadableSignal<Payload>): Rule`

Sets the source signal. Every fire on this signal will be processed by the admission pipeline.

**Usage errors:** rule must not be destroyed. Must not be called while enabled. `signal` must be a live Signal.

### `rule:When(guard: Guard<ContextValue, Payload>): Rule`

Sets the guard. A Store guard is polled at fire time; a function guard is called with context, payload, and frame.

**Usage errors:** rule must not be destroyed. Must not be called while enabled. `guard` must be a Store or function.

### `rule:Run(effect: Effect<ContextValue, Payload>): Rule`

Sets the effect function to run when a payload is admitted.

**Usage errors:** rule must not be destroyed. Must not be called while enabled. `effect` must be a function.

### `rule:Policy(policy: PartialPolicy): Rule`

Merges `policy` on top of the defaults. All unspecified fields keep their defaults.

**Usage errors:** rule must not be destroyed. Must not be called while enabled. `policy` must pass `ValidatePolicy`.

### `rule:WithContext(ctx: Context.Context<ContextValue>): Rule`

Binds a context handle to this rule. Used as the `context` argument to the guard and effect. Takes priority over the `Enable`-time context.

**Usage errors:** rule must not be destroyed. Must not be called while enabled. `ctx` must be a Context.

## Lifecycle API

### `rule:Enable(ctx?: Context.Context<ContextValue>): Rule`

Increments the enable count. On the first enable (count 0→1): connects to the signal, optionally attaches the store-guard watcher. The context from this call is used if `WithContext` was not set. If neither is set, defaults to an empty `Context.Root({})`.

**Usage errors:** rule must not be destroyed. Signal and effect must be configured. `ctx` must be a Context or nil.

### `rule:Disable(): ()`

Decrements the enable count. On the last disable (count 1→0): disconnects from the signal, disconnects the guard watcher, cancels all in-flight tasks with `Task.Reason.ModeExit`, runs the current disposer (if any), and clears all timing state (debounce/throttle timers, concat queue). Safe on already-disabled rules (no-op).

### `rule:Destroy(): ()`

Force-disables (if enabled), then marks the rule as destroyed and clears all references. Safe to call multiple times.

### `rule:IsEnabled(): boolean`

Returns `true` if the enable count is greater than zero.

### `rule:IsDestroyed(): boolean`

Returns `true` if the rule has been destroyed.

### `rule:Name(): string`

Returns `Policy.Tag` if set, otherwise the name passed to `Rule.New`.

### `rule:Metrics(): Metrics`

Returns a snapshot of the current metrics.

### `rule:ResetMetrics(): ()`

Resets all counters and clears the `CollectedErrors` list.

## Admission Pipeline

When the signal fires, the payload is processed through this pipeline in order:

1. **Debounce** — if `Policy.Debounce` is set, the timer is reset and the payload is held. The timer fires the most recent payload after the silence window.
2. **Throttle** — if `Policy.Throttle` is set, applies leading/trailing throttle logic. `Leading = true` (default) forwards the first payload immediately. `Trailing = true` (default) forwards the most recent payload seen during the window after the window closes.
3. **Cooldown** — if the elapsed time since the last admitted payload is less than `Policy.Cooldown`, the payload is skipped.
4. **Guard** — if the guard returns anything other than exactly `true`, the payload is skipped. If `Policy.RecheckGuardBeforeRun` is `true`, the guard is evaluated a **second time** immediately before the effect executes (after the scheduler fires it); a non-`true` result at that point discards the payload silently.
5. **Concurrency** — admission depends on the concurrency mode (see below).
6. **Schedule** — `"Deferred"` (default): runs the effect via `Scheduler.Defer`. `"Immediate"`: runs the effect synchronously.

## Concurrency Modes

### `"Exhaust"` (default)
Admits one payload at a time. While any task is in flight, new payloads are skipped.

### `"Merge"`
Admits up to `Policy.Capacity` concurrent tasks. Payloads beyond capacity are skipped (`"Drop"` only; `Overflow` other than `"Drop"` is invalid for Merge).

### `"Concat"`
Admits one at a time and queues subsequent payloads. Queued payloads are processed in order after the current one completes. Queue size is bounded by `Policy.Capacity`. When the queue is full, `Policy.Overflow` determines behavior:
- `"Drop"` (default): new payload is discarded.
- `"Latest"`: most recent queued payload is replaced.
- `"Fifo"`: oldest queued payload is evicted and the new one is appended.

### `"Switch"`
Cancels the current in-flight task (with `Task.Reason.Superseded`) and runs the new payload immediately.

## Effect Lifecycle

After the effect runs synchronously (non-Task return):
- If the effect returns `nil`: no cleanup registered.
- If the effect returns a function: that function is stored as the disposer. The previous disposer (if any) is called first. The disposer runs on the next successful non-Task effect run and on `Disable`.

After the effect runs and returns a `Task`:
- The task is tracked until settlement. Its elapsed time is recorded in `Metrics.AvgMs`.
- If the task errors or is cancelled: `Metrics.Errors` increments.
- If `Concurrency = "Concat"`: after the task settles, the next queued payload is processed.

If `Policy.Retry` is set: the effect is wrapped in `Task.Retry` with the given options. The `RuleFrame.Token` is the retry token.

If `Policy.Once` is true: after the first successful effect start (task launched or sync effect run), the rule is disabled (equivalent to a single `Disable` call that clears state).

**Gotcha (`Once`):** Disable happens at **effect start**, not at effect completion. If the effect returns a Task, the rule is disabled the moment the Task is returned — the task itself may still be running. A re-enable after that point starts a fresh activation.

**Gotcha (`CancelTasksWhenGuardFalse`):** In-flight task cancellation only fires when a **Store guard** transitions from `true` to `false`. Function guards are evaluated once at fire time and do not produce ongoing subscriptions — setting `CancelTasksWhenGuardFalse = true` with a function guard has no effect on in-flight tasks.

## Error behavior

- Effect errors route through `ErrorHandler.Report({ Module = "Rule", Phase = "Effect", ... })` using `Policy.ErrorPolicy`. If `ErrorPolicy = "Collect"`, the error is also appended to `Metrics.CollectedErrors`.
- Guard function errors route through `ErrorHandler.Protect({ Module = "Rule", Phase = "Guard" })`; on failure, the payload is treated as denied.
- Store guard `Get` errors route through the same phase.
- Disposer errors route through `ErrorHandler.Protect({ Module = "Rule", Phase = "Disposer" })`; on failure, `Metrics.Errors` increments.
- Tracer errors route through `ErrorHandler.Protect({ Module = "Rule", Phase = "Trace" })`.
- Configuration method calls on a destroyed rule raise immediately.
- Configuration method calls while enabled raise immediately.

## Scheduler behavior

- `Schedule = "Deferred"` (default) runs effects via `Scheduler.Defer`.
- Debounce uses `Scheduler.Delay`; the handle is cancelled on each new payload and on `Disable`.
- Throttle uses `Scheduler.Delay`; the handle is cancelled on `Disable`.

## Parallel Luau

Rule's internal state — listener registration, debounce/throttle timer handles, the concat queue, the active tracer — is stored in module-level tables. **All Rule API calls must be made from the serial (main-thread) phase.** Calling `Enable`, `Disable`, `Destroy`, or any configuration method from a parallel-phase coroutine is not safe.

Effects themselves always run on the main thread. `Schedule = "Deferred"` dispatches via `Scheduler.Defer`, which is safe to call from parallel, but the effect callback always executes on the main thread. `Schedule = "Immediate"` runs synchronously at the signal fire site — if the signal fires on the main thread (which all kernel signals do), the effect runs on the main thread.

**Gotcha — each Actor has its own Rule module instance:** A rule created in one Actor cannot be enabled, disabled, or shared across Actors. All Rule usage must stay within a single Actor.

## Nil behavior

`nil` payloads are valid. The guard and effect receive `nil` as the payload value.

## Context resolution priority

1. `WithContext` handle (if set via `rule:WithContext(ctx)`)
2. `Enable`-time context (if `rule:Enable(ctx)` is called with a context)
3. Inherited scope (future: FSM mode context)
4. Empty `Context.Root({})` (fallback)

## Not implemented / intentionally omitted

- Signal filtering at the rule level: attach a derived signal with `.Filter(...)` instead.
- Multiple signals: create multiple rules.
- Per-payload context override: use the `payload` or `frame` arguments instead.

## Example

```luau
local Rule = require(path.to.Rule)
local Signal = require(path.to.Signal)
local Task = require(path.to.Task)

local Clicked: Signal.Signal<{ Position: Vector3 }> = Signal.New()

-- Basic rule: run an async effect, skip while one is in flight
local placeEffect: Rule.Rule<{}, { Position: Vector3 }> = Rule.New("PlaceObject")
    :On(Clicked)
    :Run(function(_ctx, payload, frame)
        return Task.Start(function(token)
            Task.Sleep(0.5, token)
            placeObjectAt(payload.Position)
        end)
    end)
    :Enable()

-- With debounce and retry
local searchRule = Rule.New("Search")
    :On(inputSignal)
    :Run(function(_ctx, query, frame)
        return Task.Start(function(token)
            return searchApi(query, token)
        end)
    end)
    :Policy({
        Debounce = 0.3,
        Concurrency = Rule.Concurrency.Switch,
        Retry = { Count = 3, Backoff = Task.Backoff.Expo, Base = 0.5 },
    })
    :Enable()

-- Metrics
local m: Rule.Metrics = searchRule:Metrics()
print("runs:", m.Runs, "skipped:", m.Skipped, "errors:", m.Errors)
searchRule:ResetMetrics()

-- Cleanup
searchRule:Disable()
searchRule:Destroy()
```
