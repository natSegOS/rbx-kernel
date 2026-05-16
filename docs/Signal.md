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

## Design Goals

`Signal` is designed around five ideas:

1. **Push-based events** — values flow from producer to listener.
2. **Readable/writable separation** — derived and timer signals can be consumed without pretending they are manually fireable.
3. **Composable operators** — transformations return new signals.
4. **Deterministic teardown** — destroying a source tears down owned derived signals and scheduled work.
5. **Centralized failure routing** — listener and operator callback failures route through `ErrorHandler`.

---

## Exported Types

## `BaseReadableSignal<Value>`

```luau
type BaseReadableSignal<Value> = {
    Connect: (self: BaseReadableSignal<Value>, listener: (Value) -> ()) -> Connection.Connection,
    Once: (self: BaseReadableSignal<Value>, listener: (Value) -> ()) -> Connection.Connection,
    Wait: (self: BaseReadableSignal<Value>) -> Value,
    DisconnectAll: (self: BaseReadableSignal<Value>) -> (),
    Destroy: (self: BaseReadableSignal<Value>) -> (),
    IsDestroyed: (self: BaseReadableSignal<Value>) -> boolean,
}
```

The minimal readable signal surface. Anything that emits values but should not be manually fired can return this shape.

Examples include:

```luau
Signal.Never<T>()
Signal.After(seconds)
Signal.Every(seconds)
Signal.Merge(signals)
Signal.Zip(signals)
Signal.Race(signals)
Signal.Sequence(signals, options)
```

---

## `ReadableSignal<Value>`

A readable signal plus operator methods such as `Map`, `Filter`, `Debounce`, `Throttle`, `Take`, `Skip`, and replay configuration.

Because Luau currently has limitations around recursive generic types that change their own type parameter, the implementation uses a base/full type split. Methods that preserve the same payload type live on the base shape; methods that change the payload type are exposed through the full readable signal surface.

---

## `Signal<Value>`

A writable signal.

```luau
type Signal<Value> = ReadableSignal<Value> & {
    Fire: (self: Signal<Value>, payload: Value) -> (),
}
```

Only signals created with `Signal.New` are intended to be manually fired.

---

## `ReplayPolicy`

```luau
type ReplayPolicy = "Count" | "Time"
```

Controls replay behavior for new listeners.

Use values from:

```luau
Signal.ReplayPolicy.Count
Signal.ReplayPolicy.Time
```

---

## Constructors

## `Signal.New`

```luau
Signal.New<Value>(): Signal.Signal<Value>
```

Creates a new writable signal.

### Example

```luau
local damageTaken = Signal.New<number>()

damageTaken:Connect(function(amount)
    print(`Took {amount} damage`)
end)

damageTaken:Fire(25)
```

---

## `Signal.Never`

```luau
Signal.Never<Value>(): Signal.BaseReadableSignal<Value>
```

Creates a readable signal that never emits.

`Never` is useful as a disabled event source or neutral placeholder. It intentionally does not return the writable `Signal<Value>` type because callers should not be encouraged to fire it.

Calling `Fire` on a never signal is a usage error if reached dynamically:

```text
Signal.Fire: cannot fire a never signal
```

---

## `Signal.After`

```luau
Signal.After(seconds: number): Signal.BaseReadableSignal<nil>
```

Creates a readable timer signal that fires once after `seconds`, emits `nil`, then destroys itself.

### Usage Errors

```text
Signal.After: seconds must be non-negative
```

### Example

```luau
Signal.After(5):Connect(function()
    print("Five seconds elapsed")
end)
```

---

## `Signal.Every`

```luau
Signal.Every(seconds: number): Signal.BaseReadableSignal<nil>
```

Creates a readable timer signal that emits `nil` repeatedly until destroyed.

### Usage Errors

```text
Signal.Every: seconds must be positive
```

### Example

```luau
local ticker = Signal.Every(1)

local connection = ticker:Connect(function()
    print("tick")
end)

ticker:Destroy()
connection:Disconnect()
```

---

## `Signal.FromRoblox`

```luau
Signal.FromRoblox<Value>(
    robloxSignal: RBXScriptSignal,
    mapper: ((...any) -> Value)?
): Signal.BaseReadableSignal<Value | { any }>
```

Bridges a Roblox `RBXScriptSignal` into a CoreAPI signal.

Without a mapper, the payload is `table.pack(...)`, preserving multiple arguments, nil holes, and `.n`.

With a mapper, the mapper receives the raw Roblox arguments and returns the emitted payload. Mapper failures route through `ErrorHandler`, and the failed Roblox event is skipped.

### Usage Errors

```text
Signal.FromRoblox: expected RBXScriptSignal
Signal.FromRoblox: mapper must be a function or nil
```

---

## Predicates

## `Signal.IsSignal`

```luau
Signal.IsSignal(value: unknown): boolean
```

Returns whether `value` is a signal handle created by this module.

This is an identity predicate. It remains true even after the signal is destroyed.

Use this when you need to answer:

> Did this value originate from `Signal`?

---

## `Signal.IsLiveSignal`

```luau
Signal.IsLiveSignal(value: unknown): boolean
```

Returns whether `value` is a signal handle created by this module and not destroyed.

This is a liveness predicate. Use it before APIs that require an operational signal.

### Example

```luau
if not Signal.IsLiveSignal(source) then
    ErrorHandler.RaiseUsageError("Example: source must be a live Signal")
end
```

---

## Static Combinators

## `Signal.Merge`

