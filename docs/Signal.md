# Signal API Reference

`Signal` is the Kernel module for push-based reactive event streams.

Place this module at:

```text
ReplicatedStorage/Shared/Kernel/Signal
```

A signal represents a stream of payloads. Producers fire writable signals. Consumers connect listeners. Operators and combinators create readable derived signals without mutating their sources.

`Signal` depends on:

```text
ReplicatedStorage/Shared/Kernel/Connection
ReplicatedStorage/Shared/Kernel/ErrorHandler
ReplicatedStorage/Shared/Kernel/Scheduler
```

`Connection` owns listener lifecycle. `ErrorHandler` owns callback failure routing. `Scheduler` owns timing, replay delivery, and timer-backed signals.

---

## Exported Types

### `Signal.Signal<Value>`

```luau
type Signal<Value> = {
    Fire: (self: Signal<Value>, payload: Value) -> (),
    Connect: ..., Once: ..., Wait: ..., -- full readable interface
}
```

A writable signal created by `Signal.New`. Only this type should be manually fired.

### `Signal.ReplayPolicy`

```luau
type ReplayPolicy = "Count" | "Time"
```

Use values from `Signal.ReplayPolicy.Count` and `Signal.ReplayPolicy.Time`.

### `Signal.ThrottleOptions`

```luau
type ThrottleOptions = {
    Leading: boolean?,
    Trailing: boolean?,
}
```

Both default to `true` when `nil`.

### `Signal.SequenceOptions`

```luau
type SequenceOptions = {
    MinTimeBetween: number?,
    MaxTimeBetween: number?,
    MinTotalTime: number?,
    MaxTotalTime: number?,
    ResetOnMismatch: boolean?,
    FireOnMismatch: boolean?,
}
```

### `Signal.SequenceResult`

```luau
type SequenceResult = {
    Time: number,
    Completed: boolean,
}
```

---

## Constructors

### `Signal.New`

```luau
Signal.New(): Signal.Signal<Value>
```

Creates a new writable signal.

**Example**

```luau
local damageTaken: Signal.Signal<number> = Signal.New()

damageTaken:Connect(function(amount)
    print(`Took {amount} damage`)
end)

damageTaken:Fire(25)
```

> **Gotcha:** Luau does not support generic type arguments at call sites. Write `local sig: Signal.Signal<number> = Signal.New()`, not `Signal.New<number>()`.

---

### `Signal.Never`

```luau
Signal.Never(): Signal.BaseReadableSignal<Value>
```

Creates a readable signal that never emits. Useful as a disabled event source or neutral placeholder.

**Example**

```luau
local disabled: Signal.BaseReadableSignal<number> = Signal.Never()
-- listeners connect, but nothing ever fires
```

> **Gotcha:** `Signal.Never` is not meant to be fired. If Fire is reached dynamically it raises `"Signal.Fire: cannot fire a never signal"`. Use it only as a placeholder.

---

### `Signal.After`

```luau
Signal.After(seconds: number): Signal.BaseReadableSignal<nil>
```

Creates a readable timer signal that fires once after `seconds` seconds, emits `nil`, then destroys itself.

`seconds` must be non-negative. `0` is valid and schedules via `Scheduler.Defer`.

**Usage Errors**

```text
Signal.After: seconds must be non-negative
```

**Example**

```luau
Signal.After(5):Once(function()
    print("Five seconds elapsed")
end)
```

> **Gotcha:** After firing, the signal is destroyed. Any listeners added after firing will never receive the event.

---

### `Signal.Every`

```luau
Signal.Every(seconds: number): Signal.BaseReadableSignal<nil>
```

Creates a readable timer signal that emits `nil` repeatedly at the given interval until destroyed.

`seconds` must be strictly positive (greater than zero).

**Usage Errors**

```text
Signal.Every: seconds must be positive
```

**Example**

```luau
local ticker = Signal.Every(1)

local connection = ticker:Connect(function()
    print("tick")
end)

-- Later, to stop:
connection:Disconnect()
ticker:Destroy()
```

> **Gotcha:** Disconnecting a listener does not stop the underlying timer. Call `:Destroy()` on the signal when you no longer need it to stop all scheduling and prevent memory leaks.

