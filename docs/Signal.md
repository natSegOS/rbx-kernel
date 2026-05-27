# Signal

## Purpose

Signal is a synchronous single-payload event stream. It supports subscriptions, one-shot listeners, async waiting, replay buffers, and a rich set of reactive operators (transform, filter, timing, combining). All other kernel modules that emit events use Signal as their event primitive.

## Import

```luau
local Signal = require(path.to.Signal)
```

## Types

### `Signal<Value>`
```luau
export type Signal<Value> = ReadableSignal<Value> & {
    Fire: (self: Signal<Value>, payload: Value) -> (),
}
```
A writable signal. Created with `Signal.New()`.

### `ReadableSignal<Value>`
```luau
export type ReadableSignal<Value> = BaseReadableSignal<Value> & {
    Map: ..., Scan: ..., MergeMap: ..., SwitchMap: ...,
    TakeUntil: ..., SkipUntil: ..., SampleBy: ...,
    BufferCount: ..., BufferTime: ...,
}
```
A signal with the full operator set. `Map`, `Scan`, `MergeMap`, `SwitchMap`, `BufferCount`, and `BufferTime` change the value generic and return `BaseReadableSignal<NewValue>`. The remaining operators preserve the `Value` generic.

### `BaseReadableSignal<Value>`
```luau
export type BaseReadableSignal<Value> = {
    Connect: ..., Once: ..., Wait: ...,
    DisconnectAll: ..., Destroy: ..., IsDestroyed: ...,
    ReplayCount: ..., ReplayTime: ..., ClearReplay: ...,
    Filter: ..., Take: ..., Skip: ...,
    TakeWhile: ..., SkipWhile: ...,
    Debounce: ..., Throttle: ..., Delay: ...,
}
```
The stable base type returned by generic-changing operators like `Map`. All operators on this type preserve `Value` and return `BaseReadableSignal<Value>`. Callers working with a `BaseReadableSignal` cannot call `Fire`, `Map`, `Scan`, or the other generic-changing operators.

### `ThrottleOptions`
```luau
export type ThrottleOptions = {
    Leading: boolean?,
    Trailing: boolean?,
}
```

### `SequenceOptions`
```luau
export type SequenceOptions = {
    MinTimeBetween: number?,
    MaxTimeBetween: number?,
    MinTotalTime: number?,
    MaxTotalTime: number?,
    ResetOnMismatch: boolean?,
    FireOnMismatch: boolean?,
}
```

### `SequenceResult`
```luau
export type SequenceResult = {
    Time: number,
    Completed: boolean,
}
```

### `ReplayPolicy`
```luau
export type ReplayPolicy = "Count" | "Time"
```

## Public API — Constructors

### `Signal.New<Value>(): Signal<Value>`

Creates a new writable signal with no listeners and no replay buffer.

### `Signal.Never<Value>(): BaseReadableSignal<Value>`

Creates a signal that can never be fired. Calling `Fire` on it raises an error. Useful as a typed no-op placeholder. Returns `BaseReadableSignal` since `Fire` is intentionally inaccessible.

### `Signal.After(seconds: number): BaseReadableSignal<nil>`

Creates a signal that fires `nil` exactly once after `seconds` seconds, then self-destructs. Uses `Scheduler.Delay` internally; the timer handle is attached to the signal and cancelled on `Destroy`.

**Usage errors:** `seconds` must be non-negative.

### `Signal.Every(seconds: number): BaseReadableSignal<nil>`

Creates a signal that fires `nil` every `seconds` seconds on a repeating interval. Uses `Scheduler.Delay` recursively; the active timer handle is cancelled on `Destroy`.

**Usage errors:** `seconds` must be positive.

### `Signal.FromRoblox<Value>(robloxSignal, mapper?): BaseReadableSignal<Value | { any }>`

Bridges a `RBXScriptSignal` into a kernel Signal. Without `mapper`, fires a packed array of the Roblox event arguments (`{ any }` with `.n`). With `mapper`, fires the return value of `mapper(...)`. Mapper errors route through `ErrorHandler.Protect({ Module = "Signal", Phase = "FromRoblox" })` and suppress the fire. The Roblox connection is cleaned up on `Destroy`.

**Usage errors:** first argument must be a `RBXScriptSignal`. `mapper` must be a function or `nil`.

### `Signal.IsSignal(value: unknown): boolean`

Returns `true` if `value` is a signal handle created by this module (live or destroyed).

### `Signal.IsLiveSignal(value: unknown): boolean`

Returns `true` if `value` is a signal handle that has not been destroyed.

## Public API — Combinators

### `Signal.Merge<Value>(signals): BaseReadableSignal<Value>`

