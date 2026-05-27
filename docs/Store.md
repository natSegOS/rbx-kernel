# Store

## Purpose

Store is a reactive state container. It holds a single value, notifies subscribers when that value changes, and supports derived stores computed from other stores. All other kernel modules that need to hold reactive state use Store as their primitive.

## Import

```luau
local Store = require(path.to.Store)
```

## Types

### `WritableStore<Value>`
```luau
export type WritableStore<Value> = ReadableStore<Value> & {
    Set: (self: WritableStore<Value>, value: Value) -> (),
    Update: (self: WritableStore<Value>, updater: (Value) -> Value) -> (),
}
```
A store that supports mutation. Created by `Store.Value`.

### `ReadableStore<Value>`
```luau
export type ReadableStore<Value> = BaseReadableStore<Value> & {
    Map: <SelectedValue>(
        self: ReadableStore<Value>,
        picker: (Value) -> SelectedValue,
        equals: ((SelectedValue, SelectedValue) -> boolean)?
    ) -> BaseReadableStore<SelectedValue>,
}
```
A store with `Map`. `Map` changes the value generic and returns `BaseReadableStore<SelectedValue>`. Created by `Store.Const`, `Store.Derive`, `Store.Select`, `Store.Combine`, `Store.AllTruthy`, `Store.AnyTruthy`, `Store.Match`, `Store.Readonly`, and the `store:Map(...)` operator.

### `BaseReadableStore<Value>`
```luau
export type BaseReadableStore<Value> = {
    Get: ..., Subscribe: ..., Changed: ..., Equals: ...,
    Name: ..., Deps: ..., Wait: ...,
    DisconnectAll: ..., IsDestroyed: ..., Destroy: ...,
}
```
The stable base type returned by `Map`. Does not expose `Set`, `Update`, or `Map`. Callers working with `BaseReadableStore` can read but not mutate the store.

### `SubscribeOptions`
```luau
export type SubscribeOptions = {
    Immediate: boolean?,
    Deferred: boolean?,
}
```

### `ValueOptions<Value>`
```luau
export type ValueOptions<Value> = {
    Name: string?,
    Equals: ((Value, Value) -> boolean)?,
    ReplaceName: boolean?,
}
```

### `DeriveOptions<Value>`
```luau
export type DeriveOptions<Value> = ValueOptions<Value>
```

### `RestoreOptions`
```luau
export type RestoreOptions = {
    Strict: boolean?,
}
```

### `Snapshot`
```luau
export type Snapshot = { [any]: any }
```
A table mapping store names (strings) or store handles to their captured values.

### `History<Value>`
```luau
export type History<Value> = {
    CanUndo: ReadableStore<boolean>,
    CanRedo: ReadableStore<boolean>,
    Undo: () -> boolean,
    Redo: () -> boolean,
    Clear: () -> (),
    Destroy: () -> (),
}
```

## Public API — Constructors

### `Store.Value<Value>(initialValue: Value, options: ValueOptions<Value>?): WritableStore<Value>`

Creates a new writable store with the given initial value. Supports `Name`, `Equals`, and `ReplaceName` options.

**Usage errors:** `options` must be a table or nil. `Name` must be a non-empty string or nil. `Equals` must be a function or nil. `ReplaceName` must be a boolean or nil. If `Name` is set and a store with that name is already registered and `ReplaceName` is not `true`, raises.

### `Store.Const<Value>(value: Value): ReadableStore<Value>`

Creates a read-only store whose value can never change. `Set` and `Update` are not available on the returned handle.

### `Store.Derive<Value>(computeValue: () -> Value, dependencies: { ReadableStore<any> }, options: DeriveOptions<Value>?): ReadableStore<Value>`

Creates a derived store that recomputes whenever any dependency changes. The initial value is computed synchronously during creation.

**Usage errors:** `computeValue` must be a function. `dependencies` must be a non-empty dense array of live stores. If the initial compute fails, raises. Supports `Name`, `Equals`, `ReplaceName` via options.

### `Store.Select<InputValue, SelectedValue>(sourceStore, selectValue, valuesAreEqual?): BaseReadableStore<SelectedValue>`

Creates a derived store that applies `selectValue` to the source's value. Equivalent to wrapping `Derive` over a single dependency. `valuesAreEqual` controls when downstream notification is suppressed.

**Usage errors:** `sourceStore` must be a live store. `selectValue` must be a function. `valuesAreEqual` must be a function or nil.

### `Store.Combine(values: { [any]: ReadableStore<any> }): ReadableStore<{ any }>`

Creates a derived store whose value is a table combining the values of all input stores. Accepts either a dense array (result is an array) or a string-keyed table (result mirrors the key structure).