---

### `Signal.FromRoblox`

```luau
Signal.FromRoblox(
    robloxSignal: RBXScriptSignal,
    mapper: ((...any) -> Value)?
): Signal.BaseReadableSignal<Value | { any }>
```

Bridges a Roblox `RBXScriptSignal` into a CoreAPI signal.

Without a mapper, the payload is `table.pack(...)`, preserving multiple arguments, nil holes, and `.n`.

With a mapper, the mapper receives the raw Roblox arguments and returns the emitted payload. Mapper failures route through `ErrorHandler` and the failed event is skipped.

**Usage Errors**

```text
Signal.FromRoblox: expected RBXScriptSignal
Signal.FromRoblox: mapper must be a function or nil
```

**Example**

```luau
local playerAdded = Signal.FromRoblox(game.Players.PlayerAdded, function(player)
    return player
end)

playerAdded:Connect(function(player)
    print("Player joined:", player.Name)
end)
```

> **Gotcha:** The returned signal is readable only. Destroying it disconnects the Roblox signal bridge.

---

## Predicates

### `Signal.IsSignal`

```luau
Signal.IsSignal(value: unknown): boolean
```

Returns whether `value` is a signal handle created by this module. This is an identity predicate — it returns `true` even after the signal is destroyed.

**Example**

```luau
local sig: Signal.Signal<number> = Signal.New()
sig:Destroy()
print(Signal.IsSignal(sig)) -- true
```

> **Gotcha:** `IsSignal` does not tell you whether the signal is still usable. Use `IsLiveSignal` to check liveness before calling APIs that require an active signal.

---

### `Signal.IsLiveSignal`

```luau
Signal.IsLiveSignal(value: unknown): boolean
```

Returns whether `value` is a signal handle that has not yet been destroyed.

**Example**

```luau
if not Signal.IsLiveSignal(source) then
    error("source must be a live Signal")
end
source:Connect(listener)
```

---

## Instance Methods

### `signal:Connect`

```luau
signal:Connect(listener: (payload: Value) -> ()): Connection.Connection
```

Connects a listener. Listeners are called synchronously during `Fire`. Each listener is protected independently through `ErrorHandler`, so one failure does not stop others.

**Usage Errors**

```text
Signal.Connect: signal is destroyed
Signal.Connect: listener must be a function
```

**Example**

```luau
local connection = sig:Connect(function(value)
    print("received:", value)
end)

-- Later:
connection:Disconnect()
```

> **Gotcha:** The returned `Connection` is the only way to stop this specific listener. If you discard it, you cannot disconnect that listener individually.

---

### `signal:Once`

```luau
signal:Once(listener: (payload: Value) -> ()): Connection.Connection
```

Connects a listener that disconnects itself after the first event.

**Example**

```luau
sig:Once(function(value)
    print("fired once:", value)
end)
```

> **Gotcha:** The listener does not run if the signal is destroyed before firing. The returned connection can be used to cancel the one-time listener before it fires.

---

### `signal:Fire`

```luau
signal:Fire(payload: Value): ()
```

Fires a writable signal synchronously. All listeners present at the time of firing run before `Fire` returns.

**Example**

```luau
local onScore: Signal.Signal<number> = Signal.New()
onScore:Fire(100)
```

> **Gotcha:** `nil` is a valid payload. Do not use `payload ~= nil` as a proxy for whether an event occurred. Use a separate boolean or a dedicated sentinel value.

---

### `signal:Wait`

```luau
signal:Wait(): Value
```

Yields the current coroutine until the signal fires once, then returns that payload.

Must be called from a yieldable coroutine. If the signal is destroyed while a coroutine is waiting, the wait raises a usage error.

**Example**

```luau
local value = sig:Wait()
print("Got:", value)
```

> **Gotcha:** If you need cancellation while waiting, use `signal:Connect` inside a `Task.Start` body and cancel the task instead. There is no way to interrupt `Wait` except by destroying the signal.

---

### `signal:DisconnectAll`

```luau
signal:DisconnectAll(): ()
```