Creates a signal that forwards payloads from any of the source signals. Destroying any source destroys the derived signal. `signals` must be a non-empty dense array of live signals.

### `Signal.Zip<Value>(signals): BaseReadableSignal<{ Value }>`

Creates a signal that fires a packed array once each source has contributed exactly one payload for the current "round." Slots reset after each fire. Nil payloads are preserved via `.n` field. Each source contributes at most once per round; additional fires before the round completes are discarded.

**Gotcha — duplicate fires per round are silently dropped:** If a signal fires twice in the same round, only the first fire fills its slot; the second is ignored with no warning. If you need every fire, use `Signal.Merge` instead.

### `Signal.Race<Value>(signals): BaseReadableSignal<Value>`

Creates a signal that forwards payloads from the first source to fire. After the first fire, all other sources are disconnected (the winner remains). Destroying a source before any winner destroys the derived signal.

**Gotcha — sources are not destroyed:** `Race` only disconnects listeners on losing sources; it does not destroy the source signals. If your sources have side-effects (timers, Roblox connections) you must destroy them manually after the race concludes.

### `Signal.Sequence<Value>(signals, options?): BaseReadableSignal<SequenceResult>`

Creates a signal that fires a `SequenceResult` when signals fire in the exact order specified in `signals`, with optional timing constraints. The sequence accepts the first fire from any signal; subsequent steps must come from the next signal in order. Duplicate signal references in `signals` are deduplicated (the listener connects once). `MinTimeBetween`/`MaxTimeBetween` only apply between accepted steps (not before the first). `ResetOnMismatch` (default `true`) resets progress on any failed step or timing violation. `FireOnMismatch` (default `false`) fires `{ Time = elapsed, Completed = false }` on failures. `sequenceResult.Time` is the elapsed time since the first step.

## Instance API

### `signal:Connect(listener): Connection`

Subscribes `listener` to be called synchronously on each `Fire`. Listeners are called in connection order. Returns a `Connection`; disconnecting removes the listener. Listener errors route through `ErrorHandler.Protect({ Module = "Signal", Phase = "Listener" })` — under non-`"Throw"` policies, subsequent listeners still run.

**Usage errors:** `listener` must be a function. `signal` must not be destroyed.

### `signal:Once(listener): Connection`

Like `Connect` but disconnects automatically before the first invocation. The disconnect happens before the listener runs, so reentrant `Fire` from within the listener does not trigger a second call.

**Usage errors:** same as `Connect`.

### `signal:Fire(payload: Value): ()`

Fires the signal synchronously. All currently connected listeners receive the payload in connection order. Reentrant `Fire` is safe — disconnected listeners take effect after the outermost fire completes. Replay buffers are updated before listeners are called.

**Usage errors:** signal must not be destroyed. Signal must not be a `Never` signal.

### `signal:Wait(): Value`

Yields the calling coroutine until the signal fires once, then returns the payload. The resume is deferred via `Scheduler.Defer` to avoid resuming mid-listener-iteration. If the signal is destroyed while waiting, raises `"Signal.Wait: signal destroyed"`.

**Usage errors:** must be called from a yieldable coroutine. Signal must not be destroyed.

**Gotcha — deferred resume means one extra frame:** Because the resume is deferred via `Scheduler.Defer`, `Wait()` yields for at least two frames: the frame in which `Fire` is called, and the deferred frame when the coroutine is resumed. Code that expects synchronous continuation after `Wait()` will be surprised. If you need a synchronous callback, use `Connect` instead.

### `signal:DisconnectAll(): ()`

Disconnects all current listeners. Safe on destroyed signals (no-op). Pending replay deliveries for already-connected listeners may still run after this call.

### `signal:Destroy(): ()`

Destroys the signal. Disconnects all listeners, resumes all waiters with an error, clears the replay buffer, cancels all attached timer handles, and runs cleanup callbacks. Derived signals connected via `connectDerivedSignal` are also destroyed. Safe to call multiple times.

### `signal:IsDestroyed(): boolean`

Returns `true` if the signal has been destroyed.

## Replay Methods

Replay methods configure the signal to deliver buffered past payloads to new listeners. Only one policy may be active at a time.

### `signal:ReplayCount(count: number): BaseReadableSignal<Value>`

Retains the last `count` payloads. New listeners receive them via `Scheduler.Defer` in order. Returns `self` for chaining.

**Usage errors:** `count` must be a positive integer. A replay policy must not already be set. Signal must not be destroyed.

### `signal:ReplayTime(seconds: number): BaseReadableSignal<Value>`

Retains payloads fired within the last `seconds` seconds. Expired entries are removed when a new listener connects or when a new payload is stored. Returns `self`.