```luau
Signal.Merge<Value>(signals: { Signal.BaseReadableSignal<Value> }): Signal.BaseReadableSignal<Value>
```

Creates a readable signal that emits whenever any source emits.

---

## `Signal.Zip`

```luau
Signal.Zip<Value>(signals: { Signal.BaseReadableSignal<Value> }): Signal.BaseReadableSignal<{ Value }>
```

Creates a readable signal that emits one array when every source has produced one queued value.

---

## `Signal.Race`

```luau
Signal.Race<Value>(signals: { Signal.BaseReadableSignal<Value> }): Signal.BaseReadableSignal<Value>
```

Creates a readable signal that mirrors the first source to fire.

---

## `Signal.Sequence`

```luau
Signal.Sequence<Value>(
    signals: { Signal.BaseReadableSignal<Value> },
    options: Signal.SequenceOptions?
): Signal.BaseReadableSignal<Signal.SequenceResult>
```

Creates a readable signal that detects ordered signal sequences.

---

## Instance Methods

## `signal:Connect`

```luau
signal:Connect(listener: (payload: Value) -> ()): Connection.Connection
```

Connects a listener.

Listeners are called synchronously during `Fire`. Each listener is protected independently through `ErrorHandler`, so one listener failure does not prevent later listeners from running.

### Usage Errors

```text
Signal.Connect: signal is destroyed
Signal.Connect: listener must be a function
```

---

## `signal:Once`

```luau
signal:Once(listener: (payload: Value) -> ()): Connection.Connection
```

Connects a listener that disconnects itself after the first event.

---

## `signal:Fire`

```luau
signal:Fire(payload: Value): ()
```

Fires a writable signal synchronously.

`nil` is a valid payload. Do not use `payload ~= nil` as a proxy for whether an event occurred.

Only writable signals should be fired manually.

---

## `signal:Wait`

```luau
signal:Wait(): Value
```

Yields until the signal fires once, then returns that payload.

`Wait` must be called from a yieldable coroutine. If the signal is destroyed while waiting, the waiting coroutine resumes and raises:

```text
Signal.Wait: signal destroyed
```

The exact surfacing of that error still follows ordinary usage-error behavior; it is not a listener callback failure and is not routed through the runtime reporter.

---

## `signal:DisconnectAll`

```luau
signal:DisconnectAll(): ()
```

Disconnects all current listeners without destroying the signal.

---

## `signal:Destroy`

```luau
signal:Destroy(): ()
```

Destroys the signal.

Destruction:

1. marks the signal destroyed;
2. disconnects all listeners;
3. resumes active waiters with destroyed-signal failure;
4. clears replay state;
5. cancels signal-owned scheduled work;
6. runs cleanup callbacks through `ErrorHandler`.

Destruction is idempotent.

---

## `signal:IsDestroyed`

```luau
signal:IsDestroyed(): boolean
```

Returns whether the signal is destroyed.

---

## Replay APIs

Replay is explicit. New listeners receive previous events only after a replay policy is configured.

Replay delivery is deferred through `Scheduler.Defer`, so `Connect` returns before replayed payloads are delivered.

```luau
local messages = Signal.New<string>():ReplayCount(10)
```

Only one replay policy may be active at a time.

---

## Operators

Operators return derived readable signals.

They do not mutate the source signal.

Examples:

```luau
local positive = numbers:Filter(function(number)
    return number > 0
end)

local doubled = positive:Map(function(number)
    return number * 2
end)
```

Operator callback failures route through `ErrorHandler`. The failed event is skipped unless the specific operator documents stricter behavior.

---

## Complex Behavior

### `Fire` is synchronous

All connected listeners present at the time of firing are considered before `Fire` returns.

### Listener failures are isolated

Each listener is protected independently. A failed listener does not stop later listeners.

### Replay delivery is deferred

Replay uses `Scheduler.Defer` to avoid surprising synchronous work inside `Connect`.

### Identity and liveness are separate

`Signal.IsSignal(signal)` answers whether the handle came from this module.

`Signal.IsLiveSignal(signal)` answers whether it can still be used as a live source.

### Destroyed signals remain identifiable

A destroyed signal still satisfies `Signal.IsSignal`. This mirrors the broader Kernel distinction between identity and liveness.

---

## Gotchas

### Do not fire readable-only signals

`Signal.Never`, `Signal.After`, `Signal.Every`, and combinator results are meant to be consumed, not manually fired.

### Do not depend on replay being immediate

Replay is intentionally deferred.

### Do not forget listener lifecycle

Every `Connect` and `Once` returns a `Connection`.

```luau
local connection = signal:Connect(listener)
connection:Disconnect()
```

### Do not confuse destroyed with non-signal

Use `Signal.IsSignal` for identity.

Use `Signal.IsLiveSignal` for operational liveness.

---

## Testing Recommendations

A strong Signal test suite should cover:

1. `Signal.New` creates a writable live signal.
2. `Signal.Never` returns a readable signal and cannot be fired dynamically.
3. `Signal.After` fires once and destroys itself.
4. `Signal.Every` repeats until destroyed.
5. `Signal.IsSignal` remains true after destruction.
6. `Signal.IsLiveSignal` becomes false after destruction.
7. `Connect` returns a valid `Connection`.
8. `Once` fires only once.
9. `Fire` calls listeners synchronously.
10. Listener errors route through `ErrorHandler`.
11. `Wait` returns payloads.
12. Destroying during `Wait` raises a destroyed-signal usage error.
13. Replay delivery is deferred.
14. Operators return derived readable signals.
15. Source destruction tears down owned derived signals.