Disconnects all current listeners without destroying the signal. Future listeners can still be connected after this call.

**Example**

```luau
sig:DisconnectAll()
```

---

### `signal:Destroy`

```luau
signal:Destroy(): ()
```

Destroys the signal. Destruction is idempotent.

Destruction:
1. Marks the signal destroyed.
2. Disconnects all listeners.
3. Resumes active waiters with a destroyed-signal error.
4. Clears replay state.
5. Cancels signal-owned scheduled work.
6. Runs cleanup callbacks through `ErrorHandler`.

**Example**

```luau
sig:Destroy()
```

> **Gotcha:** Destroying a source signal also destroys all derived signals created from it via operators. Hold separate references to derived signals if you need to independently control their lifetimes.

---

### `signal:IsDestroyed`

```luau
signal:IsDestroyed(): boolean
```

Returns whether the signal has been destroyed.

**Example**

```luau
if sig:IsDestroyed() then
    return
end
sig:Fire(value)
```

---

## Replay Methods

Replay is explicit. New listeners receive previous events only after a replay policy is configured.

Replay delivery is deferred through `Scheduler.Defer`, so `Connect` returns before replayed payloads are delivered.

Only one replay policy may be active at a time. Attempting to set a second policy raises:

```text
Signal: only one replay policy may be applied
```

### `signal:ReplayCount`

```luau
signal:ReplayCount(count: number): Signal.Signal<Value>
```

Configures count-based replay. New listeners receive the most recent `count` fired payloads.

`count` must be a positive integer.

Returns `self` for chaining.

**Usage Errors**

```text
Signal.ReplayCount: count must be a positive integer
Signal.ReplayCount: signal is destroyed
Signal: only one replay policy may be applied
```

**Example**

```luau
local messages: Signal.Signal<string> = Signal.New()
messages:ReplayCount(5)

messages:Fire("Hello")
messages:Fire("World")

-- New listener immediately receives "Hello" and "World" (deferred)
messages:Connect(function(msg)
    print(msg)
end)
```

> **Gotcha:** Replay delivery is deferred via `Scheduler.Defer`. The listener is connected synchronously and the replayed payloads arrive after the current execution cycle.

---

### `signal:ReplayTime`

```luau
signal:ReplayTime(seconds: number): Signal.Signal<Value>
```

Configures time-based replay. New listeners receive all payloads fired within the past `seconds` seconds.

`seconds` must be positive (greater than zero).

Returns `self` for chaining.

**Usage Errors**

```text
Signal.ReplayTime: seconds must be positive
Signal.ReplayTime: signal is destroyed
Signal: only one replay policy may be applied
```

**Example**

```luau
local events: Signal.Signal<string> = Signal.New()
events:ReplayTime(10) -- replay events from the last 10 seconds
```

> **Gotcha:** The time window is evaluated at `Connect` time, not at `Fire` time. Expired entries are pruned when the new listener connects.

---

### `signal:ClearReplay`

```luau
signal:ClearReplay(): Signal.Signal<Value>
```

Removes the active replay policy and clears all buffered payloads. Safe to call on a destroyed signal (no-op). Returns `self` for chaining.

**Example**

```luau
messages:ClearReplay()
```

---

## Operator Methods

Operators return derived readable signals. They do not mutate the source. When the source is destroyed, all derived signals created from it are also destroyed.

Operator callback failures route through `ErrorHandler`. The failed event is skipped unless the specific operator documents stricter behavior.

> **Type Inference Note:** Operators that change the payload type (`Map`, `Scan`, `MergeMap`, `SwitchMap`, `BufferCount`, `BufferTime`) return `Signal.BaseReadableSignal<NewType>` rather than `Signal.Signal<NewType>`. This is a Luau type system limitation — recursive generic types cannot change their own type parameter in a single definition. The returned signal works fully at runtime (you can `Connect`, `Wait`, `Filter`, `Throttle`, etc.), but you cannot chain another type-changing operator with type inference. The operators that preserve the payload type (`Filter`, `Take`, `Skip`, `TakeWhile`, `SkipWhile`, `Debounce`, `Throttle`, `Delay`) return the full `Signal.ReadableSignal<Value>` and do support further chaining with type inference.