**Usage errors:** `seconds` must be positive. A replay policy must not already be set. Signal must not be destroyed.

### `signal:ClearReplay(): BaseReadableSignal<Value>`

Removes the active replay policy and clears the buffer. Returns `self`. Safe on destroyed signals.

## Operator Methods — Transform

### `signal:Map<MappedValue>(mapper): BaseReadableSignal<MappedValue>`

Creates a derived signal that fires `mapper(payload)` for each source fire. Mapper errors route through ErrorHandler and suppress the derived fire. Returns `BaseReadableSignal<MappedValue>`.

### `signal:Scan<Accumulator>(reducer, seed): BaseReadableSignal<Accumulator>`

Creates a derived signal that maintains a running accumulator. Each fire: `accumulator = reducer(accumulator, payload)`, then fires the new accumulator. Reducer errors route through ErrorHandler and the accumulator is not updated. Returns `BaseReadableSignal<Accumulator>`.

### `signal:MergeMap<InnerValue>(selector): BaseReadableSignal<InnerValue>`

Creates a derived signal. For each source fire, calls `selector(payload)` to get an inner signal, then subscribes to it. All active inner subscriptions are kept (unlike SwitchMap). Returns `BaseReadableSignal<InnerValue>`.

### `signal:SwitchMap<InnerValue>(selector): BaseReadableSignal<InnerValue>`

Like `MergeMap` but cancels the previous inner subscription on each new source fire. Only the most recent inner signal's payloads forward.

## Operator Methods — Filter

### `signal:Filter(predicate): BaseReadableSignal<Value>`

Forwards payloads only when `predicate(payload) == true` (exactly `true`, not just truthy). Predicate errors suppress the forwarding.

**Gotcha — strict boolean check:** The predicate must return the literal `true`, not a truthy value. A predicate that returns `1`, `"yes"`, or a non-nil object will be treated as `false` and the payload will be suppressed. This is intentional for type safety with Luau.

### `signal:Take(count): BaseReadableSignal<Value>`

Forwards at most `count` payloads, then self-destructs.

### `signal:Skip(count): BaseReadableSignal<Value>`

Discards the first `count` payloads, then forwards all subsequent ones.

### `signal:TakeWhile(predicate): BaseReadableSignal<Value>`

Forwards payloads while `predicate(payload) == true`. Destroys itself on the first non-`true` result or predicate error.

### `signal:SkipWhile(predicate): BaseReadableSignal<Value>`

Discards payloads while `predicate(payload) == true`. Starts forwarding after the first non-`true` result or predicate error.

### `signal:TakeUntil<StopperValue>(stopper): ReadableSignal<Value>`

Forwards payloads until `stopper` fires, then destroys itself. Destroying `stopper` also destroys the derived signal. `stopper` must be a live signal.

### `signal:SkipUntil<StarterValue>(starter): ReadableSignal<Value>`

Discards payloads until `starter` fires once. After that, forwards all payloads. `starter` must be a live signal.

### `signal:SampleBy<SamplerValue>(sampler): ReadableSignal<Value>`

Emits the most recent source payload each time `sampler` fires. If no payload has arrived since the last sample, nothing is emitted. Each emit clears the buffered payload. `sampler` must be a live signal. Destroying `sampler` destroys the derived signal.

## Operator Methods — Timing

### `signal:Debounce(seconds): BaseReadableSignal<Value>`

Delays forwarding until no new payload arrives for `seconds` seconds. Cancels and reschedules on each arrival. Only the most recent payload is forwarded. Timer handle is cancelled on `Destroy`.

### `signal:Throttle(seconds, options?): BaseReadableSignal<Value>`

Limits forwarding to at most once per `seconds` seconds. `Leading` (default `true`): forward the first payload immediately. `Trailing` (default `true`): forward the last payload seen during the window after the window closes. Timer handle is cancelled on `Destroy`.

### `signal:Delay(seconds): BaseReadableSignal<Value>`

Delays each payload by `seconds` seconds. Each payload is individually timed. All pending timer handles are cancelled on `Destroy`.

## Operator Methods — Buffering

### `signal:BufferCount(count, step?): BaseReadableSignal<{ Value } & { n: number }>`

Accumulates payloads and fires a packed array every `count` items. `step` controls how many items are removed after each fire (default `count`; set lower for sliding window). The packed array has an `.n` field for nil-awareness.

### `signal:BufferTime(seconds): BaseReadableSignal<{ Value } & { n: number }>`

Accumulates payloads for `seconds` seconds, then fires a packed array of all accumulated payloads. The first arrival starts the timer; subsequent arrivals within the window accumulate. Timer handle is cancelled on `Destroy`.

## Lifecycle behavior