**Usage errors:** `values` must be a non-empty table. Each entry must be a live store.

### `Store.AllTruthy(stores: { ReadableStore<any> }): ReadableStore<boolean>`

Creates a derived store that is `true` when every source store's value is truthy.

**Usage errors:** `stores` must be a non-empty dense array of live stores.

### `Store.AnyTruthy(stores: { ReadableStore<any> }): ReadableStore<boolean>`

Creates a derived store that is `true` when at least one source store's value is truthy.

**Usage errors:** `stores` must be a non-empty dense array of live stores.

### `Store.Match(sourceStore: ReadableStore<any>, cases: { [any]: ReadableStore<any> }): ReadableStore<any>`

Creates a derived store that selects from `cases` using the source store's value as a key. A `"_"` key acts as the default case. If no matching case is found at recompute time, `ErrorHandler.Report` is called with `Module = "Store", Phase = "Match"` and the previous value is retained.

**Gotcha — missing case retains previous value, not `nil`:** When the source key has no matching case and no `"_"` default, the derived store silently retains its last known value rather than becoming `nil`. This can hide logic errors where you expected a key transition to always have a matching case. Always provide a `"_"` default case for exhaustive matching, or add an assertion in your effect code.

**Gotcha — initial key must have a case:** `Store.Match` calls the compute function once during creation. If the source store's initial value has no matching key (and no `"_"` default), `Store.Match` raises immediately with `"Store.Match: initial case not found and no default '_' case"`. This is a construction-time error, not a runtime error.

**Usage errors:** `sourceStore` must be a live store. `cases` must be a table of live stores. An initial case must exist (matching key or `"_"`).

### `Store.Readonly<Value>(store: ReadableStore<Value>): ReadableStore<Value>`

Creates a derived store that mirrors the source but removes `Set` and `Update` from the returned type.

**Usage errors:** `store` must be a live store.

## Public API — Static Methods

### `Store.IsStore(value: unknown): boolean`

Returns `true` if `value` is a live store handle created by this module. Destroyed stores return `false`.

### `Store.Batch(block: () -> ()): ()`

Runs `block` synchronously. All store writes inside `block` are coalesced — subscribers are notified once after the outermost batch exits. Errors inside `block` are routed through `ErrorHandler.Report({ Module = "Store", Phase = "Batch" })`; writes made before the error remain applied (no rollback). Nested `Batch` calls are safe.

### `Store.Transaction(block: () -> ()): ()`

Like `Batch`, but notification is deferred via `Scheduler.Defer` instead of flushing synchronously. Useful when notification must not run in the same frame as the writes. Nested transactions work; flush is only scheduled when the outermost transaction exits.

### `Store.Snapshot(...: ReadableStore<any>): Snapshot`

Captures the current values of the given stores. Named stores are stored under their name string; unnamed stores are stored under their handle reference. Only named-store entries can be restored by `Restore`.

**Usage errors:** each argument must be a live store.

### `Store.Restore(snapshot: Snapshot, options: RestoreOptions?): ()`

Restores values from a snapshot. Only string-keyed entries are applied; handle-keyed entries are silently skipped (or raise if `Strict = true`). Unknown names and destroyed or non-writable stores are silently skipped (or raise if `Strict = true`). Runs inside a `Transaction` so all restores are flushed together.

**Usage errors:** `snapshot` must be a table. `Strict` must be a boolean or nil.

### `Store.History<Value>(store: WritableStore<Value>, limit: number?): History<Value>`

Creates an undo/redo history tracker for `store`. Subscribes to changes and maintains undo and redo stacks up to `limit` entries (default `100`). Returns a `History<Value>` with live `CanUndo`/`CanRedo` stores.

**Usage errors:** `store` must be a live writable store (kind `"value"`). `limit` must be a positive integer or nil.

## Instance API

### `store:Get(): Value`

Returns the current value. Raises if the store is destroyed.

### `store:Set(value: Value): ()`

Sets the store's value. If the new value equals the current value (via the custom `Equals` function or `==`), the store is not marked dirty and no notification occurs. Schedules a deferred notification flush.

**Usage errors:** store must not be destroyed. Store must be kind `"value"` (not const, derived, or readonly).

### `store:Update(updater: (Value) -> Value): ()`

Calls `updater(currentValue)` and sets the result. Updater errors propagate directly to the caller — they are not routed through `ErrorHandler`. Equivalent to `store:Set(updater(store:Get()))`.

**Usage errors:** `updater` must be a function. Same write restrictions as `Set`.