### `signal:Filter`

```luau
signal:Filter(predicate: (Value) -> boolean): Signal.ReadableSignal<Value>
```

Creates a derived signal that only forwards events where the predicate returns exactly `true`.

**Usage Errors**

```text
Signal.Filter: predicate must be a function
```

**Example**

```luau
local positiveNumbers = numbers:Filter(function(n)
    return n > 0
end)
```

> **Gotcha:** The predicate must return exactly `true` to forward the event. Returning any other truthy value (a number, a string) causes the event to be dropped.

---

### `signal:Take`

```luau
signal:Take(count: number): Signal.ReadableSignal<Value>
```

Creates a derived signal that forwards at most `count` events, then destroys itself.

`count` must be a positive integer.

**Usage Errors**

```text
Signal.Take: count must be a positive integer
```

**Example**

```luau
local firstThree = events:Take(3)
firstThree:Connect(function(v)
    print("got:", v)
end)
```

> **Gotcha:** The derived signal destroys itself after the `count`-th event. The `count`-th event IS delivered to listeners before destruction. Listeners connected to the derived signal will stop receiving events after it destroys.

---

### `signal:Skip`

```luau
signal:Skip(count: number): Signal.ReadableSignal<Value>
```

Creates a derived signal that ignores the first `count` events, then forwards all subsequent events.

`count` must be a non-negative integer. `0` means no events are skipped.

**Usage Errors**

```text
Signal.Skip: count must be a non-negative integer
```

**Example**

```luau
local afterFirst = events:Skip(1)
```

---

### `signal:TakeWhile`

```luau
signal:TakeWhile(predicate: (Value) -> boolean): Signal.ReadableSignal<Value>
```

Creates a derived signal that forwards events while the predicate returns `true`. When the predicate returns `false` (or fails), the triggering event is dropped and the derived signal is destroyed.

**Usage Errors**

```text
Signal.TakeWhile: predicate must be a function
```

**Example**

```luau
local whileHealthy = health:TakeWhile(function(hp)
    return hp > 0
end)
```

> **Gotcha:** The event that causes the predicate to fail is NOT forwarded. The derived signal is destroyed on that event. If the predicate throws, it is treated as `false` — the derived signal is destroyed and no error is surfaced to the listener.

---

### `signal:SkipWhile`

```luau
signal:SkipWhile(predicate: (Value) -> boolean): Signal.ReadableSignal<Value>
```

Creates a derived signal that skips events while the predicate returns `true`. Once the predicate returns `false`, that event and all subsequent events are forwarded permanently. The switch is one-way.

**Usage Errors**

```text
Signal.SkipWhile: predicate must be a function
```

**Example**

```luau
local afterCombat = events:SkipWhile(function(e)
    return e == "Combat"
end)
```

> **Gotcha:** Unlike `TakeWhile`, the event that ends the skip phase IS forwarded. The predicate is never called again after the first false return — all subsequent events are forwarded unconditionally.

---

### `signal:Debounce`

```luau
signal:Debounce(seconds: number): Signal.ReadableSignal<Value>
```

Creates a derived signal that fires only after `seconds` seconds of silence on the source. Each new source event resets the timer. Only the most recent payload is forwarded.

`seconds` must be non-negative.

**Usage Errors**

```text
Signal.Debounce: seconds must be non-negative
```

**Example**

```luau
local settledSearch = searchInput:Debounce(0.3)
settledSearch:Connect(function(query)
    performSearch(query)
end)
```

> **Gotcha:** Only the last payload within the debounce window is forwarded. Intermediate payloads are discarded. If `seconds` is `0`, each event is still deferred through `Scheduler.Delay(0, ...)` — it is not delivered synchronously.

---

### `signal:Throttle`

```luau
signal:Throttle(seconds: number, opts: Signal.ThrottleOptions?): Signal.ReadableSignal<Value>
```

Creates a derived signal that limits the firing rate to at most once per `seconds` seconds window.

`seconds` must be positive (greater than zero).

`opts` defaults to `{ Leading = true, Trailing = true }`.