Derived signals (from operators and combinators) are destroyed when their source signal is destroyed. Destroying a derived signal disconnects it from the source without destroying the source.

`Destroy` cancels all Scheduler-backed timer handles attached to the signal. `attachCleanupCallback` is the mechanism by which operators register cleanup logic — if a signal is already destroyed when `attachCleanupCallback` is called, the callback is run immediately.

## Error behavior

- Calling `Fire` on a destroyed signal is a no-op (no error).
- Calling `Fire` on a `Never` signal raises: `"Signal.Fire: cannot fire a never signal"`.
- `Connect`/`Once` on a destroyed signal raises.
- `Wait` on a destroyed signal raises.
- `ReplayCount`/`ReplayTime` on a destroyed signal raises.
- `ReplayCount`/`ReplayTime` when a policy is already set raises: `"Signal: only one replay policy may be applied"`.
- Listener errors route through `ErrorHandler.Protect({ Module = "Signal", Phase = "Listener" })`. Non-`"Throw"` policies allow subsequent listeners to continue.
- Mapper, reducer, predicate, and selector errors route through `ErrorHandler.Protect` with relevant phase names and suppress the operation without aborting the listener loop.

## Scheduler behavior

- `Wait` resumes via `Scheduler.Defer` to avoid resuming inside a listener iteration.
- Replay deliveries to new listeners are deferred via `Scheduler.Defer` per entry.
- `After`, `Every`, `Debounce`, `Throttle`, `Delay`, `BufferTime` use `Scheduler.Delay`; handles are cancelled on `Destroy`.

## Parallel Luau

Signal state (listeners, replay buffer, waiter list, fire depth) is stored in module-level tables. **All Signal API calls — `Fire`, `Connect`, `Once`, `Wait`, `Destroy`, and all operator/combinator constructors — must be made from the serial (main-thread) phase.** Calling any of these from a parallel-phase coroutine (`task.desynchronize()`) is not supported and will produce undefined behavior or errors.

`Signal.FromRoblox` connects to a Roblox signal; the resulting kernel signal's `Fire` is invoked from the Roblox event delivery system, which runs on the main thread. The mapper function passed to `FromRoblox` also runs on the main thread.

`Replay` deliveries to new listeners are deferred via `Scheduler.Defer`. In a parallel context, the deferred callback still runs on the main thread when it fires, but the `Connect` call itself must have been made from the main thread first.

## Nil behavior

Payloads of `nil` are valid. Replay entries use a presence-aware wrapper (`{ Value: unknown }`) so `nil` payloads are preserved in the buffer. `Zip` and `BufferCount`/`BufferTime` use `.n` on packed arrays for nil preservation.

## Not implemented / intentionally omitted

- Hot vs. cold distinction: all signals are hot (listeners receive only payloads fired after connecting, unless replay is active).
- Backpressure or observable-style scheduling.
- `fromPromise` / `fromTask`: create a signal manually and fire from a task body.
- Multiple replay policies simultaneously: only one of Count or Time may be active.

## Example

```luau
local Signal = require(path.to.Signal)

-- Basic use
local Hit: Signal.Signal<{ Damage: number }> = Signal.New()

local connection: Connection.Connection = Hit:Connect(function(payload)
    print("damage:", payload.Damage)
end)

Hit:Fire({ Damage = 10 })
connection:Disconnect()

-- Operators (Map changes the Value generic — returns BaseReadableSignal)
local DamageNumbers: Signal.BaseReadableSignal<number> = Hit:Map(function(payload)
    return payload.Damage
end)

DamageNumbers:Connect(function(damage: number)
    print("numeric damage:", damage)
end)

-- Replay: new subscribers get the last 3 payloads
local EventLog: Signal.Signal<string> = Signal.New()
EventLog:ReplayCount(3)

EventLog:Fire("a")
EventLog:Fire("b")
EventLog:Fire("c")

EventLog:Connect(function(entry)
    print("replayed:", entry) -- "a", "b", "c" deferred
end)

-- Sequence
local W: Signal.Signal<nil> = Signal.New()
local A: Signal.Signal<nil> = Signal.New()
local S: Signal.Signal<nil> = Signal.New()
local D: Signal.Signal<nil> = Signal.New()

local Konami: Signal.BaseReadableSignal<Signal.SequenceResult> = Signal.Sequence(
    { W, A, S, D },
    { MaxTimeBetween = 2 }
)
Konami:Connect(function(result) print("sequence done in", result.Time) end)

-- Roblox bridge
local TouchedSignal: Signal.BaseReadableSignal<BasePart> = Signal.FromRoblox(
    part.Touched,
    function(otherPart: BasePart) return otherPart end
)
```