**Gotcha — updater errors are not swallowed by ErrorHandler policy:** Unlike signal listeners or store subscribers, an error thrown inside `updater` propagates directly to the `Update` call site. The active `ErrorHandler` policy has no effect here. Wrap with `pcall` in `Update` calls where the updater might fail.

### `store:Subscribe(listener: (Value, Value?) -> (), options: SubscribeOptions?): Connection.Connection`

Subscribes `listener` to be called each time the store's value changes after a flush. The listener receives `(newValue, oldValue)`. `oldValue` is `nil` on the first immediate call.

**Options:**
- `Immediate` (default `true`): call the listener once immediately with the current value.
- `Deferred` (default `false`): when `Immediate = true`, defer the initial call via `Scheduler.Defer` instead of calling synchronously.

**Gotcha — `oldValue` is `nil` on the immediate call:** When `Immediate = true` (the default), the listener is called once right away with `(currentValue, nil)`. `oldValue` is always `nil` on this first call. Do not assume `oldValue` is the previous value — it is only non-nil on subsequent change-triggered calls. If you pass `{ Immediate = false }` to opt out, your listener will never see the initial value; call `store:Get()` separately to read the current state.

**Gotcha — `Immediate = true, Deferred = true` is async:** When both flags are set, the initial call is scheduled via `Scheduler.Defer`. The listener will not have been called by the time `Subscribe` returns. This is useful when you want to avoid calling the listener synchronously during construction.

Listener errors route through `ErrorHandler.Protect({ Module = "Store", Phase = "Subscribe" })` and do not abort other listeners. Returns a `Connection`; disconnecting it stops further calls.

**Usage errors:** store must not be destroyed. `listener` must be a function.

### `store:Changed(): Signal.Signal<{ New: Value, Old: Value }>`

Returns the store's `Changed` signal, creating it lazily on first call. The signal fires after each flush with `{ New = newValue, Old = oldValue }`. Fires after all `Subscribe` listeners have run.

**Usage errors:** store must not be destroyed.

### `store:Map<SelectedValue>(picker, equals?): BaseReadableStore<SelectedValue>`

Creates a derived store equivalent to `Store.Select(store, picker, equals)`. Returns `BaseReadableStore<SelectedValue>`.

### `store:Equals(equals: (Value, Value) -> boolean): BaseReadableStore<Value>`

Creates a derived store with the same value but a custom equality function. Useful for suppressing notifications when the value is structurally equal but not reference-equal.

**Usage errors:** store must not be destroyed. `equals` must be a function.

### `store:Name(): string?`

Returns the store's registered name, or `nil` if unnamed or destroyed.

### `store:Deps(): { any }`

Returns a clone of the store's dependency array (stores it recomputes from). Empty for `value` and `const` stores.

### `store:Wait(): (Value, Value)`

Yields the calling coroutine until the store's value changes, then returns `(newValue, oldValue)`. The resume is deferred via `Scheduler.Defer`. If the store is destroyed while waiting, raises `"Store.Wait: store destroyed"`.

**Usage errors:** must be called from a yieldable coroutine. Store must not be destroyed.

### `store:DisconnectAll(): ()`

Disconnects all current subscribers. Safe on destroyed stores (no-op).

### `store:IsDestroyed(): boolean`

Returns `true` if the store has been destroyed.

### `store:Destroy(): ()`

Destroys the store. Recursively destroys all derived consumers, disconnects all subscribers, resumes all waiters with a destruction error, destroys the `Changed` signal if created, and deregisters the store's name. Safe to call multiple times.

## History API

### `history.CanUndo: ReadableStore<boolean>`

A live store that is `true` when there is at least one entry on the undo stack.

### `history.CanRedo: ReadableStore<boolean>`

A live store that is `true` when there is at least one entry on the redo stack.

### `history.Undo(): boolean`

Restores the previous value. Returns `true` if an undo was applied, `false` if the stack is empty or the history is destroyed.

### `history.Redo(): boolean`

Re-applies the next value. Returns `true` if a redo was applied, `false` if the stack is empty or the history is destroyed.

### `history.Clear(): ()`

Clears both the undo and redo stacks.

### `history.Destroy(): ()`

Disconnects the history subscription and destroys the `CanUndo`/`CanRedo` stores. Safe to call multiple times.

## Lifecycle behavior

Store handles live until `Destroy` is called. Derived stores are destroyed when any of their dependencies are destroyed. Destroying a store destroys all derived consumers transitively.

The `Changed` signal is created lazily and destroyed alongside the store.

## Notification behavior