| Leading | Trailing | Behavior |
|---|---|---|
| `true` | `true` | First event in window fires immediately; last event in window fires at window end. |
| `true` | `false` | Only the first event in each window fires. |
| `false` | `true` | Only the last event in each window fires, at window end. |
| `false` | `false` | Nothing fires. |

**Usage Errors**

```text
Signal.Throttle: seconds must be positive
Signal.Throttle: opts must be a table or nil
Signal.Throttle: Leading must be a boolean or nil
Signal.Throttle: Trailing must be a boolean or nil
```

**Example**

```luau
local throttledClick = clickSignal:Throttle(0.5)
```

> **Gotcha:** Only one trailing payload is buffered per window. If multiple events arrive during a window, only the most recent one fires at the window end.

---

### `signal:Delay`

```luau
signal:Delay(seconds: number): Signal.ReadableSignal<Value>
```

Creates a derived signal that re-emits each source event after a delay of `seconds` seconds.

`seconds` must be non-negative.

Multiple events in-flight are tracked independently — each has its own timer.

**Usage Errors**

```text
Signal.Delay: seconds must be non-negative
```

**Example**

```luau
local delayed = events:Delay(1)
```

> **Gotcha:** Unlike `Debounce`, `Delay` does not coalesce events. Every source event produces exactly one delayed emission. If the source fires 10 times rapidly, 10 delayed events are queued.

---

### `signal:Map`

```luau
signal:Map(mapper: (Value) -> MappedValue): Signal.BaseReadableSignal<MappedValue>
```

Creates a derived signal that transforms each payload through `mapper` and emits the result.

**Usage Errors**

```text
Signal.Map: mapper must be a function
```

**Example**

```luau
local names = players:Map(function(player)
    return player.Name
end)
```

> **Gotcha — type inference:** `Map` returns `Signal.BaseReadableSignal<MappedValue>`, not `Signal.Signal<MappedValue>`. You cannot chain another `Map`, `Scan`, `MergeMap`, or `SwitchMap` on the result with type inference. The result is fully usable at runtime (`Connect`, `Wait`, `Filter`, `Throttle`, etc.) — only type-changing operators lose type inference when chained past one level.

---

### `signal:Scan`

```luau
signal:Scan(reducer: (Accumulator, Value) -> Accumulator, seed: Accumulator): Signal.BaseReadableSignal<Accumulator>
```

Creates a derived signal that folds each payload into a running accumulator and emits the accumulator after each fold.

**Usage Errors**

```text
Signal.Scan: reducer must be a function
```

**Example**

```luau
local runningTotal = scores:Scan(function(acc, score)
    return acc + score
end, 0)
```

> **Gotcha — type inference:** Like `Map`, `Scan` returns `Signal.BaseReadableSignal<Accumulator>`. See `Map` for the type inference limitation. The seed value is the first accumulator; the reducer receives the current accumulator and the new payload.

---

### `signal:MergeMap`

```luau
signal:MergeMap(selector: (Value) -> Signal.BaseReadableSignal<InnerValue>): Signal.BaseReadableSignal<InnerValue>
```

Creates a derived signal. For each source event, `selector` returns an inner signal. All inner signal subscriptions remain active concurrently — events from all active inner signals are forwarded.

**Usage Errors**

```text
Signal.MergeMap: selector must be a function
Signal.MergeMap: selector must return a Signal
```

**Example**

```luau
local allResponses = requests:MergeMap(function(request)
    return fetchResponseSignal(request)
end)
```

> **Gotcha — type inference:** Returns `Signal.BaseReadableSignal<InnerValue>`. See `Map` for the type inference limitation.
>
> **Gotcha — accumulation:** All inner subscriptions accumulate. There is no capacity limit. If the source fires frequently and inner signals live long, subscriptions grow indefinitely. Use `SwitchMap` when only the most recent inner signal matters.

---

### `signal:SwitchMap`

```luau
signal:SwitchMap(selector: (Value) -> Signal.BaseReadableSignal<InnerValue>): Signal.BaseReadableSignal<InnerValue>
```

Like `MergeMap`, but cancels the previous inner subscription before subscribing to the new inner signal.

