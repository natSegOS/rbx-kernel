# Context

## Purpose

Context is a scoped dependency container. It gives Rule and FSM callbacks a typed, read-scoped view of the capabilities they need, valid only for the lifetime of the scope that owns them. Context is not a mutable bag — it is a principled alternative to implicit globals.

## Import

```luau
local Context = require(path.to.Context)
```

## Types

### `Context<Value>`
```luau
export type Context<Value> = BaseContext<Value> & {
    ProvideLazy: <ResolvedValue>(
        self: Context<Value>,
        key: ContextKey<ResolvedValue> | string,
        provider: LazyValueProvider<ResolvedValue>
    ) -> (),
    Layer: <LayerValues>(
        self: Context<Value>,
        values: LayerValues,
        cleanupCallback: DestroyCallback?
    ) -> BaseContext<LayerValues>,
    View: (
        self: Context<Value>,
        keys: { ContextKey<unknown> | string }
    ) -> BaseContext<unknown>,
}
```
A full context handle. Supports value provision (`Set`, `Provide`, `ProvideLazy`), child creation (`Layer`, `View`), and all read operations.

### `BaseContext<Value>`
```luau
export type BaseContext<Value> = {
    Require: <ResolvedValue>(self: BaseContext<Value>, key: ContextKey<ResolvedValue> | string) -> ResolvedValue,
    Maybe: <ResolvedValue>(self: BaseContext<Value>, key: ContextKey<ResolvedValue> | string) -> ResolvedValue?,
    Has: (self: BaseContext<Value>, key: ContextKey<unknown> | string) -> boolean,
    Set: <StoredValue>(self: BaseContext<Value>, key: ContextKey<StoredValue> | string, value: StoredValue) -> (),
    Provide: (self: BaseContext<Value>, values: ContextValues) -> (),
    Readonly: (self: BaseContext<Value>) -> BaseContext<Value>,
    Destroy: (self: BaseContext<Value>) -> (),
    IsDestroyed: (self: BaseContext<Value>) -> boolean,
    OnDestroy: (self: BaseContext<Value>, callback: DestroyCallback) -> Connection.Connection,
}
```
The read-capable handle type. Returned by `Layer`, `View`, and `Readonly`. Does not expose `ProvideLazy`, `Layer`, or `View` — views and readonly handles are endpoints, not composable context factories.

### `ContextKey<Value>`
```luau
export type ContextKey<Value> = {}
```
An opaque typed key. The `Value` type parameter is a phantom type used solely for type inference on `Require`, `Maybe`, `Set`, and `ProvideLazy`. Keys are created with `Context.Key` and are reference-equal.

### `ContextValues`
```luau
export type ContextValues = { [any]: unknown }
```
A table of key → value pairs accepted by `Provide`, `Layer`, and `Root`. Keys must be `ContextKey` handles or non-empty strings.

### `LazyValueProvider<Value>`
```luau
export type LazyValueProvider<Value> = (context: BaseContext<unknown>) -> Value
```
A factory function registered with `ProvideLazy`. Receives the requesting context handle so it can look up other values. Called at most once per key per layer; the result is cached.

### `DestroyCallback`
```luau
export type DestroyCallback = () -> ()
```
A callback invoked when a context is destroyed, or when `OnDestroy` is called on an already-destroyed context.

## Public API

### `Context.Root<Values>(values: Values): Context<Values>`

Creates a root context pre-populated with `values`. The `Values` type is preserved for inference. `values` must be a table; keys must be `ContextKey` handles or non-empty strings.

**Usage errors:** `values` must be a table. Each key must be a `ContextKey` or a non-empty string.

### `Context.Key<Value>(name: string): ContextKey<Value>`

Creates a new typed key identified by `name`. Each call returns a distinct key even if `name` is the same string. The name is used for readable error messages only — keys are compared by reference, not by name.

**Gotcha:** Two calls to `Context.Key("Foo")` produce **two different keys** — not the same key. A value stored under one cannot be retrieved by the other. Always module-scope a key and re-export that single value; never call `Context.Key` twice with the same name expecting them to be interchangeable.

**Usage errors:** `name` must be a non-empty string.

### `Context.IsContext(value: unknown): boolean`

Returns `true` if `value` is a context handle created by this module, whether live or destroyed.

## Instance API

### `context:Require<ResolvedValue>(key): ResolvedValue`

Resolves `key` by walking the context tree (current → parent → root). For views, `key` must be in the visible key set. For lazy providers, resolution happens here (see Lazy provider behavior below).

**Usage errors:** `key` must be a `ContextKey` or non-empty string. Raises if the context is destroyed, if the key is not visible in a view, or if the key is not found anywhere in the tree. If a lazy provider fails (non-`"Throw"` policy), raises `"Context.Require: lazy provider failed for key '<name>'"`.