Notifications are batched and deferred by default. After `Set` or `Update`, the store is marked dirty and a single `Scheduler.Defer` callback is scheduled (if none is already scheduled). All dirty stores are flushed in a single deferred pass.

Inside `Store.Batch`, the flush runs synchronously when the outermost batch exits. Inside `Store.Transaction`, the flush is scheduled via `Scheduler.Defer` when the outermost transaction exits.

Flush order within a store: subscribers in connection order, then the `Changed` signal, then waiters.

## Error behavior

- `Set`/`Update` on a destroyed, const, derived, or readonly store raises immediately.
- `Update` updater errors propagate directly — they are not caught or routed through `ErrorHandler`.
- Subscriber listener errors route through `ErrorHandler.Protect({ Module = "Store", Phase = "Subscribe" })` and do not abort remaining listeners.
- Custom `Equals` function errors route through `ErrorHandler.Protect({ Module = "Store", Phase = "Equals" })`; on failure, values are treated as not equal.
- Derived store compute errors route through `ErrorHandler.Protect({ Module = "Store", Phase = "Derive" })`; on failure, the store value is not updated.
- `Wait` on a destroyed store raises: `"Store.Wait: store destroyed"`.
- `Restore` with `Strict = true` raises on unnamed snapshot entries, unknown store names, destroyed stores, and non-writable stores.

## Scheduler behavior

- Dirty-flush is scheduled via `Scheduler.Defer`.
- `Transaction` schedules its flush via `Scheduler.Defer` on outermost exit.
- `store:Wait` resume is deferred via `Scheduler.Defer`.
- Deferred `Subscribe` initial calls use `Scheduler.Defer`.
- `store:Destroy` resumes waiters via `Scheduler.Defer`.

## Parallel Luau

Store state — subscriber lists, derived-consumer graphs, the named store registry, and the notification flush queue — is module-level shared state. **All Store API calls must be made from the serial (main-thread) phase.** Calling `Set`, `Update`, `Get`, `Subscribe`, `Batch`, `Transaction`, or `Derive` from a parallel-phase coroutine is not safe:

- `Set` / `Update` mark the store dirty and schedule a deferred flush via `Scheduler.Defer`. The flush iterates subscriber lists and fires the `Changed` signal — all of which touches shared state that other subscribers may be modifying.
- `Get` reads module-level state that can be concurrently modified by a `Set` on another thread.
- `Batch` / `Transaction` use a shared batch-depth counter that is not atomic.

In a Roblox game using Parallel Luau with Actors, each Actor has its own require cache, so each Actor has its own Store module instance. Stores created inside an Actor are isolated from stores in other Actors. However, within a single Actor, any `task.desynchronize()` / parallel work must call `task.synchronize()` before calling any Store API.

## Nil behavior

`nil` is a valid store value. `Get` returns `nil` if the stored value is `nil`. `Subscribe` delivers `nil` values normally. `Store.Const(nil)` is valid.

## Named store registry

Stores with a `Name` option are registered globally by name. A duplicate name raises unless `ReplaceName = true`. `Store.Restore` looks up stores by name. `Store.Snapshot` captures named stores under their name key (unnamed stores under their handle reference). The name is deregistered when the store is destroyed.

## Not implemented / intentionally omitted

- Synchronous flush outside of `Batch`: all non-batched writes are deferred.
- Rollback on `Batch`/`Transaction` block error: writes before the error remain applied.
- Multiple equality functions: only one `Equals` function per store.
- Undo/redo for derived stores: `Store.History` only supports `WritableStore` (`kind = "value"`).

## Example

```luau
local Store = require(path.to.Store)

-- Value store
local Health: Store.WritableStore<number> = Store.Value(100, { Name = "Health" })

local connection = Health:Subscribe(function(new: number, old: number?)
    print("health changed:", old, "->", new)
end)

Health:Set(80)
connection:Disconnect()

-- Derived store
local IsDead: Store.BaseReadableStore<boolean> = Health:Map(function(hp: number): boolean
    return hp <= 0
end)

-- Undo/redo
local history: Store.History<number> = Store.History(Health, 50)
Health:Set(50)
history.Undo()  -- restores 80
history.Undo()  -- restores 100
history.Redo()  -- advances to 80

history.Destroy()

-- Snapshot / Restore
local snap: Store.Snapshot = Store.Snapshot(Health)
Health:Set(0)
Store.Restore(snap)  -- Health back to 80

-- Combine
local X = Store.Value(1)
local Y = Store.Value(2)
local Position: Store.ReadableStore<{ number }> = Store.Combine({ X, Y })

-- Batch: subscribers notified once after the block
Store.Batch(function()
    X:Set(10)
    Y:Set(20)
end)
```