**Usage Errors**

```text
Signal.SwitchMap: selector must be a function
Signal.SwitchMap: selector must return a Signal
```

**Example**

```luau
local latestSearchResult = searchQuery:SwitchMap(function(query)
    return searchSignal(query)
end)
```

> **Gotcha — type inference:** Returns `Signal.BaseReadableSignal<InnerValue>`. See `Map` for the type inference limitation.
>
> **Gotcha — cancellation:** `SwitchMap` only stops forwarding from the old inner signal by disconnecting from it. It does not cancel in-flight async work inside the previous selector — it is not a cancellation mechanism for async operations.

---

### `signal:TakeUntil`

```luau
signal:TakeUntil(stopper: Signal.BaseReadableSignal<any>): Signal.ReadableSignal<Value>
```

Creates a derived signal that forwards source events until `stopper` fires, then destroys itself.

`stopper` must be a live signal.

**Usage Errors**

```text
Signal.TakeUntil: stopper must be a live Signal
```

**Example**

```luau
local untilLogout = events:TakeUntil(playerLogout)
```

> **Gotcha:** If the stopper fires during a source event callback, the derived signal destroys on the same frame. The stopper event payload is not forwarded — only the source events up to (but not including) the stopper firing are delivered.

---

### `signal:SkipUntil`

```luau
signal:SkipUntil(starter: Signal.BaseReadableSignal<any>): Signal.ReadableSignal<Value>
```

Creates a derived signal that ignores source events until `starter` fires, then forwards all subsequent source events permanently.

`starter` must be a live signal.

**Usage Errors**

```text
Signal.SkipUntil: starter must be a live Signal
```

**Example**

```luau
local afterGameStart = events:SkipUntil(gameStarted)
```

> **Gotcha:** The starter is disconnected after its first fire. The switch is permanent. Events that fired on the source before the starter fires are lost.

---

### `signal:SampleBy`

```luau
signal:SampleBy(sampler: Signal.BaseReadableSignal<any>): Signal.ReadableSignal<Value>
```

Creates a derived signal that emits the most recent source payload whenever `sampler` fires. If no new source payload has arrived since the last sample, nothing fires.

`sampler` must be a live signal.

**Usage Errors**

```text
Signal.SampleBy: sampler must be a live Signal
```

**Example**

```luau
local sampledPosition = playerPosition:SampleBy(Signal.Every(0.1))
```

> **Gotcha:** Each sampler event consumes the buffered source payload. If the sampler fires twice before the source fires again, the second sampler event produces no emission. This prevents duplicate deliveries.

---

### `signal:BufferCount`

```luau
signal:BufferCount(count: number, step: number?): Signal.BaseReadableSignal<{ Value } & { n: number }>
```

Creates a derived signal that collects source events into batches and emits a `table.pack`-style array when `count` events are collected.

`count` must be a positive integer. `step` must be a positive integer if provided; defaults to `count`.

When `step < count`, the window slides (overlapping batches). When `step > count`, events between windows are skipped.

**Usage Errors**

```text
Signal.BufferCount: count must be a positive integer
Signal.BufferCount: step must be a positive integer
```

**Example**

```luau
local batches = events:BufferCount(3)
batches:Connect(function(batch)
    print(batch[1], batch[2], batch[3]) -- batch.n == 3
end)
```

> **Gotcha — type inference:** Returns `Signal.BaseReadableSignal<{ Value } & { n: number }>`. See `Map` for the type inference limitation.
>
> **Gotcha — step:** The emitted array always contains `count` elements. With `step < count`, old entries remain in the buffer after emission, creating overlapping windows.

---

### `signal:BufferTime`

```luau
signal:BufferTime(seconds: number): Signal.BaseReadableSignal<{ Value } & { n: number }>
```

Creates a derived signal that groups all source events within a `seconds`-second window into one batch array. The window starts on the first event after each flush.

`seconds` must be positive (greater than zero).

**Usage Errors**

```text
Signal.BufferTime: seconds must be positive
```

**Example**

```luau
local batchedUpdates = updates:BufferTime(0.1)
batchedUpdates:Connect(function(batch)
    applyAll(batch)
end)
```