### `context:Maybe<ResolvedValue>(key): ResolvedValue?`

Like `Require` but returns `nil` instead of raising when the key is absent, not visible, or when the context is destroyed. Does resolve lazy providers if the key is found.

**Gotcha:** `Maybe` returns `nil` for two distinct situations: (1) the key is absent from the tree, and (2) the key is present but its stored value is `nil`. These are indistinguishable from the return value alone. If you need to tell the difference, call `context:Has(key)` first — `true` means the key exists (even if the value is `nil`), `false` means it is absent.

### `context:Has(key): boolean`

Returns `true` if `key` is present anywhere in the tree (including as an unresolved lazy provider). Does **not** resolve lazy providers. Returns `false` if the key is absent, not visible, or the context is destroyed. Does not raise for invalid or missing keys.

**Gotcha:** `Has` returns `true` for keys registered via `ProvideLazy` even if the provider has never been called. The provider is invoked only on the first `Require` or `Maybe` for that key. Use `Has` for presence checks and `Require`/`Maybe` when you actually need the value.

### `context:Set<StoredValue>(key, value: StoredValue): ()`

Stores `value` under `key` in the current layer. Overwrites any existing stored value or lazy provider for that key. Only mutates the current layer.

**Usage errors:** context must be live. Context must be mutable (not a `View` or `Readonly`). `key` must be a `ContextKey` or non-empty string.

### `context:Provide(values: ContextValues): ()`

Stores multiple values in the current layer. Equivalent to calling `Set` for each entry. Note: Lua table literals drop `nil` values, so entries intended to store explicit `nil` presence must use `Set` instead.

**Gotcha:** `{ [MyKey] = nil }` is an empty table in Lua — the nil entry is never constructed. Calling `Provide` with such a literal is a silent no-op for that key. To make `Has(MyKey)` return `true` while the resolved value is `nil`, call `context:Set(MyKey, nil)` explicitly.

**Usage errors:** same as `Set`. `values` must be a table with valid keys.

### `context:ProvideLazy<ResolvedValue>(key, provider: LazyValueProvider<ResolvedValue>): ()`

Registers a lazy provider for `key`. The provider is called the first time `Require` or `Maybe` encounters this key in the tree. The result is cached; the provider is never called again for the same key in the same layer. Available only on `Context<Value>`, not on `BaseContext<Value>`.

**Usage errors:** same as `Set`. `provider` must be a function.

### `context:Layer<LayerValues>(values, cleanupCallback?): BaseContext<LayerValues>`

Creates a child layer parented to the current context. The child inherits all keys from the parent tree and can override or extend them. Destroying the parent destroys the child. `cleanupCallback` is called through `ErrorHandler.Protect({ Module = "Context", Phase = "Destroy" })` when the layer is destroyed. Available only on `Context<Value>`.

**Usage errors:** context must be live. `values` must have valid keys. `cleanupCallback` must be a function or `nil`.

### `context:View(keys: { ContextKey<unknown> | string }): BaseContext<unknown>`

Creates a read-only view exposing only the specified keys. Lookup for unlisted keys returns not-found, even if the parent has them. Mutating the view (`Set`, `Provide`) raises. Views are endpoints — they return `BaseContext`, which has no `Layer`, `View`, or `ProvideLazy`. Destroying the source context destroys the view. Available only on `Context<Value>`.

**Usage errors:** context must be live. `keys` must be a sequential array of `ContextKey` handles or non-empty strings.

### `context:Readonly(): BaseContext<Value>`

Creates a read-only view over the full context, inheriting the same visible key set. Equivalent to `View(allCurrentlyVisibleKeys)` but without explicitly enumerating keys.

**Usage errors:** context must be live.

### `context:Destroy(): ()`

Destroys the context. Recursively destroys all child layers and views, then runs the layer's cleanup callback (if any) and all `OnDestroy` callbacks, then releases stored values and lazy provider references. Safe to call multiple times — subsequent calls are no-ops.

### `context:IsDestroyed(): boolean`

Returns `true` if the context has been destroyed.

### `context:OnDestroy(callback: DestroyCallback): Connection.Connection`

Registers `callback` to be called when the context is destroyed. Returns a `Connection` whose disconnect removes the registration. If the context is already destroyed when `OnDestroy` is called, `callback` is scheduled via `Scheduler.Defer` and the returned connection is already disconnected. Errors route through `ErrorHandler.Protect({ Module = "Context", Phase = "OnDestroy" })`.

**Usage errors:** `callback` must be a function.

## Lifecycle behavior

A root context lives until `Destroy` is called. Layers live until their root/parent is destroyed or until they are explicitly destroyed. Views live until their source context is destroyed or until explicitly destroyed.