> **Gotcha — type inference:** Returns `Signal.BaseReadableSignal<{ Value } & { n: number }>`. See `Map` for the type inference limitation.
>
> **Gotcha — empty windows:** If no events arrive during a window, nothing fires. The timer resets only when the next source event arrives.

---

## Static Combinators

### `Signal.Merge`

```luau
Signal.Merge(signals: { Signal.BaseReadableSignal<Value> }): Signal.BaseReadableSignal<Value>
```

Creates a readable signal that emits whenever any source emits. The payload from whichever source fired is forwarded directly.

**Example**

```luau
local anyInput = Signal.Merge({ mouseClick, touchTap, keyPress })
anyInput:Connect(function(event)
    handleInput(event)
end)
```

> **Gotcha:** When multiple sources fire in the same frame, each event is forwarded separately. `Merge` does not coalesce simultaneous events.

---

### `Signal.Zip`

```luau
Signal.Zip(signals: { Signal.BaseReadableSignal<Value> }): Signal.BaseReadableSignal<{ Value }>
```

Creates a readable signal that emits one array when every source has produced one queued value. Each slot fills exactly once per cycle; once all slots are filled, the array is emitted and all slots reset.

**Example**

```luau
local paired = Signal.Zip({ signalA, signalB })
paired:Connect(function(values)
    print(values[1], values[2])
end)
```

> **Gotcha:** If the same signal is passed in multiple slots, a single fire from that signal fills ALL of its slots simultaneously. This is not a bug — it reflects the identity-based slot assignment.

---

### `Signal.Race`

```luau
Signal.Race(signals: { Signal.BaseReadableSignal<Value> }): Signal.BaseReadableSignal<Value>
```

Creates a readable signal that mirrors the first source to fire. Once a winner is selected, the output becomes a permanent mirror of that source — it is not a one-shot signal.

**Example**

```luau
local fastest = Signal.Race({ serverResponse, localCache })
fastest:Connect(function(result)
    display(result)
end)
```

> **Gotcha:** `Race` is not one-shot. After the first source fires, the output continues to forward all events from that winning source. The non-winning sources remain subscribed but are not forwarded.

---

### `Signal.Sequence`

```luau
Signal.Sequence(
    signals: { Signal.BaseReadableSignal<Value> },
    opts: Signal.SequenceOptions?
): Signal.BaseReadableSignal<Signal.SequenceResult>
```

Creates a readable signal that detects whether the given signals fire in order within optional time constraints.

`SequenceResult` fields:

| Field | Type | Description |
|---|---|---|
| `Time` | `number` | Total elapsed time from first to last signal. |
| `Completed` | `boolean` | `true` when the full sequence completed. |

**Example**

```luau
local combo = Signal.Sequence({ upKey, upKey, downKey }, {
    MaxTimeBetween = 0.5,
})

combo:Connect(function(result)
    if result.Completed then
        print("Combo done in", result.Time, "seconds")
    end
end)
```

> **Gotcha:** When a signal appears multiple times in the sequence array, each occurrence is tracked as a separate step. The implementation deduplicates listeners on the same signal but checks the full ordered array — the same source can satisfy multiple sequential steps.

---

## Testing Recommendations

A strong Signal test suite should cover:

1. `Signal.New` creates a writable live signal.
2. `Signal.Never` returns a readable signal that never emits.
3. `Signal.After` fires once and destroys itself.
4. `Signal.Every` repeats until destroyed.
5. `Signal.IsSignal` remains `true` after destruction.
6. `Signal.IsLiveSignal` becomes `false` after destruction.
7. `Connect` returns a valid `Connection`; listener receives payloads.
8. `Once` fires exactly once.
9. `Fire` calls all connected listeners synchronously.
10. Listener errors route through `ErrorHandler` and do not stop other listeners.
11. `Wait` yields and returns the payload.
12. Destroying during `Wait` raises a usage error in the waiting coroutine.
13. Replay delivery is deferred, not synchronous.
14. Only one replay policy may be set per signal.
15. Each operator produces the expected filtering, transformation, or timing behavior.
16. Source destruction tears down derived signals.