Destruction order within a context: child contexts first (recursively), then cleanup callback, then `OnDestroy` callbacks, then storage release.

Destroying a view does not destroy its source context. Destroying a source context destroys all views derived from it.

## Lookup behavior

`Require` and `Maybe` walk: current layer's stored/lazy entries → parent layer → ... → root. Views first verify the key is in their visible set, then delegate to the source.

`Has` uses the same walk but does not trigger lazy providers.

## Lazy provider behavior

- Providers are called with the **requesting** context handle (the one `Require` was called on), not the context where the provider is registered.
- If a provider triggers a lookup for its own key (direct or indirect cycle), raises: `"Context.Require: lazy provider cycle for key '<name>'"`.
- On success, the result is cached in the layer's stored value map (replacing the lazy provider entry). `nil` results are cached with presence — `Has` returns `true` after a successful `nil` resolve.
- On failure: error is routed through `ErrorHandler.Protect({ Module = "Context", Phase = "LazyProvider", Name = "<keyName>" })`. If the policy is not `"Throw"`, `Require` then raises `"Context.Require: lazy provider failed for key '<name>'"`. Failed providers are **not** cached — the next `Require` will retry the provider.

## Nil behavior

Explicit `nil` is a valid stored value. Presence is tracked via the `StoredValueByKey` wrapper (`{ Value: unknown }`), not by whether the value is non-nil. This means:
- `Has` returns `true` for a key whose value is `nil`.
- `Maybe` returns `nil` both when the key is absent and when the key is present with value `nil`.
- `Provide` with a table containing a `nil` entry will silently drop that entry (Lua table literal behavior). Use `Set` to store explicit `nil`.

## Error behavior

- Destroyed context: any mutating method, `Require`, `Layer`, or `View` raises.
- Read-only context (`View`/`Readonly`): `Set`, `Provide`, `ProvideLazy` raise.
- Invalid key: `Require`, `Set`, etc. raise.
- View key not visible: `Require` raises. `Maybe` returns `nil`.

## Scheduler behavior

`OnDestroy` called on an already-destroyed context defers the callback via `Scheduler.Defer` so all `OnDestroy` callbacks experience consistent asynchronous delivery regardless of when they were registered relative to destruction.

## Parallel Luau

Context's private state — the context record map, lazy provider entries, and child-list tracking — is stored in module-level tables. **All Context API calls must be made from the serial (main-thread) phase.** Calling `Require`, `Set`, `Provide`, `Layer`, `Destroy`, or any other Context method from a parallel-phase coroutine (`task.desynchronize()`) is not safe and will race with other threads reading or writing the same records.

**Gotcha — each Actor has its own Context module instance:** In a Roblox game using Parallel Luau with Actors, each Actor has its own require cache. A context created in one Actor cannot be passed to or used from another Actor — the handle's private state lives in the creating Actor's module instance and is not visible to others. All Context usage must stay within a single Actor (or the main script).

**Gotcha — `OnDestroy` on an already-destroyed context defers asynchronously:** If `OnDestroy` is called after `Destroy`, the callback fires on the next frame via `Scheduler.Defer`. Code that registers `OnDestroy` after destruction and then immediately checks side-effects will not see them yet.

## Not implemented / intentionally omitted

- Reactive state: use Store.
- Event streams: use Signal.
- Cancellation: use Task.Token.
- Mode lifecycle: use FSM.
- Security or authority: Context does not enforce access control beyond the type system.
- Reconnect or re-parent: destroyed contexts cannot be revived.

## Example

```luau
local Context = require(path.to.Context)

-- Root with typed keys
local PlayerKey: Context.ContextKey<Player> = Context.Key("Player")
local LevelKey: Context.ContextKey<number> = Context.Key("Level")

local root: Context.Context<{}> = Context.Root({
    [PlayerKey] = player,
    [LevelKey] = 1,
})

-- Resolve a value
local level: number = root:Require(LevelKey)

-- Create a child layer with overrides
local scoped: Context.BaseContext<{}> = root:Layer({ [LevelKey] = 99 })

-- Lazy provider with cycle detection
local HeavyKey: Context.ContextKey<HeavyResource> = Context.Key("HeavyResource")
root:ProvideLazy(HeavyKey, function(ctx)
    return HeavyResource.new(ctx:Require(PlayerKey))
end)

-- Read-only view for callbacks
local readOnly: Context.BaseContext<{}> = root:View({ PlayerKey })
local p: Player = readOnly:Require(PlayerKey)

-- Cleanup
local connection: Connection.Connection = root:OnDestroy(function()
    print("context gone")
end)

root:Destroy()
-- callback fires asynchronously (via Scheduler.Defer) on already-destroyed context
-- or synchronously during Destroy() when registered before destruction

connection:Disconnect() -- safe no-op after destroy
```
